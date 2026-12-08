#!/usr/bin/env bash
# Heating watchdog to thermal runaway hand-off (Marlin 2.1.3 parity, comparison item 17).
# 2.1.3 keeps the heating watchdog (WATCH_TEMP_*) running until the heater is within the
# thermal protection hysteresis of its target, and arms thermal runaway protection at that
# same point. The port stopped the watchdog about 6 C short of the target (TEMP_HYSTERESIS
# + 1 + WATCH_TEMP_INCREASE) and armed runaway protection only once the target itself was
# reached, so a heater that got close but never reached its target had neither check.
# Reachable on the shipped config: THERMAL_PROTECTION_HOTENDS and THERMAL_PROTECTION_BED are
# on with WATCH_TEMP_PERIOD and WATCH_BED_TEMP_PERIOD set, so both checks run for the hotend
# and the bed on every heat-up.
#
# 1. Host build of the tree's own HeaterWatch with its hotend and bed typedefs
#    (module/temperature.h) and the tree's own Temperature::tr_state_machine_t::run()
#    (module/temperature.cpp) against stubs (tests/thermal-handoff-driver.cpp), with the
#    port's shipped values. Scripted temperature profiles: normal heat-ups, a stall far
#    from the target, a heater that holds just inside or just outside the band, and one
#    that gets close and then falls away.
# 2. Source contract (not built here): the HeaterWatch block and the TRFirstHeating case
#    match 2.1.3 byte for byte, manage_heater() passes the THERMAL_PROTECTION_* hysteresis to
#    run() and restarts the watch after each passed check, and the shipped config values the
#    driver uses. Shipped-config checks are skipped for a tree whose config is not the port's
#    (upstream 2.1.3 ships with no DWIN screen and other values), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-thermal-handoff.sh <patched-marlin-tree>}"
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
    print(('PASS' if ok else 'FAIL') + f': thermal_handoff: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: thermal_handoff: {name}: {why}')

# Resolve Marlin's option helpers for the port's shipped flags.
ON = {'DWIN_CREALITY_LCD'}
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

th = (mar/'src/module/temperature.h').read_text()
a = th.index('// Heater watch handling')
b = th.index('#endif\n', th.index('cooler_watch_t', a)) + 7
block = th[a:b]
(out/'watch.inc').write_text(resolve(block) + '\n')

tc = (mar/'src/module/temperature.cpp').read_text()
head = 'void Temperature::tr_state_machine_t::run('
assert tc.count(head) == 1, 'tr_state_machine_t::run() not found once'
a = tc.index(head)
b = tc.index('\n  }\n', a) + 4
(out/'run.inc').write_text(resolve(tc[a:b]) + '\n')

# Source contract.
UP_BLOCK = 'c509fe0b52c06036e8cc9ce94982d18ee938166c74db1eb8d6282ba25bc1bb5a'
got = hashlib.sha256(block.encode()).hexdigest()
check(got == UP_BLOCK, 'temperature.h HeaterWatch and its typedefs match Marlin 2.1.3 byte for byte',
      f'sha256 {got[:16]}..., 2.1.3 {UP_BLOCK[:16]}...')
first = ('      // When first heating, wait until within hysteresis of the target then go to Stable state.\n'
         '      // The heating watchdog (WATCH_*) covers the heat-up until the same point.\n'
         '      case TRFirstHeating:\n'
         '        if (current < running_temp - hysteresis_degc) break;\n'
         '        state = TRStable;\n')
check(first in tc[a:b], 'run() TRFirstHeating case matches Marlin 2.1.3 (arms within hysteresis of the target)')
check('tr_state_machine[e].run(temp_hotend[e].celsius, temp_hotend[e].target, static_cast<heater_id_t>(e), THERMAL_PROTECTION_PERIOD, THERMAL_PROTECTION_HYSTERESIS);' in tc
      and 'tr_state_machine[RUNAWAY_IND_BED].run(temp_bed.celsius, temp_bed.target, H_BED, THERMAL_PROTECTION_BED_PERIOD, THERMAL_PROTECTION_BED_HYSTERESIS);' in tc,
      'manage_heater() passes THERMAL_PROTECTION_HYSTERESIS and THERMAL_PROTECTION_BED_HYSTERESIS to run()')
check(bool(re.search(r'if \(watch_hotend\[e\]\.check\(temp\)\)[^\n]*\n\s*start_watching_hotend\(e\);', tc))
      and bool(re.search(r'if \(watch_bed\.check\(deg\)\)[^\n]*\n\s*start_watching_bed\(\);', tc)),
      'manage_heater() restarts the hotend and bed watch after each passed check')
check('watch_hotend[HOTEND_INDEX].restart(degHotend(HOTEND_INDEX), degTargetHotend(HOTEND_INDEX));' in th
      and 'watch_bed.restart(degBed(), degTargetBed())' in th,
      'start_watching_hotend() and start_watching_bed() restart from the current temperature and target')

cfg = (mar/'Configuration.h').read_text(); adv = (mar/'Configuration_adv.h').read_text()
def on(n, t): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
def val(n, t):
    m = re.search(r'^\s*#define ' + n + r'\s+(\d+)', t, re.M); return int(m.group(1)) if m else None
names = ('shipped config has THERMAL_PROTECTION_HOTENDS and THERMAL_PROTECTION_BED on',
         'shipped config values match the driver (watch 40 s / 2 C, runaway 40 s / 4 C, TEMP_HYSTERESIS 3; bed watch 180 s / 2 C, runaway 180 s / 2 C, TEMP_BED_HYSTERESIS 3)',
         'shipped config keeps THERMAL_PROTECTION_VARIANCE_MONITOR and ADAPTIVE_FAN_SLOWING off')
if on('DWIN_CREALITY_LCD', cfg):
    check(on('THERMAL_PROTECTION_HOTENDS', cfg) and on('THERMAL_PROTECTION_BED', cfg), names[0])
    want = {('WATCH_TEMP_PERIOD', adv): 40, ('WATCH_TEMP_INCREASE', adv): 2, ('THERMAL_PROTECTION_PERIOD', adv): 40,
            ('THERMAL_PROTECTION_HYSTERESIS', adv): 4, ('TEMP_HYSTERESIS', cfg): 3,
            ('WATCH_BED_TEMP_PERIOD', adv): 180, ('WATCH_BED_TEMP_INCREASE', adv): 2,
            ('THERMAL_PROTECTION_BED_PERIOD', adv): 180, ('THERMAL_PROTECTION_BED_HYSTERESIS', adv): 2,
            ('TEMP_BED_HYSTERESIS', cfg): 3}
    bad = [f'{n}={val(n, t)}' for (n, t), v in want.items() if val(n, t) != v]
    check(not bad, names[1], ', '.join(bad))
    check(not on('THERMAL_PROTECTION_VARIANCE_MONITOR', adv) and not on('ADAPTIVE_FAN_SLOWING', adv), names[2])
else:
    for n in names: skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -I"$OUT" -o "$OUT/drv" "$ROOT/tests/thermal-handoff-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: thermal_handoff: host build of the tree's HeaterWatch and runaway state machine"; sed 's/^/  /' "$OUT/cc.log" | head -20; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
