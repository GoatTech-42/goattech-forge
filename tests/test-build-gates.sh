#!/usr/bin/env bash
# Build and CI gate contract: each gate must fail when what it guards is wrong.
# Usage: test-build-gates.sh <upstream-marlin-clone>
# The clone only needs the C13 and C14 pinned commits (the CI tree has both).
# Every case runs on a temporary copy of this repo. build.sh runs with a stub
# PlatformIO that refuses to build, so no firmware is ever compiled; reaching
# "Building env" means the staging gates let the tree through.
set -uo pipefail
[ "$#" -eq 1 ] || { echo "usage: $0 <upstream-marlin-clone>" >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UP="$(cd "$1" && pwd)" || { echo "no upstream clone at $1" >&2; exit 2; }
for b in C13 C14; do
  c=$(grep -m1 "^${b}_COMMIT=" "$ROOT/build.sh" | cut -d'"' -f2)
  git -C "$UP" cat-file -e "$c^{commit}" 2>/dev/null || { echo "upstream clone lacks the $b pin $c" >&2; exit 2; }
done
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
printf '#!/bin/sh\necho "STUB PIO: firmware build refused" >&2\nexit 97\n' > "$W/bin/pio"
chmod +x "$W/bin/pio"
pass=0; fail=0
chk() { if [ "$2" -eq 0 ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1"; fail=$((fail+1)); fi; }

# fresh <name>: a copy of the repo whose build.sh clones the local upstream
fresh() {
  local d="$W/$1"; rm -rf "$d"; mkdir -p "$d"
  cp -R "$ROOT/build.sh" "$ROOT/patches" "$ROOT/scripts" "$ROOT/tests" "$d/"
  mkdir -p "$d/.github/workflows"; cp "$ROOT/.github/workflows/"*.yml "$d/.github/workflows/"
  python3 - "$d/build.sh" "$UP" <<'PY'
import sys
p, up = sys.argv[1:]
t = open(p).read()
old = 'UPSTREAM_URL="https://github.com/navaismo/Marlin_bugfix_2.1_E3V3SE.git"'
assert t.count(old) == 1, 'UPSTREAM_URL line changed'
open(p, 'w').write(t.replace(old, 'UPSTREAM_URL="%s"' % up))
PY
  echo "$d"
}
# stage <dir> <board> [args]: run build.sh there; prints its log, returns its exit code
stage() { local d=$1; shift; ( cd "$d" && PATH="$W/bin:$PATH" bash ./build.sh "$@" ) > "$d/stage.log" 2>&1; }
reached_build() { grep -q '^Building env ' "$1/stage.log"; }
pin() { # pin <dir> <var> <new value>
  python3 - "$1/build.sh" "$2" "$3" <<'PY'
import re, sys
p, var, val = sys.argv[1:]
t = open(p).read()
t2, n = re.subn(r'^%s="[0-9a-f]{64}"$' % re.escape(var), '%s="%s"' % (var, val), t, flags=re.M)
assert n == 1, var
open(p, 'w').write(t2)
PY
}
verify_pins() { ( cd "$1" && python3 scripts/verify-patch-pins.py ) > "$1/verify.log" 2>&1; }

# 1. The clean chain stages on both boards (sanity for every case below).
for b in c13 c14; do
  d=$(fresh clean-$b); stage "$d" $b; reached_build "$d"; chk "clean chain stages on $b" $?
done
d=$(fresh clean-verify); verify_pins "$d"; chk "verify-patch-pins passes on the clean repo" $?

# 2. CI must run build.sh's own staging gates (content pins and file list) on
#    each board, without PlatformIO. A wrong content pin breaks every build,
#    so CI has to go red on it too.
d=$(fresh stageonly-$RANDOM)
stage "$d" c13 --stage-only; rc=$?
[ $rc -eq 0 ] && grep -q '^Stage only: ' "$d/stage.log" && ! reached_build "$d" && ! grep -q 'STUB PIO' "$d/stage.log"
chk "build.sh --stage-only verifies the staged tree and stops before PlatformIO" $?
pin "$d" EXPECTED_SETTINGSCPP_SHA256 "$(printf '0%.0s' {1..64})"; rm -rf "$d/.build"
stage "$d" c13 --stage-only; [ $? -ne 0 ] && grep -q 'post-patch worktree content mismatch' "$d/stage.log"
chk "build.sh --stage-only fails on a wrong content pin" $?
grep -qxF '          bash build.sh "${{ matrix.board }}" --stage-only' "$ROOT/.github/workflows/patch-chain-tests.yml"
chk "CI runs build.sh --stage-only for each matrix board" $?

# 3. A fresh stage must hold the same file list the reuse path holds: a pinned
#    patch that also writes an unlisted file must not reach the build.
for b in c13 c14; do
  d=$(fresh extra-$b)
  cat >> "$d/patches/forge-eeprom-init.patch" <<'EOF'
diff --git a/Marlin/src/forge_unlisted.h b/Marlin/src/forge_unlisted.h
new file mode 100644
index 0000000000000000000000000000000000000000..d00491fd7e5bb6fa28c517a0bb32b8b506539d4d
--- /dev/null
+++ b/Marlin/src/forge_unlisted.h
@@ -0,0 +1 @@
+1
EOF
  pin "$d" EXPECTED_PATCH21_SHA256 "$(sha256sum "$d/patches/forge-eeprom-init.patch" | cut -d' ' -f1)"
  stage "$d" $b; ! reached_build "$d" && grep -q 'ERROR: ' "$d/stage.log"
  chk "fresh $b stage refuses a file the pinned file list does not hold" $?
  grep -E '^(ERROR|Building env|Applied Forge patch patches/forge-eeprom-init)' "$d/stage.log" | sed 's/^/  /'
done

# 4. verify-patch-pins must see every patch build.sh could apply or carry.
d=$(fresh extra-decl)
python3 - "$d/build.sh" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
import re
n = max(int(m) for m in re.findall(r'^EXPECTED_PATCH(\d+)_SHA256=', t, re.M))
k = 'EXPECTED_PATCH%d_SHA256=' % n
i = t.index('\n', t.index(k)) + 1
t = t[:i] + 'FORGE_PATCH{0}="patches/forge-unchecked.patch"\nEXPECTED_PATCH{0}_SHA256="{1}"\n'.format(n + 1, '0' * 64) + t[i:]
open(p, 'w').write(t)
PY
: > "$d/patches/forge-unchecked.patch"
verify_pins "$d"; [ $? -ne 0 ] && grep -q "declared past" "$d/verify.log"; chk "verify-patch-pins rejects a patch declaration past its count" $?
d=$(fresh orphan); cp "$d/patches/forge-eeprom-init.patch" "$d/patches/forge-orphan.patch"
verify_pins "$d"; [ $? -ne 0 ] && grep -q "patch file not pinned" "$d/verify.log"; chk "verify-patch-pins rejects a patch file build.sh does not pin" $?

# 5. Every test script in tests/ must run in CI.
d=$(fresh ci-missing-test)
python3 - "$d/.github/workflows/patch-chain-tests.yml" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read()
line = '          bash tests/test-eeprom-init.sh "$T"\n'
assert t.count(line) == 1
open(p, 'w').write(t.replace(line, ''))
PY
verify_pins "$d"; [ $? -ne 0 ] && grep -q "CI does not run tests/test-eeprom-init.sh" "$d/verify.log"; chk "verify-patch-pins rejects a test script CI does not run" $?
missing=0
for t in "$ROOT"/tests/test-*.sh; do
  grep -qE "^( +| +(- )?run: )bash tests/$(basename "$t")( |$)" "$ROOT/.github/workflows/patch-chain-tests.yml" || { echo "  not run in CI: $(basename "$t")"; missing=1; }
done
chk "CI runs every tests/test-*.sh in this repo" $missing

# 6. CI actions and runner image must be pinned.
d=$(fresh ci-unpinned)
sed -i -E 's|uses: actions/checkout@[^ ]+.*$|uses: actions/checkout@v4|' "$d/.github/workflows/patch-chain-tests.yml"
verify_pins "$d"; [ $? -ne 0 ] && grep -q "not pinned to a commit" "$d/verify.log"; chk "verify-patch-pins rejects an action not pinned to a commit" $?
d=$(fresh ci-latest)
sed -i -E 's|runs-on: .*$|runs-on: ubuntu-latest|' "$d/.github/workflows/patch-chain-tests.yml"
verify_pins "$d"; [ $? -ne 0 ] && grep -q "runner image not pinned" "$d/verify.log"; chk "verify-patch-pins rejects a floating -latest runner image" $?

echo "build gates: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
