// Fan output timing on the shipped config: the tree's own Fan class and planner
// tail fan code, driven by a host model of the block queue. Kickstart is off by
// default, as in the printer's Configuration_adv.h (FAN_MIN_PWM 50, FAN_MAX_PWM
// 255, no LASER_SYNCHRONOUS_M106_M107, so HAS_TAIL_FAN_SPEED is on).
// -DKICK enables FAN_KICKSTART_TIME 100 / POWER 180 for the kickstart trace.
// Pins, PWM and millis() are stubbed. Host simulation, not hardware.
#include <cstdio>
#include <cstdint>
#include "core/macros.h"
#include "core/millis_t.h"

#define HAS_FAN 1
#define HAS_FAN0 1
#define FAN_COUNT 1
#define PART_COOLING_FAN0_PIN 7
#ifdef KICK
  #define FAN_KICKSTART_TIME 100
  #define FAN_KICKSTART_POWER 180
#endif
#define FAN_OFF_PWM 0
#define FAN_MIN_PWM 50
#define FAN_MAX_PWM 255
#define INIT_FAN_PIN(P) NOOP
#define WRITE(P,V) NOOP
typedef int16_t pin_t;
constexpr uint8_t ui8_to_percent(const uint8_t i) { return (int(i) * 100 + 127) / 255; }
static long map(long x, long in_min, long in_max, long out_min, long out_max) {
  return (x - in_min) * (out_max - out_min) / (in_max - in_min) + out_min;
}

static millis_t now_ms = 0;
static millis_t millis() { return now_ms; }
static struct { int duty = -1; void set_pwm_duty(pin_t, int v) { duty = v; } } hal;

#define FANS_LOOP(I) for (uint8_t I = 0; I < FAN_COUNT; ++I)
class Fan;
extern Fan fans[FAN_COUNT];
#include "fan-class.inc"
Fan fans[FAN_COUNT] = { Fan(0) };

struct block_t { uint8_t fan_speed[FAN_COUNT]; millis_t start, end; };

// Program: M106 S0, G1 A, M106 S255, G1 B, M106 S128, G1 C, then idle.
// The parser runs ahead of the stepper: all three moves are queued by t=10 ms
// while A executes; each block records fans[].speed when it is planned
// (planner.cpp: block->fan_speed[i] = fans[i].speed).
static block_t q[3];
static int nq = 0;
static void plan(millis_t start) { q[nq].fan_speed[0] = fans[0].speed; q[nq].start = start; q[nq].end = start + 200; ++nq; }
static void m106(uint8_t s) { fans[0].speed = s; }  // set_fan_speed(): no pin write here

// Planner::check_axes_activity() fan part, as the tree's planner.cpp has it.
static void check_axes_activity() {
  bool fans_need_update = false;
  block_t *block = nullptr;
  for (int i = 0; i < nq; ++i) if (now_ms >= q[i].start && now_ms < q[i].end) block = &q[i];
  if (block) {
    #include "planner-tail.inc"
  }
  else {
    #include "planner-idle.inc"
  }
  #include "planner-sync.inc"
}

int main() {
  fans[0].speed = 0;
  int last = -2;
  for (now_ms = 0; now_ms <= 700; ++now_ms) {
    if (now_ms == 0)  { m106(0);   plan(0);   }
    if (now_ms == 5)  { m106(255); plan(200); }
    if (now_ms == 10) { m106(128); plan(400); }
    check_axes_activity();
    if (hal.duty != last) {
      const block_t *b = nullptr;
      for (int i = 0; i < nq; ++i) if (now_ms >= q[i].start && now_ms < q[i].end) b = &q[i];
      printf("t=%u block=%c block_fan=%d speed=%d tail_speed=%d pwm=%d\n", (unsigned)now_ms,
             b ? char('A' + (b - q)) : '-', b ? b->fan_speed[0] : -1, fans[0].speed, fans[0].tail_speed, hal.duty);
      last = hal.duty;
    }
  }
  return 0;
}
