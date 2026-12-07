// Host driver for the purge section of load_filament(), taken from the tree under
// test by tests/test-pause-purge.sh. Stubs record each purge move. Host simulation only.
#include <cmath>
#include <cstdio>
#include <vector>
#include "cfg.h"

#define M600_PURGE_MORE_RESUMABLE 1
#define HAS_FILAMENT_SENSOR 1
#define KEEPALIVE_STATE(X) (void)0

enum PauseMessage { PAUSE_MESSAGE_PURGE, PAUSE_MESSAGE_OPTION };
enum PauseMenuResponse { PAUSE_RESPONSE_WAIT_FOR, PAUSE_RESPONSE_EXTRUDE_MORE, PAUSE_RESPONSE_RESUME_PRINT };
static PauseMenuResponse pause_menu_response;
static int prompts, options;

struct Move { float len, fr; };
static std::vector<Move> moves;
static struct { void unscaled_e_move(float l, float fr) { moves.push_back({l, fr}); } } motion;
static struct { void pause_show_message(PauseMessage m) { if (m == PAUSE_MESSAGE_OPTION) { options++; pause_menu_response = PAUSE_RESPONSE_WAIT_FOR; } }
                void refresh() {} } ui;
static struct { void filament_load_prompt() { prompts++; } template<class T> void continue_prompt(T) {} } hostui;
static struct { bool filament_ran_out = false; } runout;
static struct {
  bool wait_for_user = false;
  void wait_start() { wait_for_user = true; }
  void user_resume() { wait_for_user = false; }
  // A host answers the Purge More / Resume prompt with Resume (M876 S1).
  void idle_no_sleep() { pause_menu_response = PAUSE_RESPONSE_RESUME_PRINT; }
} marlin;

static bool run(const float purge_length, const bool show_lcd) {
#include "purge.inc"
  return true;
}

static int fails;
static void expect(const char *name, float purge_length, bool show_lcd, float want) {
  moves.clear(); prompts = options = 0; pause_menu_response = PAUSE_RESPONSE_WAIT_FOR;
  run(purge_length, show_lcd);
  float sum = 0; bool fr_ok = true;
  for (auto &m : moves) { sum += m.len; fr_ok &= m.fr == float(ADVANCED_PAUSE_PURGE_FEEDRATE); }
  const bool ok = std::fabs(sum - want) < 1e-4f && fr_ok && (want > 0 ? moves.size() == 1 : moves.empty());
  printf("%s: pause_purge: %s: extruded %.1f mm in %zu move(s), want %.1f mm at %g mm/s\n",
         ok ? "PASS" : "FAIL", name, sum, moves.size(), want, float(ADVANCED_PAUSE_PURGE_FEEDRATE));
  fails += !ok;
}

int main() {
  expect("M600 purge (ADVANCED_PAUSE_PURGE_LENGTH, show_lcd)", ADVANCED_PAUSE_PURGE_LENGTH, true, ADVANCED_PAUSE_PURGE_LENGTH);
  expect("M600 purge without LCD", ADVANCED_PAUSE_PURGE_LENGTH, false, ADVANCED_PAUSE_PURGE_LENGTH);
  expect("caller purge length 30 mm", 30, true, 30);
  expect("caller purge length 12.5 mm", 12.5f, false, 12.5f);
  expect("purge length 0 (already loaded)", 0, true, 0);
  return fails ? 1 : 0;
}
