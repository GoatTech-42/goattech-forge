#!/usr/bin/env bash
# Manual PID editor floor (DWIN Control > Temperature > manual PID). Port-specific code:
# Marlin 2.1.3's DWIN_CREALITY_LCD has no manual PID editor, so there is no
# upstream copy to compare with. Builds the tree's own editor on the host.
# Usage: test-manual-pid.sh <patched-marlin-tree>
# Host simulation only, not run on hardware.
set -uo pipefail
[ "$#" -eq 1 ] || { echo "usage: $0 <patched-marlin-tree>" >&2; exit 2; }
TREE="$1"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DWIN="$TREE/Marlin/src/lcd/dwin/creality/dwin.cpp"
[ -f "$DWIN" ] || { echo "FAIL: no $DWIN"; exit 1; }
OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
read -r -a CXXCMD <<<"${CXX:-c++}"

extract() { # extract <dwin.cpp> <out>
  python3 - "$1" "$2" <<'PY'
import sys
s = open(sys.argv[1], encoding='utf-8', errors='replace').read()
def piece(start, end):
    assert s.count(start) == 1, 'unexpected boundary: ' + start
    i = s.index(start)
    j = s.index(end, i)
    return s[i:j]
parts = [
    piece('template <typename T>\ninline bool Apply_Encoder(', '\n//'),
    piece('static void Set_HM_Value_PID(uint8_t row)\n{', '\nvoid HMI_HM_PID_Value_Set()'),
    piece('void HMI_HM_PID_Value_Set() // Manually set pid value\n{', '\n// Automatically set pid value'),
]
open(sys.argv[2], 'w').write('\n'.join(parts))
PY
}

run() { # run <editor.cpp> <log>
  cp "$1" "$OUT/editor.cpp"
  "${CXXCMD[@]}" -std=c++17 -O1 -I"$OUT" "$ROOT/tests/manual-pid-driver.cpp" -o "$OUT/driver" > "$OUT/build.log" 2>&1 \
    || { cat "$OUT/build.log"; echo "FAIL: manual_pid: driver build"; return 2; }
  "$OUT/driver" > "$2" 2>&1
}

extract "$DWIN" "$OUT/editor-tree.cpp" || { echo "FAIL: manual_pid: could not extract the editor from $DWIN"; exit 1; }
run "$OUT/editor-tree.cpp" "$OUT/tree.log"; rc=$?
cat "$OUT/tree.log"
fail=$(grep -c '^FAIL' "$OUT/tree.log")
pass=$(grep -c '^PASS' "$OUT/tree.log")
[ $((pass+fail)) -eq 31 ] || { echo "FAIL: manual_pid: expected 31 checks, got $pass passed + $fail failed"; exit 1; }

# When the tree has the floor, removing it must be caught (the checks are not vacuous).
if [ $rc -eq 0 ]; then
  python3 - "$OUT/editor-tree.cpp" "$OUT/editor-mutant.cpp" <<'PY'
import sys
s = open(sys.argv[1]).read()
line = '      NOLESS(HMI_ValueStruct.HM_PID_Temp_Value, 0); // no negative PID gains\n'
assert s.count(line) == 1, 'confirm-path floor not found'
s = s.replace(line, '')
line2 = '    NOLESS(HMI_ValueStruct.HM_PID_Temp_Value, 0); // no negative PID gains\n'
assert s.count(line2) == 1, 'turn-path floor not found'
open(sys.argv[2], 'w').write(s.replace(line2, ''))
PY
  [ $? -eq 0 ] || { echo "FAIL: manual_pid: floor lines not found for the mutant check"; exit 1; }
  run "$OUT/editor-mutant.cpp" "$OUT/mutant.log"; mrc=$?
  if [ $mrc -eq 1 ] && [ "$(grep -c '^FAIL' "$OUT/mutant.log")" -eq 24 ]; then
    echo "PASS: manual_pid: removing both floor lines is caught (24 checks fail)"
  else
    echo "FAIL: manual_pid: removing the floor was not caught as expected (exit $mrc, $(grep -c '^FAIL' "$OUT/mutant.log") failed)"
    rc=1
  fi
fi
echo "manual pid: $(grep -c '^PASS' "$OUT/tree.log") passed, $fail failed"
[ $rc -eq 0 ]
