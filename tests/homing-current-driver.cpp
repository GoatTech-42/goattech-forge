// Pinned Motion::set_homing_current() / restore_homing_current() (and
// TemporaryHomingCurrent when the tree has it), built on the host with stub
// TMC drivers. Homing current is off in the printer config; these configs are
// host-only. Expected results follow Marlin 2.1.3. Host simulation, not hardware.
#include <cstdio>
#include <cstdint>
#include "core/macros.h"

enum AxisEnum : uint8_t { X_AXIS, Y_AXIS, Z_AXIS, I_AXIS, J_AXIS, K_AXIS, U_AXIS, V_AXIS, W_AXIS,
                          A_AXIS = X_AXIS, B_AXIS = Y_AXIS, C_AXIS = Z_AXIS };
#define DEBUGGING(F) false
#define DEBUG_ECHOLNPGM(...) NOOP
#define debug_current(...) NOOP

#define X_CURRENT_HOME 300
#define Y_CURRENT_HOME 310
#define Z_CURRENT_HOME 320
#define X2_CURRENT_HOME 330
#define Y2_CURRENT_HOME 340
#define Z2_CURRENT_HOME 350
#define X_HAS_HOME_CURRENT 1
#define Y_HAS_HOME_CURRENT 1
#define Z_HAS_HOME_CURRENT 1
#if ENABLED(TEST_DUAL)
  #define X2_HAS_HOME_CURRENT 1
  #define Y2_HAS_HOME_CURRENT 1
  #define Z2_HAS_HOME_CURRENT 1
#endif
#define HAS_HOMING_CURRENT 1
#if ENABLED(TEST_COREXY)
  #define CORE_IS_XY 1
#endif
#define CORE_IS_XZ 0
#define CORE_IS_YZ 0
#define IS_SCARA 0

struct Drv {
  uint16_t mA;
  uint16_t getMilliamps() const { return mA; }
  void rms_current(const uint16_t v) { mA = v; }
};
// Run currents differ per motor so a restore from the wrong slot shows up.
Drv stepperX{600}, stepperY{610}, stepperZ{800}, stepperX2{620}, stepperY2{630}, stepperZ2{810};

#include "homing-struct.inc"

class Motion {
public:
#include "motion-decl.inc"
};
Motion motion;

#include "homing-class.inc"
#include "homing-current.inc"

static int fails = 0;
static void expect(const char *what, const Drv &d, int want) {
  if (d.mA == want) printf("PASS: homing current: %s: %s (%d mA)\n", TEST_NAME, what, want);
  else { printf("FAIL: homing current: %s: %s (%d mA, want %d)\n", TEST_NAME, what, d.mA, want); ++fails; }
}

// Home one axis the way the tree's callers do: set, move, restore.
static void home_axis(const AxisEnum a) {
  #if PER_CALL_SAVED
    homing_current_t saved;
    motion.set_homing_current(a, saved);
    motion.restore_homing_current(a, saved);
  #else
    motion.set_homing_current(a);
    motion.restore_homing_current(a);
  #endif
}

static void check_run(const char *when) {
  char b[96];
  snprintf(b, sizeof(b), "%s: X back to run current", when); expect(b, stepperX, 600);
  snprintf(b, sizeof(b), "%s: Y back to run current", when); expect(b, stepperY, 610);
  snprintf(b, sizeof(b), "%s: Z back to run current", when); expect(b, stepperZ, 800);
  #if ENABLED(TEST_DUAL)
    snprintf(b, sizeof(b), "%s: X2 back to run current", when); expect(b, stepperX2, 620);
    snprintf(b, sizeof(b), "%s: Y2 back to run current", when); expect(b, stepperY2, 630);
    snprintf(b, sizeof(b), "%s: Z2 back to run current", when); expect(b, stepperZ2, 810);
  #endif
}

#if HAS_GUARD
  // Leave a homing scope early, as homeaxis() does on a failed BLTouch deploy
  // or probe stow: the guard alone must put the run current back.
  static bool bail_home(const AxisEnum a, const bool bail) {
    const TemporaryHomingCurrent temp_current(a);
    if (bail) return true;
    return false;
  }
#endif

int main() {
  // Homing current is applied while homing
  #if PER_CALL_SAVED
    { homing_current_t s; motion.set_homing_current(X_AXIS, s);
  #else
    { motion.set_homing_current(X_AXIS);
  #endif
      expect("X at homing current while homing X", stepperX, 300);
      #if ENABLED(TEST_COREXY)
        expect("CoreXY: Y at homing current while homing X", stepperY, 310);
        #if ENABLED(TEST_DUAL)
          expect("CoreXY: X2 at homing current while homing X", stepperX2, 330);
          expect("CoreXY: Y2 at homing current while homing X", stepperY2, 340);
        #endif
      #endif
  #if PER_CALL_SAVED
      motion.restore_homing_current(X_AXIS, s); }
  #else
      motion.restore_homing_current(X_AXIS); }
  #endif
  check_run("after homing X");
  home_axis(Y_AXIS); check_run("after homing Y");
  home_axis(Z_AXIS); check_run("after homing Z");
  #if HAS_GUARD
    {
      const TemporaryHomingCurrent temp_current(X_AXIS);
      expect("guard: X at homing current inside the scope", stepperX, 300);
      {
        const TemporaryHomingCurrent nested(X_AXIS);
        expect("guard: nested X scope keeps homing current", stepperX, 300);
      }
      expect("guard: X still at homing current after the nested scope", stepperX, 300);
    }
    check_run("guard: after nested X scopes end");
    bail_home(X_AXIS, true);  check_run("guard: after an early return homing X");
    bail_home(Y_AXIS, true);  check_run("guard: after an early return homing Y");
    bail_home(Z_AXIS, true);  check_run("guard: after an early return homing Z");
    bail_home(Z_AXIS, false); check_run("guard: after a normal exit homing Z");
  #endif
  printf("homing current: %s: %d failed\n", TEST_NAME, fails);
  return fails ? 1 : 0;
}
