#!/usr/bin/env bash
# Fan output timing on the shipped config (comparison item 8). Builds the
# tree's own Fan class and planner fan code against a host block queue and
# checks the PWM trace tick by tick. With a second argument (a Marlin 2.1.3
# tree), also traces upstream's sync<use_tail_speed> path for comparison.
# Host simulation, not hardware.
set -euo pipefail
TREE="${1:?usage: test-fan-tail-trace.sh <patched-marlin-tree> [marlin-2.1.3-tree]}"
UP="${2:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
extract() {
python3 - "$1/Marlin/src/module" "$2" <<'PY'
from pathlib import Path
import sys
src, out = Path(sys.argv[1]), Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
def cut(text, a, b, inclusive=True):
    assert text.count(a) == 1, 'not found once: ' + a
    start = text.index(a); stop = text.index(b, start) + (len(b) if inclusive else 0)
    return text[start:stop]
fans = (src/'fans.h').read_text()
(out/'fan-class.inc').write_text(cut(fans, '  class Fan {\n', '\n  };\n'))
p = (src/'planner.cpp').read_text()
(out/'planner-tail.inc').write_text(cut(p, '      FANS_LOOP(i) {\n        Fan &fan = fans[i];\n        const uint8_t spd = fan.scaled_speed(block->fan_speed[i]);\n', '\n      }\n'))
(out/'planner-idle.inc').write_text(cut(p, '      FANS_LOOP(i) {\n        Fan &fan = fans[i];\n        const uint8_t spd = fan.scaled_speed();\n', '\n      }\n'))
(out/'planner-sync.inc').write_text(cut(p, '  // Update Fan speeds\n', '  // Update hotend temperature', False))
PY
}
read -r -a CXXCMD <<<"${CXX:-c++}"
trace() {  # tree outdir variant
  extract "$1" "$2"
  extra=(); [ "$3" = kick ] && extra=(-DKICK)
  "${CXXCMD[@]}" -std=c++17 -O1 "${extra[@]}" -I"$2" -I"$TREE/Marlin/src" "$ROOT/tests/fan-tail-trace-driver.cpp" -o "$2/probe-$3"
  "$2/probe-$3"
}
fails=0
chk() { if [ "$2" = "$3" ]; then echo "PASS: fan trace: $1"; else echo "FAIL: fan trace: $1"; echo "  got:"; sed 's/^/    /' <<<"$2"; echo "  want:"; sed 's/^/    /' <<<"$3"; fails=$((fails+1)); fi; }

# Port path on the shipped config: the planner syncs when the executing block's
# fan speed changes, but Fan::sync() writes the latest M106 value (speed). B is
# planned with S255, yet the fan goes straight to S128 when B starts.
PORT_SHIPPED='t=0 block=A block_fan=0 speed=0 tail_speed=0 pwm=0
t=200 block=B block_fan=255 speed=128 tail_speed=255 pwm=152'
chk "port, shipped config: B runs at S128 (pwm 152), S255 is never output" "$(trace "$TREE" "$OUT/port" shipped)" "$PORT_SHIPPED"
PORT_KICK='t=0 block=A block_fan=0 speed=0 tail_speed=0 pwm=0
t=200 block=B block_fan=255 speed=128 tail_speed=255 pwm=180
t=300 block=B block_fan=255 speed=128 tail_speed=255 pwm=152'
chk "port, kickstart on: kick 200-299 ms, then S128" "$(trace "$TREE" "$OUT/port" kick)" "$PORT_KICK"

if [ -n "$UP" ]; then
  UP_SHIPPED='t=0 block=A block_fan=0 speed=0 tail_speed=0 pwm=0
t=200 block=B block_fan=255 speed=128 tail_speed=255 pwm=255
t=400 block=C block_fan=128 speed=128 tail_speed=128 pwm=152'
  chk "upstream 2.1.3, shipped config: B at S255, C at S128" "$(trace "$UP" "$OUT/up" shipped)" "$UP_SHIPPED"
  UP_KICK='t=0 block=A block_fan=0 speed=0 tail_speed=0 pwm=0
t=200 block=B block_fan=255 speed=128 tail_speed=255 pwm=180
t=300 block=B block_fan=255 speed=128 tail_speed=255 pwm=255
t=400 block=C block_fan=128 speed=128 tail_speed=128 pwm=152'
  chk "upstream 2.1.3, kickstart on: kick 200-299 ms, S255, then S128 at C" "$(trace "$UP" "$OUT/up" kick)" "$UP_KICK"
fi
echo "fan trace: $fails failed"
[ "$fails" = 0 ]
