#!/usr/bin/env bash
# EEPROM init fallback in MarlinSettings::load() (Marlin 2.1.3 parity, comparison
# item 25). When the stored settings are not valid (first boot after a new
# EEPROM_VERSION, a CRC or version mismatch), load() falls back to defaults. The
# shipped config has EEPROM_AUTO_INIT on.
# - 2.1.3 calls init_eeprom() (reset() then save()) and shows "EEPROM Initialized" on
#   the LCD and serial only when it returns true; without an init option it calls
#   reset() alone.
# - The port called reset(), then init_eeprom() (a second reset()), and showed
#   "EEPROM Initialized" whatever init_eeprom() returned.
#
# 1. Host build of the tree's own MarlinSettings::load() (module/settings.cpp) and
#    init_eeprom() (module/settings.h) against tests/eeprom-init-driver.cpp, twice:
#    with EEPROM_AUTO_INIT (the shipped config) and with neither init option. Cases:
#    valid EEPROM, valid with a failed read, invalid with a working save, invalid with
#    a failed save.
# 2. Source contract (not built here): load() and init_eeprom() match 2.1.3 byte for
#    byte, the callers (boot first_load(), M501, the DWIN Load item), how save() can
#    fail on the shipped boards, and the shipped config and pins. Shipped-config, pins
#    and DWIN checks are skipped for a tree whose config is not the port's (upstream
#    2.1.3 has no DWIN screen and no CREALITY_V3_GD303 pins file), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-eeprom-init.sh <patched-marlin-tree>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
read -r -a CXXCMD <<<"${CXX:-c++}"

python3 - "$TREE/Marlin" "$OUT" <<'PY'
from pathlib import Path
import hashlib, re, sys
mar, out = Path(sys.argv[1]), Path(sys.argv[2])
fails = 0
def check(ok, name, detail=''):
    global fails
    print(('PASS' if ok else 'FAIL') + f': eeprom_init: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: eeprom_init: {name}: {why}')

# Resolve Marlin's option helpers for the flags these two functions use (all off here).
ON = set()
def args(t, i):
    d, k, parts, s = 0, i, [], i
    while True:
        c = t[k]
        if c == '(': d += 1
        elif c == ')':
            if d == 0: parts.append(t[s:k]); return parts, k + 1
            d -= 1
        elif c == ',' and d == 0: parts.append(t[s:k]); s = k + 1
        k += 1
def resolve(t):
    for name in ('TERN_', 'TERN0', 'TERN1'):
        while (m := re.search(r'\b' + name + r'\(', t)):
            parts, e = args(t, m.end())
            flag = parts[0].strip(); rest = ','.join(parts[1:]).strip()
            if name == 'TERN_': rep = rest if flag in ON else ''
            elif name == 'TERN0': rep = '(' + rest + ')' if flag in ON else '0'
            else: rep = '(' + rest + ')' if flag in ON else '1'
            t = t[:m.start()] + rep + t[e:]
    return t
def body(text, head):
    if text.count(head) != 1: return None
    i = text.index(head); j = text.index('{', i); d = 0
    for k in range(j, len(text)):
        d += (text[k] == '{') - (text[k] == '}')
        if d == 0: return text[i:k + 1] + '\n'
    return None

sc = (mar/'src/module/settings.cpp').read_text()
sh = (mar/'src/module/settings.h').read_text()
load = body(sc, '  bool MarlinSettings::load() {')
init = body(sh, '    FORCE_INLINE static bool init_eeprom() {')
for n, t in (('load.inc', load), ('init.inc', init)):
    check(t is not None, f"tree's {'load()' if n == 'load.inc' else 'init_eeprom()'} cut from the source once")
    (out/n).write_text(resolve(t) if t else '')

# Source contract.
UP_LOAD = 'ff1a9fa1a93b27acd65216c3b95b3f8dbc12fca7d9e4c568b4efbe7ba1aa4df4'  # 2.1.3 MarlinSettings::load(), 24 lines
UP_INIT = '10de5689ca238adca28b1c9cfc9df741cd33e3acefbf86d38630f47f5c055243'  # 2.1.3 init_eeprom(), 10 lines
h = load and hashlib.sha256(load.encode()).hexdigest()
check(h == UP_LOAD, 'MarlinSettings::load() matches 2.1.3 byte for byte', f'sha256 {h}')
h2 = init and hashlib.sha256(init.encode()).hexdigest()
check(h2 == UP_INIT, 'init_eeprom() matches 2.1.3 byte for byte', f'sha256 {h2}')
check(init is not None and 0 <= init.find('reset();') < init.find('const bool success = save();'),
      'init_eeprom() applies the defaults with reset() before save()')
fl = body(sh, '      static void first_load() {') or ''
m50x = (mar/'src/gcode/eeprom/M500-M504.cpp').read_text()
check('if (!loaded && load()) loaded = true;' in fl and 'void GcodeSuite::M501() {\n  (void)settings.load();\n}' in m50x,
      'load() is reached from the boot first_load() and from M501')
ew = body(sh, '      static void EEPROM_WRITE(const T &VAR) {') or ''
es = body(sh, '      static bool EEPROM_START(int eeprom_offset) {') or ''
# save() is defined twice (EEPROM_SETTINGS, then the 'EEPROM disabled' stub); take the first
SAVE = '  bool MarlinSettings::save() {'
sv = (body(sc[:sc.rindex(SAVE)], SAVE) if sc.count(SAVE) == 2 else None) or ''
hdr = sv.find('const uint16_t eeprom_size = eeprom_index - (EEPROM_OFFSET),')
check(ew.strip().splitlines()[1:2] == ['        persistentStore.write_data(eeprom_index, (const uint8_t *) &VAR, sizeof(VAR), &working_crc);']
      and 'if (!persistentStore.access_start()) { SERIAL_ECHO_MSG("No EEPROM."); return false; }' in es
      and 'if (!EEPROM_START(EEPROM_OFFSET)) return false;' in sv
      and 0 <= hdr < sv.find('EEPROM_WRITE(version_str);', hdr) < sv.find('EEPROM_WRITE(final_crc);', hdr) < sv.find('eeprom_error = size_error(eeprom_size);', hdr),
      "EEPROM_WRITE() ignores write_data()'s result: save() fails when EEPROM_START() fails or on the size check, which is taken before the header is written")
cfg = (mar/'Configuration.h').read_text(); cadv = (mar/'Configuration_adv.h').read_text()
def on(n, t): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
cn = ('shipped config: EEPROM_SETTINGS and EEPROM_AUTO_INIT on, EEPROM_INIT_NOW, EEPROM_CHITCHAT and EXTENSIBLE_UI off',
      "shipped EEPROM: IIC_BL24CXX_EEPROM in the board's pins.h entry (CREALITY_V3_GD303 for C13 or CREALITY_F401RE for C14), no other EEPROM type in the config",
      'shipped HAL: the BL24CXX access_start() always returns true (STM32 and STM32F1 HALs), so EEPROM_START() does not fail on these boards',
      'DWIN Control > Load (CONTROL_CASE_LOAD) calls settings.load()',
      'shipped HAL: a BL24CXX byte that does not read back returns before pos++, so a failed data write leaves the size short and save() returns false')
if on('DWIN_CREALITY_LCD', cfg):
    check(on('EEPROM_SETTINGS', cfg) and on('EEPROM_AUTO_INIT', cfg)
          and not any(on(n, cfg) or on(n, cadv) for n in ('EEPROM_INIT_NOW', 'EEPROM_CHITCHAT', 'EXTENSIBLE_UI')), cn[0])
    mb = re.search(r'^\s*#define MOTHERBOARD BOARD_(CREALITY_V3_GD303|CREALITY_F401RE)\b', cfg, re.M)
    ph = (mar/'src/pins/pins.h').read_text()
    inc = mb and re.search(r'^#elif MB\(' + mb.group(1) + r'\)\s*\n\s*#include "([^"]+)"', ph, re.M)
    # Follow the board's pins.h include, and each file a wrapper there can include (C14: E3V3SE_C14 or not)
    pfiles = []
    if inc:
        first = (mar/'src/pins'/inc.group(1)).resolve()
        if first.is_file():
            ft = first.read_text()
            subs = re.findall(r'^\s*#include "([^"]+)"', ft, re.M)
            pfiles = [first] if 'EEPROM' in ft else [(first.parent/s).resolve() for s in subs if 'pins_' in s]
    def bl24(f):
        s = f.read_text() if f.is_file() else ''
        return (re.search(r'^\s*#define IIC_BL24CXX_EEPROM\b', s, re.M) is not None
                and not re.search(r'^\s*#define (FLASH_EEPROM_EMULATION|SDCARD_EEPROM_EMULATION|SRAM_EEPROM_EMULATION|SPI_EEPROM|I2C_EEPROM)\b', s, re.M))
    other = ('FLASH_EEPROM_EMULATION', 'SDCARD_EEPROM_EMULATION', 'SRAM_EEPROM_EMULATION', 'I2C_EEPROM', 'SPI_EEPROM', 'QSPI_EEPROM')
    check(bool(pfiles) and all(bl24(f) for f in pfiles)
          and not any(on(n, cfg) or on(n, cadv) for n in other), cn[1], ', '.join(f.name for f in pfiles) or 'no pins file found')
    hal = [mar/'src/HAL/STM32/eeprom/eeprom_bl24cxx.cpp', mar/'src/HAL/STM32F1/eeprom/eeprom_bl24cxx.cpp']
    check(all(p.is_file() and 'bool PersistentStore::access_start()  { eeprom_init(); return true; }' in p.read_text() for p in hal), cn[2])
    wd = (mar/'src/HAL/STM32/eeprom/eeprom_bl24cxx.cpp').read_text()
    check('      if (eeprom_read_byte(p) != v) {\n        SERIAL_ECHO_MSG(STR_ERR_EEPROM_WRITE);\n        return true;\n      }\n    }\n    crc16(crc, &v, 1);\n    pos++;' in wd, cn[4])
    dw = (mar/'src/lcd/dwin/creality/dwin.cpp').read_text()
    check(re.search(r'case CONTROL_CASE_LOAD:\s*\{\s*// Read EEPROM\s*const bool success = settings\.load\(\);', dw) is not None, cn[3])
else:
    for n in cn: skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

for ai in 1 0; do
  if ! "${CXXCMD[@]}" -std=gnu++17 -DFORGE_AUTO_INIT=$ai -I"$OUT" -o "$OUT/drv$ai" "$ROOT/tests/eeprom-init-driver.cpp" 2>"$OUT/cc$ai.log"; then
    echo "FAIL: eeprom_init: host build of the tree's load() and init_eeprom() (FORGE_AUTO_INIT=$ai)"; sed 's/^/  /' "$OUT/cc$ai.log" | head -30; failed=1; continue
  fi
  "$OUT/drv$ai" || failed=1
done
exit $failed
