#!/usr/bin/env bash
# Fan kickstart resync (Marlin 2.1.3 parity). Compiles the tree's own Fan class
# and planner fan code with FAN_KICKSTART_TIME enabled on the host only;
# the printer config keeps it disabled. Host simulation, not hardware.
set -euo pipefail
TREE="${1:?usage: test-fan-kickstart.sh <patched-marlin-tree>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
python3 - "$TREE/Marlin/src/module" "$OUT" <<'PY'
from pathlib import Path
import sys
src, out = Path(sys.argv[1]), Path(sys.argv[2])
fans = (src/'fans.h').read_text()
a = '  class Fan {\n'
assert fans.count(a) == 1, 'Fan class not found once'
start = fans.index(a); stop = fans.index('\n  };\n', start) + len('\n  };\n')
(out/'fan-class.inc').write_text(fans[start:stop])
planner = (src/'planner.cpp').read_text()
a = '      FANS_LOOP(i) {\n        Fan &fan = fans[i];\n        const uint8_t spd = fan.scaled_speed(block->fan_speed[i]);\n'
assert planner.count(a) == 1, 'planner tail fan loop not found once'
start = planner.index(a); stop = planner.index('\n      }\n', start) + len('\n      }\n')
(out/'planner-tail.inc').write_text(planner[start:stop])
a = '      FANS_LOOP(i) {\n        Fan &fan = fans[i];\n        const uint8_t spd = fan.scaled_speed();\n'
assert planner.count(a) == 1, 'planner idle fan loop not found once'
start = planner.index(a); stop = planner.index('\n      }\n', start) + len('\n      }\n')
(out/'planner-idle.inc').write_text(planner[start:stop])
a, b = '  // Update Fan speeds\n', '  // Update hotend temperature'
assert planner.count(a) == 1 and planner.count(b) == 1, 'planner fan sync not found once'
start = planner.index(a); stop = planner.index(b, start)
(out/'planner-sync.inc').write_text(planner[start:stop])
PY
read -r -a CXXCMD <<<"${CXX:-c++}"
failed=0
for variant in fixed linear; do
  extra=(); [ "$variant" = linear ] && extra=(-DFAN_KICKSTART_LINEAR)
  "${CXXCMD[@]}" -std=c++17 -O1 "${extra[@]}" -I"$OUT" -I"$TREE/Marlin/src" \
    "$ROOT/tests/fan-kickstart-driver.cpp" -o "$OUT/probe-$variant"
  "$OUT/probe-$variant" || failed=1
done
[ "$failed" = 0 ]
