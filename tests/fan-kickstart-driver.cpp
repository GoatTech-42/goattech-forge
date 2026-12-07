// Pinned Fan class and planner fan code with FAN_KICKSTART_TIME enabled
// on the host only. Pins, PWM hardware and millis() are stubbed; the expected
// outputs are Marlin 2.1.3's kickstart behavior. Host simulation, not hardware.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include "core/macros.h"
#include "core/millis_t.h"

#define HAS_FAN 1
#define HAS_FAN0 1
#define FAN_COUNT 1
#define PART_COOLING_FAN0_PIN 7
#define FAN_KICKSTART_TIME 100
#define FAN_KICKSTART_POWER 180
#define FAN_OFF_PWM 0
#define FAN_MIN_PWM 0
#define FAN_MAX_PWM 255
#define INIT_FAN_PIN(P) NOOP
#define WRITE(P,V) NOOP
typedef int16_t pin_t;
constexpr uint8_t ui8_to_percent(const uint8_t i) { return (int(i) * 100 + 127) / 255; }

static millis_t now_ms = 0;
static millis_t millis() { return now_ms; }
static struct { int duty = -1, writes = 0; void set_pwm_duty(pin_t, int v) { duty = v; ++writes; } } hal;

#define FANS_LOOP(I) for (uint8_t I = 0; I < FAN_COUNT; ++I)
class Fan;
extern Fan fans[FAN_COUNT];
#include "fan-class.inc"
Fan fans[FAN_COUNT] = { Fan(0) };

struct block_t { uint8_t fan_speed[FAN_COUNT]; };

// Planner::check_axes_activity() fan part, as the pinned planner.cpp has it.
// A queued block carries its planned fan speed; an empty queue uses fans[].speed.
static void planner_tick(const bool queued, const uint8_t block_speed) {
  block_t b; b.fan_speed[0] = block_speed;
  block_t *block = &b;
  bool fans_need_update = false;
  if (queued) {
    #include "planner-tail.inc"
  }
  else {
    #include "planner-idle.inc"
  }
  #include "planner-sync.inc"
  (void)block;
}

static int fails = 0;
static void expect(const char *what, int want) {
  if (hal.duty == want) printf("PASS: fan kickstart: %s (pwm %d)\n", what, want);
  else { printf("FAIL: fan kickstart: %s (pwm %d, want %d)\n", what, hal.duty, want); ++fails; }
}
// M106/M107 only set fans[].speed (Temperature::set_fan_speed); the pin is
// written by the planner's sync, as on the shipped config.
static void m106(uint8_t s) { fans[0].speed = s; }
static void tail(millis_t t, uint8_t s) { now_ms = t; planner_tick(true, s); }
static void idle(millis_t t) { now_ms = t; planner_tick(false, 0); }

int main() {
  fans[0].speed = 0;
  #if ENABLED(FAN_KICKSTART_LINEAR)
    tail(999, 0);     expect("linear: fan off with an S0 block", 0);
    m106(128);        expect("linear: M106 alone writes nothing", 0);
    tail(1000, 128);  expect("linear: S128 block from off starts at kickstart power", 180);
    tail(1010, 128);  expect("linear: still kicking 10 ms in (50 ms for S128)", 180);
    tail(1049, 128);  expect("linear: still kicking at 49 ms", 180);
    tail(1050, 128);  expect("linear: planner drops to S128 when the 50 ms kick ends", 128);
    m106(255);
    tail(2000, 255);  expect("linear: raising to S255 kicks again", 180);
    tail(2010, 255);  expect("linear: still kicking during the second kick", 180);
    tail(2049, 255);  expect("linear: planner drops to S255 when the 49 ms kick ends", 255);
  #else
    tail(999, 0);     expect("fan off with an S0 block", 0);
    m106(128);        expect("M106 alone writes nothing", 0);
    tail(1000, 128);  expect("S128 block from off starts at kickstart power", 180);
    tail(1010, 128);  expect("still kicking 10 ms in", 180);
    tail(1099, 128);  expect("still kicking at 99 ms", 180);
    tail(1100, 128);  expect("planner drops to S128 when the 100 ms kick ends, no speed change", 128);
    tail(1200, 128);  expect("stays at S128 afterwards", 128);
    // M107 during a kick, then M106, with the S128 block still executing.
    // Documents exact 2.1.3 behavior in this host model (comparison item 9);
    // these are not asserts of a fix. Review suggested upstream may leave the
    // fan off here; unverified, only with FAN_KICKSTART_TIME.
    tail(2000, 0);    expect("S0 block turns the fan off", 0);
    tail(2001, 128);  expect("next S128 block kicks", 180);
    m106(0);
    tail(2010, 128);  expect("M107 during the kick: output follows the executing S128 block", 180);
    m106(128);
    tail(2101, 128);  expect("M106 after M107, block unchanged: kick ends at S128, fan not left off", 128);
    tail(2200, 0);    expect("the M107 block turns the fan off when it executes", 0);
    tail(2300, 128);  expect("the M106 block restarts the fan with a kick", 180);
    tail(2400, 128);  expect("then S128", 128);
    // Same with an empty queue
    m106(0);   idle(2999); expect("empty queue: M107 turns the fan off", 0);
    m106(200); idle(3000); expect("idle M106 S200 from off kicks", 180);
    m106(0);   idle(3010); expect("idle M107 during the kick turns the fan off", 0);
    m106(200); idle(3020); expect("idle M106 after M107 restarts with a kick", 180);
    idle(3120);        expect("idle kick ends at S200", 200);
    // millis() wrap
    m106(0);   idle(0xFFFFFFFFUL - 150); expect("off before the wrap case", 0);
    m106(200); idle(0xFFFFFFFFUL - 99);  expect("kick that ends exactly at the millis() wrap starts", 180);
    idle(0);   expect("kick end of 0 is stored as 1, still kicking at the wrap", 180);
    idle(1);   expect("kick ends after the wrap instead of restarting forever", 200);
  #endif
  printf("fan kickstart: %d failed\n", fails);
  return fails ? 1 : 0;
}
