#!/usr/bin/env bash
# G-code number parsing (Marlin 2.1.3 parity, comparison item 2).
# Builds the tree's own GCodeParser value_float()/value_long()/value_ulong()
# (and dec_to_long/ulong/float when present) on the host and checks them
# against 2.1.3: plain numbers, no exponent or hex, nan/inf read as 0, only
# spaces skipped, integers saturate. Every numeric G-code parameter on the
# shipped config goes through these readers. Also checks that queue.cpp reads
# the serial line number, checksum and stopped G number with dec_to_long(), as
# 2.1.3 does, and no longer with strtol(). Host simulation, not hardware.
set -euo pipefail
TREE="${1:?usage: test-parser-numbers.sh <patched-marlin-tree>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
failed=0
if python3 - "$TREE/Marlin/src" "$OUT" <<'PY'
from pathlib import Path
import sys
src, out = Path(sys.argv[1]), Path(sys.argv[2])
h = (src/'gcode/parser.h').read_text()
a, z = '  // The value as a string\n', '  static bool value_bool() {'
assert h.count(a) == 1 and h.count(z) == 1, 'parser.h value readers not found'
i = h.index(a); k = h.index('\n', h.index(z)) + 1
(out/'parser-values.inc').write_text(h[i:k])
c = (src/'gcode/parser.cpp').read_text()
dec = ''
a = '// Skip spaces and read the sign.'
if a in c:
    i = c.index(a); k = c.index('/**', i); dec = c[i:k]
(out/'parser-dec.inc').write_text(dec)
(out/'dec.flag').write_text('1' if dec else '0')
q = (src/'gcode/queue.cpp').read_text()
import re
calls = re.findall(r'\b(strto(?:l|ul|f)|ato[if]|parser\.dec_to_long)\(\s*(npos \+ 1|apos \+ 1|gpos \+ 1)', q)
fails = 0
for arg, what in (('npos + 1', 'serial line number'), ('apos + 1', 'checksum'), ('gpos + 1', 'stopped G command number')):
    used = [f for f, a2 in calls if a2 == arg]
    if used == ['parser.dec_to_long']:
        print(f'PASS: parser: queue.cpp reads the {what} with parser.dec_to_long()')
    else:
        print(f'FAIL: parser: queue.cpp reads the {what} with {used or "nothing found"}, want parser.dec_to_long()'); fails += 1
left = re.findall(r'\bstrto(?:l|ul|f)\(', q)
if left: print(f'FAIL: parser: queue.cpp still calls strtol/strtoul/strtof {len(left)} time(s)'); fails += 1
else: print('PASS: parser: queue.cpp has no strtol/strtoul/strtof calls')
sys.exit(1 if fails else 0)
PY
then :; else failed=1; fi
read -r -a CXXCMD <<<"${CXX:-c++}"
"${CXXCMD[@]}" -std=c++17 -O1 -DHAS_DEC="$(cat "$OUT/dec.flag")" -I"$OUT" "$ROOT/tests/parser-numbers-driver.cpp" -o "$OUT/parser-numbers"
"$OUT/parser-numbers" || failed=1
exit $failed
