#!/usr/bin/env bash
# Homing current save/restore (Marlin 2.1.3 parity, comparison item 7).
# 1) Builds the tree's own set_homing_current()/restore_homing_current() on the
#    host with stub TMC drivers (Cartesian and CoreXY, single and dual X/Y/Z)
#    and checks every motor returns to its run current after homing.
# 2) When the tree has TemporaryHomingCurrent, builds it too and checks that
#    leaving its scope (including by an early return, and nested scopes)
#    restores every run current; a mutant with an empty destructor must fail.
# 3) Source contract: in homeaxis() and the other homing-current callers, no
#    return may leave a motor at homing current. A caller counts as scoped only
#    when it uses TemporaryHomingCurrent and the guard passes (2).
#    Homing current is off in the printer config.
# Host simulation, not hardware.
set -euo pipefail
TREE="${1:?usage: test-homing-current.sh <patched-marlin-tree>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
failed=0
python3 - "$TREE/Marlin/src" "$OUT" <<'PY' || failed=1
from pathlib import Path
import re, sys
src, out = Path(sys.argv[1]), Path(sys.argv[2])
motion = (src/'module/motion.cpp').read_text()
a = '#if HAS_HOMING_CURRENT\n'
start = motion.index(a)
b = '  } // restore_homing_current()\n'
assert motion.count(b) == 1, 'restore_homing_current not found once'
stop = motion.index(b) + len(b)
body = motion[start + len(a):stop]
body = re.sub(r'  #if ENABLED\(DEBUG_LEVELING_FEATURE\)\n    auto debug_current.*?\n  #else\n    #define debug_current\(\.\.\.\)\n  #endif\n', '', body, flags=re.S)
(out/'homing-current.inc').write_text(body)
tmc = (src/'feature/tmc_util.h').read_text()
a = '  struct homing_current_t {\n'
s = tmc.index(a); e = tmc.index('\n  };\n', s) + len('\n  };\n')
(out/'homing-struct.inc').write_text(tmc[s:e])
cls = ''
if 'class TemporaryHomingCurrent {' in tmc:
    s = tmc.index('  class TemporaryHomingCurrent {'); e = tmc.index('\n  };\n', s) + len('\n  };\n')
    cls = tmc[s:e]
(out/'homing-class.inc').write_text(cls)
(out/'guard.flag').write_text('1' if cls else '0')
if cls:
    # Mutant: the guard's destructor does nothing.
    dtor = re.search(r'~TemporaryHomingCurrent\(\) \{[^{}]*\}', cls)
    assert dtor, 'guard destructor not found'
    mut = out/'mutant'; mut.mkdir()
    (mut/'homing-class.inc').write_text(cls.replace(dtor.group(0), '~TemporaryHomingCurrent() {}'))
mh = (src/'module/motion.h').read_text()
decl = [l for l in mh.splitlines() if re.search(r'static void (set|restore)_homing_current\(', l)]
assert len(decl) == 2, 'motion.h homing current declarations not found'
(out/'motion-decl.inc').write_text('\n'.join(decl) + '\n')
(out/'api.flag').write_text('1' if 'homing_current_t &saved' in decl[0] else '0')

# Source contract
def func(text, head, tail):
    assert text.count(head) == 1, f'{head!r} not found once'
    i = text.index(head); return text[i:text.index(tail, i)]
fails = 0
def check(name, body):
    global fails
    scoped = 'TemporaryHomingCurrent' in body
    if scoped and not cls:
        print(f'FAIL: homing current contract: {name}: uses TemporaryHomingCurrent but tmc_util.h defines no such guard'); fails += 1; return
    if 'set_homing_current(' in body and not scoped:
        seg = body[body.index('set_homing_current('):]
        seg = seg[:seg.index('restore_homing_current(')] if 'restore_homing_current(' in seg else seg
        n = len(re.findall(r'\breturn\b', seg))
        if n:
            print(f'FAIL: homing current contract: {name}: {n} return(s) between set_homing_current and restore_homing_current leave homing current applied'); fails += 1; return
    print(f'PASS: homing current contract: {name}: every exit restores the run current' + (' (TemporaryHomingCurrent)' if scoped else ''))
check('homeaxis()', func(motion, 'void Motion::homeaxis(const AxisEnum axis) {', '} // homeaxis()'))
g28 = (src/'gcode/calibrate/G28.cpp').read_text()
check('G28 quick_home_xy()', func(g28, 'static void quick_home_xy() {', '\n  }\n'))
probe = (src/'module/probe.cpp').read_text()
i = probe.index('\nfloat Probe::probe_at_point('); k = probe.index('\n}\n', i)
check('Probe::probe_at_point()', probe[i:k])
for f, head in (('module/delta.cpp', 'void home_delta() {'), ('module/scara.cpp', '  void home_TPARA() {')):
  t = (src/f).read_text()
  if head in t: check(head.strip()[5:-2], func(t, head, '\n  }\n' if head.startswith(' ') else '\n}\n'))
sys.exit(1 if fails else 0)
PY
read -r -a CXXCMD <<<"${CXX:-c++}"
PER=$(cat "$OUT/api.flag")
GUARD=$(cat "$OUT/guard.flag")
for cfg in "cartesian:" "cartesian-dual:-DTEST_DUAL" "corexy:-DTEST_COREXY" "corexy-dual:-DTEST_COREXY -DTEST_DUAL"; do
  name=${cfg%%:*}; read -r -a flags <<<"${cfg#*:}"
  "${CXXCMD[@]}" -std=c++17 -O1 -DTEST_NAME="\"$name\"" -DPER_CALL_SAVED=$PER -DHAS_GUARD=$GUARD ${flags[@]+"${flags[@]}"} \
    -I"$OUT" -I"$TREE/Marlin/src" "$ROOT/tests/homing-current-driver.cpp" -o "$OUT/hc-$name"
  "$OUT/hc-$name" || failed=1
  if [ "$GUARD" = 1 ]; then
    # Same build with the guard's destructor emptied: it must fail.
    "${CXXCMD[@]}" -std=c++17 -O1 -DTEST_NAME="\"$name-mutant\"" -DPER_CALL_SAVED=$PER -DHAS_GUARD=1 ${flags[@]+"${flags[@]}"} \
      -I"$OUT/mutant" -I"$OUT" -I"$TREE/Marlin/src" "$ROOT/tests/homing-current-driver.cpp" -o "$OUT/hc-$name-mutant"
    if "$OUT/hc-$name-mutant" >/dev/null; then
      echo "FAIL: homing current: $name: empty-destructor guard mutant was not caught"; failed=1
    else
      echo "PASS: homing current: $name: empty-destructor guard mutant caught"
    fi
  fi
done
[ "$failed" = 0 ]
