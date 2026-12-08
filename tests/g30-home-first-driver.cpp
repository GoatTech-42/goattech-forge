// Host driver for G30 (single Z probe), taken from the tree under test by
// tests/test-g30-home-first.sh together with the tree's own
// Motion::axes_should_home() and Motion::homing_needed_error(). Stubs record every
// probe, move, leveling and message call. Host simulation only.
#include <cmath>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <string>

using std::isnan;
typedef uint8_t main_axes_bits_t;
enum AxisEnum : uint8_t { X_AXIS, Y_AXIS, Z_AXIS, I_AXIS, J_AXIS, K_AXIS, U_AXIS, V_AXIS, W_AXIS };
#define NUM_AXES 3
#define STR_AXES_MAIN "XYZ"
#define TEST(b, n) (((b) >> (n)) & 1)
#define CBI(b, n) ((b) &= ~(1 << (n)))
#define _FIRST3(a, b, c, ...) a; b; c
#define NUM_AXIS_CODE(...) _FIRST3(__VA_ARGS__)
#define LOOP_NUM_AXES(i) for (uint8_t i = 0; i < NUM_AXES; ++i)
#define F(s) (s)
#define GET_EN_TEXT_F(m) (m)
#define GET_TEXT_F(m) (m)
static const char *const MSG_HOME_FIRST = "Home %s First", *const MSG_ZPROBE_OUT = "Z Probe Past Bed";

static std::string trace;
static void T(const char *fmt, ...) {
  char b[160]; va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
  trace += b; trace += '\n';
}
#define SERIAL_ECHO_START() (trace += "echo:")
#define SERIAL_ECHOLN(s) T("%s", s)
#define LCD_MESSAGE(m) ui.set_status(m)
#define FTM_DISABLE_IN_SCOPE() T("ftm off in scope")

struct p_float_t { float v; int p; p_float_t(float v, int p) : v(v), p(p) {} };
template<int N> struct SString {
  std::string s;
  SString() {}
  template<class... A> SString(A... a) { (add(a), ...); }
  void add(const char *c) { s += c; }
  void add(p_float_t f) { char b[32]; snprintf(b, sizeof b, "%.*f", f.p, double(f.v)); s += b; }
  SString &setf(const char *fmt, const char *x) { char b[64]; snprintf(b, sizeof b, fmt, x); s = b; return *this; }
  void echoln() { trace += s; trace += '\n'; }
};

struct xy_pos_t { float x, y; xy_pos_t asLogical() const { return *this; } };
struct xyz_pos_t { float x, y, z; operator xy_pos_t() const { return { x, y }; } };
enum ProbePtRaise { PROBE_PT_NONE, PROBE_PT_STOW, PROBE_PT_LAST_STOW, PROBE_PT_RAISE };

static struct {
  void status_printf(int, const char *fmt, const char *x) { char b[64]; snprintf(b, sizeof b, fmt, x); T("ui status: %s", b); }
  void set_status(const char *s) { T("ui status: %s", s); }
} ui;

struct Motion {
  xyz_pos_t position{ 0, 0, 0 };
  static main_axes_bits_t axes_homed, axes_trusted;
  static bool axis_was_homed(AxisEnum a) { return TEST(axes_homed, a); }
  static bool axis_is_trusted(AxisEnum a) { return TEST(axes_trusted, a); }
  static main_axes_bits_t axes_should_home(main_axes_bits_t axis_bits = 7);
  static bool homing_needed_error(main_axes_bits_t axis_bits = 7);
  float raw_x(float v) { return v; }
  float raw_y(float v) { return v; }
  void remember_feedrate_scaling_off() { T("feedrate scaling off"); }
  void restore_feedrate_and_scaling() { T("feedrate scaling restored"); }
  void blocking_move(const xy_pos_t &p) { T("blocking_move X%.2f Y%.2f", double(p.x), double(p.y)); }
  void report_position() { T("report_position"); }
};
main_axes_bits_t Motion::axes_homed, Motion::axes_trusted;
static Motion motion;
#include "motion.inc"

static struct {
  bool sx, sy, se; float vx, vy; bool e; char last;
  bool seenval(char c) { last = c; return c == 'X' ? sx : c == 'Y' ? sy : false; }
  float value_linear_units() { return last == 'X' ? vx : vy; }
  bool boolval(char c, bool d) { return c == 'E' && se ? e : d; }
} parser;

static struct {
  bool reach; float z;
  void use_probing_tool(bool on = true) { (void)on; }
  bool can_reach(const xy_pos_t &) { return reach; }
  float probe_at_point(const xy_pos_t &p, ProbePtRaise r) {
    T("probe_at_point X%.2f Y%.2f %s", double(p.x), double(p.y), r == PROBE_PT_STOW ? "stow" : "none"); return z;
  }
  void move_z_after_probing() { T("move_z_after_probing"); }
} probe;
static void set_bed_leveling_enabled(bool on) { T("leveling %s", on ? "on" : "off"); }
static void process_subcommands_now(const char *s) { T("subcommands %s", s); }

#include "g30.inc"

static int fails;
static bool has(const char *s) { return trace.find(s) != std::string::npos; }
static void run(main_axes_bits_t homed, const char *args) {
  trace.clear();
  Motion::axes_homed = Motion::axes_trusted = homed;
  motion.position = { 100, 80, 5 };
  parser = {}; probe.reach = true; probe.z = 0.123f;
  float v;
  for (const char *a = args; *a; ++a) {
    if (*a == 'X' && sscanf(a + 1, "%f", &v) == 1) { parser.sx = true; parser.vx = v; }
    if (*a == 'Y' && sscanf(a + 1, "%f", &v) == 1) { parser.sy = true; parser.vy = v; }
    if (*a == 'E' && sscanf(a + 1, "%f", &v) == 1) { parser.se = true; parser.e = v != 0; }
    if (*a == 'R') probe.reach = false;
    if (*a == 'N') probe.z = NAN;
  }
  G30_tree();
}
static void check(bool ok, const char *name) {
  printf("%s: g30_home_first: %s\n", ok ? "PASS" : "FAIL", name);
  if (!ok) { printf("  trace:\n"); size_t s = 0, e; while ((e = trace.find('\n', s)) != std::string::npos) { printf("    %s\n", trace.substr(s, e - s).c_str()); s = e + 1; } }
  fails += !ok;
}
static bool refused(const char *need) {
  char m[64], u[64];
  snprintf(m, sizeof m, "echo:Home %s First\n", need);
  snprintf(u, sizeof u, "ui status: Home %s First", need);
  return has(m) && has(u) && !has("probe_at_point") && !has("blocking_move") && !has("leveling")
      && !has("feedrate scaling") && !has("ftm off") && !has("Bed X:");
}

int main() {
  run(0, "");            check(refused("XYZ"), "G30 with no axis homed is refused with Home XYZ First, no probe or move");
  run(0, "X50 Y60");     check(refused("XYZ"), "G30 X50 Y60 with no axis homed is refused, no probe or move");
  run(3, "");            check(refused("Z"), "G30 with X and Y homed but not Z is refused with Home Z First");
  run(4, "");            check(refused("XY"), "G30 with only Z homed is refused with Home XY First");
  run(7, "");
  check(!has("Home") && has("leveling off\nfeedrate scaling off\nftm off in scope\nprobe_at_point X100.00 Y80.00 stow\n")
        && has("Bed X:100.00 Y:80.00 Z:0.123\n") && has("blocking_move X100.00 Y80.00\nmove_z_after_probing\nreport_position"),
        "G30 with all axes homed probes once at the current XY, reports and stows");
  run(7, "X50 Y60 E0");
  check(!has("Home") && has("probe_at_point X50.00 Y60.00 none\n") && has("Bed X:50.00 Y:60.00 Z:0.123\n")
        && has("blocking_move X50.00 Y60.00\nreport_position") && !has("move_z_after_probing"),
        "G30 X50 Y60 E0 with all axes homed probes at X50 Y60 and does not raise");
  run(7, "R");
  check(!has("Home") && has("Z Probe Past Bed\nui status: Z Probe Past Bed") && !has("probe_at_point"),
        "G30 out of reach with all axes homed reports Z Probe Past Bed, no probe");
  run(7, "N");
  check(has("probe_at_point") && !has("Bed X:") && has("blocking_move X100.00 Y80.00"),
        "G30 with a failed probe (NaN) prints no Bed line");
  return fails ? 1 : 0;
}
