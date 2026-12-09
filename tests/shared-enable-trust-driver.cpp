// Host driver for the shared stepper ENA pin (Marlin 2.1.3 parity, comparison item 24).
// Compiles the tree's own stepper.h enable-overlap block and its axis_enabled /
// mark_axis_enabled() / mark_axis_disabled() / can_axis_disable() members, its
// indirection.h ENABLE_AXIS / DISABLE_AXIS macros for X, Y, Z and E0, its stepper.cpp
// enable_axis() .. disable_axis() and enable_extruder() .. disable_all_steppers(), and
// its M17_M18_M84.cpp try_to_disable(), against the stubs below. The pins are the
// shipped board's (X, Y, Z and E0 ENABLE all on PC3), which the shell script checks in
// the tree's pins file. The pin, the motion trust bits and serial are stubs.
// Host simulation only, not hardware.
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>

#define ENABLED(V) (V##_ON + 0)
#define DISABLED(V) (!ENABLED(V))
#define HAS_EXTRUDERS 1
#define HAS_Z_AXIS 1
#define NUM_AXES 3
#define E_STEPPERS 1
#define EXTRUDERS 1
#define E_STATES 1
#define ENABLE_COUNT (NUM_AXES + E_STATES)
#define NOOP ((void)0)
#define _BV(b) (1U << (b))
#define TEST(n, b) (((n) >> (b)) & 1U)
#define SBI(n, b) ((n) |= _BV(b))
#define CBI(n, b) ((n) &= ~_BV(b))
#define E_TERN_(V...)
#define E_OPTARG(V...)
#define E_TERN0(V...) 0
#define NUM_AXIS_LIST_(X, Y, Z, V...) X, Y, Z,
#define NUM_AXIS_CODE(X, Y, Z, V...) do { X; Y; Z; } while (0)
#define LIST_N(N, A, V...) A
#define REPEAT_1(OP) OP(0)
#define REPEAT_3(OP) OP(0) OP(1) OP(2)
#define _REPEAT(N, OP) REPEAT_##N(OP)
#define REPEAT(N, OP) _REPEAT(N, OP)
#define MAIN_AXIS_MAP(F) F(X) F(Y) F(Z)
#define LOOP_NUM_AXES(VAR) for (uint8_t VAR = 0; VAR < NUM_AXES; ++VAR)
#define EXTRUDER_LOOP() for (uint8_t e = 0; e < EXTRUDERS; ++e)
#define ENABLE_EXTRUDER(N) enable_extruder(E_TERN_(N))
#define DISABLE_EXTRUDER(N) disable_extruder(E_TERN_(N))

enum AxisEnum : uint8_t { X_AXIS = 0, Y_AXIS = 1, Z_AXIS = 2, E_AXIS = 3 };
typedef int16_t pin_t;
typedef uint8_t ena_mask_t;
typedef struct { ena_mask_t bits; } stepper_flags_t;
constexpr uint8_t index_of_axis(const AxisEnum axis) { return uint8_t(axis); }
#define INDEX_OF_AXIS(A, V...) index_of_axis(A)

// Shipped board pins_CREALITY_V3_GD303.h: X, Y, Z and E0 ENABLE are all PC3
#define PC3 0x23
#define X_ENABLE_PIN PC3
#define Y_ENABLE_PIN PC3
#define Z_ENABLE_PIN PC3
#define E0_ENABLE_PIN PC3
#include "ena.inc"

// One shared ENA line: on while any write turned it on last
static bool ena_on;
static int ena_writes;
#define ENABLE_STEPPER_X() (ena_on = true, ++ena_writes)
#define ENABLE_STEPPER_Y() (ena_on = true, ++ena_writes)
#define ENABLE_STEPPER_Z() (ena_on = true, ++ena_writes)
#define ENABLE_STEPPER_E0() (ena_on = true, ++ena_writes)
#define DISABLE_STEPPER_X() (ena_on = false, ++ena_writes)
#define DISABLE_STEPPER_Y() (ena_on = false, ++ena_writes)
#define DISABLE_STEPPER_Z() (ena_on = false, ++ena_writes)
#define DISABLE_STEPPER_E0() (ena_on = false, ++ena_writes)
#define ENABLE_STEPPER_X2() NOOP
#define ENABLE_STEPPER_Y2() NOOP
#define ENABLE_STEPPER_Z2() NOOP
#define ENABLE_STEPPER_Z3() NOOP
#define ENABLE_STEPPER_Z4() NOOP
#define DISABLE_STEPPER_X2() NOOP
#define DISABLE_STEPPER_Y2() NOOP
#define DISABLE_STEPPER_Z2() NOOP
#define DISABLE_STEPPER_Z3() NOOP
#define DISABLE_STEPPER_Z4() NOOP
// SOFTWARE_DRIVER_ENABLE is off on the shipped config (the tree's #else branch)
#define SHOULD_ENABLE(N) true
#define SHOULD_DISABLE(N) true
#define AFTER_CHANGE(N, TF) NOOP

struct Motion {
  uint8_t axes_trusted = 0, axes_homed = 0;
  bool z_min_trusted = false;
  struct { float z = 0; } position;
  void set_axis_untrusted(const AxisEnum a) { CBI(axes_trusted, a); }
  void set_all_unhomed() { axes_homed = axes_trusted = 0; }
  void sync_plan_position() {}
} motion;

#include "ind.inc"

struct Stepper {
  #include "members.inc"
  static void enable_axis(const AxisEnum axis);
  static bool disable_axis(const AxisEnum axis);
  static void enable_extruder();
  static bool disable_extruder();
  static void enable_e_steppers();
  static void disable_e_steppers();
  static void enable_all_steppers();
  static void disable_all_steppers();
};
stepper_flags_t Stepper::axis_enabled;
Stepper stepper;

#include "axis.inc"
#include "estep.inc"

// try_to_disable() needs serial and debug output
static std::string out;
typedef const char *PGM_P;
#define pgm_read_ptr(p) (*(p))
static const char *const SP_AXIS_STR[] = { " X", " Y", " Z" };
#define AXIS_CHAR(a) ("XYZ"[a])
#define AS_DIGIT(n) ('0' + (n))
static int hex_word(int v) { return v; }
static void ser_char() {}
template <typename... T> static void ser_char(char c, T... r) { out += c; ser_char(r...); }
#define SERIAL_CHAR(V...) ser_char(V)
#define SERIAL_ECHOPGM(S) (out += (S))
#define SERIAL_ECHOPGM_P(S) (out += (S))
#define SERIAL_ECHOLNPGM(S) (out += std::string(S) + "\n")
#define DEBUG_ECHOPGM(V...) NOOP
#define DEBUG_ECHOLNPGM(V...) NOOP
#include "try.inc"

static int fails, passes;
static void check(bool ok, const std::string &name) {
  printf("%s: shared_enable_trust: %s\n", ok ? "PASS" : "FAIL", name.c_str());
  ok ? ++passes : ++fails;
}

static const ena_mask_t XB = _BV(X_AXIS), YB = _BV(Y_AXIS), ZB = _BV(Z_AXIS), EB = _BV(E_AXIS);

// A homed printer: G28 enabled X, Y and Z, and the print enabled E0 if 'withE'
static void homed(const bool withE) {
  ena_on = false; out.clear();
  Stepper::axis_enabled.bits = 0;
  stepper.enable_axis(X_AXIS); stepper.enable_axis(Y_AXIS); stepper.enable_axis(Z_AXIS);
  if (withE) stepper.enable_extruder();
  motion.axes_homed = motion.axes_trusted = XB | YB | ZB;
}

static void trust(const std::string &s, const ena_mask_t want) {
  static const char *n[] = { "X", "Y", "Z" };
  for (uint8_t a = 0; a < NUM_AXES; ++a)
    check(TEST(motion.axes_trusted, a) == TEST(want, a),
          s + ": " + n[a] + (TEST(want, a) ? " stays trusted" : " is untrusted"));
}
static void off_means_untrusted(const std::string &s) {
  check(ena_on || !(motion.axes_trusted & (XB | YB | ZB)), s + ": no axis is trusted while the shared ENA line is off");
}

int main() {
  check(any_enable_overlap() && enable_overlap[X_AXIS] == (YB | ZB | EB) && enable_overlap[E_AXIS] == (XB | YB | ZB),
        "the tree's enable_overlap[] sees X, Y, Z and E0 on one ENA pin");

  // M84 with no axes (DWIN Disable Steppers, the shipped SD abort G-code, end G-code): planner.finish_and_disable()
  std::string s = "M84 after a print (disable_all_steppers)";
  homed(true); stepper.disable_all_steppers();
  check(!ena_on, s + ": the shared ENA line is off");
  trust(s, 0); off_means_untrusted(s);
  check(motion.axes_homed == (XB | YB | ZB), s + ": homed bits are kept (G28 O still skips homing, as in 2.1.3)");

  s = "M84 after G28 with E0 never enabled";
  homed(false); stepper.disable_all_steppers();
  check(!ena_on, s + ": the shared ENA line is off");
  trust(s, 0); off_means_untrusted(s);

  // M84 X Y E, the usual Creality end G-code: try_to_disable() is the any_enable_overlap() path.
  // Z is still enabled, so the shared line stays on in both trees and every axis keeps its trust.
  s = "M84 X Y E";
  homed(true); try_to_disable(stepper_flags_t{ ena_mask_t(XB | YB | EB) });
  check(ena_on, s + ": the shared ENA line stays on (Z still holds it)");
  trust(s, XB | YB | ZB);
  check(out == "X not disabled. Shared with Z.\nY not disabled. Shared with Z.\nE0 not disabled. Shared with Z.\n",
        s + ": the shared-pin warnings name Z");

  // M18 X Y Z E powers everything off in one command
  s = "M18 X Y Z E";
  homed(true); try_to_disable(stepper_flags_t{ ena_mask_t(XB | YB | ZB | EB) });
  check(!ena_on, s + ": the shared ENA line is off");
  trust(s, 0); off_means_untrusted(s);
  check(out.empty(), s + ": no shared-pin warning once the line is off");

  // M18 E while X, Y and Z still hold: nothing powers off, nothing loses trust
  s = "M18 E with X, Y and Z enabled";
  homed(true); try_to_disable(stepper_flags_t{ EB });
  check(ena_on, s + ": the shared ENA line stays on");
  trust(s, XB | YB | ZB);
  check(out == "E0 not disabled. Shared with X Y Z.\n", s + ": the shared-pin warning names X Y Z");

  s = "M18 Z with X, Y and E0 enabled";
  homed(true); try_to_disable(stepper_flags_t{ ZB });
  check(ena_on, s + ": the shared ENA line stays on");
  trust(s, XB | YB | ZB);

  // M18 X, then M18 Y Z E: the second command powers off X, which was only marked disabled
  s = "M18 X then M18 Y Z E";
  homed(true); try_to_disable(stepper_flags_t{ XB });
  check(ena_on, s + ": after M18 X the shared ENA line is still on");
  check(TEST(motion.axes_trusted, X_AXIS), s + ": after M18 X, X is still powered and trusted");
  out.clear(); try_to_disable(stepper_flags_t{ ena_mask_t(YB | ZB | EB) });
  check(!ena_on, s + ": the shared ENA line is off");
  trust(s, 0); off_means_untrusted(s);

  // Powering back on (M17, or the next move) does not bring the trust back
  s = "M84 then M17";
  homed(true); stepper.disable_all_steppers(); stepper.enable_all_steppers();
  check(ena_on, s + ": the shared ENA line is on again");
  trust(s, 0);

  printf("shared_enable_trust driver: %d passed, %d failed\n", passes, fails);
  return fails ? 1 : 0;
}
