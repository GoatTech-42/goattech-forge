#!/usr/bin/env bash
# FT Motion input shaper gains in module/ft_motion/shaping.cpp (Marlin 2.1.3 parity,
# comparison item 21). The shipped config has FT_MOTION and FTM_IS_DEFAULT_MOTION on, so
# every move goes through FT Motion, and every shaper is compiled in. M493 C picks a shaper
# for X and Y (6 = 2HEI, 8 = MZV), M493 Q sets the vibration tolerance (0.0-1.0), and the
# DWIN input shaping screen cycles through all nine shapers.
# - 2HEI: 2.1.3 keeps vtol at 0.001 or more inside set_axis_shaping_A(). The port used
#   vtol as given, so Q0 made X == 0 and Ai[0] = 0/0, and every 2HEI gain was NaN.
# - MZV: 2.1.3 damps each impulse by K^0.75 (impulses 0.375 periods apart, as in
#   Klipper's get_mzv_shaper). The port used K, so with damping above 0 the shaper left
#   residual vibration at its own design frequency.
#
# 1. Host build of the tree's own AxisShaping::set_axis_shaping_A() and
#    set_axis_shaping_N() (module/ft_motion/shaping.cpp) and its ftMotionShaper_t enum
#    (shaping.h) against tests/ftm-shaper-gains-driver.cpp, with the port's shipped flags
#    (every FTM_SHAPER_* on, FTM_FS 1000). Every shaper at zeta 0, 0.1 and 0.25, and the
#    EI shapers at vtol 0, 0.05 and 1: gains finite, not negative, summing to 1 and equal
#    to an independent reference (Klipper's formulas, the binomial ZVD extension for ZVDD
#    and ZVDDD); delay indices at 42 Hz and 20 Hz; and, for ZV to ZVDDD and MZV, zero
#    residual vibration at the 42 Hz design frequency.
# 2. Source contract (not built here): shaping.cpp matches 2.1.3 byte for byte, the
#    update_shaping_params() calls, M493's shaper numbers and vtol range, the driver's
#    struct and enum model, the DWIN shaper menu, and the shipped config. Shipped-config
#    and DWIN checks are skipped for a tree whose config is not the port's (upstream
#    2.1.3 ships with FT_MOTION off and no DWIN screen), and said so.
# Host simulation, not hardware.
set -uo pipefail
TREE="${1:?usage: test-ftm-shaper-gains.sh <patched-marlin-tree>}"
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
    print(('PASS' if ok else 'FAIL') + f': ftm_shaper_gains: {name}' + (f' ({detail})' if detail and not ok else ''))
    fails += not ok
def skip(name, why): print(f'SKIP: ftm_shaper_gains: {name}: {why}')
def sha(s): return hashlib.sha256(s.encode()).hexdigest()

# Resolve Marlin's option helpers for the port's shipped flags.
ON = {'FT_MOTION', 'FTM_SHAPER_ZV', 'FTM_SHAPER_ZVD', 'FTM_SHAPER_ZVDD', 'FTM_SHAPER_ZVDDD', 'FTM_SHAPER_EI',
      'FTM_SHAPER_2HEI', 'FTM_SHAPER_3HEI', 'FTM_SHAPER_MZV', 'HAS_FTM_EI_SHAPING', 'HAS_FTM_SHAPING'}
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
    for name in ('OPTARG', 'TERN_', 'TERN0', 'TERN1', 'TERN', 'ENABLED', 'DISABLED', 'ANY', 'ALL'):
        while (m := re.search(r'\b' + name + r'\(', t)):
            parts, e = args(t, m.end())
            flag = parts[0].strip()
            if name == 'OPTARG': rep = (', ' + ','.join(parts[1:]).strip()) if flag in ON else ''
            elif name == 'TERN_': rep = ','.join(parts[1:]).strip() if flag in ON else ''
            elif name == 'TERN0': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '0'
            elif name == 'TERN1': rep = '(' + ','.join(parts[1:]).strip() + ')' if flag in ON else '1'
            elif name == 'TERN': rep = (parts[1] if flag in ON else parts[2]).strip()
            elif name == 'ENABLED': rep = '1' if flag in ON else '0'
            elif name == 'DISABLED': rep = '0' if flag in ON else '1'
            elif name == 'ANY': rep = '1' if any(x.strip() in ON for x in parts) else '0'
            else: rep = '1' if all(x.strip() in ON for x in parts) else '0'
            t = t[:m.start()] + rep + t[e:]
    return t

sc = (mar/'src/module/ft_motion/shaping.cpp').read_text()
sh = (mar/'src/module/ft_motion/shaping.h').read_text()
def between(text, start, stop, keep_stop=False):
    if text.count(start) != 1: return None
    a = text.index(start); b = text.find(stop, a)
    return None if b < 0 else text[a:b + (len(stop) if keep_stop else 0)]
fns = between(sc, 'void AxisShaping::set_axis_shaping_A(', '} // set_axis_shaping_N\n', True)
enum = between(sh, 'enum ftMotionShaper_t : uint8_t {', '};\n', True)
assert fns and enum, 'shaper functions or enum not found'
(out/'shaping.inc').write_text(resolve(fns) + '\n')
(out/'shaping-enum.inc').write_text(enum)

# Source contract: 2.1.3 byte for byte
UP_SHAPING = 'd4683df3026bc19b936b2634c11eeb6848965088c6dccbc84e9c4862cfc6cd8d'
check(sha(sc) == UP_SHAPING, 'module/ft_motion/shaping.cpp matches Marlin 2.1.3 byte for byte',
      f'sha256 {sha(sc)[:16]}..., 2.1.3 {UP_SHAPING[:16]}...')
check('const float vtolx2 = sq(_MAX(vtol, 0.001f));' in sc, '2HEI keeps vtol at 0.001 or more, as in 2.1.3')
check('const float Km = POW(K, 0.75f), Km2 = sq(Km);' in sc, 'MZV damps each impulse by K^0.75, as in 2.1.3')

fm = (mar/'src/module/ft_motion.cpp').read_text()
upd = between(fm, '    auto update_shaper = [&](AxisEnum axis, axis_shaping_t &shap) {\n', '    };\n')
ca = upd.find('shap.set_axis_shaping_A(cfg.shaper[axis], cfg.zeta[axis] OPTARG(HAS_FTM_EI_SHAPING, cfg.vtol[axis]));') if upd else -1
cb = upd.find('shap.set_axis_shaping_N(cfg.shaper[axis], cfg.baseFreq[axis], cfg.zeta[axis]);') if upd else -1
check(0 <= ca < cb,
      'update_shaping_params() sets the gains from shaper, zeta and vtol, then the delays from shaper, frequency and zeta')
ftmh = (mar/'src/module/ft_motion.h').read_text()
check('constexpr bool goodVtol(const float v) { return WITHIN(v, 0.00f, 1.0f); }' in ftmh,
      'M493 Q accepts a vibration tolerance from 0.0 to 1.0 (goodVtol), so Q0 reaches the shaper')
m493 = (mar/'src/gcode/feature/ft_motion/M493.cpp').read_text()
check(all(s in m493 for s in (' *       6: 2HEI  : 2-Hump Extra-Intensive', 'if (AXIS_IS_EISHAPING(X)) {', 'if (goodVtol && c.setVtol(X_AXIS, vtolVal))',
                              'if (goodVtol && c.setVtol(Y_AXIS, vtolVal))', 'const bool apply_xy = !parser.seen("XYZE");')),
      'M493 C6 selects 2HEI and Q sets its vtol, for X and Y when no axis is named')
model = ('  float Ai[ftm_shaping_ni_size];', '  int32_t Ni[ftm_shaping_ni_size] = { 0 };', '  uint32_t max_i;',
         '  OPTARG(FTM_SHAPER_ZVDDD, 5)  OPTARG(FTM_SHAPER_MZV,  3)')
miss = [m.strip()[:40] for m in model if m not in sh]
check(not miss, 'shaping.h Ai, Ni, max_i and ftm_shaping_ni_size (5 with every shaper on) match the driver model', '; '.join(miss))

cfg = (mar/'Configuration.h').read_text(); adv = (mar/'Configuration_adv.h').read_text()
def on(n, t): return bool(re.search(r'^\s*#define ' + n + r'\b', t, re.M))
def val(n, t):
    m = re.search(r'^\s*#define ' + n + r'\s+([^\s/]+)', t, re.M); return m.group(1) if m else None
cn = ('shipped config: FT_MOTION and FTM_IS_DEFAULT_MOTION on, so every move is shaped by FT Motion',
      'shipped config: all nine shapers compiled in (FTM_SHAPER_ZV to FTM_SHAPER_MZV)',
      'shipped config: FTM_FS 1000, Y shaper 3HEI at 42 Hz, zeta 0.1 and vtol 0.05 (driver values)',
      'DWIN input shaping screen cycles X and Y through all nine shapers, MZV included')
if on('DWIN_CREALITY_LCD', cfg):
    check(on('FT_MOTION', adv) and on('FTM_IS_DEFAULT_MOTION', adv), cn[0])
    sh_on = [n for n in ('ZV', 'ZVD', 'ZVDD', 'ZVDDD', 'EI', '2HEI', '3HEI', 'MZV') if on('FTM_SHAPER_' + n, adv)]
    check(len(sh_on) == 8, cn[1], 'on: ' + ','.join(sh_on))
    want = (('FTM_FS', '1000'), ('FTM_DEFAULT_SHAPER_Y', 'ftMotionShaper_3HEI'), ('FTM_SHAPING_DEFAULT_FREQ_Y', '42.0f'),
            ('FTM_SHAPING_ZETA_Y', '0.1f'), ('FTM_SHAPING_V_TOL_Y', '0.05f'), ('FTM_SHAPING_ZETA_X', '0.1f'))
    bad = [f'{n}={val(n, adv)}' for n, v in want if val(n, adv) != v]
    check(not bad, cn[2], ', '.join(bad))
    dw = (mar/'src/lcd/dwin/creality/dwin.cpp').read_text()
    check(all(s in dw for s in ('const ftMotionShaper_t c = (ftMotionShaper_t)((s + i) % 9);', 'case ftMotionShaper_MZV: return c;',
                                'ftMotion.cfg.setShaper(X_AXIS, ns);', 'ftMotion.cfg.setShaper(Y_AXIS, ns);')), cn[3])
else:
    for n in cn: skip(n, "this tree's config is not the port's (no DWIN_CREALITY_LCD)")
sys.exit(1 if fails else 0)
PY
failed=$?

if ! "${CXXCMD[@]}" -std=gnu++17 -I"$OUT" -o "$OUT/drv" "$ROOT/tests/ftm-shaper-gains-driver.cpp" 2>"$OUT/cc.log"; then
  echo "FAIL: ftm_shaper_gains: host build of the tree's shaper gain and delay functions"; sed 's/^/  /' "$OUT/cc.log" | head -30; exit 1
fi
"$OUT/drv" || failed=1
exit $failed
