// Host driver for the temperature wait before filament moves in feature/pause.cpp,
// taken from the tree under test by tests/test-pause-temp-wait.sh: the tree's own
// ensure_safe_temperature() (feature/pause.cpp) and, where the tree has them, its own
// Temperature::hotendOnTarget() and hotendReachedTarget() (module/temperature.h). The
// thermal manager reads (degHotend, wholeDegHotend, degTargetHotend, tooCold and
// targetTooColdToExtrude) and Marlin's heat-up flag are modelled here as both trees
// write them; the script checks that text. Each idle() call is one 100 ms step of a
// scripted nozzle temperature. Host simulation only.
#include <cstdint>
#include <cstdio>
#include <string>

typedef int16_t celsius_t;
typedef float celsius_float_t;
#define HOTEND_INDEX 0
#define E_NAME
#define TEMP_WINDOW 1   // shipped Configuration.h (checked by the script)
#define ABS(a) ((a) < 0 ? -(a) : (a))
#define WITHIN(N, L, H) ((N) >= (L) && (N) <= (H))
#define DEBUG_SECTION(...)
#define DEBUG_ECHOLNPGM(...)
#define STR_ERR_HOTEND_TOO_COLD "Hotend too cold"

enum PauseMode : int8_t { PAUSE_MODE_SAME, PAUSE_MODE_PAUSE_PRINT };
enum PauseMessage : int8_t { PAUSE_MESSAGE_HEATING };

static bool dry_run = false;              // M111 S8
#define DEBUGGING(F) dry_run
static int too_cold_msgs = 0;
#define SERIAL_ECHO_MSG(S) (++too_cold_msgs)

static struct { void pause_show_message(PauseMessage, PauseMode = PAUSE_MODE_SAME) {} } ui;
static struct { uint8_t extruder = 0; } motion;

static int wait_for_hotend_calls = 0;
static bool wait_for_hotend_result = true;

struct Temperature {
  static inline float celsius = 25;
  static inline celsius_t target = 0;
  static inline bool allow_cold_extrude = false, allow_cold_extrude_override = false;
  static inline celsius_t extrude_min_temp = 170;   // EXTRUDE_MINTEMP
  static celsius_float_t degHotend(const uint8_t) { return celsius; }
  static celsius_t wholeDegHotend(const uint8_t) { return static_cast<celsius_t>(celsius + 0.5f); }
  static celsius_t degTargetHotend(const uint8_t) { return target; }
  static bool tooCold(const celsius_t temp) { return !allow_cold_extrude && !allow_cold_extrude_override && temp < extrude_min_temp - (TEMP_WINDOW); }
  static bool targetTooColdToExtrude(const uint8_t) { return tooCold(degTargetHotend(HOTEND_INDEX)); }
  static void setTargetHotend(const celsius_t c, const uint8_t) { target = c; }
  static bool wait_for_hotend(const uint8_t, const bool = true) { ++wait_for_hotend_calls; return wait_for_hotend_result; }
  #include "helpers.inc"
};
static Temperature thermalManager;

// Scenario state driven by idle()
static int idles = 0, m108_after = -1;
static float step_c = 0;
static constexpr int CAP = 3000;   // 300 s of 100 ms steps: treat as still waiting
static bool capped = false;

struct Marlin {
  static inline bool wait_for_heatup = false;
  static bool is_heating() { return wait_for_heatup; }
  static void heatup_done() { wait_for_heatup = false; }
  static void idle() {
    ++idles;
    Temperature::celsius += step_c;
    if (m108_after >= 0 && idles >= m108_after) wait_for_heatup = false;   // M108 via emergency parser
    if (idles >= CAP) { capped = true; wait_for_heatup = false; }
  }
};
static Marlin marlin;

#include "est.inc"

static int fails = 0;
static void check(bool ok, const std::string &name, const std::string &detail = "") {
  printf("%s: pause_temp_wait: %s%s\n", ok ? "PASS" : "FAIL", name.c_str(),
         (!ok && !detail.empty()) ? (" (" + detail + ")").c_str() : "");
  fails += !ok;
}

struct Run { bool ret; int idles; bool capped; float end_c; celsius_t end_target; };
static Run run(float start_c, celsius_t target, float step, bool wait = false,
               int m108 = -1, bool cold_ok = false, bool dry = false) {
  Temperature::celsius = start_c; Temperature::target = target;
  Temperature::allow_cold_extrude = cold_ok; dry_run = dry;
  step_c = step; m108_after = m108; idles = 0; capped = false;
  too_cold_msgs = 0; wait_for_hotend_calls = 0;
  Marlin::wait_for_heatup = false;
  const bool r = ensure_safe_temperature(wait, PAUSE_MODE_PAUSE_PRINT);
  return { r, idles, capped, Temperature::celsius, Temperature::target };
}
static std::string got(const Run &r) {
  char b[160];
  snprintf(b, sizeof b, "ret %d, %d idle steps%s, ended at %.1f C, target %d", r.ret, r.idles,
           r.capped ? " (still waiting at the 300 s cap)" : "", r.end_c, r.end_target);
  return b;
}

int main() {
  Run r;
  // Waits that both trees share
  r = run(150, 200, 1.0f);
  check(r.ret && !r.capped && r.idles == 49 && r.end_c == 199,
        "heating 150 -> 200 C at 1 C/step: waits until 199 C (TEMP_WINDOW below target), returns true", got(r));
  r = run(200, 200, 0);
  check(r.ret && r.idles == 0, "nozzle at target 200 C: no wait", got(r));
  r = run(201, 200, 0);
  check(r.ret && r.idles == 0, "nozzle at 201 C, target 200 C (inside TEMP_WINDOW): no wait", got(r));
  r = run(25, 0, 5.0f);
  check(r.ret && r.end_target == 170 && r.idles == 29 && r.end_c == 170,
        "target 0: raised to EXTRUDE_MINTEMP 170 C, waits from 25 C until reached (5 C/step)", got(r));
  r = run(100, 200, 0, false, 20);
  check(r.ret && r.idles == 20 && !r.capped && too_cold_msgs == 0,
        "M108 while heating ends the wait, target 200 C is not too cold, returns true", got(r));
  r = run(100, 200, 0, false, -1, true);
  check(r.ret && r.idles == 0 && r.end_target == 200, "M302 (cold extrusion allowed): no wait, target kept", got(r));
  r = run(25, 0, 0, false, -1, true);
  check(r.ret && r.idles == 0 && r.end_target == 0, "M302 with target 0: target not raised, no wait", got(r));
  wait_for_hotend_result = false;
  r = run(100, 200, 0, true);
  check(!r.ret && r.idles == 0 && wait_for_hotend_calls == 1,
        "wait=true: hands off to wait_for_hotend() once and returns its result", got(r));
  wait_for_hotend_result = true;

  // 2.1.3 waits only for the nozzle to heat up (hotendReachedTarget), never for it to cool
  r = run(240, 200, -0.1f);
  check(r.ret && r.idles == 0,
        "nozzle 240 C, target lowered to 200 C (cooling 1 C/s): no wait, filament moves at once", got(r));
  r = run(205, 200, 0);
  check(r.ret && r.idles == 0 && !r.capped,
        "nozzle holding at 205 C, target 200 C: no wait", got(r));
  r = run(202, 200, 0);
  check(r.ret && r.idles == 0, "nozzle at 202 C, target 200 C (just past TEMP_WINDOW): no wait", got(r));
  r = run(25, 0, 0, false, -1, false, true);
  check(r.ret && r.idles == 0 && r.end_target == 0,
        "dry run (M111 S8) with target 0 and nozzle at 25 C: no wait", got(r));

  return fails ? 1 : 0;
}
