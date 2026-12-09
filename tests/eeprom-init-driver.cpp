// Host driver for the EEPROM init fallback (Marlin 2.1.3 parity, comparison item 25).
// Compiles the tree's own MarlinSettings::load() from module/settings.cpp and its
// init_eeprom() from module/settings.h against the stubs below: validate(), _load(),
// reset(), save() and report() only count calls and return what each case sets, and
// LCD_MESSAGE() / SERIAL_ECHO_MSG() only record what they were given. FORGE_AUTO_INIT
// picks EEPROM_AUTO_INIT (1, the shipped config) or neither option (0).
// Host simulation only, not hardware.
#include <cstdio>
#include <cstring>
#include <string>

#ifndef FORGE_AUTO_INIT
  #define FORGE_AUTO_INIT 1
#endif
#define EEPROM_AUTO_INIT_ON FORGE_AUTO_INIT
#define EEPROM_INIT_NOW_ON 0
#define EEPROM_SETTINGS_ON 1
#define EEPROM_CHITCHAT_ON 0
#define ENABLED(V) (V##_ON + 0)
#define DISABLED(V) (!ENABLED(V))
#define ANY(A, B) (ENABLED(A) || ENABLED(B))
#define FORCE_INLINE inline

enum EEPROM_Error : unsigned char { ERR_EEPROM_NOERR, ERR_EEPROM_VERSION, ERR_EEPROM_SIZE, ERR_EEPROM_CRC, ERR_EEPROM_CORRUPT, ERR_EEPROM_NOPROM };

static std::string trace;            // call order: V validate, L _load, R reset, S save, P report, M LCD, E serial
static int n_validate, n_load, n_reset, n_save, n_report, n_lcd, n_serial_init;
static bool valid_ok, load_ok, save_ok;

#define MSG_EEPROM_INITIALIZED "MSG_EEPROM_INITIALIZED"
#define STR_EEPROM_INITIALIZED "EEPROM Initialized"
#define LCD_MESSAGE(M) do { ++n_lcd; trace += 'M'; } while (0)
#define SERIAL_ECHO_MSG(S) do { if (!strcmp(S, STR_EEPROM_INITIALIZED)) ++n_serial_init; trace += 'E'; } while (0)

class MarlinSettings {
  public:
    static bool validate() { ++n_validate; trace += 'V'; return valid_ok; }
    static EEPROM_Error _load() { ++n_load; trace += 'L'; return load_ok ? ERR_EEPROM_NOERR : ERR_EEPROM_CRC; }
    static void reset() { ++n_reset; trace += 'R'; }
    static bool save() { ++n_save; trace += 'S'; return save_ok; }
    static void report() { ++n_report; trace += 'P'; }
#include "init.inc"
    static bool load();
};

#include "load.inc"

static int fails;
static void check(bool ok, const char *name, const std::string &detail) {
  printf("%s: eeprom_init: %s%s\n", ok ? "PASS" : "FAIL", name, (!ok && !detail.empty()) ? (" (" + detail + ")").c_str() : "");
  fails += !ok;
}

static bool run(bool v, bool l, bool s) {
  trace.clear(); n_validate = n_load = n_reset = n_save = n_report = n_lcd = n_serial_init = 0;
  valid_ok = v; load_ok = l; save_ok = s;
  return MarlinSettings::load();
}

static std::string counts() {
  char b[160];
  snprintf(b, sizeof b, "trace %s, reset %d, save %d, LCD %d, serial 'EEPROM Initialized' %d", trace.c_str(), n_reset, n_save, n_lcd, n_serial_init);
  return b;
}

int main() {
  const char *mode = FORGE_AUTO_INIT ? "EEPROM_AUTO_INIT" : "no auto init";
  char name[200];
  bool r;

  // Valid EEPROM: the data is loaded, nothing is reset or written.
  r = run(true, true, true);
  snprintf(name, sizeof name, "%s: valid EEPROM loads it, returns true, no reset, no save, no message", mode);
  check(r && n_load == 1 && n_reset == 0 && n_save == 0 && n_lcd == 0 && n_serial_init == 0, name, counts());

  // Valid header, but the second read fails: returns false, nothing reset or written.
  r = run(true, false, true);
  snprintf(name, sizeof name, "%s: valid EEPROM with a failed read returns false, no reset, no save", mode);
  check(!r && n_reset == 0 && n_save == 0, name, counts());

  // Invalid EEPROM, the save works.
  r = run(false, true, true);
  snprintf(name, sizeof name, "%s: invalid EEPROM returns false", mode);
  check(!r, name, counts());
  snprintf(name, sizeof name, "%s: invalid EEPROM, save works: defaults applied by exactly one reset()", mode);
  check(n_reset == 1, name, counts());
  if (FORGE_AUTO_INIT) {
    check(n_save == 1 && trace.find('R') < trace.find('S'), "EEPROM_AUTO_INIT: invalid EEPROM, save works: one save() after the reset()", counts());
    check(n_lcd == 1 && n_serial_init == 1, "EEPROM_AUTO_INIT: invalid EEPROM, save works: 'EEPROM Initialized' on the LCD and serial once", counts());
  }
  else {
    check(n_save == 0 && n_lcd == 0 && n_serial_init == 0, "no auto init: invalid EEPROM: no save and no 'EEPROM Initialized'", counts());
  }

  // Invalid EEPROM, the save fails.
  r = run(false, true, false);
  snprintf(name, sizeof name, "%s: invalid EEPROM, save fails: returns false", mode);
  check(!r, name, counts());
  snprintf(name, sizeof name, "%s: invalid EEPROM, save fails: defaults still applied by exactly one reset()", mode);
  check(n_reset == 1, name, counts());
  if (FORGE_AUTO_INIT) {
    check(n_save == 1, "EEPROM_AUTO_INIT: invalid EEPROM, save fails: one save() attempted", counts());
    check(n_lcd == 0, "EEPROM_AUTO_INIT: invalid EEPROM, save fails: no 'EEPROM Initialized' on the LCD", counts());
    check(n_serial_init == 0, "EEPROM_AUTO_INIT: invalid EEPROM, save fails: no 'EEPROM Initialized' on serial", counts());
  }
  else {
    check(n_save == 0 && n_lcd == 0 && n_serial_init == 0, "no auto init: invalid EEPROM: no save and no 'EEPROM Initialized'", counts());
  }

  check(n_report == 0, "init_eeprom() reports nothing with EEPROM_CHITCHAT off", counts());
  return fails ? 1 : 0;
}
