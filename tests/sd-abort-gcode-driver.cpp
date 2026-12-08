// Host driver for the SD abort G-code (Marlin 2.1.3 parity, comparison item 22).
// Compiles the tree's own abortSDPrinting() (MarlinCore.cpp), its queue.cpp
// enqueue_now_P(), enqueue_one_now(const char *), process_injected_command_P()
// and process_injected_command(), and its queue.h inject_P() / inject() /
// enqueue_now() inline lines, against the stubs below. The ring buffer, parser,
// planner and the rest of Marlin are stubs. advance() copies the tree's order
// (injected commands before the ring), which the shell script checks in the
// tree's source. Host simulation only, not hardware.
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

typedef const char *PGM_P;
class __FlashStringHelper;
typedef const __FlashStringHelper *FSTR_P;
#define pgm_read_byte(p) (*(const uint8_t *)(p))
#define memcpy_P memcpy
#define FTOP(S) reinterpret_cast<PGM_P>(S)
#define F(S) reinterpret_cast<FSTR_P>(S)
#define PSTR(S) (S)
#include "abort-cfg.inc"  // EVENT_GCODE_SD_ABORT as the port's shipped Configuration_adv.h sets it
#define TERN0(O, A) 0   // CREALITY_RTS is off on the shipped config
#define BUFSIZE 16      // shipped Configuration_adv.h
#ifndef EVENT_GCODE_SD_ABORT
  #error "EVENT_GCODE_SD_ABORT must be set by the test script"
#endif

static std::vector<std::string> ev;       // every stubbed call, in order
static std::vector<std::string> ran;      // commands executed by the parser
static long idles;
// Own copy: glibc 2.38+ declares strlcpy() in <cstring>, older libcs do not.
static size_t forge_strlcpy(char *d, const char *s, size_t n) {
  const size_t l = strlen(s);
  if (n) { const size_t c = l < n - 1 ? l : n - 1; memcpy(d, s, c); d[c] = '\0'; }
  return l;
}
#define strlcpy forge_strlcpy
#define SERIAL_ECHO_MSG(V...) ((void)0)

struct Marlin {
  static void idle() { ++idles; ev.push_back("marlin.idle"); }
  static void heatup_done() { ev.push_back("marlin.heatup_done"); }
} marlin;

static std::string parsed;
struct Parser { static void parse(char *c) { parsed = c; } } parser;
struct GcodeSuite { static void process_parsed_command() { ran.push_back(parsed); ev.push_back("run:" + parsed); } } gcode;

struct RingBuffer {
  std::deque<std::string> q;
  bool enqueue(const char *c) { if (q.size() >= BUFSIZE) return false; q.push_back(c); return true; }
  bool empty() const { return q.empty(); }
  bool full() const { return q.size() >= BUFSIZE; }
  void clear() { q.clear(); }
};

struct GCodeQueue {
  static RingBuffer ring_buffer;
  static void clear() { ev.push_back("queue.clear"); ring_buffer.clear(); }
  static PGM_P injected_commands_P;
  static char injected_commands[64];
  #include "queue-h-inject.inc"
  static bool enqueue_one(const char *cmd) {
    if (!ring_buffer.enqueue(cmd)) return false;
    ev.push_back(std::string("ring:") + cmd); return true;
  }
  static void enqueue_one_now(const char * const cmd);
  static void enqueue_now_P(PGM_P const pgcode);
  #include "queue-h-enqueue-now.inc"
  static bool process_injected_command_P();
  static bool process_injected_command();
  static void advance() {
    // The tree's advance() opens with this line (checked by the shell script)
    if (process_injected_command_P() || process_injected_command()) return;
    if (ring_buffer.empty()) return;
    std::string c = ring_buffer.q.front(); ring_buffer.q.pop_front();
    parsed = c; gcode.process_parsed_command();
  }
};
RingBuffer GCodeQueue::ring_buffer;
PGM_P GCodeQueue::injected_commands_P = nullptr;
char GCodeQueue::injected_commands[64] = { 0 };
static GCodeQueue queue;
#include "enqueue-one-now.inc"
#include "enqueue-now-p.inc"
#include "process-injected-p.inc"
#include "process-injected.inc"

struct Card { static void abortFilePrintNow(const bool = false) { ev.push_back("card.abortFilePrintNow"); } } card;
struct Motion {
  static void quickstop_stepper() { ev.push_back("motion.quickstop_stepper"); }
  static void report_position() { ev.push_back("motion.report_position"); }
} motion;
struct Timer { static void abort() { ev.push_back("print_job_timer.abort"); } } print_job_timer;
struct Thermal {
  static void disable_all_heaters() { ev.push_back("thermalManager.disable_all_heaters"); }
  static void zero_fan_speeds() { ev.push_back("thermalManager.zero_fan_speeds"); }
} thermalManager;

#include "abort.inc"

static int fails, passes;
static void check(bool ok, const std::string &name, const std::string &detail = "") {
  printf("%s: sd_abort_gcode: %s%s\n", ok ? "PASS" : "FAIL", name.c_str(), (!ok && !detail.empty()) ? (" (" + detail + ")").c_str() : "");
  ok ? ++passes : ++fails;
}
static std::string join(const std::vector<std::string> &v) {
  std::string s; for (auto &x : v) { if (!s.empty()) s += " | "; s += x; } return s;
}
static void reset() {
  ev.clear(); ran.clear(); idles = 0; queue.ring_buffer.clear();
  GCodeQueue::injected_commands_P = nullptr; GCodeQueue::injected_commands[0] = '\0';
}
static void drain() { for (int i = 0; i < 64 && (GCodeQueue::injected_commands_P || GCodeQueue::injected_commands[0] || !queue.ring_buffer.empty()); ++i) queue.advance(); }
static std::vector<std::string> lines() {
  std::vector<std::string> v; std::string s = EVENT_GCODE_SD_ABORT, cur;
  for (char c : s) { if (c == '\n') { v.push_back(cur); cur.clear(); } else cur += c; }
  v.push_back(cur); return v;
}
static int count(const std::vector<std::string> &v, const std::string &x) { int n = 0; for (auto &y : v) n += (y == x); return n; }
static bool in_order(const std::vector<std::string> &v, const std::vector<std::string> &want) {
  size_t k = 0; for (auto &y : v) if (k < want.size() && y == want[k]) ++k; return k == want.size();
}
static long idx(const std::string &x) { for (size_t i = 0; i < ev.size(); ++i) if (ev[i] == x) return (long)i; return -1; }

int main() {
  const std::vector<std::string> L = lines();
  check(L.size() == 3, "shipped abort G-code has three lines", join(L));

  // 1. Stop, then nothing else: each abort line runs once, in order.
  reset(); abortSDPrinting(); drain();
  bool once = true; for (auto &l : L) once &= count(ran, l) == 1;
  check(once && in_order(ran, L) && ran.size() == L.size(), "plain Stop runs each abort line once, in order", join(ran));
  const std::vector<std::string> pre = { "card.abortFilePrintNow", "queue.clear", "motion.quickstop_stepper", "print_job_timer.abort",
                                         "thermalManager.disable_all_heaters", "thermalManager.zero_fan_speeds", "marlin.heatup_done" };
  check(in_order(ev, pre) && idx("marlin.heatup_done") < idx("run:" + L[0]), "abort steps before the G-code keep their order", join(ev));
  check(idles == 0, "queueing the abort G-code does not wait (ring was just cleared)", std::to_string(idles) + " idle calls");

  // 2. The position is reported once, after the quickstop has synced it and the
  //    abort G-code is queued, so it is the position where the print stopped.
  reset(); abortSDPrinting();
  const long rp = idx("motion.report_position");
  check(rp >= 0 && count(ev, "motion.report_position") == 1, "position reported once after the abort", join(ev));
  check(rp > idx("motion.quickstop_stepper") && rp > idx("ring:" + L.back()), "position report follows the quickstop and the queued abort G-code", join(ev));
  drain();
  check(idx("motion.report_position") >= 0 && idx("motion.report_position") < idx("run:" + L[0]), "position report comes before the first abort line runs (stop position, not park position)", join(ev));

  // 3. DWIN screen command injected while the abort G28XY runs (Prepare > Home
  //    injects G28_STR, Prepare > Disable steppers injects M84). The rest of the
  //    abort G-code must still run.
  for (const char *dwin : { "G28", "M84" }) {
    reset(); abortSDPrinting();
    queue.advance();                         // first abort line (G28XY) runs
    queue.inject_P(PSTR(dwin));              // the tree's own inject_P()
    drain();
    bool all = true; for (auto &l : L) all &= count(ran, l) >= 1;
    check(all && in_order(ran, L), std::string("DWIN inject_P(\"") + dwin + "\") during the abort G28XY keeps the rest of the abort G-code", join(ran));
  }

  // 4. A DWIN command injected before the Stop and not yet run is not dropped.
  reset(); queue.inject_P(PSTR("G1 F1200 X0 Y0"));
  abortSDPrinting(); drain();
  check(count(ran, "G1 F1200 X0 Y0") == 1, "a pending injected command still runs after the abort", join(ran));
  bool all = true; for (auto &l : L) all &= count(ran, l) == 1;
  check(all && in_order(ran, L), "and every abort line still runs once, in order", join(ran));

  printf("sd_abort_gcode driver: %d passed, %d failed\n", passes, fails);
  return fails ? 1 : 0;
}
