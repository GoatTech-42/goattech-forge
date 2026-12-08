#!/usr/bin/env bash
# M109/M190 settle wait in module/temperature.cpp (Marlin 2.1.3 parity, comparison item
# 19). 2.1.3 has each heater note when it came within TEMP_SETTLE_BAND (default
# TEMP_HYSTERESIS, 3 C) of its target and keep that time until the target changes or the
# temperature leaves TEMP_HYSTERESIS (HeaterInfo::track_range(), called from
# manage_hotends() and manage_heated_bed()). M109 and M190 then wait until the heater has
# been in range for more than TEMP_RESIDENCY_TIME / TEMP_BED_RESIDENCY_TIME, counting the
# time already spent there, and the G29 preheat waits for both heaters the same way
# (wait_for_settle()). The port started its own residency timer inside each wait, only
# once the heater came within TEMP_WINDOW (1 C), added a third of the residency time when
# the heater was already there, and kept nothing between waits. Reachable on the shipped
# config: every M109 and M190 (slicer start G-code, the DWIN preheat and filament screens
# that call wait_for_hotend()), and G29 with PREHEAT_BEFORE_LEVELING on.
#
# 1. Host build of the tree's own wait_for_hotend(), wait_for_bed(), wait_for_bed_heating()
#    and preheat_for_probing() and, where the tree has them, its own HeaterInfo range
#    tracking, settle helpers and the range tracking lines from manage_hotends() and
#    manage_heated_bed() (module/temperature.h, temperature.cpp) against stubs
#    (tests/heater-settle-driver.cpp), with the port's shipped flags: DWIN_CREALITY_LCD,
#    AUTOTEMP, HOST_KEEPALIVE_FEATURE, BUSY_WHILE_HEATING and PREHEAT_BEFORE_LEVELING on;
#    PRINTER_EVENT_LEDS, G26 click-cancel, WAIT_FOR_HOTEND and LEVELING_HEAT_SOAK_TIME
#    off. Scripted heater temperatures, 100 ms per idle() step.
# 2. Source contract (not built here): the settle code matches 2.1.3 byte for byte
#    (wait_for_hotend() up to its DWIN end-of-wait block), the M109, M190 and G29 callers,
#    the thermal readings and heat-up flag text the driver models, and the shipped config.
#    Shipped-config checks are skipped for a tree whose config is not the port's (upstream
#    2.1.3 ships with no DWIN screen), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-heater-settle.sh <patched-marlin-tree>}"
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
    print(('PASS' if ok else 'FAIL') + f': heater_settle: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: heater_settle: {name}: {why}')
def sha(s): return hashlib.sha256(s.encode()).hexdigest()

# Resolve Marlin's option helpers for the port's shipped flags.
ON = {'DWIN_CREALITY_LCD', 'AUTOTEMP', 'HOST_KEEPALIVE_FEATURE', 'BUSY_WHILE_HEATING',
      'PREHEAT_BEFORE_LEVELING', 'HAS_HOTEND', 'HAS_TEMP_HOTEND', 'HAS_HEATED_BED', 'HAS_STATUS_MESSAGE'}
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
    for name in ('OPTARG', 'TERN_', 'TERN0', 'TERN1', 'TERN', 'ENABLED', 'DISABLED', 'ANY', 'ALL'):
        while (m := re.search(r'\b' + name + r'\(', t)):
            parts, e = args(t, m.end())
            flag = parts[0].strip()
            if name == 'OPTARG': rep = (', ' + ','.join(parts[1:]).strip()) if flag in ON else ''
            elif name == 'TERN_': rep = ','.join(parts[1:]).strip() if flag in ON else ''
            elif name == 'TERN0': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '0'
            elif name == 'TERN1': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '1'
            elif name == 'TERN': rep = (parts[1] if flag in ON else parts[2]).strip()
            elif name == 'ENABLED': rep = '1' if flag in ON else '0'
            elif name == 'DISABLED': rep = '0' if flag in ON else '1'
            elif name == 'ANY': rep = '1' if any(x.strip() in ON for x in parts) else '0'
            else: rep = '1' if all(x.strip() in ON for x in parts) else '0'
            t = t[:m.start()] + rep + t[e:]
    return t

tc = (mar/'src/module/temperature.cpp').read_text()
th = (mar/'src/module/temperature.h').read_text()
END4 = re.compile(r'\n    \}[^\n]*\n')
def func(text, head, end=END4):
    if text.count(head) != 1: return None
    a = text.index(head)
    m = end.search(text, a)
    return text[a:m.end()]
def between(text, start, stop):
    if text.count(start) != 1: return None
    a = text.index(start); b = text.find(stop, a)
    return None if b < 0 else text[a:b]

wh = func(tc, '    bool Temperature::wait_for_hotend(const uint8_t target_extruder')
wb = func(tc, '    bool Temperature::wait_for_bed(const bool no_wait_for_cooling')
wbh = func(tc, '    void Temperature::wait_for_bed_heating() {')
pre = func(tc, '  void Temperature::preheat_for_probing(', re.compile(r'\n  \}\n'))
settle = between(tc, '  #if HAS_TEMP_HOTEND || HAS_HEATED_BED\n\n    // Called for each heater to find how long it has to go\n',
                 '  #endif // HAS_TEMP_HOTEND || HAS_HEATED_BED\n')
settle = settle + '  #endif // HAS_TEMP_HOTEND || HAS_HEATED_BED\n' if settle else ''
assert wh and wb and wbh and pre, 'settle wait functions not found'
mh = between(tc, '  void Temperature::manage_hotends(const millis_t &ms) {\n', '    HOTEND_LOOP() {\n')
track_h = mh[len('  void Temperature::manage_hotends(const millis_t &ms) {\n'):] if mh else ''
mb = between(tc, '  void Temperature::manage_heated_bed(const millis_t &ms) {\n', '    #if ENABLED(THERMAL_PROTECTION_BED)')
track_b = mb[len('  void Temperature::manage_heated_bed(const millis_t &ms) {\n'):] if mb else ''
hi = between(th, '  uint8_t soft_pwm_amount;\n', '} heater_info_t;')
assert hi is not None, 'HeaterInfo not found'
hi_range = between(hi, '  /**\n   * Remember when the heater came into range', '  bool is_below_target(') or ''
decls = between(th, '    #if HAS_TEMP_HOTEND || HAS_HEATED_BED\n\n      // The current time in whole seconds', '\n    #endif\n')
decls = decls + '\n    #endif\n' if decls else ''

(out/'heaterinfo.inc').write_text(resolve(hi_range) + '\n')
(out/'settle-decls.inc').write_text(resolve(decls) + '\n')
(out/'track-hotend.inc').write_text(resolve(track_h) + '\n')
(out/'track-bed.inc').write_text(resolve(track_b) + '\n')
(out/'settle.inc').write_text('\n'.join(resolve(x) for x in (wh, wb, wbh, settle or '', pre)) + '\n')

# Source contract: 2.1.3 byte for byte
UP = {
  'hi': 'c7e1bf13488ff834b39fd552b50ff074b7f9ca87b7f0a28e58bb4483a6a62b26', 'decls': '43fe85770ffdb084fa296bd04b2f997b5b6bf8af6f0c32538903715be2f448ab', 'track_h': 'a935364e3f58445ae8b161155933accd08dc6a34b0b06406e43a2a35d77fa151', 'track_b': '8ec4e15a622e0caff0e551d953e3da48b9b89b915446b4dc318e8f0073737724', 'wh': 'e9e9e55e42768037fbc5cd895beef432349c34d80b28d66e42d65c6fd76f8f06', 'wb': '3684773dae34a1c6c745272baf45b875a678481652050f9b13137b5aa14b620d',
  'wbh': '61fa5a486d371970566c6f9963f1a993d060ab639a12b5df61ed2b8bd96a5c07', 'settle': '8e893904ffcf87308f63e73313ed408753a692db3ef582cc1f45387c53efc1ff', 'early': '3af30801ed8bfb8c66ee2c978105c59984477e790df38729aeee35361aad2af5', 'cond': '56e46ef841f55fe93cae10f24c8480f943d861b6cd86eb119b3b41dd9884dbe6', 'sanity': '8a2ba1a7d20ef6dd2a808ddc9ab2295b08a03fb362c4e6fabb9bfe02df71e356',
}
wh_head = wh[:wh.find('      // If ')] if '      // If ' in wh else wh
early = between(pre, '    if (!early) {\n', '\n  }\n') or ''
cp = (mar/'src/inc/Conditionals-5-post.h').read_text()
cond = between(cp, '// Heaters count time in range from when they come this close to their targets\n', '#if TEMP_SENSOR(CHAMBER)') or ''
sc = (mar/'src/inc/SanityCheck.h').read_text()
sanity = between(sc, '/**\n * Settle bands must not be wider than the hysteresis that ends them\n */\n', '#endif\n') or ''
got = {'hi': hi_range, 'decls': decls, 'track_h': track_h, 'track_b': track_b, 'wh': wh_head, 'wb': wb,
       'wbh': wbh, 'settle': settle or '', 'early': early, 'cond': cond, 'sanity': sanity}
import os
if os.environ.get('HEATER_SETTLE_DUMP'):
    for k, v in got.items(): print(f'DUMP {k} {sha(v)}')
names = {
  'hi': 'temperature.h HeaterInfo range tracking (track_range, is_in_range, secs_in_range, settled)',
  'decls': 'temperature.h now_sec(), hotend_settled(), bed_settled(), heaters_settled() and wait_for_settle() declarations',
  'track_h': 'manage_hotends() notes when each hotend comes into range (track_range with TEMP_SETTLE_BAND)',
  'track_b': 'manage_heated_bed() notes when the bed comes into range (track_range with TEMP_BED_SETTLE_BAND)',
  'wh': 'wait_for_hotend() up to its DWIN end-of-wait block',
  'wb': 'wait_for_bed()',
  'wbh': 'wait_for_bed_heating()',
  'settle': 'settle_secs(), heaters_settled() and wait_for_settle()',
  'early': 'preheat_for_probing() wait block (heaters_settled / wait_for_settle with the heat soak)',
  'cond': 'Conditionals-5-post.h TEMP_SETTLE_BAND and TEMP_BED_SETTLE_BAND defaults',
  'sanity': 'SanityCheck.h settle band check',
}
for k, n in names.items():
    v = got[k]
    check(bool(v) and sha(v) == UP[k], n + ' matches Marlin 2.1.3 byte for byte',
          'not in this tree' if not v else f'sha256 {sha(v)[:16]}..., 2.1.3 {UP[k][:16]}...')
check('wait_for_heat_soak' not in tc and 'wait_for_heat_soak' not in th,
      'the separate wait_for_heat_soak() is gone, as in 2.1.3 (the heat soak is part of wait_for_settle())')

m109 = (mar/'src/gcode/temp/M104_M109.cpp').read_text()
m190 = (mar/'src/gcode/temp/M140_M190.cpp').read_text()
check('(void)thermalManager.wait_for_hotend(target_extruder, no_wait_for_cooling);' in m109, 'M109 waits with wait_for_hotend(target_extruder, no_wait_for_cooling)')
check('thermalManager.wait_for_bed(no_wait_for_cooling);' in m190, 'M190 waits with wait_for_bed(no_wait_for_cooling)')
g29 = (mar/'src/gcode/bedlevel/abl/G29.cpp').read_text()
check('if (!abl.dryrun) thermalManager.preheat_for_leveling();' in g29, 'G29 preheats with preheat_for_leveling() unless dry run')
mc = (mar/'src/MarlinCore.h').read_text()
check(all(s in mc for s in ('static bool is_heating() { return wait_for_heatup; }', 'static void heatup_start() { wait_for_heatup = true; }',
                            'static void heatup_done() { wait_for_heatup = false; }')),
      'MarlinCore.h is_heating(), heatup_start() and heatup_done() read and set wait_for_heatup as the driver models')
flat = re.sub(r'\s+', ' ', th)
# Each helper as the port writes it, or as 2.1.3 does (same comparison)
model = (('static bool isHeatingHotend(const uint8_t E_NAME) { return temp_hotend[HOTEND_INDEX].target > temp_hotend[HOTEND_INDEX].celsius; }',
          'static bool isHeatingHotend(const uint8_t E_NAME) { return degHotend(HOTEND_INDEX) < degTargetHotend(HOTEND_INDEX); }'),
         ('static bool isCoolingHotend(const uint8_t E_NAME) { return temp_hotend[HOTEND_INDEX].target < temp_hotend[HOTEND_INDEX].celsius; }',
          'static bool isCoolingHotend(const uint8_t E_NAME) { return degHotend(HOTEND_INDEX) > degTargetHotend(HOTEND_INDEX); }'),
         ('static bool isHeatingBed() { return temp_bed.target > temp_bed.celsius; }',),
         ('static bool isCoolingBed() { return temp_bed.target < temp_bed.celsius; }',),
         ('return TERN0(HAS_HOTEND, temp_hotend[HOTEND_INDEX].celsius);',),
         ('return TERN0(HAS_HOTEND, temp_hotend[HOTEND_INDEX].target);',))
miss = [m[0][:44] for m in model if not any(x in flat for x in m)]
check(not miss, 'temperature.h degHotend(), degTargetHotend() and the isHeating/isCooling helpers for hotend and bed match the driver model', '; '.join(miss))

cfg = (mar/'Configuration.h').read_text(); adv = (mar/'Configuration_adv.h').read_text()
def on(n, t): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
def val(n, t):
    m = re.search(r'^\s*#define ' + n + r'\s+(\d+)', t, re.M); return int(m.group(1)) if m else None
cn = ('shipped config: residency 10 s, window 1 C and hysteresis 3 C for nozzle and bed, leveling preheat 120/50 C (driver values)',
      'shipped config sets no TEMP_SETTLE_BAND or TEMP_BED_SETTLE_BAND, so both default to the hysteresis',
      'shipped config has PREHEAT_BEFORE_LEVELING on, LEVELING_HEAT_SOAK_TIME, WAIT_FOR_HOTEND and WAIT_FOR_BED_HEATER off')
if on('DWIN_CREALITY_LCD', cfg):
    want = (('TEMP_RESIDENCY_TIME', 10), ('TEMP_WINDOW', 1), ('TEMP_HYSTERESIS', 3), ('TEMP_BED_RESIDENCY_TIME', 10),
            ('TEMP_BED_WINDOW', 1), ('TEMP_BED_HYSTERESIS', 3), ('LEVELING_NOZZLE_TEMP', 120), ('LEVELING_BED_TEMP', 50))
    bad = [f'{n}={val(n, cfg)}' for n, v in want if val(n, cfg) != v]
    check(not bad, cn[0], ', '.join(bad))
    check(not any(on(n, t) for n in ('TEMP_SETTLE_BAND', 'TEMP_BED_SETTLE_BAND') for t in (cfg, adv)), cn[1])
    check(on('PREHEAT_BEFORE_LEVELING', cfg) and not any(on(n, t) for n in ('LEVELING_HEAT_SOAK_TIME', 'WAIT_FOR_HOTEND', 'WAIT_FOR_BED_HEATER') for t in (cfg, adv)), cn[2])
else:
    for n in cn: skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -I"$OUT" -o "$OUT/drv" "$ROOT/tests/heater-settle-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: heater_settle: host build of the tree's M109/M190 settle wait"; sed 's/^/  /' "$OUT/cc.log" | head -30; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
