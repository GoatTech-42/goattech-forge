// Real-planner host driver for tests/test-unscaled-e-move.sh (comparison item 3).
//
// Linked with the tree's REAL planner.cpp and temperature.cpp and harness/real/stubs.cpp,
// built with harness/config (see harness/real/README.md: no bed leveling is compiled in on
// the host). The tree's own Motion::goto_current_position() and Motion::unscaled_e_move()
// are cut from its motion.cpp and included below. The test's copy of stubs.cpp calls
// harness_idle_hook() from Marlin::idle(), so planner.synchronize() drains the queued
// blocks here, the way the stepper ISR would empty the queue.
//
// The planner end position is set apart from motion.position with
// set_machine_position_mm(), which models the planner being left at a leveled (or
// otherwise offset) machine position after the last planned move.
//
// Host simulation only. Nothing here runs or validates real hardware.

#include "MarlinCore.h"
#include "module/planner.h"
#include "module/motion.h"
#include "module/temperature.h"
#include "harness_hooks.h"

#if !defined(FORGE_HOST_HARNESS_CONFIG) || !defined(FORGE_HOST_HARNESS_CONFIG_ADV)
  #error "the real-planner driver must be built against harness/config/Configuration*.h"
#endif

#include <cstdio>
#include <cstdlib>

// Runout sensor stand-in: counts reset() calls made by the tree's unscaled_e_move().
struct HarnessRunout { int resets = 0; void reset() { ++resets; } };
static HarnessRunout harness_runout;
#define runout harness_runout
#include "motion-e.inc"
#undef runout

static const float steps_default[] = DEFAULT_AXIS_STEPS_PER_UNIT;
static const float feed_default[] = DEFAULT_MAX_FEEDRATE;
static const float accel_default[] = DEFAULT_MAX_ACCELERATION;

struct Seen { int blocks = 0; long a = 0, b = 0, c = 0, e = 0; };
static Seen seen;
static long idles = 0;

void harness_idle_hook() {
  if (++idles > 200000) { printf("FAIL: unscaled_e_move: real: planner.synchronize() never finished\n"); exit(2); }
  block_t * const blk = planner.get_current_block();
  if (!blk) return;
  ++seen.blocks;
  seen.a += blk->steps.a; seen.b += blk->steps.b; seen.c += blk->steps.c; seen.e += blk->steps.e;
  planner.release_current_block();
}

static void load_config_defaults() {
  for (uint8_t i = 0; i < DISTINCT_AXES; ++i) {
    planner.settings.axis_steps_per_mm[i] = steps_default[i];
    planner.settings.max_feedrate_mm_s[i] = feed_default[i];
    planner.settings.max_acceleration_mm_per_s2[i] = accel_default[i];
  }
  planner.settings.min_segment_time_us = DEFAULT_MINSEGMENTTIME;
  planner.settings.acceleration = DEFAULT_ACCELERATION;
  planner.settings.retract_acceleration = DEFAULT_RETRACT_ACCELERATION;
  planner.settings.travel_acceleration = DEFAULT_TRAVEL_ACCELERATION;
  planner.settings.min_feedrate_mm_s = DEFAULT_MINIMUMFEEDRATE;
  planner.settings.min_travel_feedrate_mm_s = DEFAULT_MINTRAVELFEEDRATE;
  #if HAS_JUNCTION_DEVIATION
    planner.junction_deviation_mm = float(JUNCTION_DEVIATION_MM);
  #endif
  planner.refresh_positioning();
  planner.refresh_acceleration_rates();
}

static int fails = 0, passes = 0;
static void check(const bool ok, const char *what) {
  printf("%s: unscaled_e_move: real: %s", ok ? "PASS" : "FAIL", what);
  if (!ok) printf(" (blocks %d, steps X%ld Y%ld Z%ld E%ld)", seen.blocks, seen.a, seen.b, seen.c, seen.e);
  printf("\n");
  ok ? ++passes : ++fails;
}

static void start(const bool diverged) {
  seen = Seen(); harness_runout.resets = 0;
  motion.position.set(10, 20, 0.2f, 0);
  planner.set_position_mm(motion.position);
  if (diverged) {
    // Planner left at X10.0125 Z0.30 (one X step, 40 Z steps away), motion at X10 Z0.2.
    abce_pos_t m = { 10.0125f, 20, 0.30f, 0 };
    planner.set_machine_position_mm(m);
  }
}

int main() {
  harness_millis = 1000;
  thermalManager.allow_cold_extrude = true;   // no heater simulation: hotend treated as hot
  load_config_defaults();

  start(false);
  motion.unscaled_e_move(5, 10);
  check(seen.blocks == 1, "aligned: one block reaches the stepper");
  check(!seen.a && !seen.b && !seen.c, "aligned: block has no X, Y or Z steps");
  check(seen.e == 3576, "aligned: block has 3576 E steps (5 mm at 715.12/mm)");

  start(true);
  const xyze_long_t before = planner.position;
  motion.unscaled_e_move(5, 10);
  check(seen.blocks == 1, "diverged: one block reaches the stepper");
  check(!seen.a && !seen.b && !seen.c, "diverged: block has no X, Y or Z steps (2.1.3 starts from the planner end)");
  check(seen.e == 3576, "diverged: block has 3576 E steps");
  check(planner.position.x == before.x && planner.position.y == before.y && planner.position.z == before.z,
    "diverged: planner end X/Y/Z unchanged after the move");

  start(true);
  const int32_t e_before = planner.position.e;
  motion.unscaled_e_move(-2, 25);
  check(!seen.a && !seen.b && !seen.c, "retract: block has no X, Y or Z steps");
  check(seen.e == 1430 && planner.position.e == e_before - 1430, "retract: block has 1430 E steps and the planner E end moves back by 1430");

  printf("RESULT: %d pass, %d fail\n", passes, fails);
  return fails ? 1 : 0;
}
