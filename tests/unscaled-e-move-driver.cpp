// Host driver for tests/test-unscaled-e-move.sh (Marlin 2.1.3 parity, comparison item 3).
//
// Builds the tree's own Motion::goto_current_position() and Motion::unscaled_e_move()
// (cut from its motion.cpp) and, when the tree has it, Planner::buffer_e_move() (cut from
// its planner.cpp) against a stub Planner and Motion with the shipped config's shape: one
// extruder, cartesian, filament runout sensor on, no DISTINCT_E_FACTORS, steps per mm
// 80/80/400/715.12. Marlin's own core/macros.h supplies TERN_, OPTARG and friends.
//
// The stub planner keeps its end position in steps, like Planner::position.
// buffer_segment() rounds a machine-space target to steps and records the step change of
// the queued move. buffer_line() turns a cartesian target into machine space by adding
// 'leveling_z' to Z, which stands in for apply_leveling() on this cartesian printer, then
// calls buffer_segment(). A test sets the planner end position apart from motion.position
// to model a leveling or fade change (or any pending offset) after the last planned move.
//
// Host simulation only. Nothing here runs or validates real hardware.

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <initializer_list>
#include "core/macros.h"
#include "tree-flags.h"

#define HAS_EXTRUDERS 1
#define HAS_FILAMENT_SENSOR 1
#define NUM_AXES 3
enum AxisEnum : uint8_t { X_AXIS, Y_AXIS, Z_AXIS, E_AXIS };
#define E_AXIS_N(E) AxisEnum(E_AXIS + 0)   // E_INDEX_N(E) is 0 without DISTINCT_E_FACTORS
#define LOOP_NUM_AXES(VAR) for (uint8_t VAR = 0; VAR < NUM_AXES; ++VAR)
typedef float feedRate_t;

struct pos4 {
  float x, y, z, e;
  float &operator[](const int i) {
    switch (i) { case 0: return x; case 1: return y; case 2: return z; default: return e; }
  }
  const float &operator[](const int i) const {
    switch (i) { case 0: return x; case 1: return y; case 2: return z; default: return e; }
  }
};
typedef pos4 xyze_pos_t;
typedef pos4 abce_pos_t;
typedef pos4 xyze_float_t;
struct steps4 {
  int32_t x, y, z, e;
  int32_t &operator[](const int i) {
    switch (i) { case 0: return x; case 1: return y; case 2: return z; default: return e; }
  }
  int32_t operator[](const int i) const {
    switch (i) { case 0: return x; case 1: return y; case 2: return z; default: return e; }
  }
};

static const float steps_per_mm[4] = { 80, 80, 400, 715.12f };

struct Planner {
  static steps4 position;
  static float mm_per_step[4];
  static float e_factor[1];
  static uint8_t last_extruder;
  static pos4 position_cart;
  static float leveling_z;
  // What the test reads back
  static int segments, lines, syncs;
  static steps4 last_delta;
  static float last_fr;

  static bool buffer_segment(const abce_pos_t &abce, const feedRate_t fr_mm_s, const uint8_t /*extruder*/=0) {
    steps4 target;
    for (int i = 0; i < 4; ++i) target[i] = int32_t(lroundf(abce[i] * steps_per_mm[i]));
    for (int i = 0; i < 4; ++i) last_delta[i] = target[i] - position[i];
    position = target;
    last_fr = fr_mm_s;
    ++segments;
    return true;
  }
  static bool buffer_line(const xyze_pos_t &cart, const feedRate_t fr_mm_s, const uint8_t extruder=0) {
    ++lines;
    xyze_pos_t machine = cart;
    machine.z += leveling_z;
    return buffer_segment(machine, fr_mm_s, extruder);
  }
  #if FORGE_TREE_BUFFER_E_MOVE
    static bool buffer_e_move(const float de_mm, const feedRate_t fr_mm_s, const uint8_t extruder=0);
  #endif
  static void synchronize() { ++syncs; }
};
steps4 Planner::position{};
float Planner::mm_per_step[4] = { 1 / 80.0f, 1 / 80.0f, 1 / 400.0f, 1 / 715.12f };
float Planner::e_factor[1] = { 1 };
uint8_t Planner::last_extruder = 0;
pos4 Planner::position_cart{};
float Planner::leveling_z = 0;
int Planner::segments = 0, Planner::lines = 0, Planner::syncs = 0;
steps4 Planner::last_delta{};
float Planner::last_fr = 0;
Planner planner;

struct RunoutStub { int resets = 0; void reset() { ++resets; } };
RunoutStub runout;

struct Motion {
  static xyze_pos_t position;
  static constexpr uint8_t extruder = 0;
  static void goto_current_position(const feedRate_t fr_mm_s);
  #if FORGE_TREE_NORESET
    static void unscaled_e_move(const float length, const feedRate_t fr_mm_s, const bool noreset=false);
  #else
    static void unscaled_e_move(const float length, const feedRate_t fr_mm_s);
  #endif
};
xyze_pos_t Motion::position{};
Motion motion;

// The tree's own code
#include "planner-e.inc"
#include "motion-e.inc"

static int fails = 0, passes = 0;
static void check(const bool ok, const char *what) {
  printf("%s: unscaled_e_move: %s\n", ok ? "PASS" : "FAIL", what);
  ok ? ++passes : ++fails;
}
static void checkf(const bool ok, const char *what, const char *detail) {
  if (ok) check(true, what);
  else { printf("FAIL: unscaled_e_move: %s (%s)\n", what, detail); ++fails; }
}

static int32_t steps(const float mm, const int axis) { return int32_t(lroundf(mm * steps_per_mm[axis])); }

// Planner and motion agree: X10 Y20 Z0.2 E0, no leveling offset.
static void setup_aligned() {
  motion.position = { 10, 20, 0.2f, 0 };
  Planner::position = { steps(10, 0), steps(20, 1), steps(0.2f, 2), 0 };
  Planner::leveling_z = 0;
  Planner::e_factor[0] = 1;
  Planner::segments = Planner::lines = Planner::syncs = 0;
  Planner::last_delta = {};
  runout.resets = 0;
}

// The last move was planned with a 0.10 mm leveling correction at this XY, and the
// correction is now 0.05 mm (a fade height or leveling change). X also sits one step
// apart from motion.position (a pending offset). motion.position is unchanged.
static void setup_diverged() {
  setup_aligned();
  Planner::position.x = steps(10, 0) + 1;
  Planner::position.z = steps(0.2f + 0.10f, 2);
  Planner::leveling_z = 0.05f;
}

static char buf[200];
static const char *delta_str() {
  snprintf(buf, sizeof buf, "queued step change X%d Y%d Z%d E%d",
    int(Planner::last_delta.x), int(Planner::last_delta.y), int(Planner::last_delta.z), int(Planner::last_delta.e));
  return buf;
}
static bool no_xyz() { return !Planner::last_delta.x && !Planner::last_delta.y && !Planner::last_delta.z; }

int main() {
  // 1. Planner and motion agree.
  setup_aligned();
  motion.unscaled_e_move(5, 10);
  check(Planner::segments == 1, "aligned: one move queued");
  checkf(no_xyz(), "aligned: no X, Y or Z steps", delta_str());
  checkf(Planner::last_delta.e == steps(5, 3), "aligned: E changes by 5 mm of steps (3576)", delta_str());
  check(Planner::last_fr == 10, "aligned: queued at the given feed rate");
  check(fabsf(motion.position.e - 5) < 1e-6f, "aligned: motion.position.e advances by 5");
  check(Planner::syncs == 1, "aligned: waits for the move (planner.synchronize)");
  check(runout.resets == 1, "aligned: runout sensor reset by default");

  // 2. Planner end position differs from motion.position in X and Z.
  setup_diverged();
  const steps4 before = Planner::position;
  motion.unscaled_e_move(5, 10);
  check(Planner::segments == 1, "diverged: one move queued");
  checkf(no_xyz(), "diverged: queued move has no X, Y or Z steps (2.1.3 starts from the planner end)", delta_str());
  snprintf(buf, sizeof buf, "planner end X%d Y%d Z%d, was X%d Y%d Z%d",
    int(Planner::position.x), int(Planner::position.y), int(Planner::position.z), int(before.x), int(before.y), int(before.z));
  checkf(Planner::position.x == before.x && Planner::position.y == before.y && Planner::position.z == before.z,
    "diverged: planner end X/Y/Z unchanged after the move", buf);
  checkf(Planner::last_delta.e == steps(5, 3), "diverged: E changes by 5 mm of steps (3576)", delta_str());
  check(Planner::lines == 0, "diverged: no cartesian re-plan through buffer_line (leveling not reapplied)");
  check(fabsf(motion.position.x - 10) < 1e-6f && fabsf(motion.position.z - 0.2f) < 1e-6f,
    "diverged: motion.position X/Z untouched");

  // 3. Flow: E is scaled by 1/e_factor (M221 S80 gives e_factor 0.8).
  setup_aligned();
  Planner::e_factor[0] = 0.8f;
  motion.unscaled_e_move(4, 10);
  checkf(Planner::last_delta.e == steps(5, 3), "flow 80%: 4 mm queues 5 mm of E steps (length / e_factor)", delta_str());
  check(fabsf(motion.position.e - 5) < 1e-5f, "flow 80%: motion.position.e advances by length / e_factor");

  // 4. Retract from the diverged state.
  setup_diverged();
  motion.unscaled_e_move(-2, 25);
  checkf(no_xyz(), "retract: no X, Y or Z steps", delta_str());
  checkf(Planner::last_delta.e == steps(-2, 3), "retract: E changes by -2 mm of steps (-1430)", delta_str());

  // 5. noreset (2.1.3 adds it for the MMU3 extruder_move caller).
  #if FORGE_TREE_NORESET
    setup_aligned();
    motion.unscaled_e_move(1, 10, true);
    check(runout.resets == 0, "noreset=true: runout sensor not reset");
    check(Planner::segments == 1 && Planner::syncs == 1, "noreset=true: move still queued and waited for");
    setup_aligned();
    motion.unscaled_e_move(1, 10, false);
    check(runout.resets == 1, "noreset=false: runout sensor reset");
  #else
    for (const char *w : { "noreset=true: runout sensor not reset", "noreset=true: move still queued and waited for", "noreset=false: runout sensor reset" })
      checkf(false, w, "the tree's unscaled_e_move() has no noreset parameter");
  #endif

  printf("RESULT: %d pass, %d fail\n", passes, fails);
  return fails ? 1 : 0;
}
