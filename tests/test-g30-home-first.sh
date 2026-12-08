#!/usr/bin/env bash
# G30 requires homing first (Marlin 2.1.3 parity, comparison item 16).
# 2.1.3's G30 starts with "if (motion.homing_needed_error()) return;" when
# VERBOSE_SINGLE_PROBE is off. The port's G30 had no check, so a G30 sent before G28
# moved to the probe point and probed from an untrusted position. Reachable on the
# shipped config: BLTOUCH is on (HAS_BED_PROBE), the screen is DWIN_CREALITY_LCD, so
# VERBOSE_SINGLE_PROBE (JyersUI or EXTENSIBLE_UI only) is not defined, and
# NO_MOTION_BEFORE_HOMING is off, so nothing else stops the move.
#
# 1. Host build of the tree's own G30() (from the VERBOSE_SINGLE_PROBE block to the
#    end of the function in gcode/probe/G30.cpp) and the tree's own
#    Motion::axes_should_home() and Motion::homing_needed_error() (module/motion.cpp)
#    against stubs (tests/g30-home-first-driver.cpp), with the port's shipped flags:
#    HAS_LEVELING and FT_MOTION on, HAS_PTC and HOME_AFTER_DEACTIVATE off. Every probe,
#    move, leveling change and message is recorded, for no, partial and full homing.
# 2. Source contract (not built here): gcode.cpp dispatches G30, G30.cpp matches the
#    2.1.3 file byte for byte, and the shipped config facts above. Shipped-config checks
#    are skipped for a tree whose config is not the port's (upstream 2.1.3 ships with
#    no probe and no DWIN screen), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-g30-home-first.sh <patched-marlin-tree>}"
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
    print(('PASS' if ok else 'FAIL') + f': g30_home_first: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: g30_home_first: {name}: {why}')

# Resolve Marlin's option helpers for the port's shipped flags.
ON = {'HAS_LEVELING', 'FT_MOTION'}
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
    for name in ('TERN_', 'TERN0', 'TERN', 'ENABLED', 'DISABLED', 'ANY'):
        while (m := re.search(r'\b' + name + r'\(', t)):
            parts, e = args(t, m.end())
            flag = parts[0].strip()
            if name == 'TERN_': rep = parts[1].strip() if flag in ON else ''
            elif name == 'TERN0': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '0'
            elif name == 'TERN': rep = (parts[1] if flag in ON else parts[2]).strip()
            elif name == 'ENABLED': rep = '1' if flag in ON else '0'
            elif name == 'DISABLED': rep = '0' if flag in ON else '1'
            else: rep = '1' if any(x.strip() in ON for x in parts) else '0'
            t = t[:m.start()] + rep + t[e:]
    return t

g = (mar/'src/gcode/probe/G30.cpp').read_text()
head = 'void GcodeSuite::G30() {'
assert g.count(head) == 1, 'G30() not found once'
a = g.index('#if ANY(DWIN_CREALITY_LCD_JYERSUI, EXTENSIBLE_UI)')
b = g.index('\n}\n', g.index(head)) + 3
(out/'g30.inc').write_text(resolve(g[a:b]).replace(head, 'static void G30_tree() {') + '\n')

mc = (mar/'src/module/motion.cpp').read_text()
a = mc.index('main_axes_bits_t Motion::axes_should_home(')
hn = mc.index('bool Motion::homing_needed_error(', a)
b = mc.index('\n  }\n', mc.index('return true;', hn)) + 5
(out/'motion.inc').write_text(resolve(mc[a:b]) + '\n')

# Source contract.
gc = (mar/'src/gcode/gcode.cpp').read_text()
check(bool(re.search(r'case 30:\s*G30\(\);\s*break;', gc)), 'gcode.cpp dispatches G30')
UP = 'bd3346c282613da197280abcdc30fb4e2eaf550129bad7e6ae493d35d9e813d9'
got = hashlib.sha256((mar/'src/gcode/probe/G30.cpp').read_bytes()).hexdigest()
check(got == UP, 'G30.cpp matches Marlin 2.1.3 byte for byte', f'sha256 {got[:16]}..., 2.1.3 {UP[:16]}...')
cfg = (mar/'Configuration.h').read_text()
def on(n, t=cfg): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
if on('DWIN_CREALITY_LCD'):
    check(on('BLTOUCH'), 'shipped config has a bed probe (BLTOUCH)')
    check(not on('DWIN_CREALITY_LCD_JYERSUI') and not on('EXTENSIBLE_UI'),
          'shipped screen is DWIN_CREALITY_LCD without JyersUI or EXTENSIBLE_UI, so VERBOSE_SINGLE_PROBE is off')
    check(not on('NO_MOTION_BEFORE_HOMING') and not on('HOME_AFTER_DEACTIVATE'),
          'shipped config keeps NO_MOTION_BEFORE_HOMING and HOME_AFTER_DEACTIVATE off')
else:
    for n in ('shipped config has a bed probe (BLTOUCH)',
              'shipped screen is DWIN_CREALITY_LCD without JyersUI or EXTENSIBLE_UI, so VERBOSE_SINGLE_PROBE is off',
              'shipped config keeps NO_MOTION_BEFORE_HOMING and HOME_AFTER_DEACTIVATE off'):
        skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -I"$OUT" -o "$OUT/drv" "$ROOT/tests/g30-home-first-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: g30_home_first: host build of the tree's G30 and homing check"; sed 's/^/  /' "$OUT/cc.log" | head -20; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
