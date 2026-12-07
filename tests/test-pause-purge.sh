#!/usr/bin/env bash
# Post-load purge in load_filament() (Marlin 2.1.3 parity, comparison item 15).
# 2.1.3 purges purge_length (its first pass: purge_len == purge_length) after loading.
# The port extruded a fixed 40 mm whatever length the caller asked for. Reachable on
# the shipped config: ADVANCED_PAUSE_FEATURE is on, FILAMENT_RUNOUT_SCRIPT is "M600",
# and M600 resumes with ADVANCED_PAUSE_PURGE_LENGTH (50 mm), so a runout purged 40 mm.
#
# 1. Host build of the tree's own purge section of load_filament() (the text from
#    "#if ENABLED(ADVANCED_PAUSE_CONTINUOUS_PURGE)" to "TERN_(MPCTEMP") against stubs
#    (tests/pause-purge-driver.cpp), with the port's shipped flags: continuous purge off,
#    HOST_PROMPT_SUPPORT on, M600_PURGE_MORE_RESUMABLE 1 (EMERGENCY_PARSER + host
#    prompts), DWIN_CREALITY_LCD (no MarlinUI menu). The stub idle loop answers a
#    Purge More / Resume prompt with Resume, as a host M876 S1 would. The extruded
#    length and feedrate of every purge move are recorded.
# 2. Source contract (not built here): M600 passes ADVANCED_PAUSE_PURGE_LENGTH to
#    resume_print(), resume_print() forwards purge_length to load_filament(), and no
#    purge move in load_filament() uses a numeric literal length. Shipped-config checks
#    are skipped for a tree whose config is not the port's (upstream 2.1.3 ships with
#    ADVANCED_PAUSE_FEATURE off), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-pause-purge.sh <patched-marlin-tree>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
read -r -a CXXCMD <<<"${CXX:-c++}"

python3 - "$TREE/Marlin" "$OUT" <<'PY'
from pathlib import Path
import re, sys
mar, out = Path(sys.argv[1]), Path(sys.argv[2])
fails = 0
def check(ok, name, detail=''):
    global fails
    print(('PASS' if ok else 'FAIL') + f': pause_purge: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: pause_purge: {name}: {why}')

p = (mar/'src/feature/pause.cpp').read_text()
head = 'bool load_filament('
assert p.count(head) == 1, 'load_filament() not found once'
lf = p.index(head)
a = p.index('#if ENABLED(ADVANCED_PAUSE_CONTINUOUS_PURGE)', lf)
b = p.index('TERN_(MPCTEMP', a)
sec = p[a:b]

# Resolve Marlin's option helpers for the port's shipped flags.
ON = {'HOST_PROMPT_SUPPORT', 'M600_PURGE_MORE_RESUMABLE', 'HAS_FILAMENT_SENSOR'}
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
    for name in ('TERN_', 'TERN0', 'ENABLED', 'ANY'):
        while (m := re.search(r'\b' + name + r'\(', t)):
            parts, e = args(t, m.end())
            flag = parts[0].strip()
            if name == 'TERN_': rep = parts[1].strip() if flag in ON else ''
            elif name == 'TERN0': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '0'
            elif name == 'ENABLED': rep = '1' if flag in ON else '0'
            else: rep = '1' if any(x.strip() in ON for x in parts) else '0'
            t = t[:m.start()] + rep + t[e:]
    return t
(out/'purge.inc').write_text(resolve(sec) + '\n')
adv = (mar/'Configuration_adv.h').read_text()
L = re.search(r'#define ADVANCED_PAUSE_PURGE_LENGTH\s+(\S+)', adv).group(1)
F = re.search(r'#define ADVANCED_PAUSE_PURGE_FEEDRATE\s+(\S+)', adv).group(1)
(out/'cfg.h').write_text(f'#define ADVANCED_PAUSE_PURGE_LENGTH {L}\n#define ADVANCED_PAUSE_PURGE_FEEDRATE {F}\n')

# Source contract.
m6 = (mar/'src/gcode/feature/pause/M600.cpp').read_text()
r = re.search(r'resume_print\(\s*FILAMENT_CHANGE_SLOW_LOAD_LENGTH,[^;]*?\),\s*ADVANCED_PAUSE_PURGE_LENGTH,', m6, re.S)
check(bool(r), 'M600 resumes with purge length ADVANCED_PAUSE_PURGE_LENGTH')
rp = p[p.index('void resume_print('):]
check('load_filament(slow_load_length, fast_load_length, purge_length,' in rp[:rp.index('\n}\n')],
      'resume_print() forwards purge_length to load_filament()')
lit = re.findall(r'^\s*motion\.unscaled_e_move\(\s*[0-9][^,]*,\s*ADVANCED_PAUSE_PURGE_FEEDRATE', sec[sec.index('#else'):], re.M)
check(not lit, 'no post-load purge move uses a literal length (continuous purge steps 1 mm by design)', f'{len(lit)} literal purge move(s): {lit[0].strip() if lit else ""}')
cfg = (mar/'Configuration.h').read_text()
if re.search(r'^#define ADVANCED_PAUSE_FEATURE', adv, re.M):
    check(L == '50', 'shipped ADVANCED_PAUSE_PURGE_LENGTH is 50 mm', L)
    check(bool(re.search(r'^\s*//#define ADVANCED_PAUSE_CONTINUOUS_PURGE', adv, re.M)), 'shipped config keeps continuous purge off')
    check(bool(re.search(r'^#define FILAMENT_RUNOUT_SENSOR', cfg, re.M)) and '#define FILAMENT_RUNOUT_SCRIPT "M600"' in cfg,
          'shipped runout sensor runs M600')
else:
    for n in ('shipped ADVANCED_PAUSE_PURGE_LENGTH is 50 mm', 'shipped config keeps continuous purge off', 'shipped runout sensor runs M600'):
        skip(n, "this tree's config is not the port's (ADVANCED_PAUSE_FEATURE off)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -I"$OUT" -o "$OUT/drv" "$ROOT/tests/pause-purge-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: pause_purge: host build of the tree's purge section"; sed 's/^/  /' "$OUT/cc.log" | head -20; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
