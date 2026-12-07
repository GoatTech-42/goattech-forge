// Pinned Fan class and planner tail fan block with FAN_KICKSTART_TIME enabled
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
static void planner_tail(const uint8_t block_speed) {
  block_t b; b.fan_speed[0] = block_speed;
  block_t *block = &b;
  bool fans_need_update = false;
  #include "planner-tail.inc"
  #include "planner-sync.inc"
}

static int fails = 0;
static void expect(const char *what, int want) {
  if (hal.duty == want) printf("PASS: fan kickstart: %s (pwm %d)\n", what, want);
  else { printf("FAIL: fan kickstart: %s (pwm %d, want %d)\n", what, hal.duty, want); ++fails; }
}
static void m106(millis_t t, uint8_t s) { now_ms = t; fans[0].speed = s; Fan::sync_speeds(); }
static void tail(millis_t t, uint8_t s) { now_ms = t; planner_tail(s); }

int main() {
  fans[0].speed = 0;
  #if ENABLED(FAN_KICKSTART_LINEAR)
    m106(1000, 128);  expect("linear: M106 S128 from off starts at kickstart power", 180);
    tail(1010, 128);  expect("linear: tail sync 10 ms in stays kicking (50 ms for S128)", 180);
    tail(1049, 128);  expect("linear: still kicking at 49 ms", 180);
    tail(1050, 128);  expect("linear: planner drops to S128 when the 50 ms kick ends", 128);
    m106(2000, 255);  expect("linear: raising to S255 kicks again", 180);
    tail(2010, 255);  expect("linear: tail sync during the second kick", 180);
    tail(2049, 255);  expect("linear: planner drops to S255 when the 49 ms kick ends", 255);
  #else
    m106(1000, 128);  expect("M106 S128 from off starts at kickstart power", 180);
    tail(1010, 128);  expect("tail speed change syncs while kicking", 180);
    tail(1099, 128);  expect("still kicking at 99 ms", 180);
    tail(1100, 128);  expect("planner drops to S128 when the 100 ms kick ends, no speed change", 128);
    tail(1200, 128);  expect("stays at S128 afterwards", 128);
    m106(1300, 0);    expect("M106 S0 turns the fan off", 0);
    tail(1310, 0);    expect("tail S0 keeps the fan off", 0);
    m106(0xFFFFFFFFUL - 99, 200); expect("kick that ends exactly at the millis() wrap starts", 180);
    m106(0, 200);     expect("kick end of 0 is stored as 1, still kicking at the wrap", 180);
    m106(1, 200);     expect("kick ends after the wrap instead of restarting forever", 200);
  #endif
  printf("fan kickstart: %d failed\n", fails);
  return fails ? 1 : 0;
}
