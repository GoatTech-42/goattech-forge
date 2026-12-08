#!/usr/bin/env bash
# Temperature wait before filament moves in feature/pause.cpp (Marlin 2.1.3 parity,
# comparison item 18). 2.1.3's ensure_safe_temperature(false) waits only while the
# nozzle is still heating up to its target (Temperature::hotendReachedTarget(): target 0,
# or nozzle within TEMP_WINDOW below it or hotter). The port waited until the nozzle was
# within TEMP_WINDOW of the target either way, so a nozzle hotter than its target held
# the load, unload or resume until it had cooled. Reachable on the shipped config:
# ADVANCED_PAUSE_FEATURE and FILAMENT_LOAD_UNLOAD_GCODES are on, so M600, M701 and
# M702 (and M600 from the filament runout script) run this wait before moving filament.
#
# 1. Host build of the tree's own ensure_safe_temperature() (feature/pause.cpp) and, where
#    the tree has them, its own Temperature::hotendOnTarget() and hotendReachedTarget()
#    (module/temperature.h) against stubs (tests/pause-temp-wait-driver.cpp), with the
#    port's shipped flags: PREVENT_COLD_EXTRUSION on, CREALITY_RTS and SOVOL_SV06_RTS
#    off. Scripted nozzle temperatures: heat-ups, a nozzle at or above target, M108,
#    M302, a dry run, and the wait=true hand-off to wait_for_hotend().
# 2. Source contract (not built here): ensure_safe_temperature() and the two helpers
#    match 2.1.3 byte for byte, the callers in load_filament(), unload_filament() and
#    resume_print(), the thermal manager and heat-up flag text the driver models, and the
#    shipped config. Shipped-config checks are skipped for a tree whose config is not the
#    port's (upstream 2.1.3 ships with no DWIN screen and ADVANCED_PAUSE_FEATURE off),
#    and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-pause-temp-wait.sh <patched-marlin-tree>}"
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
    print(('PASS' if ok else 'FAIL') + f': pause_temp_wait: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: pause_temp_wait: {name}: {why}')

# Resolve Marlin's option helpers for the port's shipped flags.
ON = {'PREVENT_COLD_EXTRUSION', 'DWIN_CREALITY_LCD'}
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
    for name in ('TERN_', 'TERN0', 'TERN1', 'TERN', 'ENABLED', 'DISABLED', 'ANY'):
        while (m := re.search(r'\b' + name + r'\(', t)):
            parts, e = args(t, m.end())
            flag = parts[0].strip()
            if name == 'TERN_': rep = parts[1].strip() if flag in ON else ''
            elif name == 'TERN0': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '0'
            elif name == 'TERN1': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '1'
            elif name == 'TERN': rep = (parts[1] if flag in ON else parts[2]).strip()
            elif name == 'ENABLED': rep = '1' if flag in ON else '0'
            elif name == 'DISABLED': rep = '0' if flag in ON else '1'
            else: rep = '1' if any(x.strip() in ON for x in parts) else '0'
            t = t[:m.start()] + rep + t[e:]
    return t

p = (mar/'src/feature/pause.cpp').read_text()
head = 'static bool ensure_safe_temperature('
assert p.count(head) == 1, 'ensure_safe_temperature() not found once'
a = p.index(head)
b = p.index('\n}\n', a) + 3
est = p[a:b]
(out/'est.inc').write_text(resolve(est) + '\n')

th = (mar/'src/module/temperature.h').read_text()
helpers = ''
for fn in ('hotendOnTarget', 'hotendReachedTarget'):
    h = f'      static bool {fn}(const uint8_t E_NAME) {{\n'
    if th.count(h) == 1:
        i = th.index(h); helpers += th[i:th.index('\n      }\n', i) + 9]
(out/'helpers.inc').write_text(helpers + '\n')

# Source contract.
UP_EST = '209d512748dd37ac0619cd416596de6421837e51991d3d9ef6f65bb3c1d5857b'
UP_HELPERS = '154b7da405741cdc840e79203a63522b051998e720e179d766907b0ae0136205'
got = hashlib.sha256(est.encode()).hexdigest()
check(got == UP_EST, 'pause.cpp ensure_safe_temperature() matches Marlin 2.1.3 byte for byte',
      f'sha256 {got[:16]}..., 2.1.3 {UP_EST[:16]}...')
got = hashlib.sha256(helpers.encode()).hexdigest()
check(got == UP_HELPERS, 'temperature.h hotendOnTarget() and hotendReachedTarget() match Marlin 2.1.3 byte for byte',
      'not in this tree' if not helpers else f'sha256 {got[:16]}..., 2.1.3 {UP_HELPERS[:16]}...')
lf = p[p.index('bool load_filament('):]
uf = p[p.index('bool unload_filament('):]
rp = p[p.index('void resume_print('):]
check('if (!ensure_safe_temperature(false, mode)) {' in lf[:lf.index('\n}\n')]
      and 'if (!ensure_safe_temperature(false, mode)) {' in uf[:uf.index('\n}\n')],
      'load_filament() and unload_filament() wait with ensure_safe_temperature(false, mode) before moving filament')
rpb = rp[:rp.index('\n}\n')]
check('ensure_safe_temperature(DISABLED(BELTPRINTER));' in rpb, 'resume_print() checks the temperature with ensure_safe_temperature(DISABLED(BELTPRINTER)) before moving')
check('      ensure_safe_temperature(false);\n' in p[p.index('void wait_for_confirmation('):], 'wait_for_confirmation() reheats with ensure_safe_temperature(false) after a heater timeout')
mc = (mar/'src/MarlinCore.h').read_text()
check('static bool is_heating() { return wait_for_heatup; }' in mc and 'static void heatup_done() { wait_for_heatup = false; }' in mc,
      'MarlinCore.h is_heating() and heatup_done() read and clear wait_for_heatup as the driver models')
model = ('static bool tooCold(const celsius_t temp) { return !allow_cold_extrude && !allow_cold_extrude_override && temp < extrude_min_temp - (TEMP_WINDOW); }',
         'static bool targetTooColdToExtrude(const uint8_t E_NAME) { return tooCold(degTargetHotend(HOTEND_INDEX)); }',
         'return TERN0(HAS_HOTEND, static_cast<celsius_t>(temp_hotend[HOTEND_INDEX].celsius + 0.5f));',
         'return TERN0(HAS_HOTEND, temp_hotend[HOTEND_INDEX].celsius);',
         'return TERN0(HAS_HOTEND, temp_hotend[HOTEND_INDEX].target);')
flat = re.sub(r'[ \t]+', ' ', th)
miss = [m.split('(')[0][-30:] for m in model if m not in flat]
check(not miss, 'temperature.h tooCold(), targetTooColdToExtrude(), wholeDegHotend(), degHotend() and degTargetHotend() match the driver model', ', '.join(miss))

cfg = (mar/'Configuration.h').read_text(); adv = (mar/'Configuration_adv.h').read_text()
def on(n, t): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
def val(n, t):
    m = re.search(r'^\s*#define ' + n + r'\s+(\d+)', t, re.M); return int(m.group(1)) if m else None
names = ('shipped config has ADVANCED_PAUSE_FEATURE, FILAMENT_LOAD_UNLOAD_GCODES and PREVENT_COLD_EXTRUSION on',
         'shipped config keeps CREALITY_RTS, SOVOL_SV06_RTS and BELTPRINTER off',
         'shipped config values match the driver (TEMP_WINDOW 1, EXTRUDE_MINTEMP 170)')
if on('DWIN_CREALITY_LCD', cfg):
    check(on('ADVANCED_PAUSE_FEATURE', adv) and on('FILAMENT_LOAD_UNLOAD_GCODES', adv) and on('PREVENT_COLD_EXTRUSION', cfg), names[0])
    check(not any(on(n, t) for n in ('CREALITY_RTS', 'SOVOL_SV06_RTS', 'BELTPRINTER') for t in (cfg, adv)), names[1])
    bad = [f'{n}={val(n, cfg)}' for n, v in (('TEMP_WINDOW', 1), ('EXTRUDE_MINTEMP', 170)) if val(n, cfg) != v]
    check(not bad, names[2], ', '.join(bad))
else:
    for n in names: skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -I"$OUT" -o "$OUT/drv" "$ROOT/tests/pause-temp-wait-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: pause_temp_wait: host build of the tree's ensure_safe_temperature()"; sed 's/^/  /' "$OUT/cc.log" | head -20; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
