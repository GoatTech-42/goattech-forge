// Host driver for the heating watchdog and the thermal runaway state machine, taken
// from the tree under test by tests/test-thermal-handoff.sh: the tree's own HeaterWatch
// (module/temperature.h) with its hotend and bed typedefs, and the tree's own
// Temperature::tr_state_machine_t::run() (module/temperature.cpp). The manage_heater()
// steps around them (hotend: runaway check then watch check; bed: watch check then
// runaway check; start_watching_*() on a new target and after each passed check) are
// modelled here in the same order as both trees. Temperatures follow scripted
// profiles in 100 ms steps. Host simulation only.
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <string>

typedef uint32_t millis_t;
typedef int16_t celsius_t;
typedef float celsius_float_t;
enum heater_id_t : int8_t { H_BED = -1, H_E0 = 0 };

static millis_t now_ms = 1000;
static millis_t millis() { return now_ms; }
constexpr millis_t next_millis(const millis_t ms) { return ms ?: 1; }
#define SEC_TO_MS(N) millis_t((N) * 1000UL)
#define ELAPSED(NOW, SOON) (int32_t((NOW) - (SOON)) >= 0)
#define PENDING(NOW, SOON) (!ELAPSED(NOW, SOON))
#define _MIN(a, b) ((a) < (b) ? (a) : (b))
#define ABS(a) ((a) < 0 ? -(a) : (a))
#define NEAR_ZERO(x) (std::fabs(x) < 0.000001f)
#define FPSTR(s) (s)
#define F(s) (s)
#define HEATER_IDLE_HANDLER 1

// Shipped config values (Configuration.h / Configuration_adv.h, checked by the script)
#define WATCH_TEMP_PERIOD 40
#define WATCH_TEMP_INCREASE 2
#define TEMP_HYSTERESIS 3
#define THERMAL_PROTECTION_PERIOD 40
#define THERMAL_PROTECTION_HYSTERESIS 4
#define WATCH_BED_TEMP_PERIOD 180
#define WATCH_BED_TEMP_INCREASE 2
#define TEMP_BED_HYSTERESIS 3
#define THERMAL_PROTECTION_BED_PERIOD 180
#define THERMAL_PROTECTION_BED_HYSTERESIS 2
#define WATCH_HOTENDS 1
#define WATCH_BED 1
#define WATCH_CHAMBER 0
#define WATCH_COOLER 0

static std::string error_kind;   // "" until _TEMP_ERROR, then "runaway" or "heating failed"
static float error_at_s = -1;
static const char *const str_t_thermal_runaway = "runaway", *const str_t_heating_failed = "heating failed";
#define _TEMP_ERROR(e, m, l, d) do{ if (error_kind.empty()) { error_kind = (m); error_at_s = now_ms / 1000.0f; } }while(0)
static void DWIN_Popup_Temperature(int, int) {}
static void dwinPopupTemperature(int) {}

#include "watch.inc"

struct Temperature {
  enum TRState : char { TRInactive, TRFirstHeating, TRStable, TRRunaway };
  enum IdleIndex : int8_t { IDLE_INDEX_E0 = 0, IDLE_INDEX_BED = 1 };
  struct idle_t { bool timed_out; };
  static inline idle_t heater_idle[2] = { { false }, { false } };
  static IdleIndex idle_index_for_id(const int8_t id) { return id == H_BED ? IDLE_INDEX_BED : IDLE_INDEX_E0; }
  typedef struct tr_state_machine_s {
    millis_t timer = 0;
    TRState state = TRInactive;
    celsius_float_t running_temp;
    void run(const celsius_float_t current, const celsius_float_t target, const heater_id_t heater_id, const uint16_t period_seconds, const celsius_float_t hysteresis_degc);
  } tr_state_machine_t;
};

#include "run.inc"

static int fails = 0;
static void check(bool ok, const std::string &name) {
  printf("%s: thermal_handoff: %s\n", ok ? "PASS" : "FAIL", name.c_str());
  fails += !ok;
}

// Piecewise-linear profile: (time s, temperature C) points, held after the last one.
struct Pt { float t, c; };
template<size_t N> static float at(const Pt (&p)[N], float t) {
  if (t <= p[0].t) return p[0].c;
  for (size_t i = 1; i < N; ++i)
    if (t <= p[i].t) return p[i - 1].c + (p[i].c - p[i - 1].c) * (t - p[i - 1].t) / (p[i].t - p[i - 1].t);
  return p[N - 1].c;
}

static std::string res() {
  if (error_kind.empty()) return "no error";
  char b[64]; snprintf(b, sizeof b, "%s at %.1f s", error_kind.c_str(), double(error_at_s - 1)); return b;
}

// Hotend: manage_heater() runs tr_state_machine.run() and then the watch check.
template<size_t N> static std::string hotend(const Pt (&p)[N], celsius_t target, float secs) {
  error_kind.clear(); error_at_s = -1; now_ms = 1000;
  Temperature::tr_state_machine_t tr{};
  hotend_watch_t watch{};
  watch.restart(celsius_t(at(p, 0)), target);   // setTargetHotend + start_watching_hotend
  for (float t = 0; t <= secs && error_kind.empty(); t += 0.1f) {
    now_ms = 1000 + millis_t(t * 1000 + 0.5f);
    const celsius_float_t c = at(p, t);
    tr.run(c, target, H_E0, THERMAL_PROTECTION_PERIOD, THERMAL_PROTECTION_HYSTERESIS);
    if (!error_kind.empty()) break;
    if (watch.elapsed(now_ms)) {
      auto temp = c;
      if (watch.check(temp)) watch.restart(c, target);
      else _TEMP_ERROR(H_E0, str_t_heating_failed, 0, temp);
    }
  }
  return res();
}

// Bed: manage_heater() runs the watch check and then tr_state_machine.run().
template<size_t N> static std::string bed(const Pt (&p)[N], celsius_t target, float secs) {
  error_kind.clear(); error_at_s = -1; now_ms = 1000;
  Temperature::tr_state_machine_t tr{};
  bed_watch_t watch{};
  watch.restart(celsius_t(at(p, 0)), target);   // setTargetBed + start_watching_bed
  for (float t = 0; t <= secs && error_kind.empty(); t += 0.1f) {
    now_ms = 1000 + millis_t(t * 1000 + 0.5f);
    const celsius_float_t c = at(p, t);
    if (watch.elapsed(now_ms)) {
      const auto deg = c;
      if (watch.check(deg)) watch.restart(c, target);
      else _TEMP_ERROR(H_BED, str_t_heating_failed, 0, deg);
    }
    if (!error_kind.empty()) break;
    tr.run(c, target, H_BED, THERMAL_PROTECTION_BED_PERIOD, THERMAL_PROTECTION_BED_HYSTERESIS);
  }
  return res();
}

static bool starts(const std::string &s, const char *p) { return s.rfind(p, 0) == 0; }
static float when(const std::string &s) { const size_t i = s.find(" at "); return i == std::string::npos ? -1 : std::stof(s.substr(i + 4)); }

int main() {
  // H1: normal heat-up to 200 C and hold.
  static const Pt h1[] = { {0, 25}, {87.5f, 200} };
  std::string r = hotend(h1, 200, 900);
  check(r == "no error", "hotend heats to 200 C and holds: no error (" + r + ")");

  // H2: heater stalls far below target at 120 C.
  static const Pt h2[] = { {0, 25}, {47.5f, 120} };
  r = hotend(h2, 200, 900);
  check(starts(r, "heating failed") && when(r) <= 47.5f + 2 * WATCH_TEMP_PERIOD, "hotend stalled at 120 C for target 200: heating failed within two watch periods (" + r + ")");

  // H3: heats to 197 C (inside 4 C of the target, never at it), then the reading falls to
  // 150 C (sensor coming loose or heater failing) and stays there.
  static const Pt h3[] = { {0, 25}, {82.5f, 190}, {117.5f, 197}, {300, 197}, {347, 150} };
  r = hotend(h3, 200, 1200);
  check(starts(r, "runaway"), "hotend at 197 C for target 200 then falling to 150 C: thermal runaway (" + r + ")");
  check(starts(r, "runaway") && when(r) >= 301 && when(r) <= 301 + THERMAL_PROTECTION_PERIOD + 1,
        "hotend runaway is raised within THERMAL_PROTECTION_PERIOD (40 s) of leaving the 4 C band (" + r + ")");

  // H4: heats to 197 C and holds there (inside the 4 C band): no error.
  static const Pt h4[] = { {0, 25}, {82.5f, 190}, {117.5f, 197} };
  r = hotend(h4, 200, 1200);
  check(r == "no error", "hotend holding at 197 C for target 200 (inside the 4 C band): no error (" + r + ")");

  // H5: heats to 195 C and stops rising (5 C short, outside the 4 C band).
  static const Pt h5[] = { {0, 25}, {82.5f, 190}, {107.5f, 195} };
  r = hotend(h5, 200, 1200);
  check(starts(r, "heating failed"), "hotend stalled at 195 C for target 200 (outside the 4 C band): heating failed (" + r + ")");

  // B1: bed heats to 60 C and holds.
  static const Pt b1[] = { {0, 25}, {350, 60} };
  r = bed(b1, 60, 1500);
  check(r == "no error", "bed heats to 60 C and holds: no error (" + r + ")");

  // B3: bed reaches 58.5 C (inside 2 C of the target, never at it), holds, then cools to 30 C.
  static const Pt b3[] = { {0, 25}, {335, 58.5f}, {600, 58.5f}, {1200, 30} };
  r = bed(b3, 60, 2000);
  check(starts(r, "runaway"), "bed at 58.5 C for target 60 then cooling to 30 C: thermal runaway (" + r + ")");
  check(starts(r, "runaway") && when(r) <= 600 + 20 + THERMAL_PROTECTION_BED_PERIOD + 1,
        "bed runaway is raised within THERMAL_PROTECTION_BED_PERIOD (180 s) of leaving the 2 C band (" + r + ")");

  // B4: bed holds at 58.5 C (inside the 2 C band): no error.
  static const Pt b4[] = { {0, 25}, {335, 58.5f} };
  r = bed(b4, 60, 2000);
  check(r == "no error", "bed holding at 58.5 C for target 60 (inside the 2 C band): no error (" + r + ")");

  return fails ? 1 : 0;
}
