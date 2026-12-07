// Host driver for G-code queue fetch and enqueue (Marlin 2.1.3 parity,
// comparison items 12-14). Compiles functions cut from the tree's own
// queue.cpp and motion.cpp against the stubs below. Host simulation only.
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

typedef const char *PGM_P;
typedef const char *FSTR_P;
#define pgm_read_byte(p) (*(const uint8_t *)(p))
#define memcpy_P memcpy
#define TERN0(O, A) 0
#define TERN_(O, A)
#define F(S) S
#define FPSTR(S) S
#define M112_KILL_STR "M112 Shutdown"
#define STR_SD_ERR_CARD_REMOVED "SD card removed"
#define STR_PRINT_ABORTED " Print aborted."
#define PS_NORMAL 0
#define HAS_SD_DETECT 1   // shipped config: SD_DETECT_PIN PC7 on BOARD_CREALITY_V3_GD303

static std::vector<std::string> msgs;
static void msg(const char *a, const char *b = "") { msgs.push_back(std::string(a) + b); }
#define SERIAL_ECHO_MSG(V...) msg(V)
#define SERIAL_ERROR_MSG(V...) msg(V)

struct IdleLimit {};
static long idles, idle_limit = 100000;
static int end_waits, kills;
struct Marlin {
  static void idle() { if (++idles > idle_limit) throw IdleLimit(); }
  static void end_waiting() { ++end_waits; }
  static void kill(const char *, const char *, bool) { ++kills; }
} marlin;

static std::vector<std::string> calls;
struct Planner {
  static void quick_stop() { calls.push_back("planner.quick_stop"); }
  static void synchronize() { calls.push_back("planner.synchronize"); }
} planner;
enum { ALL_AXES_ENUM = 0xFF };
struct Motion {
  static void quickstop_stepper();
  static void set_current_from_steppers_for_axis(int) { calls.push_back("set_current_from_steppers"); }
  static void sync_plan_position() { calls.push_back("sync_plan_position"); }
} motion;
#include "quickstop.inc"

static std::vector<std::string> queued;
static long fail_left;   // enqueue_one() refuses this many times (-1: always)
struct GCodeQueue {
  struct { static bool full() { return false; } } ring_buffer;
  static bool enqueue_one(const char *cmd) {
    if (fail_left < 0) return false;
    if (fail_left > 0) { --fail_left; return false; }
    queued.push_back(cmd); return true;
  }
  static void enqueue_one_now(const char * const cmd);
  static void enqueue_now_P(PGM_P const pgcode);
};
#include "enqueue-one-now.inc"
#include "enqueue-now-p.inc"

static void critical(const char *command) {
  #include "critical.inc"
}

struct Card {
  bool fetching = true, sd_inserted = true, flash_inserted = false;
  int aborts = 0;
  bool isStillFetching() const { return fetching; }
  bool isSDCardInserted() const { return sd_inserted; }
  bool isInserted() const { return flash_inserted || sd_inserted; }
  void abortFilePrintNow() { ++aborts; }
} card;
static bool reached_read;
static void sd_fetch() {
  #include "sd-head.inc"
  reached_read = true;
}

static int fails;
static void check(bool ok, const std::string &what) {
  printf("%s: queue: %s\n", ok ? "PASS" : "FAIL", what.c_str()); if (!ok) ++fails;
}
static std::string join(const std::vector<std::string> &v) {
  std::string s; for (auto &x : v) { if (!s.empty()) s += " | "; s += x; }
  for (auto &c : s) if (c == '\n') c = '/';
  return "[" + s + "]";
}

// enqueue_now_P() on a zero-padded buffer, so a scan past a line's end stays
// inside the test's own memory.
static void now_p(const char *text, const std::vector<std::string> &want) {
  static char pg[256]; memset(pg, 0, sizeof pg); strcpy(pg, text);
  queued.clear(); fail_left = 0; idles = 0;
  GCodeQueue::enqueue_now_P(pg);
  std::string shown(text); for (auto &c : shown) if (c == '\n') c = '/';
  check(queued == want, "enqueue_now_P(\"" + shown + "\") queues " + join(queued) + " (want " + join(want) + ")");
}

int main() {
  // 1. enqueue_now_P splits one command per line.
  now_p("G28", {"G28"});
  now_p("G28\nG1 F200 Z0.0", {"G28", "G1 F200 Z0.0"});
  now_p("G28\nM84\nM18", {"G28", "M84", "M18"});
  now_p("G1 F200 Z0.0\nG28\nM84", {"G1 F200 Z0.0", "G28", "M84"});
  now_p("G0 F3000 X0 Y0\nM18 S0", {"G0 F3000 X0 Y0", "M18 S0"});
  now_p("G1 F200 Z0.0\nG28", {"G1 F200 Z0.0", "G28"});

  // 2. Early critical-command check in the serial reader.
  calls.clear(); critical("M410");
  check(calls == std::vector<std::string>{"planner.quick_stop"},
        "serial M410 early check calls " + join(calls) + " (want [planner.quick_stop], no synchronize)");
  calls.clear(); critical("M400"); critical("M41"); critical("G410");
  check(calls.empty(), "M400, M41 and G410 do not stop the planner " + join(calls));
  end_waits = kills = 0; critical("M108"); critical("M112");
  check(end_waits == 1 && kills == 1, "M108 ends waiting and M112 kills, as before");

  // 3. enqueue_one_now(const char *): upstream 2.1.3 gives up after the idle
  //    bound (documented deviation, kept as is).
  queued.clear(); msgs.clear(); idles = 0; fail_left = 3;
  GCodeQueue::enqueue_one_now("G1 X1");
  check(queued == std::vector<std::string>{"G1 X1"} && idles == 3 && msgs.empty(),
        "enqueue_one_now waits 3 idles for room, then queues (idles " + std::to_string(idles) + ")");
  queued.clear(); msgs.clear(); idles = 0; fail_left = -1;
  bool bounded = true;
  try { GCodeQueue::enqueue_one_now("G1 X2"); } catch (IdleLimit &) { bounded = false; }
  check(bounded, "enqueue_one_now on a queue that stays full returns (unbounded: " +
        std::string(bounded ? "no" : "yes, stopped by the test at 100000 idles") + ")");
  check(bounded && idles == 502 && queued.empty(),
        "enqueue_one_now gives up after 502 idle() calls and drops the command (idles " + std::to_string(idles) + ")");
  check(bounded && msgs == std::vector<std::string>{"_full"}, "enqueue_one_now echoes \"_full\" once when it gives up " + join(msgs));

  // 4. get_sdcard_commands() gate (HAS_SD_DETECT on, no USB flash drive).
  card = Card(); reached_read = false; msgs.clear(); sd_fetch();
  check(reached_read && card.aborts == 0, "SD inserted and fetching: reads the file");
  card = Card(); card.fetching = false; reached_read = false; sd_fetch();
  check(!reached_read && card.aborts == 0, "not fetching: returns before reading");
  card = Card(); card.sd_inserted = false; reached_read = false; msgs.clear(); sd_fetch();
  check(!reached_read, "SD removed mid-print: does not read");
  check(card.aborts == 0 && msgs.empty(),
        "SD removed mid-print: returns before the card-removed abort, print not aborted here (aborts " +
        std::to_string(card.aborts) + ", messages " + join(msgs) + ")");

  printf("queue-fetch: %d failure(s)\n", fails);
  return fails ? 1 : 0;
}
