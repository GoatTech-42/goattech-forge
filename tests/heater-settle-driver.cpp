// Host driver for the M109/M190 settle wait in module/temperature.cpp, taken from the
// tree under test by tests/test-heater-settle.sh: the tree's own wait_for_hotend(),
// wait_for_bed(), wait_for_bed_heating(), preheat_for_probing() and, where the tree has
// them, its own HeaterInfo range tracking (module/temperature.h), settle helpers
// (heaters_settled(), wait_for_settle(), now_sec(), hotend_settled(), bed_settled()) and
// the range tracking lines at the top of manage_hotends() and manage_heated_bed(). The
// thermal readings and Marlin's heat-up flag are modelled here as both trees write them;
// the script checks that text. Each idle() call is one 100 ms step: the scripted heater
// temperatures move, then the tree's own range tracking runs, as Temperature::task() does
// from idle(). Host simulation only.
#include <cstdint>
#include <cstdio>
#include <string>

typedef int16_t celsius_t;
typedef float celsius_float_t;
typedef uint32_t millis_t;

// Shipped Configuration.h values (checked by the script)
#define TEMP_RESIDENCY_TIME 10
#define TEMP_WINDOW 1
#define TEMP_HYSTERESIS 3
#define TEMP_BED_RESIDENCY_TIME 10
#define TEMP_BED_WINDOW 1
#define TEMP_BED_HYSTERESIS 3
#define LEVELING_NOZZLE_TEMP 120
#define LEVELING_BED_TEMP 50
#define PROBING_NOZZLE_TEMP 0
#define PROBING_BED_TEMP 0
// Conditionals-5-post.h defaults (2.1.3), used only by trees that track range
#define TEMP_SETTLE_BAND TEMP_HYSTERESIS
#define TEMP_BED_SETTLE_BAND TEMP_BED_HYSTERESIS
#define HAS_TEMP_HOTEND 1
#define HAS_HOTEND 1
#define HAS_HEATED_BED 1
#define HOTENDS 1

#define MIN_COOLING_SLOPE_DEG 1.50
#define MIN_COOLING_SLOPE_TIME 60
#define MIN_COOLING_SLOPE_DEG_BED 1.00
#define MIN_COOLING_SLOPE_TIME_BED 60
#define HOTEND_INDEX 0
#define E_NAME
#define HOTEND_LOOP() for (int8_t e = 0; e < HOTENDS; e++)
#define ABS(a) ((a) < 0 ? -(a) : (a))
#define _MAX(a, b) ((a) > (b) ? (a) : (b))
#define _MIN(a, b) ((a) < (b) ? (a) : (b))
#define _BV(n) (1 << (n))
#define TEST(n, b) (!!((n) & _BV(b)))
#define WITHIN(N, L, H) ((N) >= (L) && (N) <= (H))
#define SEC_TO_MS(N) millis_t((N) * 1000UL)
#define MS_TO_SEC(N) millis_t((N) / 1000UL)
// core/millis_t.h, both trees
constexpr bool _PENDING(const millis_t now, const millis_t when) { return int32_t(when - now) > 0; }
constexpr bool _PENDING(const millis_t now, const millis_t start, const millis_t interval) { return (now - start) < interval; }
#define PENDING(V...)  _PENDING(V)
#define ELAPSED(V...) !_PENDING(V)
#define F(S) S
#define C(c) c
#define S_FMT "%s"
#define GET_TEXT(M) #M
#define STR_WAIT_FOR_HOTEND "Wait for hotend heating..."
#define STR_WAIT_FOR_BED "Wait for bed heating..."
#define SERIAL_ECHOLNPGM(...) ((void)0)
#define SERIAL_ECHOPGM(...) ((void)0)
#define SERIAL_ECHOLN(...) ((void)0)
#define SERIAL_EOL() ((void)0)
#define LCD_MESSAGE(M) ((void)0)
#define KEEPALIVE_STATE(S) ((void)0)
#define DEBUG_ECHO(...) ((void)0)
#define DEBUG_ECHOPGM(...) ((void)0)
#define DEBUG_EOL() ((void)0)
#define REMEMBER(N, V, X) Remember<decltype(V)> _rem_##N(V, X)

template<typename T> struct Remember {
  T &ref; T old;
  Remember(T &r, T v) : ref(r), old(r) { ref = v; }
  ~Remember() { ref = old; }
};

template<int N> struct SString {
  SString(const char *) {}
  SString &operator+=(long) { return *this; }
  SString &operator+=(char) { return *this; }
  void echo() {}
};

static millis_t sim_ms = 1000;
static millis_t millis() { return sim_ms; }

static int status_resets = 0;
static struct {
  void reset_status() { ++status_resets; }
  template<typename... A> void status_printf(A...) {}
  bool use_click() { return false; }
} ui;
static struct { uint8_t extruder = 0; } motion;
static struct { void reset_stepper_timeout() {} } gcode;
struct { uint8_t heat_flag = 1; } HMI_flag, hmiFlag;
struct duration_t { uint32_t value; };
static struct { duration_t duration() { return { sim_ms / 1000 }; } } print_job_timer;
millis_t dwin_heat_time = 0;

struct HeaterInfo {
  celsius_float_t celsius = 25;
  celsius_t target = 0;
  uint8_t soft_pwm_amount = 0;
  #include "heaterinfo.inc"
};

static void sim_step();
struct AutoTemp { bool enabled; };

struct Temperature {
  static inline HeaterInfo temp_hotend[HOTENDS];
  static inline HeaterInfo temp_bed;
  static inline AutoTemp autotemp = { false };
  typedef struct { celsius_t hotend, bed; } leveling_temp_t;
  static constexpr leveling_temp_t leveling_temp = { LEVELING_NOZZLE_TEMP, LEVELING_BED_TEMP };

  static celsius_float_t degHotend(const uint8_t) { return temp_hotend[0].celsius; }
  static celsius_t wholeDegHotend(const uint8_t) { return static_cast<celsius_t>(temp_hotend[0].celsius + 0.5f); }
  static celsius_t degTargetHotend(const uint8_t) { return temp_hotend[0].target; }
  static bool isHeatingHotend(const uint8_t) { return temp_hotend[0].target > temp_hotend[0].celsius; }
  static bool isCoolingHotend(const uint8_t) { return temp_hotend[0].target < temp_hotend[0].celsius; }
  static void setTargetHotend(const celsius_t c, const uint8_t) { temp_hotend[0].target = c; }
  static celsius_float_t degBed() { return temp_bed.celsius; }
  static celsius_t wholeDegBed() { return static_cast<celsius_t>(temp_bed.celsius + 0.5f); }
  static celsius_t degTargetBed() { return temp_bed.target; }
  static bool isHeatingBed() { return temp_bed.target > temp_bed.celsius; }
  static bool isCoolingBed() { return temp_bed.target < temp_bed.celsius; }
  static void setTargetBed(const celsius_t c) { temp_bed.target = c; }
  static void print_heater_states(const int8_t) {}

  static bool wait_for_hotend(const uint8_t target_extruder, const bool no_wait_for_cooling=true);
  static bool wait_for_bed(const bool no_wait_for_cooling=true);
  static void wait_for_bed_heating();
  static void preheat_for_probing(const bool early=false, const bool and_leveling=false);
  #include "settle-decls.inc"

  static void manage_hotends(const millis_t &ms) {
    (void)ms;
    #include "track-hotend.inc"
  }
  static void manage_heated_bed(const millis_t &ms) {
    (void)ms;
    #include "track-bed.inc"
  }
};
static Temperature thermalManager;

struct Marlin {
  static inline bool wait_for_heatup = false;
  static bool is_heating() { return wait_for_heatup; }
  static void heatup_start() { wait_for_heatup = true; }
  static void heatup_done() { wait_for_heatup = false; }
  static void idle() { sim_step(); }
};
static Marlin marlin;

#include "settle.inc"

// Scripted heaters: each moves toward its target plus a hold offset at a fixed rate
struct Script { float rate = 0.05f, hold = 0; };
static Script sh, sb;
static int idles = 0, m108_after = -1, dip_at = -1;
static float dip_by = 0;
static constexpr int CAP = 6000;   // 600 s of 100 ms steps: treat as still waiting
static bool capped = false;

static void move(HeaterInfo &h, const Script &s) {
  if (!h.target) return;
  const float goal = h.target + s.hold, d = goal - h.celsius;
  h.celsius += d > s.rate ? s.rate : d < -s.rate ? -s.rate : d;
}
static void sim_step() {
  sim_ms += 100;
  ++idles;
  move(Temperature::temp_hotend[0], sh);
  move(Temperature::temp_bed, sb);
  if (dip_at >= 0 && idles == dip_at) Temperature::temp_hotend[0].celsius -= dip_by;
  Temperature::manage_hotends(sim_ms);
  Temperature::manage_heated_bed(sim_ms);
  if (m108_after >= 0 && idles >= m108_after) Marlin::wait_for_heatup = false;   // M108 via emergency parser
  if (idles >= CAP) { capped = true; Marlin::wait_for_heatup = false; }
}

static int fails = 0;
static void check(bool ok, const std::string &name, const std::string &detail = "") {
  printf("%s: heater_settle: %s%s\n", ok ? "PASS" : "FAIL", name.c_str(),
         (!ok && !detail.empty()) ? (" (" + detail + ")").c_str() : "");
  fails += !ok;
}

// Reset the heaters, then hold them where a test starts for 'pre_s' seconds of idle() steps
static void setup(float hc, celsius_t ht, float bc, celsius_t bt, int pre_s = 0) {
  Temperature::temp_hotend[0] = HeaterInfo(); Temperature::temp_bed = HeaterInfo();
  Temperature::temp_hotend[0].celsius = hc; Temperature::temp_hotend[0].target = ht;
  Temperature::temp_bed.celsius = bc; Temperature::temp_bed.target = bt;
  sh = Script(); sb = Script(); sh.rate = sb.rate = 0;   // hold still during the lead-in
  m108_after = -1; dip_at = -1; capped = false; idles = 0;
  for (int i = 0; i < pre_s * 10; ++i) sim_step();
  sh = Script(); sb = Script();
  idles = 0; status_resets = 0;
  Marlin::wait_for_heatup = false;
}
struct Run { bool ret; int idles; bool capped; float end_c; };
static std::string got(const Run &r) {
  char b[160];
  snprintf(b, sizeof b, "ret %d, %.1f s (%d steps)%s, ended at %.2f C", r.ret, r.idles / 10.0f, r.idles,
           r.capped ? ", still waiting at the 600 s cap" : "", r.end_c);
  return b;
}
static Run m109(celsius_t target, bool r_mode = false) {
  Temperature::temp_hotend[0].target = target;
  const bool ret = Temperature::wait_for_hotend(0, !r_mode);
  return { ret, idles, capped, Temperature::temp_hotend[0].celsius };
}
static Run m190(celsius_t target, bool r_mode = false) {
  Temperature::temp_bed.target = target;
  const bool ret = Temperature::wait_for_bed(!r_mode);
  return { ret, idles, capped, Temperature::temp_bed.celsius };
}
// Steps from the start of the wait until the heater first came within 'band' of 'target'
static int entry_step(float start, float target, float rate, float band) {
  return int((ABS(target - start) - band) / rate + 0.999f);
}

int main() {
  Run r;
  // ---- Behaviour both trees share ----
  setup(100, 0, 25, 0);
  m108_after = 50;
  r = m109(200);
  check(!r.ret && r.idles == 50 && !r.capped, "M109 S200: M108 while heating ends the wait and returns false", got(r));
  setup(200, 200, 25, 0, 30);
  r = m109(180);
  check(r.ret && r.idles <= 1, "M109 S180 with the nozzle at 200 C: S does not wait for cooling, returns at once", got(r));
  setup(25, 0, 40, 0);
  m108_after = 30;
  r = m190(60);
  check(!r.ret && r.idles == 30, "M190 S60: M108 while heating ends the wait and returns false", got(r));
  setup(200, 0, 25, 0);
  sh.rate = 0.05f;
  r = m109(150);
  check(r.ret && r.idles <= 1, "M109 S150 with the nozzle at 200 C (target newly set): no wait for cooling", got(r));

  // Heat-up from cold: both end after TEMP_RESIDENCY_TIME, 2.1.3 counts from TEMP_SETTLE_BAND (3 C)
  setup(150, 0, 25, 0);
  r = m109(200);
  {
    const int band = entry_step(150, 200, 0.05f, TEMP_HYSTERESIS);   // 197 C at 0.5 C/s
    check(r.ret && !r.capped && r.idles >= band + 100 && r.idles <= band + 120,
          "M109 S200 from 150 C at 0.5 C/s: returns 10-12 s after first coming within 3 C (TEMP_SETTLE_BAND), as 2.1.3",
          got(r) + ", band entered at step " + std::to_string(band));
  }

  setup(200, 200, 25, 0, 60);
  r = m109(200);
  check(r.ret && r.idles <= 1,
        "M109 S200 with the nozzle settled at 200 C for 60 s: no residency wait", got(r));

  // ---- 2.1.3 counts the time already spent in range ----
  setup(200, 200, 25, 0, 4);
  r = m109(200);
  check(r.ret && r.idles >= 60 && r.idles <= 80,
        "M109 S200 after 4 s at 200 C: waits the rest of the 10 s residency (6-8 s), counting the 4 s already in range", got(r));
  setup(198, 200, 25, 0, 60);
  sh.hold = -2;
  r = m109(200);
  check(r.ret && r.idles == 0 && !r.capped,
        "M109 S200 with the nozzle holding 2 C low (198 C) for 60 s: settled inside the 3 C band, no wait", got(r));
  setup(198, 200, 25, 0);
  sh.hold = -2;
  r = m109(200);
  check(r.ret && !r.capped && r.idles >= 100 && r.idles <= 120,
        "M109 S200 with the nozzle holding at 198 C from the start: returns after 10-12 s, not held forever", got(r));
  setup(200, 200, 25, 0, 60);
  r = m109(210);
  {
    const int band = entry_step(200, 210, 0.05f, TEMP_HYSTERESIS);
    check(r.ret && r.idles >= band + 100 && r.idles <= band + 120,
          "M109 S210 after 60 s settled at 200 C: a new target starts the count again (10-12 s after 207 C)",
          got(r) + ", band entered at step " + std::to_string(band));
  }
  setup(150, 0, 25, 0);
  dip_at = entry_step(150, 200, 0.05f, TEMP_HYSTERESIS) + 50;   // 5 s into the band
  dip_by = 6;
  r = m109(200);
  {
    // After the dip the nozzle is ~6 C low and climbs back at 0.5 C/s into the band
    const int back = dip_at + int((6 - TEMP_HYSTERESIS) / 0.05f);
    check(r.ret && r.idles >= back + 95 && r.idles <= back + 125,
          "M109 S200 with a 6 C dip 5 s into the band: the count restarts when the nozzle comes back within 3 C",
          got(r) + ", back in band near step " + std::to_string(back));
  }
  setup(200, 200, 25, 0, 30);
  sh.rate = 0.05f;
  r = m109(180, true);
  {
    const int band = entry_step(200, 180, 0.05f, TEMP_HYSTERESIS);   // 183 C
    check(r.ret && r.idles >= band + 100 && r.idles <= band + 120,
          "M109 R180 from 200 C cooling at 0.5 C/s: returns 10-12 s after first coming within 3 C (183 C)",
          got(r) + ", band entered at step " + std::to_string(band));
  }

  // ---- Bed (M190) ----
  setup(25, 0, 60, 60, 60);
  r = m190(60);
  check(r.ret && r.idles <= 1,
        "M190 S60 with the bed settled at 60 C for 60 s: no residency wait (2.1.3's bed loop runs one idle step)", got(r));
  setup(25, 0, 40, 0);
  r = m190(60);
  {
    const int band = entry_step(40, 60, 0.05f, TEMP_BED_HYSTERESIS);
    check(r.ret && r.idles >= band + 100 && r.idles <= band + 120,
          "M190 S60 from 40 C at 0.5 C/s: returns 10-12 s after first coming within 3 C (TEMP_BED_SETTLE_BAND)",
          got(r) + ", band entered at step " + std::to_string(band));
  }
  setup(25, 0, 58, 60, 60);
  sb.hold = -2;
  r = m190(60);
  check(r.ret && r.idles <= 1 && !r.capped,
        "M190 S60 with the bed holding 2 C low (58 C) for 60 s: settled inside the band, no wait", got(r));
  setup(25, 0, 40, 60);
  sb.rate = 0.05f;
  Temperature::wait_for_bed_heating();
  r = { true, idles, capped, Temperature::temp_bed.celsius };
  {
    const int band = entry_step(40, 60, 0.05f, TEMP_BED_HYSTERESIS);
    check(!r.capped && r.idles >= band - 1 && r.idles <= band + 1,
          "wait_for_bed_heating() from 40 C to 60 C: waits only until the bed is within 3 C, no residency",
          got(r) + ", band entered at step " + std::to_string(band));
  }

  // ---- G29 preheat (PREHEAT_BEFORE_LEVELING: 120 C nozzle, 50 C bed) ----
  setup(120, 120, 50, 50, 60);
  Temperature::preheat_for_probing(false, true);
  check(idles == 0, "G29 preheat with both heaters settled at 120/50 C for 60 s: no wait",
        std::to_string(idles) + " steps");
  setup(118, 120, 50, 50, 60);
  sh.hold = -2;
  Temperature::preheat_for_probing(false, true);
  check(idles == 0 && !capped, "G29 preheat with the nozzle holding 2 C low (118 C) for 60 s: settled, no wait",
        std::to_string(idles) + " steps" + (capped ? ", still waiting at the 600 s cap" : ""));
  setup(25, 0, 25, 0);
  Temperature::preheat_for_probing(false, true);
  {
    const int hband = entry_step(25, 120, 0.05f, TEMP_HYSTERESIS), bband = entry_step(25, 50, 0.05f, TEMP_BED_HYSTERESIS);
    const int need = _MAX(hband, bband) + 100;
    check(!capped && idles >= need && idles <= need + 20 && Temperature::temp_hotend[0].target == 120 && Temperature::temp_bed.target == 50,
          "G29 preheat from cold: sets 120/50 C and waits until both have been within 3 C for 10-12 s",
          std::to_string(idles) + " steps, need about " + std::to_string(need));
  }
  return fails ? 1 : 0;
}
