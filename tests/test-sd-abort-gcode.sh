#!/usr/bin/env bash
# SD abort G-code in MarlinCore.cpp abortSDPrinting() (Marlin 2.1.3 parity, comparison
# item 22). The shipped config sets EVENT_GCODE_SD_ABORT to "G28XY\nG1 X0 Y215\nM84",
# and the DWIN Stop button, M524 and a filament-runout Stop all end in abortSDPrinting().
# - 2.1.3 queues the abort G-code with queue.enqueue_now(), one ring entry per line,
#   and then reports the position (motion.report_position()). The port used
#   queue.inject(), which only keeps one PROGMEM pointer: any later inject_P() (the
#   DWIN screens inject G28, M84 and "G1 F1200 X0 Y0") replaced the rest of the abort
#   G-code, and an injected command still waiting when Stop ran was dropped.
#
# 1. Host build of the tree's own abortSDPrinting() (MarlinCore.cpp), enqueue_now_P(),
#    enqueue_one_now(const char *), process_injected_command_P() and
#    process_injected_command() (queue.cpp), and its inject_P() / inject() / enqueue_now()
#    lines (queue.h), against tests/sd-abort-gcode-driver.cpp with the port's shipped
#    flags (NO_SD_AUTOSTART on; POWER_LOSS_RECOVERY, HAS_CUTTER, SD_RESORT, CREALITY_RTS
#    and PASSWORD_FEATURE off) and its abort G-code: each abort line runs once and in
#    order on a plain Stop, with a DWIN inject_P() during the abort G28XY, and with an
#    injected command already waiting; the position is reported once, after the
#    quickstop and before the first abort line runs.
# 2. Source contract (not built here): abortSDPrinting() matches 2.1.3 byte for byte,
#    advance() runs injected commands before the ring (the driver's model), the main
#    loop calls abortSDPrinting(), Motion::report_position() exists, CREALITY_RTS is off
#    (its line compiles out), the shipped abort G-code, and the DWIN Stop and inject
#    sites. Shipped-config and DWIN checks are skipped for a tree whose config is not
#    the port's (upstream 2.1.3 sets "G28XY" and has no DWIN screen), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-sd-abort-gcode.sh <patched-marlin-tree>}"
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
    print(('PASS' if ok else 'FAIL') + f': sd_abort_gcode: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: sd_abort_gcode: {name}: {why}')

# Resolve Marlin's option helpers for the port's shipped flags.
ON = {'NO_SD_AUTOSTART'}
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
    for name in ('IF_DISABLED', 'IF_ENABLED', 'TERN_', 'TERN0', 'TERN1', 'TERN'):
        while (m := re.search(r'\b' + name + r'\(', t)):
            parts, e = args(t, m.end())
            flag = parts[0].strip(); rest = ','.join(parts[1:]).strip()
            if name == 'IF_DISABLED': rep = '' if flag in ON else rest
            elif name in ('IF_ENABLED', 'TERN_'): rep = rest if flag in ON else ''
            elif name == 'TERN0': rep = '(' + rest + ')' if flag in ON else '0'
            elif name == 'TERN1': rep = '(' + rest + ')' if flag in ON else '1'
            else: rep = (parts[1] if flag in ON else parts[2]).strip()
            t = t[:m.start()] + rep + t[e:]
    return t
def body(text, head):
    if text.count(head) != 1: return None
    i = text.index(head); j = text.index('{', i); d = 0
    for k in range(j, len(text)):
        d += (text[k] == '{') - (text[k] == '}')
        if d == 0: return text[i:k + 1] + '\n'
    return None

mc = (mar/'src/MarlinCore.cpp').read_text()
qc = (mar/'src/gcode/queue.cpp').read_text()
qh = (mar/'src/gcode/queue.h').read_text()
mo = (mar/'src/module/motion.cpp').read_text()

ab = body(mc, '  inline void abortSDPrinting() {')
parts = {
  'abort.inc': ab and resolve(ab),
  'enqueue-one-now.inc': body(qc, 'void GCodeQueue::enqueue_one_now(const char * const cmd) {'),
  'enqueue-now-p.inc': body(qc, 'void GCodeQueue::enqueue_now_P(PGM_P const pgcode) {'),
  'process-injected-p.inc': body(qc, 'bool GCodeQueue::process_injected_command_P() {'),
  'process-injected.inc': body(qc, 'bool GCodeQueue::process_injected_command() {'),
}
inj = ('  static void inject_P(PGM_P const pgcode) { injected_commands_P = pgcode; }\n'
       '  static void inject(FSTR_P const fgcode) { inject_P(FTOP(fgcode)); }\n')
injs = body(qh, '  static void inject(const char * const gcode) {')
enq = '  static void enqueue_now(FSTR_P const fcmd) { enqueue_now_P(FTOP(fcmd)); }\n'
parts['queue-h-inject.inc'] = (inj + injs) if (inj in qh and injs) else None
parts['queue-h-enqueue-now.inc'] = enq if enq in qh else None
for n, t in parts.items():
    check(t is not None, f"tree's {n[:-4]} cut from the source once")
    (out/n).write_text(t or '')
(out/'abort-cfg.inc').write_text('#define EVENT_GCODE_SD_ABORT "G28XY\\nG1 X0 Y215\\nM84"\n')

# Source contract.
UP = '49c9c13d0ac7996f96956fd824d2f9ebaacaaad84ff5c104d37890adfd9e06a8'   # 2.1.3 abortSDPrinting(), 25 lines
blk = None
if mc.count('  inline void abortSDPrinting() {') == 1:
    i = mc.index('  inline void abortSDPrinting() {'); j = mc.find('\n  }\n', i)
    blk = mc[i:j + 5] if j > 0 else None
h = blk and hashlib.sha256(blk.encode()).hexdigest()
check(h == UP, 'abortSDPrinting() matches 2.1.3 byte for byte', f'sha256 {h}')
check(blk is not None and blk.count('queue.enqueue_now(F(EVENT_GCODE_SD_ABORT));\n      motion.report_position();\n      TERN_(CREALITY_RTS, RTS_UpdatePosition());') == 1
      and 'queue.inject(F(EVENT_GCODE_SD_ABORT))' not in blk, 'abort G-code is queued with enqueue_now() and the position reported')
adv = body(qc, 'void GCodeQueue::advance() {')
check(adv is not None and re.search(r'\{\s*(//[^\n]*\n\s*)*if \(process_injected_command_P\(\) \|\| process_injected_command\(\)\) return;', adv) is not None,
      'advance() runs injected commands before the ring (driver model)')
check('if (card.flag.abort_sd_printing) abortSDPrinting();' in mc, 'main loop runs abortSDPrinting() when abort_sd_printing is set')
check('void Motion::report_position() {' in mo, 'Motion::report_position() is defined')
cfg = (mar/'Configuration.h').read_text(); cadv = (mar/'Configuration_adv.h').read_text()
def on(n, t): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
check(not on('CREALITY_RTS', cfg) and not on('CREALITY_RTS', cadv), 'CREALITY_RTS is off, so the RTS_UpdatePosition() line compiles out')
cn = ('shipped config: EVENT_GCODE_SD_ABORT "G28XY\\nG1 X0 Y215\\nM84" (driver value), NO_SD_AUTOSTART on, POWER_LOSS_RECOVERY and SD_ABORT_NO_COOLDOWN off',
      'DWIN Stop (print and filament-runout screens) ends in card.abortFilePrintSoon()',
      'DWIN screens inject_P() G28, M84 and "G1 F1200 X0 Y0" (driver scenarios)')
if on('DWIN_CREALITY_LCD', cfg):
    check(re.search(r'^\s*#define EVENT_GCODE_SD_ABORT "G28XY\\nG1 X0 Y215\\nM84"', cadv, re.M) is not None
          and on('NO_SD_AUTOSTART', cadv) and not on('POWER_LOSS_RECOVERY', cadv) and not on('SD_ABORT_NO_COOLDOWN', cadv), cn[0])
    dw = (mar/'src/lcd/dwin/creality/dwin.cpp').read_text()
    check(dw.count('card.abortFilePrintSoon(); // Let the main loop handle SD abort  //rock_20211020') >= 1
          and dw.count('card.abortFilePrintSoon();') >= 3, cn[1])
    check(all(s in dw for s in ('queue.inject_P(G28_STR); // G28 will set home_flag', 'queue.inject_P(PSTR("M84"));',
                                'queue.inject_P(PSTR("G1 F1200 X0 Y0"));')), cn[2])
else:
    for n in cn: skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -Wno-vla -I"$OUT" -o "$OUT/drv" "$ROOT/tests/sd-abort-gcode-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: sd_abort_gcode: host build of the tree's abortSDPrinting() and queue functions"; sed 's/^/  /' "$OUT/cc.log" | head -30; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
