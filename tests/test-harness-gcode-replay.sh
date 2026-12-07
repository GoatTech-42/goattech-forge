#!/usr/bin/env bash
# Forge F1(b): replay G-code through Marlin's REAL Planner (harness-real --gcode)
# and compare the result with an independent Python model
# (tests/replay_reference.py, no Marlin code).
#  1. hand-written fixture: every block (steps, length, nominal speed) matches
#     the model, and no block has a junction/exit rate above its nominal rate;
#  2. generated diagnostics plates (the real forge_diag emission, 3 nozzle
#     variants): block count and total steps per axis match the model;
#  3. negative checks: wrong X steps/mm, an edited move and an unsupported
#     command (G2) are all caught;
#  4. parser edge cases read the same way by harness and model;
#  5-10. E-only G92 keeps the X/Y/Z baseline, other G92 forms and unknown
#     commands fail closed in both programs, half-step E resets, short X/Y/Z
#     segments with extrusion, the supported-command subset, and the E mode
#     after each G90/G91 and M82/M83 ordering against Marlin's own GcodeSuite;
#  11. review cases: packed command keys, G28 E resync, unreadable word text,
#     repeated G92 E words;
#  12. G0/G1 axis words with no value are refused without changing state.
#  13-18. feed-rate words, M200 S0 and the M220/M221 S100 baseline resets.
#  19. E step remainder: at flow other than 100% (--flow) no fraction of a
#      step is dropped from accepted blocks, as in Marlin 2.1.3; 19b pins the
#      upstream totals when short segments are dropped (documented expected
#      deviation from the ideal value).
#  20. Number reader: harness and model read numbers with the tree's own reader
#      (2.1.3 dec_to_float() once patch 10 is in the tree), so G1 X167.78125 is
#      13422 X steps at 80 steps/mm as in the firmware, not the 13423 that
#      strtof() gives; a corpus of 5-decimal coordinates agrees on every block's steps.
# Host simulation only: no stepper ISR, no heaters, no time. Not hardware
# validation.
set -u
TREE="${1:?usage: test-harness-gcode-replay.sh <marlin-tree containing Marlin/>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIX="$ROOT/tests/fixtures"
REF="$ROOT/tests/replay_reference.py"
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
fails=0
chk(){ if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2"; fails=$((fails+1)); fi; }

bash "$ROOT/harness/build-real.sh" "$TREE" "$OUT" >"$OUT/build.log" 2>&1
rc=$?; [ $rc = 0 ] || sed 's/^/  build: /' "$OUT/build.log"
chk $rc "real planner harness builds"
[ $rc = 0 ] || { echo "RESULT: $fails failure(s)"; exit 1; }
H="$OUT/harness-real"
# The tree's firmware number reader decides how both programs read G-code
# numbers (sections 17 and 20): 2.1.3's dec_to_float() with patch 10, else strtof().
if grep -q 'GCodeParser::dec_to_float(' "$TREE/Marlin/src/gcode/parser.cpp"; then TREE_READER=dec_to_float; else TREE_READER=strtof; fi
export FORGE_REPLAY_READER=$TREE_READER

# --- 1. fixture vs model, block by block
"$H" --gcode "$FIX/replay-small.gcode" --blocks >"$OUT/fix.txt"; chk $? "fixture replays (exit 0)"
python3 "$REF" "$FIX/replay-small.gcode" >"$OUT/fix.ref"
grep -c '^rblock ' "$OUT/fix.txt" | grep -qx 19; chk $? "fixture produced 19 blocks"
diff <(grep '^rblock ' "$OUT/fix.txt") <(grep '^rblock ' "$OUT/fix.ref") >"$OUT/fix.diff"
chk $? "every block (steps, mm, nominal speed) equals the independent model"
sed 's/^/  /' "$OUT/fix.diff" | head -10
diff <(grep '^replay steps=' "$OUT/fix.txt") <(grep '^replay steps=' "$OUT/fix.ref") >/dev/null
chk $? "total steps per axis equal the model"
grep -qx 'replay rate_violations=0' "$OUT/fix.txt"; chk $? "no block has initial/final rate above its nominal rate"
grep -q 'unsupported=0' "$OUT/fix.txt"; chk $? "no unsupported command in the fixture"

# --- 2. real diagnostics plates: generate with the real forge_diag, replay each
W="$OUT/pg"; mkdir -p "$W"; cp -R "$ROOT/harness/." "$W/"
mkdir -p "$W/src/e3v3se"
cp "$TREE/Marlin/src/e3v3se/forge_diag.cpp" "$TREE/Marlin/src/e3v3se/forge_diag.h" "$W/src/e3v3se/"
read -r -a CXXCMD <<<"${CXX:-c++}"
( cd "$W" && "${CXXCMD[@]}" -std=c++17 -O1 -include harness_common.h -I. main.cpp src/e3v3se/forge_diag.cpp -o "$OUT/plate-gen" ) >"$OUT/plate-build.log" 2>&1
rc=$?; [ $rc = 0 ] || sed 's/^/  plate build: /' "$OUT/plate-build.log"
chk $rc "diagnostics plate generator builds from the patched tree"
"$OUT/plate-gen" "$OUT/plate" >/dev/null 2>&1; chk $? "diagnostics plates generated (nozzle 0.4, 0.2, 0.8)"
for v in 40 20 80; do
  g="$OUT/plate.$v.gcode"
  [ -s "$g" ] || { chk 1 "plate $v exists"; continue; }
  "$H" --gcode "$g" >"$OUT/p$v.txt"; rc=$?
  chk $rc "plate $v replays through the real planner (exit 0)"
  python3 "$REF" "$g" --totals >"$OUT/p$v.ref"
  exp_blocks=$(sed -n 's/^replay moves=.* blocks=\([0-9]*\)$/\1/p' "$OUT/p$v.ref")
  got_blocks=$(sed -n 's/^replay file=.* blocks=\([0-9]*\) ignored.*/\1/p' "$OUT/p$v.txt")
  [ -n "$exp_blocks" ] && [ "$exp_blocks" = "$got_blocks" ]; chk $? "plate $v block count equals the model ($got_blocks vs $exp_blocks)"
  diff <(grep '^replay steps=' "$OUT/p$v.txt") <(grep '^replay steps=' "$OUT/p$v.ref") >/dev/null
  chk $? "plate $v total steps per axis equal the model ($(grep '^replay steps=' "$OUT/p$v.txt"))"
  grep -qx 'replay rate_violations=0' "$OUT/p$v.txt"; chk $? "plate $v has no rate above nominal"
  grep -q 'unsupported=0' "$OUT/p$v.txt"; chk $? "plate $v has no unsupported command"
done

# --- 3. negative checks
# 3a. wrong X steps/mm reaches the real planner and is caught by the model
"$H" --steps-x 81 --gcode "$FIX/replay-small.gcode" --blocks >"$OUT/neg1.txt"
# Materialize diff inputs: process substitutions inside $(...) leave unreaped
# subshells on some runners even after diff has read their complete output.
grep '^rblock ' "$OUT/neg1.txt" >"$OUT/neg1.blocks"
grep '^rblock ' "$OUT/fix.ref" >"$OUT/reference.blocks"
n=$(diff "$OUT/neg1.blocks" "$OUT/reference.blocks" | grep -c '^<')
[ "$n" -gt 0 ]; chk $? "wrong X steps/mm (81) is caught ($n blocks differ from the model)"
# 3b. a motion-breaking edit (one move shifted 1 mm) is caught against the golden model
sed 's/^G1 X60 Y60 E4.5 F1800$/G1 X61 Y60 E4.5 F1800/' "$FIX/replay-small.gcode" >"$OUT/edited.gcode"
cmp -s "$OUT/edited.gcode" "$FIX/replay-small.gcode"; chk $([ $? = 1 ]; echo $?) "edit was applied to the fixture copy"
"$H" --gcode "$OUT/edited.gcode" --blocks >"$OUT/neg2.txt"
grep '^rblock ' "$OUT/neg2.txt" >"$OUT/neg2.blocks"
n=$(diff "$OUT/neg2.blocks" "$OUT/reference.blocks" | grep -c '^<')
[ "$n" -gt 0 ]; chk $? "edited move (X61 instead of X60) is caught ($n blocks differ from the golden model)"
# 3c. unsupported motion command fails closed
"$H" --gcode "$FIX/replay-unsupported.gcode" >"$OUT/neg3.txt"; rc=$?
[ $rc = 3 ]; chk $? "unsupported G2 arc makes the replay exit 3 (got $rc)"
grep -qx 'unsupported line 5: G2' "$OUT/neg3.txt"; chk $? "unsupported command is named with its line number"

# --- 4. parser edge cases (CodeRabbit review of F1b): same reading in harness and model
# Speeds are not compared here: the 4-step segment is shorter than the minimum
# segment time, so the planner's own slowdown applies.
"$H" --gcode "$FIX/replay-parse.gcode" --blocks >"$OUT/parse.txt"; chk $? "parser edge-case fixture replays (exit 0)"
grep -qx 'replay file=replay-parse.gcode lines=15 moves=5 rejected=0 blocks=4 ignored=1 unsupported=0' "$OUT/parse.txt"; chk $? "M117 text is ignored, not parsed (5 moves, 4 blocks, 1 ignored)"
python3 "$REF" "$FIX/replay-parse.gcode" >"$OUT/parse.ref"; chk $? "model reads the parser edge-case fixture"
diff <(grep '^rblock ' "$OUT/parse.txt" | sed 's/ nominal_speed=.*//') <(grep '^rblock ' "$OUT/parse.ref" | sed 's/ nominal_speed=.*//') >"$OUT/parse.diff"
chk $? "X10E2, G1X20, M117 text and a 1-step deferral give the same blocks in harness and model"
sed 's/^/  /' "$OUT/parse.diff" | head -10
grep -c '^rblock ' "$OUT/parse.txt" | grep -qx 4; chk $? "parser fixture produced 4 blocks (5 moves, one 1-step move deferred)"
grep -q '^rblock 0 steps=800,0,0,1430 ' "$OUT/parse.txt"; chk $? "X10E2 is X=10 with E=2 (800 X steps, 1430 E steps)"
python3 - "$OUT/long.gcode" <<'PY'
import sys
open(sys.argv[1], 'w').write('G28\nG90\nG1 X10 F600 ;' + ' ' * 1500 + 'G1 X100 F600\nG1 X20 F600\n')
PY
"$H" --gcode "$OUT/long.gcode" >"$OUT/long.txt"
grep -q 'moves=2 ' "$OUT/long.txt"; chk $? "a 1500-character comment is read whole and its G1 text is not replayed as a move (2 moves)"
"$H" --gcode "$OUT" >"$OUT/dir.txt" 2>&1; rc=$?
[ $rc != 0 ]; chk $? "a read error is not reported as success (exit $rc)"

# 4b. command numbers are read whole (CodeRabbit round 2): no truncation, no missing number
printf 'G90\nG1.5 X10 F600\n' >"$OUT/frac.gcode"
"$H" --gcode "$OUT/frac.gcode" >"$OUT/frac.txt"; rc=$?
[ $rc = 3 ]; chk $? "fractional command G1.5 fails closed with exit 3 (got $rc)"
grep -q 'moves=0 ' "$OUT/frac.txt"; chk $? "G1.5 is not replayed as a G1 move"
printf 'G90\nG X10 F600\n' >"$OUT/nonum.gcode"
"$H" --gcode "$OUT/nonum.gcode" >"$OUT/nonum.txt"; rc=$?
[ $rc = 3 ]; chk $? "command letter with no number fails closed with exit 3 (got $rc)"
grep -q 'moves=0 ' "$OUT/nonum.txt"; chk $? "G with no number is not replayed as G0"
python3 "$REF" "$OUT/frac.gcode" >/dev/null 2>&1; rc=$?
[ $rc = 3 ]; chk $? "model rejects G1.5 too, exit 3 (got $rc)"
python3 "$REF" "$OUT/nonum.gcode" >/dev/null 2>&1; rc=$?
[ $rc = 3 ]; chk $? "model rejects a command letter with no number, exit 3 (got $rc)"
printf 'G90\nG01 X10 F600\nG1 X20 F600\n' >"$OUT/zero.gcode"
"$H" --gcode "$OUT/zero.gcode" --blocks >"$OUT/zero.txt"; chk $? "G01 replays"
python3 "$REF" "$OUT/zero.gcode" >"$OUT/zero.ref"
diff <(grep '^rblock ' "$OUT/zero.txt" | sed 's/ nominal_speed=.*//') <(grep '^rblock ' "$OUT/zero.ref" | sed 's/ nominal_speed=.*//') >/dev/null
chk $? "G01 and G1 give the same blocks in harness and model"
grep -q 'moves=2 ' "$OUT/zero.txt"; chk $? "G01 counts as a move (2 moves)"

# --- 5-10. Supported subset, E-only G92 and short-segment length (F1 PR3)
# Expected values are derived from the pinned Marlin source, not copied from
# either program: G92.cpp + motion.cpp sync_plan_position_e() + planner.cpp
# set_e_position_mm() for G92 E, planner.cpp _populate_block() for the
# MIN_STEPS_PER_SEGMENT (4) length rule, gcode.h for the relative modes.
# Step arithmetic is float32 like the firmware: LROUND(float(v) * 715.12f).
run_pair(){   # run_pair NAME GCODE: harness (--blocks) and model on the same file
  printf '%b' "$2" >"$OUT/$1.gcode"
  "$H" --gcode "$OUT/$1.gcode" --blocks >"$OUT/$1.h" 2>&1; hrc=$?
  python3 "$REF" "$OUT/$1.gcode" >"$OUT/$1.m" 2>"$OUT/$1.merr"; mrc=$?
}
steps_of(){ sed -n 's/^replay steps=//p' "$1"; }
path_of(){ sed -n 's/^replay path_mm=//p' "$1"; }
both_steps(){   # both_steps NAME EXPECTED_STEPS LABEL: both exit 0 with these totals
  [ $hrc = 0 ] && [ "$(steps_of "$OUT/$1.h")" = "$2" ]; chk $? "$3: harness exit 0, steps=$2 (got $hrc, $(steps_of "$OUT/$1.h"))"
  [ $mrc = 0 ] && [ "$(steps_of "$OUT/$1.m")" = "$2" ]; chk $? "$3: model exit 0, steps=$2 (got $mrc, $(steps_of "$OUT/$1.m"))"
}

# 5. E-only G92 leaves the X/Y/Z step baseline alone. G92.cpp sets only
#    motion.position.e and calls sync_plan_position_e() ->
#    planner.set_e_position_mm(), which writes position.e only; and only when
#    E changes by more than NEAR_ZERO. A deferred sub-4-step X/Y/Z move must
#    therefore still count from the old baseline after the reset.
run_pair g92x 'G90\nG1 X0.0125 F600\nG92 E0\nG1 X1 F600\n'
both_steps g92x 80,0,0,0 "X 1-step deferral survives G92 E0"
[ "$(path_of "$OUT/g92x.h")" = 1.000 ] && [ "$(path_of "$OUT/g92x.m")" = 1.000 ]
chk $? "X deferral across G92 E0: path_mm=1.000 in harness and model ($(path_of "$OUT/g92x.h"), $(path_of "$OUT/g92x.m"))"
run_pair g92y 'G90\nG1 Y0.0125 F600\nG92 E0\nG1 Y1 F600\n'
both_steps g92y 0,80,0,0 "Y 1-step deferral survives G92 E0"
run_pair g92z 'G90\nG1 Z0.005 F600\nG92 E0\nG1 Z1 F600\n'      # Z0.005 = 2 steps
both_steps g92z 0,0,400,0 "Z 2-step deferral survives G92 E0"
# changed E: E baseline becomes LROUND(5*715.12f)=LROUND(3575.6001)=3576, then
# E6 is 4291 (4290.7197): 715 E steps; X still counts from 0 (80 steps)
run_pair g92chg 'G90\nM82\nG1 X0.0125 F600\nG92 E5\nG1 X1 E6 F600\n'
both_steps g92chg 80,0,0,715 "changed-E G92 E5 resets only E (X keeps its deferral)"
# unchanged E: G1 E0.002 is 1 step (1.43) and deferred, so motion.position.e
# is 0.002 while the planner E baseline is still 0. G92 E0.002 changes nothing
# (NEAR_ZERO), so the next G1 E1 is 715 steps, not 714 from a re-rounded baseline.
run_pair g92same 'G90\nM82\nG1 E0.002 F600\nG92 E0.002\nG1 E1 F600\n'
both_steps g92same 0,0,0,715 "unchanged-E G92 is a no-op (deferred E baseline kept)"

# 6. X/Y/Z and other non-E G92 words are refused (exit 3) before any state
#    change: workspace offsets are on in this config, so real G92 X shifts the
#    workspace, which neither program models.
for c in 'G92 X0' 'G92 Y0' 'G92 Z0' 'G92 X0 E0' 'G92 E' 'G92 F100'; do
  n="g92ref$(echo "$c" | tr -dc 'A-Z0-9')"
  run_pair "$n" "G90\\n$c\\nG1 X10 F600\\n"
  [ $hrc = 3 ] && grep -q '^unsupported line 2: G92' "$OUT/$n.h"; chk $? "harness refuses '$c' with exit 3 and its line number (got $hrc)"
  grep -q 'unsupported=0' "$OUT/$n.h"; chk $([ $? = 1 ]; echo $?) "harness summary does not report '$c' as supported"
  [ $mrc = 3 ] && grep -q '^unsupported line 2: G92' "$OUT/$n.merr"; chk $? "model refuses '$c' with exit 3 and its line number (got $mrc)"
done
# refused mixed G92 X0 E5 mutates neither X nor E: the next move still counts
# X 10->20 (800 steps) and E 1->2 (1430-715 = 715 steps)
run_pair g92mix 'G90\nM82\nG1 X10 E1 F600\nG92 X0 E5\nG1 X20 E2 F600\n'
[ $hrc = 3 ] && [ "$(steps_of "$OUT/g92mix.h")" = 1600,0,0,1430 ]; chk $? "harness: refused G92 X0 E5 leaves X and E untouched, exit 3 (got $hrc, $(steps_of "$OUT/g92mix.h"))"
[ $mrc = 3 ] && [ "$(steps_of "$OUT/g92mix.m")" = 1600,0,0,1430 ]; chk $? "model: refused G92 X0 E5 leaves X and E untouched, exit 3 (got $mrc, $(steps_of "$OUT/g92mix.m"))"
run_pair g92xonly 'G90\nG1 X0.0125 F600\nG92 X5\nG1 X1 F600\n'
[ $hrc = 3 ] && [ "$(steps_of "$OUT/g92xonly.h")" = 80,0,0,0 ]; chk $? "harness: refused G92 X5 keeps the deferred X baseline, exit 3 (got $hrc, $(steps_of "$OUT/g92xonly.h"))"
[ $mrc = 3 ] && [ "$(steps_of "$OUT/g92xonly.m")" = 80,0,0,0 ]; chk $? "model: refused G92 X5 keeps the deferred X baseline, exit 3 (got $mrc, $(steps_of "$OUT/g92xonly.m"))"

# 7. E reset values on a half step. float32 products (exact values checked
#    separately): 3.9385f*715.12f = 2816.5 (exact 2816.50004894),
#    6.25f*715.12f = 4469.5 (exact 4469.49996948, so double maths would give
#    4469), 0.5992f*715.12f = 428.49991. LROUND is lroundf: half away from
#    zero, so 2817, 4470 and 428 steps back to E0, with either sign.
for c in 3.9385:2817 -3.9385:2817 6.25:4470 -6.25:4470 0.5992:428 -0.5992:428; do
  v=${c%%:*}; e=${c#*:}; n="g92half$(echo "$v" | tr -dc '0-9')$( [ "${v#-}" = "$v" ] || echo n)"
  run_pair "$n" "G90\\nM82\\nG92 E$v\\nG1 E0 F600\\n"
  both_steps "$n" "0,0,0,$e" "G92 E$v then G1 E0 is LROUND half away from zero"
done
# queued ordinary moves before an E reset are all counted before it, and a
# nonzero negative reset works: E -2.5 -> -1.5 is LROUND(-1072.68)-LROUND(-1787.8) = 715
run_pair g92queue 'G90\nM82\nG1 X10 E1 F600\nG1 X20 E2 F600\nG92 E0\nG1 X30 E1 F600\nG92 E-2.5\nG1 X40 E-1.5 F600\n'
both_steps g92queue 3200,0,0,2860 "queued moves around G92 E0 and G92 E-2.5"
grep -q '^rblock 1 steps=800,0,0,715 ' "$OUT/g92queue.h"; chk $? "second queued move before G92 E0 is counted in full (800 X, 715 E)"
diff <(grep '^rblock ' "$OUT/g92queue.h" | sed 's/ nominal_speed=.*//') <(grep '^rblock ' "$OUT/g92queue.m" | sed 's/ nominal_speed=.*//') >/dev/null
chk $? "queued G92 case: every block equals the model"

# 8. Block length when X/Y/Z have fewer than MIN_STEPS_PER_SEGMENT steps:
#    planner.cpp sets block->millimeters = |E mm| when !XYZ_HAS_ENOUGH_STEPS
#    (no axis >= 4 steps), so a 1-step X with 1 mm E is a 1.000 mm block at
#    the full 10 mm/s feed, not 0.013 mm.
tiny(){   # tiny NAME GCODE EXPECTED_RBLOCK0 LABEL
  run_pair "$1" "G90\\nM82\\n$2\\n"
  grep -qx "rblock 0 $3" "$OUT/$1.h"; chk $? "$4: harness block is '$3' ($(grep '^rblock 0' "$OUT/$1.h"))"
  grep -qx "rblock 0 $3" "$OUT/$1.m"; chk $? "$4: model block is '$3' ($(grep '^rblock 0' "$OUT/$1.m"))"
}
tiny tinyx 'G1 X0.0125 E1 F600' 'steps=1,0,0,715 mm=1.000 nominal_speed=10.00' "1-step X with E"
tiny tinyy 'G1 Y0.0125 E1 F600' 'steps=0,1,0,715 mm=1.000 nominal_speed=10.00' "1-step Y with E"
tiny tinyz 'G1 Z0.005 E1 F600' 'steps=0,0,2,715 mm=1.000 nominal_speed=10.00' "2-step Z with E"
tiny tiny3 'G1 X0.0375 E1 F600' 'steps=3,0,0,715 mm=1.000 nominal_speed=10.00' "3-step X with E (below the threshold)"
# at 4 steps the X length counts: 0.050 mm, E limits speed to 30*0.05/1 = 1.5 mm/s
tiny tiny4 'G1 X0.05 E1 F600' 'steps=4,0,0,715 mm=0.050 nominal_speed=1.50' "4-step X with E (at the threshold)"
tiny tinyord 'G1 X10 E1 F600' 'steps=800,0,0,715 mm=10.000 nominal_speed=10.00' "ordinary X with E"
run_pair tinynoe 'G90\nG1 X0.0125 F600\n'
grep -q 'moves=1 rejected=0 blocks=0 ' "$OUT/tinynoe.h" && grep -q 'moves=1 short_or_zero=1 blocks=0' "$OUT/tinynoe.m"
chk $? "1-step X with no E is dropped by both (no block)"

# 9. Supported subset: both programs accept exactly the same commands.
run_pair subset "$(cat "$FIX/replay-subset.gcode")\n"
[ $hrc = 0 ] && [ $mrc = 0 ]; chk $? "subset fixture (every supported and ignored command) exits 0 in both (got $hrc, $mrc)"
grep -q 'unsupported=0' "$OUT/subset.h"; chk $? "harness reports no unsupported command in the subset fixture"
diff <(grep '^rblock ' "$OUT/subset.h" | sed 's/ nominal_speed=.*//') <(grep '^rblock ' "$OUT/subset.m" | sed 's/ nominal_speed=.*//') >/dev/null
chk $? "subset fixture gives the same blocks in harness and model ($(grep -c '^rblock ' "$OUT/subset.h") blocks)"
python3 "$REF" "$FIX/replay-unsupported.gcode" >"$OUT/unsup.m" 2>"$OUT/unsup.merr"; rc=$?
[ $rc = 3 ]; chk $? "model fails closed on the G2 fixture with exit 3 (got $rc)"
grep -qx 'unsupported line 5: G2' "$OUT/unsup.merr"; chk $? "model names the unsupported G2 with its line number"
for c in 'G2 X20 Y20 I5 J5' 'G3 X20 Y20 I5 J5' 'G20' 'G29' 'G999' 'M203 X100' 'M220 S50' 'M999' 'T1'; do
  n="unsup$(echo "$c" | cut -d' ' -f1)"
  run_pair "$n" "G90\\n$c\\nG1 X10 F600\\n"
  [ $hrc = 3 ]; chk $? "harness refuses '$c' with exit 3 (got $hrc)"
  [ $mrc = 3 ] && grep -q "^unsupported line 2: $(echo "$c" | cut -d' ' -f1)" "$OUT/$n.merr"; chk $? "model refuses '$c' with exit 3 and its line number (got $mrc)"
done

# 10. E mode after every ordering of G90/G91 with M82/M83: Marlin's own
#     GcodeSuite methods (harness-real --emode-table) are the reference;
#     E_MODE_ABS/E_MODE_REL win until the next G90/G91 clears them.
"$H" --emode-table >"$OUT/emode.txt"; rc=$?
[ $rc = 0 ] && [ "$(grep -c '^emode ' "$OUT/emode.txt")" = 8 ]; chk $? "real GcodeSuite E-mode table has 8 orderings (exit $rc)"
for a in G90 G91 M82 M83; do for b in G90 G91 M82 M83; do
  [ "${a:0:1}" = "${b:0:1}" ] && continue
  ref=$(sed -n "s/^emode $a,$b e_relative=//p" "$OUT/emode.txt")
  hand=0; { [ "$b" = M83 ] || [ "$b" = G91 ]; } && hand=1   # the later command decides
  [ "$ref" = "$hand" ]; chk $? "$a then $b: GcodeSuite says E relative=$ref (hand reading of gcode.h: $hand)"
  [ "$ref" = 1 ] && exp=0,0,0,1430 || exp=0,0,0,715
  run_pair "emode$a$b" "G28\\n$a\\n$b\\nG1 E1 F600\\nG1 E1 F600\\n"
  both_steps "emode$a$b" "$exp" "$a then $b: two G1 E1 moves"
done; done

# 11. CodeRabbit review of 30ecaba.
# 11a. A command is its letter and its number: F1092 is not G92 (the old packed
#      letter*1000+number key made them equal), nor F1090/F1028 G90/G28, nor
#      L1082/L1400 M82/M400. All are outside the subset, so both exit 3.
for c in 'F1092 E5' 'F1090' 'F1028' 'L1082' 'L1400'; do
  n="pack$(echo "$c" | cut -d' ' -f1)"
  run_pair "$n" "G90\\nM82\\n$c\\nG1 X10 F600\\n"
  [ $hrc = 3 ] && grep -q "^unsupported line 3: $(echo "$c" | cut -d' ' -f1)\$" "$OUT/$n.h"; chk $? "harness refuses '$c' as its own command, exit 3 (got $hrc)"
  [ $mrc = 3 ]; chk $? "model refuses '$c', exit 3 (got $mrc)"
done
# 11b. G28 resyncs E as well: homing ends in sync_plan_position(), i.e.
#      planner.set_position_mm(), which re-rounds every axis. G1 E0.002 is
#      1 step (1.43) and deferred, so after G28 the E baseline is
#      LROUND(0.002f*715.12f) = 1 and G1 E1 is 715 - 1 = 714 steps.
run_pair g28e 'G90\nM82\nG1 E0.002 F600\nG28\nG1 E1 F600\n'
both_steps g28e 0,0,0,714 "deferred E before G28 is resynced by homing"
# 11c. Word text the parser cannot read (a checksum, a stray sign) is refused,
#      not skipped: the harness stops with exit 3 on a bad token, and the
#      model must not accept the rest of the line either.
for c in 'G92 E5*7' 'G1 X10*7' 'G1 X10 E-' 'G1 X.' 'M104 S200*7'; do
  n="junk$(echo "$c" | tr -dc 'A-Z0-9')"
  run_pair "$n" "G90\\nM82\\n$c\\n"
  [ $hrc = 3 ]; chk $? "harness refuses unreadable words in '$c', exit 3 (got $hrc)"
  [ $mrc = 3 ] && grep -q '^unsupported line 3: ' "$OUT/$n.merr"; chk $? "model refuses unreadable words in '$c' with its line number, exit 3 (got $mrc)"
done

# 11d. A repeated word letter: Marlin's FASTER_GCODE_PARSER (on in this config)
#      keeps the last occurrence, so G92 E E5 sets E to 5 (back to E0 is
#      LROUND(5f*715.12f) = 3576 steps), while G92 E5 E ends with no value
#      and is refused by both programs.
run_pair dupev 'G90\nM82\nG92 E E5\nG1 E0 F600\n'
both_steps dupev 0,0,0,3576 "G92 E E5 uses the last E word (E5)"
run_pair dupve 'G90\nM82\nG92 E5 E\nG1 E0 F600\n'
[ $hrc = 3 ] && [ $mrc = 3 ]; chk $? "G92 E5 E (last E has no value) is refused by both, exit 3 (got $hrc, $mrc)"

# 12. A G0/G1 axis word with no value. Pinned Marlin (FASTER_GCODE_PARSER)
#     keeps the last occurrence of a letter, and get_destination_from_command()
#     reads each axis with parser.seenval(), which is false when that last
#     occurrence has no number, so the axis keeps its position. Neither
#     program models that "not given" reading, so a final X/Y/Z/E with no
#     value is refused (exit 3) before the feed rate or any position changes.
#     A repeated word whose last occurrence has a value is that value.
for c in 'G1 X' 'G1 Y' 'G1 Z' 'G1 E' 'G0 X' 'G1 X10 X' 'G1 Y10 Y' 'G1 Z1 Z' 'G1 E1 E'; do
  n="novalue$(echo "$c" | tr -dc 'A-Z0-9')"
  run_pair "$n" "G90\\nM82\\n$c\\nG1 X20 F600\\n"
  cw=$(echo "$c" | cut -d' ' -f1)
  [ $hrc = 3 ] && grep -q "^unsupported line 3: $cw " "$OUT/$n.h"; chk $? "harness refuses '$c' (last axis word has no value), exit 3 with its line number (got $hrc)"
  grep -q 'unsupported=0' "$OUT/$n.h"; chk $([ $? = 1 ]; echo $?) "harness summary does not report '$c' as supported"
  [ $mrc = 3 ] && grep -q "^unsupported line 3: $cw " "$OUT/$n.merr"; chk $? "model refuses '$c' (last axis word has no value), exit 3 with its line number (got $mrc)"
done
# guards: the last occurrence has a value, so seenval() reads it
for c in 'G1 X X10:800,0,0,0' 'G1 Y Y10:0,800,0,0' 'G1 Z Z1:0,0,400,0' 'G1 E E1:0,0,0,715' 'G1 X5 X X10:800,0,0,0'; do
  g=${c%%:*}; s=${c#*:}; n="lastval$(echo "$g" | tr -dc 'A-Z0-9')"
  run_pair "$n" "G90\\nM82\\n$g F600\\n"
  both_steps "$n" "$s" "'$g' uses the last word's value"
done
# a refused line changes nothing: not X, not E, not the feed rate. The next
# move still runs X 5->10 and E 1->2 at F600 (10 mm/s), so the totals are the
# two real moves and the last block keeps nominal_speed=10.00.
run_pair novaluekeep 'G90\nM82\nG1 X5 E1 F600\nG1 X F6000\nG1 Y E F6000\nG1 X10 E2\n'
[ $hrc = 3 ] && [ "$(steps_of "$OUT/novaluekeep.h")" = 800,0,0,1430 ]; chk $? "harness: refused valueless words leave X and E untouched, exit 3 (got $hrc, $(steps_of "$OUT/novaluekeep.h"))"
[ $mrc = 3 ] && [ "$(steps_of "$OUT/novaluekeep.m")" = 800,0,0,1430 ]; chk $? "model: refused valueless words leave X and E untouched, exit 3 (got $mrc, $(steps_of "$OUT/novaluekeep.m"))"
grep -qx 'rblock 1 steps=400,0,0,715 mm=5.000 nominal_speed=10.00' "$OUT/novaluekeep.h"; chk $? "harness: feed rate is unchanged after the refused lines ($(grep '^rblock 1' "$OUT/novaluekeep.h"))"
grep -qx 'rblock 1 steps=400,0,0,715 mm=5.000 nominal_speed=10.00' "$OUT/novaluekeep.m"; chk $? "model: feed rate is unchanged after the refused lines ($(grep '^rblock 1' "$OUT/novaluekeep.m"))"
grep -q '^unsupported line 4: ' "$OUT/novaluekeep.h" && grep -q '^unsupported line 5: ' "$OUT/novaluekeep.h"; chk $? "harness names both refused lines (4 and 5)"
grep -q '^unsupported line 4: ' "$OUT/novaluekeep.merr" && grep -q '^unsupported line 5: ' "$OUT/novaluekeep.merr"; chk $? "model names both refused lines (4 and 5)"

# 13. A final feed-rate word without a number is NOT refused: Marlin's
#     floatval('F') > 0 is false for it, so the previous feed rate stays and the
#     move still runs (the open F1 follow-up). Unlike a valueless axis word.
for c in 'G1 X20 F' 'G0 X20 F' 'G1 X20 F600 F' 'G1 X20 F F600 F'; do
  n="feedmissing$(echo "$c" | tr -dc 'A-Z0-9')"
  run_pair "$n" "G90\\nM82\\nG1 X5 F600\\n$c\\nG1 X10\\n"
  both_steps "$n" "2400,0,0,0" "'$c' runs the move"
  for program in h m; do
    grep -qx 'rblock 1 steps=1200,0,0,0 mm=15.000 nominal_speed=10.00' "$OUT/$n.$program" && grep -qx 'rblock 2 steps=800,0,0,0 mm=10.000 nominal_speed=10.00' "$OUT/$n.$program"; chk $? "$program keeps prior feed (10 mm/s) after '$c' and on the next move"
  done
done
# A numbered final F still wins, even after a valueless or earlier valued F.
for c in 'G1 X10 F F1200' 'G0 X10 F600 F F1200'; do
  n="feedlast$(echo "$c" | tr -dc 'A-Z0-9')"
  run_pair "$n" "G90\\nM82\\n$c\\n"
  both_steps "$n" '800,0,0,0' "'$c' uses the final valued F"
  grep -qx 'rblock 0 steps=800,0,0,0 mm=10.000 nominal_speed=20.00' "$OUT/$n.h"; chk $? "harness uses final F1200 in '$c'"
  grep -qx 'rblock 0 steps=800,0,0,0 mm=10.000 nominal_speed=20.00' "$OUT/$n.m"; chk $? "model uses final F1200 in '$c'"
done

# 14. Marlin changes feed only for floatval('F') > 0. Nonpositive values keep it.
for f in '0' '-600'; do
  for g in G0 G1; do
    n="feednonpositive${g}$(echo "$f" | tr -dc '0-9')"
    run_pair "$n" "G90\\nM82\\nG1 X5 F600\\n$g X10 F$f\\nG1 X15\\n"
    both_steps "$n" '1200,0,0,0' "'$g X10 F$f' keeps valid motion"
    for i in 1 2; do
      grep -qx "rblock $i steps=400,0,0,0 mm=5.000 nominal_speed=10.00" "$OUT/$n.h"; chk $? "harness preserves feed at block $i after '$g X10 F$f'"
      grep -qx "rblock $i steps=400,0,0,0 mm=5.000 nominal_speed=10.00" "$OUT/$n.m"; chk $? "model preserves feed at block $i after '$g X10 F$f'"
    done
  done
done

# 15. A negative F outside binary32 still keeps the previous feed, without a model traceback.
run_pair feednegativeoverflow 'G90\nM82\nG1 X5 F600\nG1 X10 F-400000000000000000000000000000000000000\nG1 X15\n'
both_steps feednegativeoverflow '1200,0,0,0' 'negative F beyond binary32 keeps valid motion'
for i in 1 2; do
  grep -qx "rblock $i steps=400,0,0,0 mm=5.000 nominal_speed=10.00" "$OUT/feednegativeoverflow.h"; chk $? "harness keeps prior feed for huge negative F, block $i"
  grep -qx "rblock $i steps=400,0,0,0 mm=5.000 nominal_speed=10.00" "$OUT/feednegativeoverflow.m"; chk $? "model keeps prior feed for huge negative F, block $i"
done
# 16. Positive F beyond finite binary32 is outside the replay subset.
for g in G0 G1; do
  n="feedpositiveoverflow$g"
  run_pair "$n" "G90\nM82\nG1 X5 F600\n$g X50 F400000000000000000000000000000000000000\nG1 X10\n"
  [ "$hrc" = 3 ] && grep -q '^unsupported line 4: ' "$OUT/$n.h"; chk $? "harness refuses overflowing positive F in $g"
  [ "$mrc" = 3 ] && grep -q '^unsupported line 4: ' "$OUT/$n.merr"; chk $? "model refuses overflowing positive F in $g"
  [ "$(steps_of "$OUT/$n.h")" = 800,0,0,0 ]; chk $? "harness leaves position unchanged after overflowing F in $g"
  [ "$(steps_of "$OUT/$n.m")" = 800,0,0,0 ]; chk $? "model leaves position unchanged after overflowing F in $g"
  grep -qx 'rblock 1 steps=400,0,0,0 mm=5.000 nominal_speed=10.00' "$OUT/$n.h"; chk $? "harness keeps prior feed after overflowing F in $g"
  grep -qx 'rblock 1 steps=400,0,0,0 mm=5.000 nominal_speed=10.00' "$OUT/$n.m"; chk $? "model keeps prior feed after overflowing F in $g"
done
# 17. The tree's number reader decides the overflow boundary. strtof() rounds
#     the decimal directly to binary32, so ...568448 already overflows. 2.1.3's
#     dec_to_float() keeps 9 significant digits and scales by 10 in binary32,
#     so every token up to mantissa 340282415 (then 30 zeros) reads as the
#     largest finite float, and 340282416 is the first that overflows.
if [ "$TREE_READER" = dec_to_float ]; then
for g in G0 G1; do
  for f in 340282356779733661637539395458142568447 340282356779733661637539395458142568448 340282356779733661637539395458142568449 340282415000000000000000000000000000000; do
    n="feedbelowoverflow$g$f"
    run_pair "$n" "G90\nM82\n$g X10 F$f\n"
    [ "$hrc" = 0 ] && [ "$mrc" = 0 ]; chk $? "both accept finite F$f in $g (dec_to_float)"
    both_steps "$n" '800,0,0,0' "finite boundary F$f keeps valid motion in $g"
    diff <(grep '^rblock ' "$OUT/$n.h") <(grep '^rblock ' "$OUT/$n.m") >/dev/null; chk $? "finite boundary F$f blocks agree in $g"
  done
  for f in 340282416000000000000000000000000000000 340282416779733661637539395458142568447; do
    n="feedatoverflow$g$f"
    run_pair "$n" "G90\nM82\nG1 X5 F600\n$g X50 F$f\nG1 X10\n"
    [ "$hrc" = 3 ] && [ "$mrc" = 3 ]; chk $? "both refuse F$f in $g (dec_to_float overflows)"
    [ "$(steps_of "$OUT/$n.h")" = 800,0,0,0 ] && [ "$(steps_of "$OUT/$n.m")" = 800,0,0,0 ]; chk $? "refused boundary F leaves position unchanged in $g"
    for program in h m; do
      grep -qx 'rblock 1 steps=400,0,0,0 mm=5.000 nominal_speed=10.00' "$OUT/$n.$program"; chk $? "$program keeps prior feed after F$f in $g"
    done
  done
done
else
# strtof(): direct decimal-to-binary32 rounding decides the overflow boundary.
for g in G0 G1; do
  n="feedbelowoverflow$g"
  run_pair "$n" "G90\nM82\n$g X10 F340282356779733661637539395458142568447\n"
  [ "$hrc" = 0 ] && [ "$mrc" = 0 ]; chk $? "both accept finite F just below overflow in $g"
  both_steps "$n" '800,0,0,0' "finite boundary F keeps valid motion in $g"
  diff <(grep '^rblock ' "$OUT/$n.h") <(grep '^rblock ' "$OUT/$n.m") >/dev/null; chk $? "finite boundary F blocks agree in $g"
  for f in 340282356779733661637539395458142568448 340282356779733661637539395458142568449; do
    n="feedatoverflow$g$f"
    run_pair "$n" "G90\nM82\nG1 X5 F600\n$g X50 F$f\nG1 X10\n"
    [ "$hrc" = 3 ] && [ "$mrc" = 3 ]; chk $? "both refuse F$f in $g"
    [ "$(steps_of "$OUT/$n.h")" = 800,0,0,0 ] && [ "$(steps_of "$OUT/$n.m")" = 800,0,0,0 ]; chk $? "refused boundary F leaves position unchanged in $g"
    for program in h m; do
      grep -qx 'rblock 1 steps=400,0,0,0 mm=5.000 nominal_speed=10.00' "$OUT/$n.$program"; chk $? "$program keeps prior feed after F$f in $g"
    done
  done
done
fi
# 18. Only the generated M200 S0 reset joins the supported subset.
run_pair linearreset "G90\nM82\nM200 S0\nG1 X10 E1 F600\n"
[ "$hrc" = 0 ] && [ "$mrc" = 0 ]; chk $? "both accept linear-E M200 S0 reset"
both_steps linearreset '800,0,0,715' "linear-E reset retains expected extrusion steps"
for words in S1 D0 'S0 D1.75' 'S0 T0' S; do
  run_pair refusedvolumetric "G90\nM82\nM200 $words\nG1 X10 E1 F600\n"
  [ "$hrc" = 3 ] && [ "$mrc" = 3 ]; chk $? "both refuse unsupported M200 $words"
done
# Runtime override support is limited to baseline resets.
run_pair baselinereset "G90\nM82\nM220 S100\nM221 S100\nG1 X10 E1 F600\n"
[ "$hrc" = 0 ] && [ "$mrc" = 0 ]; chk $? "both accept baseline speed/flow resets"
for cmd in M220 M221; do
  for value in 100.000001 99.999999; do
    run_pair fractionalreset "G90\nM82\n$cmd S$value\nG1 X10 E1 F600\n"
    [ "$hrc" = 0 ] && [ "$mrc" = 0 ]; chk $? "both accept $cmd S$value rounded to binary32 baseline"
  done
  for words in S50 S150 S100.00001 S99.99999 S1000000000000000000000000000000000000000 S 'S100 T0'; do
    run_pair refusedoverride "G90\nM82\n$cmd $words\nG1 X10 E1 F600\n"
    [ "$hrc" = 3 ] && [ "$mrc" = 3 ]; chk $? "both refuse unsupported $cmd $words"
  done
done

# A valueless or non-positive F keeps the previous feed rate. Pinned Marlin
# gcode.cpp get_destination_from_command(): `if (parser.floatval('F') > 0)`
# sets the feed rate, so "F", "F0" and "F-600" all leave it alone (floatval()
# is 0 when the word has no value). The block after each must still run at
# the F600 (10 mm/s) set before it.
for g in 'G1 X20 F' 'G1 X20 F0' 'G1 X20 F-600' 'G1 X20 F-0.5'; do
  n=fkeep$(printf '%s' "$g" | tr -c 'A-Za-z0-9' _)
  run_pair "$n" "G90\nG1 X10 F600\n$g\n"
  both_steps "$n" "1600,0,0,0" "'$g' keeps the previous feed rate"
  grep -qx 'rblock 1 steps=800,0,0,0 mm=10.000 nominal_speed=10.00' "$OUT/$n.h"; chk $? "harness: '$g' block runs at 10 mm/s ($(grep '^rblock 1' "$OUT/$n.h"))"
  grep -qx 'rblock 1 steps=800,0,0,0 mm=10.000 nominal_speed=10.00' "$OUT/$n.m"; chk $? "model: '$g' block runs at 10 mm/s ($(grep '^rblock 1' "$OUT/$n.m"))"
done

# 19. E step remainder at flow other than 100% (harness-real --flow N, what
#     M221 S<N> calls; the file itself may still only reset to S100).
#     planner.cpp scales E by e_factor = flow * 0.01f. The pinned port took
#     ABS(esteps_float) as a uint32_t, i.e. truncated every block, so on short
#     segments up to a step per block was lost for good. Marlin 2.1.3
#     (planner.cpp L1888-1900) rounds and carries the fraction in
#     Planner::e_step_remainder[]. Expected totals come from the E distance
#     alone: total E steps = LROUND(E_final * 715.12f) at 100%, and with the
#     carry the scaled total stays within half a step of flow/100 times that.
#     Each segment is 0.2 mm of X (16 steps), so no block is deferred here.
segs(){   # segs FILE COUNT E_PER_SEG [X_PER_SEG]: absolute-E segments, then 0.02 mm more E
  python3 - "$@" <<'PY'
import sys
path, n, e = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
x = float(sys.argv[4]) if len(sys.argv) > 4 else 0.2
with open(path, 'w') as f:
    f.write('G28\nG90\nM82\nG92 E0\n')
    for i in range(1, n + 1):
        f.write('G1 X%.4f E%.5f F1800\n' % (i * x, i * e) if x else 'G1 E%.5f F1800\n' % (i * e))
    # A last 0.02 mm of E (14 steps) is never deferred, so the planner's E
    # baseline ends exactly at the final E position.
    f.write('G1 E%.5f F1800\n' % (n * e + 0.02))
PY
}
ideal(){   # ideal E_FINAL FLOW: flow/100 * LROUND(float32(E_FINAL) * 715.12f)
  python3 - "$1" "$2" <<'PY'
import math, struct, sys
f32 = lambda v: struct.unpack('<f', struct.pack('<f', v))[0]
steps = math.floor(f32(f32(float(sys.argv[1])) * f32(715.12)) + 0.5)
print('%d %.4f' % (steps, steps * int(sys.argv[2]) / 100.0))
PY
}
e_of(){ steps_of "$1" | cut -d, -f4; }
remainder_case(){   # remainder_case NAME FLOW COUNT E_PER_SEG X_PER_SEG
  segs "$OUT/$1.gcode" "$3" "$4" "$5"
  "$H" --flow "$2" --gcode "$OUT/$1.gcode" --blocks >"$OUT/$1.h" 2>&1; hrc=$?
  python3 "$REF" --flow "$2" "$OUT/$1.gcode" >"$OUT/$1.m" 2>"$OUT/$1.merr"; mrc=$?
  read -r unscaled want <<<"$(ideal "$(python3 -c "print('%.5f' % ($3 * $4 + 0.02))")" "$2")"
  got=$(e_of "$OUT/$1.h"); mod=$(e_of "$OUT/$1.m")
  [ $hrc = 0 ] && [ $mrc = 0 ]; chk $? "$1: flow $2%, $3 segments of E$4: harness and model exit 0 (got $hrc, $mrc)"
  python3 -c "import sys; sys.exit(0 if abs(float('${mod:-nan}') - $want) <= 0.5 else 1)"
  chk $? "$1: model E total $mod is within half a step of $2% of $unscaled ($want)"
  python3 -c "import sys; sys.exit(0 if abs(float('${got:-nan}') - $want) <= 0.5 else 1)"
  chk $? "$1: real planner E total $got is within half a step of $2% of $unscaled ($want), no remainder dropped"
  diff <(grep '^rblock ' "$OUT/$1.h" | sed 's/ mm=.*//') <(grep '^rblock ' "$OUT/$1.m" | sed 's/ mm=.*//') >"$OUT/$1.diff"
  chk $? "$1: every block's steps equal the model ($(grep -c '^rblock ' "$OUT/$1.h") blocks, $(grep -c '^<' "$OUT/$1.diff") differ)"
}
remainder_case erem90 90 500 0.01 0.2       # 7.15 E steps/segment -> 6.44 scaled
remainder_case erem95 95 400 0.0035 0.2     # 2.5 E steps/segment -> 2.38 scaled
remainder_case erem50 50 300 0.02 0.2
remainder_case erem110 110 500 0.01 0.2     # over 100% truncates as well
remainder_case erem100 100 500 0.01 0.2     # baseline: nothing to carry
# 19b. DOCUMENTED EXPECTED DEVIATION (upstream Marlin 2.1.3 behaviour, not a
#      fix). Short E-only segments, most of them dropped by
#      MIN_STEPS_PER_SEGMENT (fewer than 4 scaled E steps). A dropped block
#      leaves the step baseline unchanged, so the next accepted block covers
#      that E distance again; but upstream (planner.cpp L1898, ported exactly
#      by patch 7) has already stored the dropped block's fraction, so it
#      appears to count it twice (unverified on hardware). These checks pin
#      the exact upstream totals (about +6.8% at 90% and +11.8% at 50% over
#      the ideal) and, separately, that the model's ideal carry (fraction kept
#      only for accepted blocks, --ideal-remainder) stays within half a step
#      of the ideal value. They are ordinary checks: a change in either number
#      fails the run.
deviation_case(){   # deviation_case NAME FLOW COUNT E_PER_SEG UPSTREAM_E_TOTAL
  local tag="$1 [expected deviation: upstream Marlin 2.1.3]"
  segs "$OUT/$1.gcode" "$3" "$4" 0
  "$H" --flow "$2" --gcode "$OUT/$1.gcode" --blocks >"$OUT/$1.h" 2>&1; hrc=$?
  python3 "$REF" --flow "$2" "$OUT/$1.gcode" >"$OUT/$1.m" 2>"$OUT/$1.merr"; mrc=$?
  python3 "$REF" --flow "$2" --ideal-remainder "$OUT/$1.gcode" >"$OUT/$1.i" 2>"$OUT/$1.ierr"; irc=$?
  read -r unscaled want <<<"$(ideal "$(python3 -c "print('%.5f' % ($3 * $4 + 0.02))")" "$2")"
  got=$(e_of "$OUT/$1.h"); mod=$(e_of "$OUT/$1.m"); idl=$(e_of "$OUT/$1.i")
  [ $hrc = 0 ] && [ $mrc = 0 ] && [ $irc = 0 ]; chk $? "$tag: flow $2%, $3 segments of E$4: harness, upstream model and ideal model exit 0 (got $hrc, $mrc, $irc)"
  python3 -c "import sys; sys.exit(0 if abs(float('${idl:-nan}') - $want) <= 0.5 else 1)"
  chk $? "$tag: ideal model (--ideal-remainder) E total $idl is within half a step of $2% of $unscaled ($want)"
  [ "$mod" = "$5" ]; chk $? "$tag: upstream model E total is $5 (got $mod)"
  [ "$got" = "$5" ]; chk $? "$tag: real planner E total is the upstream $5 (got $got)"
  diff <(grep '^rblock ' "$OUT/$1.h" | sed 's/ mm=.*//') <(grep '^rblock ' "$OUT/$1.m" | sed 's/ mm=.*//') >"$OUT/$1.diff"
  chk $? "$tag: every block's steps equal the upstream model ($(grep -c '^rblock ' "$OUT/$1.h") blocks, $(grep -c '^<' "$OUT/$1.diff") differ)"
  echo "NOTE: $1: upstream E total ${got:-?} vs ideal $want: $(python3 -c "print('%+.1f%%' % ((float('${got:-nan}') / $want - 1) * 100))") (documents upstream behaviour)"
}
deviation_case eremdefer90 90 1000 0.005 3450   # ideal 3231.0
deviation_case eremdefer50 50 1000 0.005 2007   # ideal 1795.0
# 19c. Retract/prime cycles at 93%: the carry crosses direction changes, and
#      the totals must still match the model block by block.
python3 - "$OUT/eremretract.gcode" <<'PY'
import sys
with open(sys.argv[1], 'w') as f:
    f.write('G28\nG90\nM83\n')
    for i in range(1, 201):
        f.write('G1 X%.1f E0.0213 F1800\n' % (i * 0.5))
        if i % 20 == 0:
            f.write('G1 E-0.8 F2400\nG1 X%.1f Y5 F6000\nG1 Y0 F6000\nG1 E0.8 F2400\n' % (i * 0.5))
PY
"$H" --flow 93 --gcode "$OUT/eremretract.gcode" --blocks >"$OUT/eremretract.h" 2>&1; hrc=$?
python3 "$REF" --flow 93 "$OUT/eremretract.gcode" >"$OUT/eremretract.m" 2>/dev/null; mrc=$?
[ $hrc = 0 ] && [ $mrc = 0 ] && [ "$(steps_of "$OUT/eremretract.h")" = "$(steps_of "$OUT/eremretract.m")" ]
chk $? "retract/prime cycles at 93%: harness and model totals agree ($(steps_of "$OUT/eremretract.h") vs $(steps_of "$OUT/eremretract.m"))"
diff <(grep '^rblock ' "$OUT/eremretract.h" | sed 's/ mm=.*//') <(grep '^rblock ' "$OUT/eremretract.m" | sed 's/ mm=.*//') >/dev/null
chk $? "retract/prime cycles at 93%: every block's steps equal the model"
# 19d. --flow input is checked, and M221 S100 in the file goes back to 100%.
"$H" --flow 0 --gcode "$FIX/replay-small.gcode" >/dev/null 2>&1; rc=$?
[ $rc = 64 ]; chk $? "harness refuses --flow 0 (exit $rc)"
"$H" --flow 9x --gcode "$FIX/replay-small.gcode" >/dev/null 2>&1; rc=$?
[ $rc = 64 ]; chk $? "harness refuses --flow 9x (exit $rc)"
"$H" --gcode "$FIX/replay-small.gcode" --flow >/dev/null 2>&1; rc=$?
[ $rc = 64 ]; chk $? "harness refuses --flow with no operand (exit $rc)"
for bad in 0 9x; do
  python3 "$REF" --flow "$bad" "$FIX/replay-small.gcode" >/dev/null 2>&1; rc=$?
  [ $rc = 64 ]; chk $? "model refuses --flow $bad (exit $rc)"
done
python3 "$REF" "$FIX/replay-small.gcode" --flow >/dev/null 2>&1; rc=$?
[ $rc = 64 ]; chk $? "model refuses --flow with no operand (exit $rc)"
python3 "$REF" --flow >/dev/null 2>&1; rc=$?
[ $rc = 64 ]; chk $? "model refuses a bare --flow (exit $rc)"
printf 'G28\nG90\nM82\nG1 X10 E1 F600\nM221 S100\nG1 X20 E2 F600\n' >"$OUT/eremreset.gcode"
"$H" --flow 90 --gcode "$OUT/eremreset.gcode" --blocks >"$OUT/eremreset.h" 2>&1; hrc=$?
python3 "$REF" --flow 90 "$OUT/eremreset.gcode" >"$OUT/eremreset.m" 2>/dev/null; mrc=$?
# 715 * 0.9 = 643.5 -> 644 (remainder -0.5), then 715 at 100% - 0.5 = 714.5 -> 715
[ $hrc = 0 ] && [ $mrc = 0 ] && [ "$(steps_of "$OUT/eremreset.h")" = 1600,0,0,1359 ] && [ "$(steps_of "$OUT/eremreset.m")" = 1600,0,0,1359 ]
chk $? "flow 90% then M221 S100: E 644 + 715 = 1359 in harness and model ($(steps_of "$OUT/eremreset.h"), $(steps_of "$OUT/eremreset.m"))"

# 20. Number reader (Marlin 2.1.3 dec_to_float, patch 10). The harness must
#     use the tree's reader, and the model the same one.
[ "$("$H" --reader 2>/dev/null)" = "$TREE_READER" ]; chk $? "harness reads numbers with the tree's reader ($TREE_READER)"
grep -qx "replay reader=$TREE_READER" "$OUT/fix.txt"; chk $? "fixture replay reports reader=$TREE_READER"
# 167.78125 needs 8 significant digits. dec_to_float computes 16778125 / 1e5
# in binary32 = 167.781235f (0x1.4f8ffep+7); 167.781235f * 80 = 13422.499 ->
# 13422. strtof gives 167.78125f exactly, * 80 = 13422.5 -> 13423.
if [ "$TREE_READER" = dec_to_float ]; then hs=13422; else hs=13423; fi
for g in G0 G1; do
  run_pair "halfstep$g" "G90\nM82\n$g X167.78125 F600\n"
  both_steps "halfstep$g" "$hs,0,0,0" "$g X167.78125 F600 reads as the firmware does ($TREE_READER)"
done
# Steps only: the printed block length (mm, 3 decimals) is the model's own
# binary64 length and can differ from the planner's binary32 one in the last
# printed digit on long moves.
blocksteps(){ sed -n 's/^\(rblock [0-9]* steps=[0-9,-]*\) .*/\1/p; /^replay steps=/p' "$1"; }
run_pair halfstepback 'G90\nM82\nG1 X167.78125 F600\nG1 X0\nG1 X167.78125\n'
grep -c "^rblock [0-9]* steps=$hs,0,0,0 " "$OUT/halfstepback.h" | grep -qx 3; chk $? "harness: X167.78125 there, back and there again is $hs X steps each way"
diff <(blocksteps "$OUT/halfstepback.h") <(blocksteps "$OUT/halfstepback.m") >/dev/null; chk $? "model agrees on every block's steps for X167.78125 there and back"
# Corpus: 5-decimal X/Y/E coordinates (about 1 in 10 read one float step away
# from strtof), every block compared.
python3 - "$OUT/corpus.gcode" <<'PYC'
import random, sys
r = random.Random(20261207)
with open(sys.argv[1], 'w') as f:
    f.write('G90\nM82\nG1 F3000\n')
    e = 0.0
    for _ in range(300):
        e += r.randint(1, 50000) / 1e5
        f.write('G1 X%d.%05d Y%d.%05d E%.5f\n' % (r.randint(5, 215), r.randint(0, 99999), r.randint(5, 215), r.randint(0, 99999), e))
PYC
"$H" --gcode "$OUT/corpus.gcode" --blocks >"$OUT/corpus.h" 2>&1; hrc=$?
python3 "$REF" "$OUT/corpus.gcode" >"$OUT/corpus.m" 2>"$OUT/corpus.merr"; mrc=$?
[ $hrc = 0 ] && [ $mrc = 0 ]; chk $? "5-decimal corpus replays in harness and model (exit $hrc, $mrc)"
# Steps only, as above.
diff <(blocksteps "$OUT/corpus.h") <(blocksteps "$OUT/corpus.m") >/dev/null
chk $? "5-decimal corpus: every block's steps and the totals agree ($(steps_of "$OUT/corpus.h"))"
[ "$(grep -c '^rblock ' "$OUT/corpus.h")" = 300 ]; chk $? "5-decimal corpus: 300 blocks"

echo "NOTE: host simulation of the real planner; no hardware validation."
[ $fails = 0 ] && echo "RESULT: all checks passed" || echo "RESULT: $fails failure(s)"
[ $fails = 0 ]
