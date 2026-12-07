#!/usr/bin/env bash
# G-code queue fetch and enqueue (Marlin 2.1.3 parity, comparison items 12-14).
# Builds the tree's own queue.cpp functions on the host with stubs and checks
# them against 2.1.3:
#   - enqueue_now_P() splits a multi-line string into one command per line
#     (2.1.3 resets the scan index for each line);
#   - the serial reader's early M410 check calls planner.quick_stop() only,
#     not motion.quickstop_stepper() (no planner.synchronize() there);
#   - enqueue_one_now(const char *) gives up after the 500-idle bound with
#     "_full" (upstream 2.1.3 behavior, kept as is: documented deviation);
#   - get_sdcard_commands() returns before its card-removed abort when the SD
#     card is not inserted (upstream 2.1.3 behavior, kept as is: documented
#     deviation). HAS_SD_DETECT is set as the shipped config reads it.
# The functions are cut from the tree's queue.cpp (and Motion::quickstop_stepper
# from motion.cpp) and compiled against stubs; nothing else of Marlin is built.
# The CREALITY_RTS lines and the SD globals are compiled out or unused on the
# shipped config, so they get a source-contract check only.
# Host simulation, not hardware.
set -euo pipefail
TREE="${1:?usage: test-queue-fetch.sh <patched-marlin-tree>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
failed=0
python3 - "$TREE/Marlin/src" "$OUT" <<'PY'
from pathlib import Path
import sys
src, out = Path(sys.argv[1]), Path(sys.argv[2])
q = (src/'gcode/queue.cpp').read_text()

def body(text, head, what):
    # From head to its matching closing brace.
    assert text.count(head) == 1, f'{what} not found once in the tree'
    i = text.index(head); j = text.index('{', i); d = 0
    for k in range(j, len(text)):
        d += (text[k] == '{') - (text[k] == '}')
        if d == 0: return text[i:k + 1] + '\n'
    raise AssertionError(f'{what}: no closing brace')

(out/'enqueue-one-now.inc').write_text(body(q, 'void GCodeQueue::enqueue_one_now(const char * const cmd) {', 'enqueue_one_now(const char *)'))
(out/'enqueue-now-p.inc').write_text(body(q, 'void GCodeQueue::enqueue_now_P(PGM_P const pgcode) {', 'enqueue_now_P()'))
crit = body(q, "if (command[0] == 'M') switch (command[3]) {", 'critical command switch')
(out/'critical.inc').write_text(crit)
a = 'inline void GCodeQueue::get_sdcard_commands() {'
z = '#ifndef SD_MAX_READ_ERRORS'
assert q.count(a) == 1 and q.count(z) == 1, 'get_sdcard_commands() head not found'
(out/'sd-head.inc').write_text(q[q.index(a) + len(a):q.index(z)])
m = (src/'module/motion.cpp').read_text()
(out/'quickstop.inc').write_text(body(m, 'void Motion::quickstop_stepper() {', 'Motion::quickstop_stepper()'))
PY
# Source contract for the lines the host build cannot reach on the shipped config.
python3 - "$TREE/Marlin/src/gcode/queue.cpp" <<'PY' || failed=1
import sys
q = open(sys.argv[1], encoding='utf-8').read()
fails = 0
for s, what in (
  ('#if ENABLED(CREALITY_RTS)\n  #include "../lcd/rts/lcd_rts.h"\n#endif', 'CREALITY_RTS include guarded as in 2.1.3'),
  ('if (TERN0(CREALITY_RTS, ring_buffer.full())) return;', 'enqueue_now_P() CREALITY_RTS full check as in 2.1.3'),
  ('TERN_(CREALITY_RTS, RTS_FileHasFinished());', 'end of file CREALITY_RTS hook as in 2.1.3'),
  ('uint16_t SD_ReadTimeout = 0;\n  bool SD_Card_status = true;\n  bool sd_printing_autopause = false;', 'SD read globals as in 2.1.3'),
):
  ok = s in q
  print(f"{'PASS' if ok else 'FAIL'}: queue: source contract: {what}"); fails += not ok
sys.exit(1 if fails else 0)
PY
read -r -a CXXCMD <<<"${CXX:-c++}"
"${CXXCMD[@]}" -std=c++17 -O1 -Wno-vla -Wno-unknown-warning-option -Wno-vla-cxx-extension -I"$OUT" "$ROOT/tests/queue-fetch-driver.cpp" -o "$OUT/queue-fetch"
"$OUT/queue-fetch" || failed=1
exit $failed
