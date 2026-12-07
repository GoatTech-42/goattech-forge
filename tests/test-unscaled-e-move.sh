#!/usr/bin/env bash
# Extruder-only moves (Marlin 2.1.3 parity, comparison item 3).
# 2.1.3's Motion::unscaled_e_move(length, fr_mm_s, noreset=false) queues an E-only
# move with Planner::buffer_e_move(), which starts from the planner's end position
# in machine space, so no other axis moves whatever leveling is active or the last
# move was. The port's version added the length to motion.position.e and called
# goto_current_position(), which re-plans every axis from motion.position. Reachable
# on the shipped config: ADVANCED_PAUSE_FEATURE is on and FILAMENT_RUNOUT_SCRIPT is
# "M600", so filament load, unload, purge and the park retract in pause.cpp use it.
#
# 1. Source contract against tests/fixtures/unscaled-e-move-2.1.3.json (exact 2.1.3
#    text): buffer_e_move() in planner.h and planner.cpp, unscaled_e_move() in
#    motion.h and motion.cpp, the MMU3 extruder_move() caller that passes noreset
#    (MMU_MODEL is off on the shipped config, so it is not built: source check only),
#    and the pause.cpp callers' arguments.
# 2. Host build of the tree's own goto_current_position(), unscaled_e_move() and,
#    when present, buffer_e_move(), against a stub planner (tests/unscaled-e-move-driver.cpp).
# 3. Host build of the same motion.cpp code against the tree's REAL planner.cpp with
#    harness/config (tests/unscaled-e-move-real.cpp). Skipped for a tree that does not
#    build with the port's host config (upstream 2.1.3 rejects it), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-unscaled-e-move.sh <patched-marlin-tree>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
failed=0
read -r -a CXXCMD <<<"${CXX:-c++}"

python3 - "$TREE/Marlin/src" "$OUT" <<'PY' || exit 1
from pathlib import Path
import sys
src, out = Path(sys.argv[1]), Path(sys.argv[2])

def body(text, head, what):
    # From head to its matching closing brace.
    assert text.count(head) == 1, f'{what} not found once in the tree'
    i = text.index(head); j = text.index('{', i); d = 0
    for k in range(j, len(text)):
        d += (text[k] == '{') - (text[k] == '}')
        if d == 0: return i, k + 1
    raise AssertionError(f'{what}: no closing brace')

m = (src/'module/motion.cpp').read_text()
g = 'void Motion::goto_current_position('
gi, _ = body(m, g, 'Motion::goto_current_position()')
ui, uk = body(m, 'void Motion::unscaled_e_move(', 'Motion::unscaled_e_move()')
assert gi < ui, 'goto_current_position() does not come before unscaled_e_move()'
end = m.index('#endif', uk) + len('#endif')
(out/'motion-e.inc').write_text(m[gi:end] + '\n')
noreset = 'const bool noreset' in m[ui:m.index('{', ui)]
p = (src/'module/planner.cpp').read_text()
pe = ''
if 'bool Planner::buffer_e_move(' in p:
    a, b = body(p, 'bool Planner::buffer_e_move(', 'Planner::buffer_e_move()')
    pe = p[a:b] + '\n'
(out/'planner-e.inc').write_text(pe)
(out/'tree-flags.h').write_text(f'#define FORGE_TREE_NORESET {int(noreset)}\n#define FORGE_TREE_BUFFER_E_MOVE {int(bool(pe))}\n')
print(f"tree: unscaled_e_move noreset parameter {'present' if noreset else 'absent'}, Planner::buffer_e_move {'present' if pe else 'absent'}")
PY

# 1. Source contract (exact 2.1.3 text).
python3 - "$TREE/Marlin/src" "$ROOT/tests/fixtures/unscaled-e-move-2.1.3.json" <<'PY' || failed=1
from pathlib import Path
import json, re, sys
src, fx = Path(sys.argv[1]), json.load(open(sys.argv[2]))
fails = 0
def chk(ok, what, detail=''):
    global fails
    print(f"{'PASS' if ok else 'FAIL'}: unscaled_e_move: source: {what}" + ('' if ok or not detail else f' ({detail})'))
    fails += not ok
def rd(p): return (src/p).read_text(encoding='utf-8')
chk(fx['planner_h_buffer_e_move'] in rd('module/planner.h'), 'planner.h declares buffer_e_move() as 2.1.3 does')
chk(fx['planner_cpp_buffer_e_move'] in rd('module/planner.cpp'), 'planner.cpp Planner::buffer_e_move() is the 2.1.3 code')
chk(fx['motion_h_unscaled_e_move'] in rd('module/motion.h'), 'motion.h declares unscaled_e_move(length, fr_mm_s, noreset=false)')
chk(fx['motion_cpp_unscaled_e_move'] in rd('module/motion.cpp'), 'motion.cpp Motion::unscaled_e_move() is the 2.1.3 code')
mmu = src/'feature/mmu3/mmu3_marlin1.cpp'
chk(mmu.exists() and fx['mmu3_extruder_move'] in mmu.read_text(encoding='utf-8'),
    'MMU3 extruder_move() passes noreset=true and uses buffer_e_move() as 2.1.3 does (MMU_MODEL off: not built)')
# pause.cpp callers: active (not commented) calls, whitespace folded.
pa = rd('feature/pause.cpp'); calls = []
for m in re.finditer(r'motion\.unscaled_e_move\(', pa):
    ls = pa.rfind('\n', 0, m.start()) + 1
    if pa[ls:m.start()].lstrip().startswith('//'): continue
    i = m.end(); d = 1
    while d: d += (pa[i] == '(') - (pa[i] == ')'); i += 1
    calls.append(' '.join(pa[m.start():i].split()))
def nargs(c):
    inner = c[c.index('(') + 1:-1]; d = 0; n = 1
    for ch in inner:
        d += (ch in '([') - (ch in ')]')
        n += (ch == ',' and d == 0)
    return n
chk(calls and all(nargs(c) == 2 for c in calls), 'pause.cpp passes no noreset argument, as 2.1.3 (all calls take length and feed rate)',
    ', '.join(c for c in calls if nargs(c) != 2))
# 2.1.3's purge_len call sits in a purge block the port replaced with its own (fixed 40 mm,
# comparison item 3); every other 2.1.3 call must be in the tree with the same arguments.
want = [c for c in fx['pause_cpp_calls'] if 'purge_len' not in c]
missing = [c for c in want if c not in calls]
chk(not missing, f'pause.cpp has the {len(want)} other 2.1.3 load, unload, park and resume calls with the same arguments', '; '.join(missing))
extra = sorted(set(c for c in calls if c not in fx['pause_cpp_calls']))
for c in extra: print(f'INFO: unscaled_e_move: source: pause.cpp call not in 2.1.3 (port purge block, comparison item 3): {c}')
sys.exit(1 if fails else 0)
PY

# 2. Tree's own code against the stub planner.
if "${CXXCMD[@]}" -std=c++17 -O1 -I"$OUT" -I"$TREE/Marlin/src" "$ROOT/tests/unscaled-e-move-driver.cpp" -o "$OUT/stub" 2>"$OUT/stub.log"; then
  "$OUT/stub" || failed=1
else
  sed 's/^/  build: /' "$OUT/stub.log"; echo "FAIL: unscaled_e_move: stub planner build"; failed=1
fi

# 3. Tree's own code against its real planner.cpp (host config).
if grep -q 'MINIMUM_PLANNER_SPEED is obsolete' "$TREE/Marlin/src/inc/Changes.h" 2>/dev/null; then
  echo "SKIP: unscaled_e_move: real: this tree rejects the port's host config (MINIMUM_PLANNER_SPEED is obsolete in its Changes.h), so its planner.cpp is not built here"
else
  W="$OUT/w"; mkdir -p "$W"
  cp -RL "$TREE/Marlin" "$W/Marlin"; rm -f "$W/Marlin/Config.h"
  for c in Configuration.h Configuration_adv.h; do rm -f "$W/Marlin/$c"; cp "$ROOT/harness/config/$c" "$W/Marlin/$c"; done
  python3 - "$ROOT/harness/real/stubs.cpp" "$OUT/stubs.cpp" <<'PY' || exit 1
import sys
t = open(sys.argv[1]).read(); old = 'void Marlin::idle(const bool) {}'
assert t.count(old) == 1, 'Marlin::idle stub not found in harness/real/stubs.cpp'
open(sys.argv[2], 'w').write(t.replace(old, 'void harness_idle_hook();\nvoid Marlin::idle(const bool) { harness_idle_hook(); }'))
PY
  FLAGS=(-std=gnu++17 -O1 -w -D__PLAT_LINUX__ -DHAL_PATH=src/HAL -I"$OUT" -I"$W" -I"$W/Marlin" -I"$W/Marlin/src" -I"$W/Marlin/src/HAL/LINUX/include" -I"$ROOT/harness/real")
  pids=()
  for s in "$W/Marlin/src/module/planner.cpp" "$W/Marlin/src/module/temperature.cpp" "$OUT/stubs.cpp" "$ROOT/tests/unscaled-e-move-real.cpp"; do
    ( "${CXXCMD[@]}" "${FLAGS[@]}" -c "$s" -o "$OUT/$(basename "$s" .cpp).o" ) >"$OUT/$(basename "$s" .cpp).log" 2>&1 & pids+=("$!")
  done
  rc=0; for p in "${pids[@]}"; do wait "$p" || rc=1; done
  if [ "$rc" = 0 ] && "${CXXCMD[@]}" "$OUT/unscaled-e-move-real.o" "$OUT/stubs.o" "$OUT/planner.o" "$OUT/temperature.o" -o "$OUT/real" -lm 2>"$OUT/link.log"; then
    "$OUT/real" || failed=1
  else
    cat "$OUT"/*.log | grep -m 20 -E 'error|undefined' | sed 's/^/  build: /'
    echo "FAIL: unscaled_e_move: real: tree planner.cpp + motion.cpp code build with harness/config"; failed=1
  fi
fi
exit $failed
