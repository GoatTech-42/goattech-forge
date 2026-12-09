#!/usr/bin/env bash
# Shared stepper ENA pin and axis trust in module/stepper.cpp (Marlin 2.1.3 parity,
# comparison item 24). The shipped board (pins_CREALITY_V3_GD303.h) drives X, Y, Z and
# E0 ENABLE from one pin, PC3 (C14: pins_CREALITY_F401_C14.h and pins_CREALITY_F401.h
# too), so the last axis to be disabled powers off all four.
# - 2.1.3 disable_axis() and disable_extruder() then also run DISABLE_AXIS_<N>() for
#   every axis on that pin (_disable_overlapping_axes()), which marks it untrusted.
#   The port ran DISABLE_AXIS_<N>() only for the axis being disabled, so after M84
#   (also the DWIN Disable Steppers item and the shipped SD abort G-code), M81 or
#   M18 X Y Z E the unpowered axes stayed trusted.
#
# 1. Host build of the tree's own stepper.h enable-overlap block and axis_enabled /
#    mark_axis_enabled() / mark_axis_disabled() / can_axis_disable(), its indirection.h
#    ENABLE_AXIS / DISABLE_AXIS lines for X, Y, Z and E0 (with Z_RESET()), its
#    stepper.cpp enable_axis() .. disable_axis() and enable_extruder() ..
#    disable_all_steppers(), and its M17_M18_M84.cpp try_to_disable(), against
#    tests/shared-enable-trust-driver.cpp with the shipped pins and flags
#    (SOFTWARE_DRIVER_ENABLE, Z_IDLE_HEIGHT, Z_CAN_FALL_DOWN, BD_SENSOR, EXTENSIBLE_UI
#    off; one extruder): M84, M84 with E0 never enabled, M84 X Y E, M18 X Y Z E,
#    M18 E, M18 Z, M18 X then M18 Y Z E, and M84 then M17.
# 2. Source contract (not built here): disable_axis() with its two helpers and
#    disable_extruder() match 2.1.3 byte for byte, M18/M84 use try_to_disable() on
#    shared pins and planner.finish_and_disable() otherwise, the shipped pins and
#    flags, and the trust readers on the shipped config (the probe low point and the DWIN
#    axis value). Shipped-config, pins and DWIN checks are skipped for a tree
#    whose config is not the port's (upstream 2.1.3 has no DWIN screen and no
#    CREALITY_V3_GD303 pins file), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-shared-enable-trust.sh <patched-marlin-tree>}"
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
    print(('PASS' if ok else 'FAIL') + f': shared_enable_trust: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: shared_enable_trust: {name}: {why}')

# Resolve Marlin's option helpers for the shipped flags.
ON = {'HAS_Z_AXIS', 'HAS_E0_ENABLE'}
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
def between(text, a, b):
    if text.count(a) != 1: return None
    i = text.index(a); j = text.find(b, i)
    return text[i:j] if j > 0 else None

sh = (mar/'src/module/stepper.h').read_text()
sc = (mar/'src/module/stepper.cpp').read_text()
ih = (mar/'src/module/stepper/indirection.h').read_text()
mc = (mar/'src/gcode/control/M17_M18_M84.cpp').read_text()

ena = between(sh, '#if DISABLED(SOFTWARE_DRIVER_ENABLE)\n  // All the stepper enable pins', '#endif // !SOFTWARE_DRIVER_ENABLE')
ena = ena and ena + '#endif // !SOFTWARE_DRIVER_ENABLE\n'
mem = between(sh, '    static stepper_flags_t axis_enabled;  // Axis stepper(s) ENABLED states', '    static void enable_axis(const AxisEnum axis);')
ind = []
for a in 'XYZ':
    for k in ('ENABLE', 'DISABLE'):
        m = re.findall(r'^  #define ' + (' ' if k == 'ENABLE' else '') + k + '_AXIS_' + a + r'\(\) if .*$', ih, re.M)
        ind.append(m[0] if len(m) == 1 else None)
zr = between(ih, '#ifdef Z_IDLE_HEIGHT\n  #define Z_RESET()', '#if HAS_I_AXIS')
ind.append(zr)
for k in ('ENABLE', 'DISABLE'):
    m = re.findall(r'^#ifndef ' + k + r'_AXIS_E0\n  #define ' + (' ' if k == 'ENABLE' else '') + k + r'_AXIS_E0\(\) TERN\(HAS_E0_ENABLE, .*\n#endif$', ih, re.M)
    ind.append(m[0] if len(m) == 1 else None)
axis = between(sc, 'void Stepper::enable_axis(const AxisEnum axis) {', '#if ALL(RESONANCE_TEST, HAS_STANDARD_MOTION)')
ehead = '#if HAS_EXTRUDERS\n\n  void Stepper::enable_extruder('
dall = body(sc, 'void Stepper::disable_all_steppers() {')
est = None
if sc.count(ehead) == 1 and dall and sc.count(dall) == 1:
    i = sc.index(ehead); j = sc.index(dall) + len(dall)
    est = sc[i:j] if j > i else None
tryd = body(mc, 'void try_to_disable(const stepper_flags_t to_disable) {')
parts = {'ena.inc': ena, 'members.inc': mem, 'ind.inc': None if None in ind else '\n'.join(ind) + '\n',
         'axis.inc': axis, 'estep.inc': est, 'try.inc': tryd}
for n, t in parts.items():
    check(t is not None, f"tree's {n[:-4]} cut from the source once")
    (out/n).write_text(resolve(t) if t else '')

# Source contract.
UP_AXIS = '6c9f5fa3a87f65cd6c9412fe32c275634cb6d4ea8438b62c730bb568df66c27d'  # 2.1.3 helpers + doc + disable_axis(), 47 lines
UP_EXT = '84e6a7b4453559301820c830f8c956d9131085d2ef1b80ed61151ac461798602'   # 2.1.3 disable_extruder(), 11 lines
blk = between(sc, '// Power off the given axis stepper(s) and apply side-effects', '#if ALL(RESONANCE_TEST, HAS_STANDARD_MOTION)')
h = blk and hashlib.sha256(blk.encode()).hexdigest()
check(h == UP_AXIS, '_disable_axis_steppers(), _disable_overlapping_axes() and disable_axis() match 2.1.3 byte for byte', f'sha256 {h}')
de = body(sc, '  bool Stepper::disable_extruder(E_TERN_(const uint8_t eindex/*=0*/)) {')
h2 = de and hashlib.sha256(de.encode()).hexdigest()
check(h2 == UP_EXT, 'disable_extruder() matches 2.1.3 byte for byte', f'sha256 {h2}')
check(axis is not None and axis.count('_disable_overlapping_axes(enable_overlap[INDEX_OF_AXIS(axis)]);') == 1
      and de is not None and de.count('_disable_overlapping_axes(enable_overlap[INDEX_OF_AXIS(E_AXIS, eindex)]);') == 1,
      'disable_axis() and disable_extruder() apply the side-effects to every axis on the shared ENA pin')
m84 = body(mc, 'void GcodeSuite::M18_M84() {') or ''
check('if (any_enable_overlap())\n        try_to_disable(selected_axis_bits());' in m84 and 'planner.finish_and_disable();' in m84,
      'M18/M84 use try_to_disable() on shared pins and planner.finish_and_disable() with no axes')
pl = (mar/'src/module/planner.cpp').read_text()
fd = body(pl, 'void Planner::finish_and_disable() {') or ''
check('stepper.disable_all_steppers();' in fd, 'planner.finish_and_disable() calls stepper.disable_all_steppers()')
cfg = (mar/'Configuration.h').read_text(); cadv = (mar/'Configuration_adv.h').read_text()
def on(n, t): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
off = ('SOFTWARE_DRIVER_ENABLE', 'Z_IDLE_HEIGHT', 'Z_CAN_FALL_DOWN', 'BD_SENSOR', 'EXTENSIBLE_UI', 'MIXING_EXTRUDER', 'E_DUAL_STEPPER_DRIVERS')
check(not any(on(n, cfg) or on(n, cadv) for n in off), 'driver flags are off in this tree: ' + ', '.join(off))
pr = (mar/'src/module/probe.cpp').read_text()
check(re.search(r'z_probe_low_point = zoffs \+ z_min_point -\s?float\(\(!motion\.axis_is_trusted\(Z_AXIS\)\) \* 10\);', pr) is not None, 'the probe allows 10 mm more travel when Z is untrusted (probe.cpp)')
cn = ('shipped config: CREALITY_V3_GD303 (C13) or CREALITY_F401RE (C14), one extruder, HOME_AFTER_DEACTIVATE, HOME_BEFORE_FILAMENT_CHANGE and EP_BABYSTEPPING off (G28 O, M600 and M293/M294 do not read trust)',
      "shipped pins: X, Y, Z and E0 ENABLE all on PC3 in every pins file the board's pins.h entry can include (driver value)",
      'DWIN axis value blinks empty for an untrusted axis, and Disable Steppers injects M84',
      'shipped SD abort G-code ends with M84')
if on('DWIN_CREALITY_LCD', cfg):
    mb = re.search(r'^\s*#define MOTHERBOARD BOARD_(CREALITY_V3_GD303|CREALITY_F401RE)\b', cfg, re.M)
    check(mb is not None
          and re.search(r'^#define EXTRUDERS 1\b', cfg, re.M) is not None
          and not any(on(n, cfg) or on(n, cadv) for n in ('HOME_AFTER_DEACTIVATE', 'HOME_BEFORE_FILAMENT_CHANGE', 'EP_BABYSTEPPING')), cn[0])
    # Follow the board's pins.h include, and each file a wrapper there can include (C14: E3V3SE_C14 or not)
    pfiles = []
    ph = (mar/'src/pins/pins.h').read_text()
    inc = mb and re.search(r'^#elif MB\(' + mb.group(1) + r'\)\s*\n\s*#include "([^"]+)"', ph, re.M)
    if inc:
        first = (mar/'src/pins'/inc.group(1)).resolve()
        if first.is_file():
            subs = re.findall(r'^\s*#include "([^"]+)"', first.read_text(), re.M)
            pfiles = [first] if 'ENABLE_PIN' in first.read_text() else [(first.parent/s).resolve() for s in subs if 'pins_' in s]
    def ena_pc3(f):
        s = f.read_text() if f.is_file() else ''
        return all(re.search(r'^#define ' + p + r'_ENABLE_PIN\s+PC3\b', s, re.M) for p in ('X', 'Y', 'Z', 'E0'))
    check(bool(pfiles) and all(ena_pc3(f) for f in pfiles), cn[1], ', '.join(f.name for f in pfiles) or 'no pins file found')
    dw = (mar/'src/lcd/dwin/creality/dwin.cpp').read_text()
    check('draw_empty = NONE(HOME_AFTER_DEACTIVATE, DISABLE_REDUCED_ACCURACY_WARNING) && !draw_qmark && !motion.axis_is_trusted(axis);' in dw
          and 'case PREPARE_CASE_DISA: // Disable steppers\n      queue.inject_P(PSTR("M84"));' in dw, cn[2])
    check(re.search(r'^\s*#define EVENT_GCODE_SD_ABORT "[^"]*\\nM84"', cadv, re.M) is not None, cn[3])
else:
    for n in cn: skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -I"$OUT" -o "$OUT/drv" "$ROOT/tests/shared-enable-trust-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: shared_enable_trust: host build of the tree's stepper enable/disable code"; sed 's/^/  /' "$OUT/cc.log" | head -30; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
