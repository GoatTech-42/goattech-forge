#!/usr/bin/env bash
# build-real.sh <marlin-tree> [out-dir] - compile Marlin's REAL planner.cpp
# and temperature.cpp against the host config in harness/config, then link
# them with harness/real/{main,stubs}.cpp into <out-dir>/harness-real.
# <marlin-tree> is the directory holding Marlin/ (the patched pinned tree).
# Works on a scratch copy so the tree is never modified. Host build only.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
TREE="${1:?usage: $0 <marlin-tree> [out-dir]}"
OUT="${2:-$HERE/build-real}"
CXX="${CXX:-c++}"
[ -f "$TREE/Marlin/src/module/planner.cpp" ] || { echo "no Marlin/src/module/planner.cpp under $TREE" >&2; exit 1; }
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
# Copy with -L so every symlink (the Marlin/ root, Configuration*.h, anything
# else) becomes a regular file in the scratch tree; the overlay below can then
# never write through a link into the caller's tree.
cp -RL "$TREE/Marlin" "$W/Marlin"
if [ -n "$(find "$W/Marlin" -type l -print -quit)" ]; then
  echo "scratch copy of $TREE/Marlin still contains symlinks; refusing to overlay" >&2; exit 1
fi
# Marlin's include chain uses Marlin/Config.h instead of Configuration*.h when
# it exists, so drop any caller Config.h from the scratch copy (only there).
rm -f "$W/Marlin/Config.h"
for c in Configuration.h Configuration_adv.h; do
  rm -f "$W/Marlin/$c"
  cp "$HERE/config/$c" "$W/Marlin/$c"
  if [ -e "$TREE/Marlin/$c" ] && [ "$W/Marlin/$c" -ef "$TREE/Marlin/$c" ]; then
    echo "scratch $c is the caller's file; refusing to build" >&2; exit 1
  fi
done
cd "$W"
# Number reader: the replay reads G-code numbers with the tree's own reader.
# A tree with 2.1.3's dec_to_float() (patch 10) gets that code, copied from its
# parser.cpp; an older tree reads with strtof(), as its parser.h does.
python3 - "$W/Marlin/src/gcode/parser.cpp" "$W/tree_reader.inc" <<'PY2'
import sys
c = open(sys.argv[1]).read()
a = '// Skip spaces and read the sign.'
body = ''
if 'GCodeParser::dec_to_float(' in c:
    i = c.index(a); body = c[i:c.index('/**', i)].replace('GCodeParser::', '')
    assert 'float dec_to_float(const char *p)' in body, 'dec_to_float not found in the tree'
open(sys.argv[2], 'w').write(('#define FORGE_TREE_DEC_TO_FLOAT 1\n' if body else '#define FORGE_TREE_DEC_TO_FLOAT 0\n') + body)
PY2
echo "number reader: $(grep -q 'FORGE_TREE_DEC_TO_FLOAT 1' "$W/tree_reader.inc" && echo dec_to_float || echo strtof)"
# Flags and the compiler command are arrays so paths with spaces stay whole.
read -r -a CXXCMD <<<"$CXX"
FLAGS=(-std=gnu++17 -O1 -w -D__PLAT_LINUX__ -DHAL_PATH=src/HAL
  -I"$W" -I"$W/Marlin" -I"$W/Marlin/src" -I"$W/Marlin/src/HAL/LINUX/include" -I"$HERE/real")
pids=()
for src in "$W/Marlin/src/module/planner.cpp" "$W/Marlin/src/module/temperature.cpp" "$HERE/real/stubs.cpp" "$HERE/real/main.cpp"; do
  o="$W/$(basename "$src" .cpp).o"
  ( "${CXXCMD[@]}" "${FLAGS[@]}" -c "$src" -o "$o" && echo "compiled $(basename "$src")" ) & pids+=("$!")
done
rc=0; for p in "${pids[@]}"; do wait "$p" || rc=1; done
[ "$rc" = 0 ] || { echo "compile failed" >&2; exit 1; }
# main.cpp and stubs.cpp #error without the host config markers; check the two
# Marlin modules too by preprocessing them with the same flags.
for src in "$W/Marlin/src/module/planner.cpp" "$W/Marlin/src/module/temperature.cpp"; do
  m="$("${CXXCMD[@]}" "${FLAGS[@]}" -dM -E "$src" | grep -cE '^#define FORGE_HOST_HARNESS_CONFIG(_ADV)? 1$' || true)"
  [ "$m" = 2 ] || { echo "$(basename "$src") was not preprocessed with harness/config" >&2; exit 1; }
  echo "host config marker present in $(basename "$src")"
done
"${CXXCMD[@]}" "$W/main.o" "$W/stubs.o" "$W/planner.o" "$W/temperature.o" -o "$OUT/harness-real" -lm
echo "linked $OUT/harness-real"
