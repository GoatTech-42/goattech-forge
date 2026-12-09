#!/usr/bin/env bash
# GoatTech firmware build for the Ender-3 V3 SE.
#
# Overlay model: this repo vendors no Marlin source. The script clones the
# pinned upstream navaismo Marlin 2.1 port, applies the minimal GoatTech
# branding diff plus the pinned Forge patch set (DWIN FT-Motion shaping menu,
# #74 SD-close guard, diagnostics start guard, config restore, diagnostics
# plate generator, diagnostics menu / review screen, planner E step
# remainder, fan kickstart resync, per-call homing current, G-code number
# parsing, queue command fetch, extruder-only moves, post-load purge length,
# G30 homing check, heater watch hand-off, pause temperature wait, M109/M190
# settle wait, FT Motion shaper gains, SD abort G-code, shared stepper
# enable pin, EEPROM init fallback, manual PID editor floor), and builds
# exactly one binary for
# exactly one board.
#
# Safety gate: build only the target matching the printer's physically
# confirmed mainboard label and MCU. A compiled binary is not a validated
# binary. The printer owner performs any flash, by their own decision.
set -euo pipefail

UPSTREAM_URL="https://github.com/navaismo/Marlin_bugfix_2.1_E3V3SE.git"
C13_BRANCH="c13_sd"
C13_COMMIT="efc211e87aa74c16587cc6f15899b3206aa3295c"
C13_ENV="STM32F103RET6_creality"
C14_BRANCH="c14_sd"
C14_COMMIT="14c5165729684b7b87282f6d25c1239b6569d9e3"
C14_ENV="STM32F401RE_creality"
GOATTECH_VERSION="0.5.0"

# Forge patch set, pinned by full-content hash. Never bypassed: a patch file
# whose bytes differ from this hash stops the build.
FORGE_PATCH="patches/forge-dwin-input-shaping-menu.patch"
EXPECTED_PATCH_SHA256="7e73818d9119f87655feaf5532c83770e2bece20f505396ff42eb3f1a1b0c576"
# Patch 2: issue #74 SD-close guard (applied after the menu patch, same strict pin)
FORGE_PATCH2="patches/forge-74-sdclose-guard.patch"
EXPECTED_PATCH2_SHA256="99e96511b52520bce35d9ed6d72d54cc8918902cdfa5a67140c02a49d031801f"
# Patch 3: Forge diagnostics start guard (applied after the #74 patch, same strict pin)
FORGE_PATCH3="patches/forge-diag-startguard.patch"
EXPECTED_PATCH3_SHA256="4e630368d80d1e1df24b2fc64e37069b18cdd32eb51c0b974841181573a4ede4"
# Patch 4: config restore to the krasnaya_4 baseline (S_CURVE_ACCELERATION + LIN_ADVANCE)
FORGE_PATCH4="patches/forge-config-restore.patch"
EXPECTED_PATCH4_SHA256="47c5fe85488ae6a3ca13746645ee47a239d600adac90096b48d75e04217d31d4"
# Patch 5: Forge diagnostics phase-1 plate generator (applied after the config restore, same strict pin)
FORGE_PATCH5="patches/forge-diag-generator.patch"
EXPECTED_PATCH5_SHA256="0ecad55fc6c60dedf57e14c8a4a229e06e0dbab64eae255845d16969b640fc44"
# Patch 6: Forge diagnostics menu / review screen (applied after the generator, same strict pin)
FORGE_PATCH6="patches/forge-diag-menu.patch"
EXPECTED_PATCH6_SHA256="e9da35d93df76c5dfbd28d575fd93bc0ec0881a58cf8c57b5594bfe9830c3132"
# Patch 7: planner E step remainder from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH7="patches/forge-e-step-remainder.patch"
EXPECTED_PATCH7_SHA256="fd8d37c6618a03d3860a7ea5020e79c5dfec4003d72e421856d74fd6b7f7eb02"
# Patch 8: fan kickstart resync from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH8="patches/forge-fan-kickstart-resync.patch"
EXPECTED_PATCH8_SHA256="be8683fbc7a1741949109b7cc6457baba0f405cc7a41c7debf7dbded367d44a3"
# Patch 9: per-call homing current save/restore from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH9="patches/forge-homing-current-per-call.patch"
EXPECTED_PATCH9_SHA256="ece18d4b41e29dba3ccd342a8d09488bca1627160fdfce4fa578d9bcb77975c5"
# Patch 10: G-code number parsing (dec_to_long/ulong/float) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH10="patches/forge-parser-numbers.patch"
EXPECTED_PATCH10_SHA256="b97a0b6f0c3d312f9e6226d7a96acf6e6c18b95830f9c47584eb3d306bfbafb9"
# Patch 11: G-code queue command fetch/enqueue (queue.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH11="patches/forge-queue-fetch.patch"
EXPECTED_PATCH11_SHA256="ad8f57ed0647dd2cb033c48e104b9a91b61a9a8e3778c2a4b8a9ae8a901c076f"
# Patch 12: extruder-only moves (Planner::buffer_e_move, Motion::unscaled_e_move noreset) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH12="patches/forge-unscaled-e-move.patch"
EXPECTED_PATCH12_SHA256="d4eef9e1421953a1cc8e606124f6ccd87d3c580ac828bed20fc2518e9d16c1ce"
# Patch 13: post-load purge length in load_filament() (pause.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH13="patches/forge-pause-purge.patch"
EXPECTED_PATCH13_SHA256="ce55ad053ab6d0c832b135b43a5283ebdf510a30c29fae4a9d61b73516ba3a6b"
# Patch 14: G30 requires homing first (gcode/probe/G30.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH14="patches/forge-g30-home-first.patch"
EXPECTED_PATCH14_SHA256="380655cb9782851d2e76cc7f1fd0b66cacecb02c6f0c07d068459c2c62a2c650"
# Patch 15: heater watch hands off to thermal runaway protection (module/temperature.h, temperature.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH15="patches/forge-thermal-watch-handoff.patch"
EXPECTED_PATCH15_SHA256="0f6f4277e9f63e6f61d6d085dbff80d93d983fd5e42a2f456c9802ac09471995"
# Patch 16: pause temperature wait only waits for heating (feature/pause.cpp, module/temperature.h) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH16="patches/forge-pause-temp-wait.patch"
EXPECTED_PATCH16_SHA256="b976953ad9e35044888737f3eda3cdbadd817ef9aafd604b987f05ed48f23487"
# Patch 17: M109/M190 settle wait counts time already in range (module/temperature.h, temperature.cpp, inc/Conditionals-5-post.h, inc/SanityCheck.h) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH17="patches/forge-heater-settle.patch"
EXPECTED_PATCH17_SHA256="3aa4961c1a5d25d66cf41ca389384c7e23ce1c620f4ec1ab806cb7f5820fddc0"
# Patch 18: FT Motion 2HEI and MZV shaper gains (module/ft_motion/shaping.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH18="patches/forge-ftm-shaper-gains.patch"
EXPECTED_PATCH18_SHA256="6b605ca5dcd559cc95c1de91c11b48b4b45df61bcdad2a611053747114ad28c0"
# Patch 19: SD abort G-code queued with enqueue_now() and the position reported (MarlinCore.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH19="patches/forge-sd-abort-gcode.patch"
EXPECTED_PATCH19_SHA256="91bf26097af9c3e88710d629ad9e725bf1c55060556d489eb915d19042c4b66c"
# Patch 20: axes sharing a just-disabled stepper ENA pin are marked untrusted (module/stepper.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH20="patches/forge-shared-enable-trust.patch"
EXPECTED_PATCH20_SHA256="85ee92f60ca7eda63920be9393481d1242d4021ff6f427d550326d9038f95be4"
# Patch 21: EEPROM init fallback in MarlinSettings::load() (module/settings.cpp) from Marlin 2.1.3 (applied last, same strict pin)
FORGE_PATCH21="patches/forge-eeprom-init.patch"
EXPECTED_PATCH21_SHA256="87f88b6835d84d49c784479deef03ee397a5ab1b07a18db71b89b858d8fced58"
# Patch 22: manual PID editor never applies a negative gain (lcd/dwin/creality/dwin.cpp, port-specific code with no 2.1.3 counterpart; applied last, same strict pin)
FORGE_PATCH22="patches/forge-manual-pid-floor.patch"
EXPECTED_PATCH22_SHA256="b887c0e8721696110566458f552056af89746581a230ea7293e0f9c14060d83d"
# Full-content hashes of every file the patches touch, after applying the
# full pinned patch chain to the pinned upstream source. Identical for both boards
# (the patched files are byte-identical across the two pins).
EXPECTED_ADV_SHA256="f7d60f5273e82b28c6ed34af506fb11faef0df0cea1cc3984084606fb1dbed60"
EXPECTED_CARDREADER_SHA256="d21515e3650c9c97bb8494bd95c48f7ad54f9b9611c5858a877df5d89608048b"
EXPECTED_FORGEDIAGH_SHA256="c348e7a0a5a899689818ed0c3f05727c50e000b619914d4d5a625900b26d6729"
EXPECTED_FORGEDIAGCPP_SHA256="505c4eda1f357a26f8df47d75f212aedf17606ee6e81cc6aaad7b78c0f097455"
EXPECTED_DWINCPP_SHA256="39efc39644d15d58072ab37ee1a891058a994511c2267c310d893ca9133b17e7"
EXPECTED_DWINH_SHA256="9e9c4bee320819789f4f1af70da05761c7182012fe32ba222b20fd4c161f3476"
EXPECTED_LANGEN_SHA256="e3c389755f03beceb4edc995ea071c32c022ddfb47681d2c2252c2102cb7be25"
EXPECTED_PLANNERCPP_SHA256="1c9b388ddf04dc8c8d56dd5e66ac6d59da976c8ec1d3ef53fc9af3b050393434"
EXPECTED_PLANNERH_SHA256="3a173517a434c042d6b014384f65083963aa8c9c45ee2462d0027a6729a9fa39"
EXPECTED_FANSH_SHA256="7246b61509efd43f2f35583bf133e9dc7528e86d75ac551901f41ad9448ea1e0"
EXPECTED_FTMSHAPINGCPP_SHA256="d4683df3026bc19b936b2634c11eeb6848965088c6dccbc84e9c4862cfc6cd8d"
EXPECTED_MARLINCORECPP_SHA256="dbb73e7b869460738f8003147abd8d8eae8df8e81a886e211a1e6b6f04024ec2"
EXPECTED_STEPPERCPP_SHA256="8e7036d141fc06a686f85d5737e3ce704cd7d99987c83565ad1f7c0db6b829fb"
EXPECTED_SETTINGSCPP_SHA256="b7ffa714d75a5394f211bc66f5182da9e19a1948fd9340acbbfc0ab381319a1e"
EXPECTED_MILLIS_SHA256="bcb1a6ba68526727fa895bacb4703b5a0add48bd1522c3e89f4ae9fa840b9080"
EXPECTED_MMU3MARLIN1_SHA256="3ebd957a174eba5a932a40e80d1f08c5a29df54afd74dd69f4f975a9b1246c73"
EXPECTED_PAUSECPP_SHA256="8cd85042ba9060b2f3afc73306a0c1781b1e4d42c57c738371394ed227dae77e"
EXPECTED_TMCUTILH_SHA256="e7769d6b55d6f0dc2d30c57e5c8036c93029f85e35f2924997758e921579400d"
EXPECTED_PARSERCPP_SHA256="d2350ff07b86882bed65bad195ad384d0d8e9b4196424fb11bb5cbd852f157db"
EXPECTED_PARSERH_SHA256="34060cc86a13266df627ddad7b610ea450fab19813bc3388a98afee5d3003239"
EXPECTED_QUEUECPP_SHA256="92b946a245c53b091c434a8707ec1d8cb5308d574aba40bc7a65c53ec296e46e"
EXPECTED_G30CPP_SHA256="bd3346c282613da197280abcdc30fb4e2eaf550129bad7e6ae493d35d9e813d9"
EXPECTED_G28CPP_SHA256="3773c138c53edeec80e4292e96f5ef2e8a5c4a790bb01a56a56872073eb5dec2"
EXPECTED_DELTACPP_SHA256="112e88c6ca15bdd13f8fcb17ce677503c687bd589ebf34aeb3b402bd0c0656e4"
EXPECTED_MOTIONCPP_SHA256="5d40c97974abfa9adf56bd2105d76092d414d9eb0234bc33334061de1591cc58"
EXPECTED_MOTIONH_SHA256="d6929827d0f4d325c45fcb7af703d011861e869081ff4223cbc530d046a5dd40"
EXPECTED_PROBECPP_SHA256="4bc98fc381ddae8d114343cb144638f0cb09a23d8e485e01b052302597d628de"
EXPECTED_TEMPERATURECPP_SHA256="87738c1765428f31f543e391e425d723a918b85a30b8139c1e561a35af87fac3"
EXPECTED_TEMPERATUREH_SHA256="eaf40800dde257ddea34a0d64634e42674c5ad95f2ce3f32d40feaade3d646c9"
EXPECTED_CONDPOST_SHA256="bde851d2530ab8ccb3347e15672caec15f86d7a26cc345706a780bad5409ba61"
EXPECTED_SANITYCHECK_SHA256="81d64fdd3e0df7adddc3e16bbcc1130e337d2953f4916a26a9564bda570598c0"
EXPECTED_SCARACPP_SHA256="d4cc35fa59d69b1d9e7522ea4a7a5e73cab2c968b83fedb709e4ba768b0ad20c"

fail() { echo "ERROR: $*" >&2; exit 1; }

# --stage-only stages and verifies the tree exactly as a build would, then
# stops before PlatformIO (CI runs it on both boards; no firmware is built).
STAGE_ONLY=0
if [ $# -eq 2 ] && [ "$2" = "--stage-only" ]; then
  STAGE_ONLY=1
elif [ $# -ne 1 ]; then
  fail "Usage: $0 c13|c14 [--stage-only]"
fi
case "$1" in
  c13)
    BOARD=c13; BRANCH="$C13_BRANCH"; COMMIT="$C13_COMMIT"; ENV_NAME="$C13_ENV"
    EXPECTED_CFG_SHA256="53e4411f7110ce2b121c6fa10f8fc794ab264b26582f50bf2221efb940b1eed4"
    SD_NOTE="C13 (GD32F303RET6): copy the .bin onto the SD card root. Use a unique name per flash attempt if the bootloader ignores a repeated one."
    ;;
  c14)
    BOARD=c14; BRANCH="$C14_BRANCH"; COMMIT="$C14_COMMIT"; ENV_NAME="$C14_ENV"
    EXPECTED_CFG_SHA256="76411607e83dbbf6c4d38e5bf63c3f5c272dd562b11d9ac1fe6dfee50d285853"
    SD_NOTE="C14 (STM32F401RET6): place the .bin inside a folder named STM32F4_UPDATE on the SD card."
    ;;
  *) fail "Unknown board '$1'. Expected c13 or c14." ;;
esac

command -v git >/dev/null || fail "git not found"
if [ "$STAGE_ONLY" -eq 0 ]; then
  command -v pio >/dev/null || command -v platformio >/dev/null || fail "PlatformIO not found (pip install platformio)"
  PIO=$(command -v pio || command -v platformio)
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_FILE="$SCRIPT_DIR/$FORGE_PATCH"

cat <<BANNER
GoatTech build for Ender-3 V3 SE, board target: $BOARD
Confirm before flashing anything:
  - mainboard silkscreen label matches this target (CR4NS200320C13 or CR4NS200320C14)
  - MCU part number matches (C13: GD32F303RET6, C14: STM32F401RET6)
  - a label alone is not proof; at least one C14-labelled unit shipped with a GD chip
BANNER

WORK=".build/$BOARD"
SRC="$WORK/src"
CFG="$SRC/Marlin/Configuration.h"

AUTHOR_OLD='#define STRING_CONFIG_H_AUTHOR "Marlin, Creality, Kraplax & Navaismo" // Original author or contributor.'
AUTHOR_NEW='#define STRING_CONFIG_H_AUTHOR "GoatTech build of Marlin by Creality, Kraplax \& Navaismo" // Original author or contributor.'
NAME_OLD='#define CUSTOM_MACHINE_NAME "Ender-3 V3 SE"'
NAME_NEW='#define CUSTOM_MACHINE_NAME "GoatTech Ender-3 V3 SE"'

# sha256 of a file under the staged source tree
tree_sha256() { sha256sum "$SRC/$1" | cut -d' ' -f1; }

# Verify every file the build depends on beyond the pin itself: branding
# target plus every file the Forge patch chain rewrites, each by full-content
# hash. Deterministic because pin + patch bytes are both pinned.
verify_worktree_files() {
  [ "$(tree_sha256 Marlin/Configuration.h)" = "$EXPECTED_CFG_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/Configuration_adv.h)" = "$EXPECTED_ADV_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/MarlinCore.cpp)" = "$EXPECTED_MARLINCORECPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/core/millis_t.h)" = "$EXPECTED_MILLIS_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/feature/mmu3/mmu3_marlin1.cpp)" = "$EXPECTED_MMU3MARLIN1_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/feature/pause.cpp)" = "$EXPECTED_PAUSECPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/feature/tmc_util.h)" = "$EXPECTED_TMCUTILH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/gcode/calibrate/G28.cpp)" = "$EXPECTED_G28CPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/gcode/parser.cpp)" = "$EXPECTED_PARSERCPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/gcode/parser.h)" = "$EXPECTED_PARSERH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/gcode/probe/G30.cpp)" = "$EXPECTED_G30CPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/gcode/queue.cpp)" = "$EXPECTED_QUEUECPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/inc/Conditionals-5-post.h)" = "$EXPECTED_CONDPOST_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/inc/SanityCheck.h)" = "$EXPECTED_SANITYCHECK_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/lcd/dwin/creality/dwin.cpp)" = "$EXPECTED_DWINCPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/lcd/dwin/creality/dwin.h)" = "$EXPECTED_DWINH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/lcd/language/language_en.h)" = "$EXPECTED_LANGEN_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/delta.cpp)" = "$EXPECTED_DELTACPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/fans.h)" = "$EXPECTED_FANSH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/ft_motion/shaping.cpp)" = "$EXPECTED_FTMSHAPINGCPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/motion.cpp)" = "$EXPECTED_MOTIONCPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/motion.h)" = "$EXPECTED_MOTIONH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/planner.cpp)" = "$EXPECTED_PLANNERCPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/planner.h)" = "$EXPECTED_PLANNERH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/probe.cpp)" = "$EXPECTED_PROBECPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/scara.cpp)" = "$EXPECTED_SCARACPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/settings.cpp)" = "$EXPECTED_SETTINGSCPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/stepper.cpp)" = "$EXPECTED_STEPPERCPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/temperature.cpp)" = "$EXPECTED_TEMPERATURECPP_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/module/temperature.h)" = "$EXPECTED_TEMPERATUREH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/sd/cardreader.cpp)" = "$EXPECTED_CARDREADER_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/e3v3se/forge_diag.h)" = "$EXPECTED_FORGEDIAGH_SHA256" ] || return 1
  [ "$(tree_sha256 Marlin/src/e3v3se/forge_diag.cpp)" = "$EXPECTED_FORGEDIAGCPP_SHA256" ] || return 1
}

EXPECTED_PORCELAIN=" M Marlin/Configuration.h
 M Marlin/Configuration_adv.h
 M Marlin/src/MarlinCore.cpp
 M Marlin/src/core/millis_t.h
 M Marlin/src/feature/mmu3/mmu3_marlin1.cpp
 M Marlin/src/feature/pause.cpp
 M Marlin/src/feature/tmc_util.h
 M Marlin/src/gcode/calibrate/G28.cpp
 M Marlin/src/gcode/parser.cpp
 M Marlin/src/gcode/parser.h
 M Marlin/src/gcode/probe/G30.cpp
 M Marlin/src/gcode/queue.cpp
 M Marlin/src/inc/Conditionals-5-post.h
 M Marlin/src/inc/SanityCheck.h
 M Marlin/src/lcd/dwin/creality/dwin.cpp
 M Marlin/src/lcd/dwin/creality/dwin.h
 M Marlin/src/lcd/language/language_en.h
 M Marlin/src/module/delta.cpp
 M Marlin/src/module/fans.h
 M Marlin/src/module/ft_motion/shaping.cpp
 M Marlin/src/module/motion.cpp
 M Marlin/src/module/motion.h
 M Marlin/src/module/planner.cpp
 M Marlin/src/module/planner.h
 M Marlin/src/module/probe.cpp
 M Marlin/src/module/scara.cpp
 M Marlin/src/module/settings.cpp
 M Marlin/src/module/stepper.cpp
 M Marlin/src/module/temperature.cpp
 M Marlin/src/module/temperature.h
 M Marlin/src/sd/cardreader.cpp
?? Marlin/src/e3v3se/forge_diag.cpp
?? Marlin/src/e3v3se/forge_diag.h"

# Reuse a staged tree only when the pin holds AND the worktree is exactly
# "pinned source + branding patch + pinned Forge patch", proven three ways
# (a freshly staged tree must pass the same three checks before it builds):
#   1. git status --porcelain is exactly the thirty-one expected modified files plus
#      the two untracked Forge diagnostics sources
#      (no other modified, staged or untracked entries);
#   2. each of the thirty-three files matches its full-content sha256;
#   3. no ignored entries outside .pio/ (upstream .gitignore can hide named
#      source/build inputs; only the PlatformIO output dir and reproducible
#      Python __pycache__ bytecode caches are exempt).
READY=0
if [ -d "$SRC/.git" ] && [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" = "$COMMIT" ]; then
  PORCELAIN=$(git -C "$SRC" status --porcelain)
  IGNORED_NONPIO=$(git -C "$SRC" status --porcelain --ignored | grep '^!!' | grep -v '^!! \.pio/' | grep -v '__pycache__/$' || true)
  if [ "$PORCELAIN" = "$EXPECTED_PORCELAIN" ] && [ -z "$IGNORED_NONPIO" ] && verify_worktree_files; then
    echo "Reusing staged upstream tree at $COMMIT (worktree verified: exact pinned source + branding + pinned Forge patch chain)"
    READY=1
  else
    echo "Staged tree differs from the pinned source beyond the known diffs; re-staging clean"
    rm -rf "$WORK"
  fi
fi
if [ ! -d "$SRC" ]; then
  mkdir -p "$WORK"
  echo "Cloning upstream $BRANCH @ $COMMIT"
  git clone --quiet "$UPSTREAM_URL" "$SRC"
  git -C "$SRC" checkout --quiet "$COMMIT"
  [ "$(git -C "$SRC" rev-parse HEAD)" = "$COMMIT" ] || fail "pinned commit checkout mismatch"
fi

if [ "$READY" -eq 0 ]; then
  # Branding diff (Configuration.h only).
  grep -qF "$AUTHOR_OLD" "$CFG" || fail "upstream author line changed; re-verify Configuration.h before branding"
  grep -qF "$NAME_OLD" "$CFG" || fail "upstream machine-name line changed; re-verify Configuration.h before branding"
  sed -i "s|$AUTHOR_OLD|$AUTHOR_NEW|" "$CFG"
  sed -i "s|$NAME_OLD|$NAME_NEW|" "$CFG"
  grep -qF 'GoatTech build of Marlin' "$CFG" || fail "branding did not apply (author)"
  grep -qF 'GoatTech Ender-3 V3 SE' "$CFG" || fail "branding did not apply (machine name)"

  # Forge patch set: pinned by full-content hash, no bypass path.
  [ -f "$PATCH_FILE" ] || fail "Forge patch missing: $PATCH_FILE"
  ACTUAL_PATCH_SHA256=$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH_SHA256" = "$EXPECTED_PATCH_SHA256" ] \
    || fail "Forge patch content mismatch (got $ACTUAL_PATCH_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE" || fail "Forge patch does not apply cleanly to the pinned source"
  git -C "$SRC" apply "$PATCH_FILE"
  echo "Applied Forge patch $FORGE_PATCH (sha256 $EXPECTED_PATCH_SHA256)"
  PATCH_FILE2="$SCRIPT_DIR/$FORGE_PATCH2"
  [ -f "$PATCH_FILE2" ] || fail "Forge patch 2 missing: $PATCH_FILE2"
  ACTUAL_PATCH2_SHA256=$(sha256sum "$PATCH_FILE2" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH2_SHA256" = "$EXPECTED_PATCH2_SHA256" ] \
    || fail "Forge patch 2 content mismatch (got $ACTUAL_PATCH2_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE2" || fail "Forge patch 2 does not apply cleanly on top of the menu patch"
  git -C "$SRC" apply "$PATCH_FILE2"
  echo "Applied Forge patch $FORGE_PATCH2 (sha256 $EXPECTED_PATCH2_SHA256)"
  PATCH_FILE3="$SCRIPT_DIR/$FORGE_PATCH3"
  [ -f "$PATCH_FILE3" ] || fail "Forge patch 3 missing: $PATCH_FILE3"
  ACTUAL_PATCH3_SHA256=$(sha256sum "$PATCH_FILE3" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH3_SHA256" = "$EXPECTED_PATCH3_SHA256" ] \
    || fail "Forge patch 3 content mismatch (got $ACTUAL_PATCH3_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE3" || fail "Forge patch 3 does not apply cleanly on top of the #74 patch"
  git -C "$SRC" apply "$PATCH_FILE3"
  echo "Applied Forge patch $FORGE_PATCH3 (sha256 $EXPECTED_PATCH3_SHA256)"
  PATCH_FILE4="$SCRIPT_DIR/$FORGE_PATCH4"
  [ -f "$PATCH_FILE4" ] || fail "Forge patch 4 missing: $PATCH_FILE4"
  ACTUAL_PATCH4_SHA256=$(sha256sum "$PATCH_FILE4" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH4_SHA256" = "$EXPECTED_PATCH4_SHA256" ] \
    || fail "Forge patch 4 content mismatch (got $ACTUAL_PATCH4_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE4" || fail "Forge patch 4 does not apply cleanly on top of the start-guard patch"
  git -C "$SRC" apply "$PATCH_FILE4"
  echo "Applied Forge patch $FORGE_PATCH4 (sha256 $EXPECTED_PATCH4_SHA256)"
  PATCH_FILE5="$SCRIPT_DIR/$FORGE_PATCH5"
  [ -f "$PATCH_FILE5" ] || fail "Forge patch 5 missing: $PATCH_FILE5"
  ACTUAL_PATCH5_SHA256=$(sha256sum "$PATCH_FILE5" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH5_SHA256" = "$EXPECTED_PATCH5_SHA256" ] \
    || fail "Forge patch 5 content mismatch (got $ACTUAL_PATCH5_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE5" || fail "Forge patch 5 does not apply cleanly on top of the config-restore patch"
  git -C "$SRC" apply "$PATCH_FILE5"
  echo "Applied Forge patch $FORGE_PATCH5 (sha256 $EXPECTED_PATCH5_SHA256)"
  PATCH_FILE6="$SCRIPT_DIR/$FORGE_PATCH6"
  [ -f "$PATCH_FILE6" ] || fail "Forge patch 6 missing: $PATCH_FILE6"
  ACTUAL_PATCH6_SHA256=$(sha256sum "$PATCH_FILE6" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH6_SHA256" = "$EXPECTED_PATCH6_SHA256" ] \
    || fail "Forge patch 6 content mismatch (got $ACTUAL_PATCH6_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE6" || fail "Forge patch 6 does not apply cleanly on top of the generator patch"
  git -C "$SRC" apply "$PATCH_FILE6"
  echo "Applied Forge patch $FORGE_PATCH6 (sha256 $EXPECTED_PATCH6_SHA256)"
  PATCH_FILE7="$SCRIPT_DIR/$FORGE_PATCH7"
  [ -f "$PATCH_FILE7" ] || fail "Forge patch 7 missing: $PATCH_FILE7"
  ACTUAL_PATCH7_SHA256=$(sha256sum "$PATCH_FILE7" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH7_SHA256" = "$EXPECTED_PATCH7_SHA256" ] \
    || fail "Forge patch 7 content mismatch (got $ACTUAL_PATCH7_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE7" || fail "Forge patch 7 does not apply cleanly on top of the diagnostics menu patch"
  git -C "$SRC" apply "$PATCH_FILE7"
  echo "Applied Forge patch $FORGE_PATCH7 (sha256 $EXPECTED_PATCH7_SHA256)"
  PATCH_FILE8="$SCRIPT_DIR/$FORGE_PATCH8"
  [ -f "$PATCH_FILE8" ] || fail "Forge patch 8 missing: $PATCH_FILE8"
  ACTUAL_PATCH8_SHA256=$(sha256sum "$PATCH_FILE8" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH8_SHA256" = "$EXPECTED_PATCH8_SHA256" ] \
    || fail "Forge patch 8 content mismatch (got $ACTUAL_PATCH8_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE8" || fail "Forge patch 8 does not apply cleanly on top of the E step remainder patch"
  git -C "$SRC" apply "$PATCH_FILE8"
  echo "Applied Forge patch $FORGE_PATCH8 (sha256 $EXPECTED_PATCH8_SHA256)"
  PATCH_FILE9="$SCRIPT_DIR/$FORGE_PATCH9"
  [ -f "$PATCH_FILE9" ] || fail "Forge patch 9 missing: $PATCH_FILE9"
  ACTUAL_PATCH9_SHA256=$(sha256sum "$PATCH_FILE9" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH9_SHA256" = "$EXPECTED_PATCH9_SHA256" ] \
    || fail "Forge patch 9 content mismatch (got $ACTUAL_PATCH9_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE9" || fail "Forge patch 9 does not apply cleanly on top of the fan kickstart patch"
  git -C "$SRC" apply "$PATCH_FILE9"
  echo "Applied Forge patch $FORGE_PATCH9 (sha256 $EXPECTED_PATCH9_SHA256)"
  PATCH_FILE10="$SCRIPT_DIR/$FORGE_PATCH10"
  [ -f "$PATCH_FILE10" ] || fail "Forge patch 10 missing: $PATCH_FILE10"
  ACTUAL_PATCH10_SHA256=$(sha256sum "$PATCH_FILE10" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH10_SHA256" = "$EXPECTED_PATCH10_SHA256" ] \
    || fail "Forge patch 10 content mismatch (got $ACTUAL_PATCH10_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE10" || fail "Forge patch 10 does not apply cleanly on top of the homing current patch"
  git -C "$SRC" apply "$PATCH_FILE10"
  echo "Applied Forge patch $FORGE_PATCH10 (sha256 $EXPECTED_PATCH10_SHA256)"
  PATCH_FILE11="$SCRIPT_DIR/$FORGE_PATCH11"
  [ -f "$PATCH_FILE11" ] || fail "Forge patch 11 missing: $PATCH_FILE11"
  ACTUAL_PATCH11_SHA256=$(sha256sum "$PATCH_FILE11" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH11_SHA256" = "$EXPECTED_PATCH11_SHA256" ] \
    || fail "Forge patch 11 content mismatch (got $ACTUAL_PATCH11_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE11" || fail "Forge patch 11 does not apply cleanly on top of the number parsing patch"
  git -C "$SRC" apply "$PATCH_FILE11"
  echo "Applied Forge patch $FORGE_PATCH11 (sha256 $EXPECTED_PATCH11_SHA256)"
  PATCH_FILE12="$SCRIPT_DIR/$FORGE_PATCH12"
  [ -f "$PATCH_FILE12" ] || fail "Forge patch 12 missing: $PATCH_FILE12"
  ACTUAL_PATCH12_SHA256=$(sha256sum "$PATCH_FILE12" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH12_SHA256" = "$EXPECTED_PATCH12_SHA256" ] \
    || fail "Forge patch 12 content mismatch (got $ACTUAL_PATCH12_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE12" || fail "Forge patch 12 does not apply cleanly on top of the queue fetch patch"
  git -C "$SRC" apply "$PATCH_FILE12"
  echo "Applied Forge patch $FORGE_PATCH12 (sha256 $EXPECTED_PATCH12_SHA256)"
  PATCH_FILE13="$SCRIPT_DIR/$FORGE_PATCH13"
  [ -f "$PATCH_FILE13" ] || fail "Forge patch 13 missing: $PATCH_FILE13"
  ACTUAL_PATCH13_SHA256=$(sha256sum "$PATCH_FILE13" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH13_SHA256" = "$EXPECTED_PATCH13_SHA256" ] \
    || fail "Forge patch 13 content mismatch (got $ACTUAL_PATCH13_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE13" || fail "Forge patch 13 does not apply cleanly on top of the extruder-only move patch"
  git -C "$SRC" apply "$PATCH_FILE13"
  echo "Applied Forge patch $FORGE_PATCH13 (sha256 $EXPECTED_PATCH13_SHA256)"
  PATCH_FILE14="$SCRIPT_DIR/$FORGE_PATCH14"
  [ -f "$PATCH_FILE14" ] || fail "Forge patch 14 missing: $PATCH_FILE14"
  ACTUAL_PATCH14_SHA256=$(sha256sum "$PATCH_FILE14" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH14_SHA256" = "$EXPECTED_PATCH14_SHA256" ] \
    || fail "Forge patch 14 content mismatch (got $ACTUAL_PATCH14_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE14" || fail "Forge patch 14 does not apply cleanly on top of the post-load purge patch"
  git -C "$SRC" apply "$PATCH_FILE14"
  echo "Applied Forge patch $FORGE_PATCH14 (sha256 $EXPECTED_PATCH14_SHA256)"
  PATCH_FILE15="$SCRIPT_DIR/$FORGE_PATCH15"
  [ -f "$PATCH_FILE15" ] || fail "Forge patch 15 missing: $PATCH_FILE15"
  ACTUAL_PATCH15_SHA256=$(sha256sum "$PATCH_FILE15" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH15_SHA256" = "$EXPECTED_PATCH15_SHA256" ] \
    || fail "Forge patch 15 content mismatch (got $ACTUAL_PATCH15_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE15" || fail "Forge patch 15 does not apply cleanly on top of the G30 homing check patch"
  git -C "$SRC" apply "$PATCH_FILE15"
  echo "Applied Forge patch $FORGE_PATCH15 (sha256 $EXPECTED_PATCH15_SHA256)"
  PATCH_FILE16="$SCRIPT_DIR/$FORGE_PATCH16"
  [ -f "$PATCH_FILE16" ] || fail "Forge patch 16 missing: $PATCH_FILE16"
  ACTUAL_PATCH16_SHA256=$(sha256sum "$PATCH_FILE16" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH16_SHA256" = "$EXPECTED_PATCH16_SHA256" ] \
    || fail "Forge patch 16 content mismatch (got $ACTUAL_PATCH16_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE16" || fail "Forge patch 16 does not apply cleanly on top of the heater watch hand-off patch"
  git -C "$SRC" apply "$PATCH_FILE16"
  echo "Applied Forge patch $FORGE_PATCH16 (sha256 $EXPECTED_PATCH16_SHA256)"
  PATCH_FILE17="$SCRIPT_DIR/$FORGE_PATCH17"
  [ -f "$PATCH_FILE17" ] || fail "Forge patch 17 missing: $PATCH_FILE17"
  ACTUAL_PATCH17_SHA256=$(sha256sum "$PATCH_FILE17" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH17_SHA256" = "$EXPECTED_PATCH17_SHA256" ] \
    || fail "Forge patch 17 content mismatch (got $ACTUAL_PATCH17_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE17" || fail "Forge patch 17 does not apply cleanly on top of the pause temperature wait patch"
  git -C "$SRC" apply "$PATCH_FILE17"
  echo "Applied Forge patch $FORGE_PATCH17 (sha256 $EXPECTED_PATCH17_SHA256)"
  PATCH_FILE18="$SCRIPT_DIR/$FORGE_PATCH18"
  [ -f "$PATCH_FILE18" ] || fail "Forge patch 18 missing: $PATCH_FILE18"
  ACTUAL_PATCH18_SHA256=$(sha256sum "$PATCH_FILE18" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH18_SHA256" = "$EXPECTED_PATCH18_SHA256" ] \
    || fail "Forge patch 18 content mismatch (got $ACTUAL_PATCH18_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE18" || fail "Forge patch 18 does not apply cleanly on top of the M109/M190 settle wait patch"
  git -C "$SRC" apply "$PATCH_FILE18"
  echo "Applied Forge patch $FORGE_PATCH18 (sha256 $EXPECTED_PATCH18_SHA256)"
  PATCH_FILE19="$SCRIPT_DIR/$FORGE_PATCH19"
  [ -f "$PATCH_FILE19" ] || fail "Forge patch 19 missing: $PATCH_FILE19"
  ACTUAL_PATCH19_SHA256=$(sha256sum "$PATCH_FILE19" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH19_SHA256" = "$EXPECTED_PATCH19_SHA256" ] \
    || fail "Forge patch 19 content mismatch (got $ACTUAL_PATCH19_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE19" || fail "Forge patch 19 does not apply cleanly on top of the FT Motion shaper gains patch"
  git -C "$SRC" apply "$PATCH_FILE19"
  echo "Applied Forge patch $FORGE_PATCH19 (sha256 $EXPECTED_PATCH19_SHA256)"
  PATCH_FILE20="$SCRIPT_DIR/$FORGE_PATCH20"
  [ -f "$PATCH_FILE20" ] || fail "Forge patch 20 missing: $PATCH_FILE20"
  ACTUAL_PATCH20_SHA256=$(sha256sum "$PATCH_FILE20" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH20_SHA256" = "$EXPECTED_PATCH20_SHA256" ] \
    || fail "Forge patch 20 content mismatch (got $ACTUAL_PATCH20_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE20" || fail "Forge patch 20 does not apply cleanly on top of the SD abort G-code patch"
  git -C "$SRC" apply "$PATCH_FILE20"
  echo "Applied Forge patch $FORGE_PATCH20 (sha256 $EXPECTED_PATCH20_SHA256)"
  PATCH_FILE21="$SCRIPT_DIR/$FORGE_PATCH21"
  [ -f "$PATCH_FILE21" ] || fail "Forge patch 21 missing: $PATCH_FILE21"
  ACTUAL_PATCH21_SHA256=$(sha256sum "$PATCH_FILE21" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH21_SHA256" = "$EXPECTED_PATCH21_SHA256" ] \
    || fail "Forge patch 21 content mismatch (got $ACTUAL_PATCH21_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE21" || fail "Forge patch 21 does not apply cleanly on top of the shared stepper enable pin patch"
  git -C "$SRC" apply "$PATCH_FILE21"
  echo "Applied Forge patch $FORGE_PATCH21 (sha256 $EXPECTED_PATCH21_SHA256)"
  PATCH_FILE22="$SCRIPT_DIR/$FORGE_PATCH22"
  [ -f "$PATCH_FILE22" ] || fail "Forge patch 22 missing: $PATCH_FILE22"
  ACTUAL_PATCH22_SHA256=$(sha256sum "$PATCH_FILE22" | cut -d' ' -f1)
  [ "$ACTUAL_PATCH22_SHA256" = "$EXPECTED_PATCH22_SHA256" ] \
    || fail "Forge patch 22 content mismatch (got $ACTUAL_PATCH22_SHA256); refusing to apply an unverified patch"
  git -C "$SRC" apply --check "$PATCH_FILE22" || fail "Forge patch 22 does not apply cleanly on top of the EEPROM init fallback patch"
  git -C "$SRC" apply "$PATCH_FILE22"
  echo "Applied Forge patch $FORGE_PATCH22 (sha256 $EXPECTED_PATCH22_SHA256)"

  verify_worktree_files || fail "post-patch worktree content mismatch; refusing to build an unverified tree"
  [ "$(git -C "$SRC" status --porcelain)" = "$EXPECTED_PORCELAIN" ] \
    || fail "post-patch worktree file list mismatch; refusing to build an unverified tree"
  IGNORED_NONPIO=$(git -C "$SRC" status --porcelain --ignored | grep '^!!' | grep -v '^!! \.pio/' | grep -v '__pycache__/$' || true)
  [ -z "$IGNORED_NONPIO" ] || fail "post-patch worktree has ignored files outside .pio/; refusing to build an unverified tree"
fi

if [ "$STAGE_ONLY" -eq 1 ]; then
  echo "Stage only: $BOARD tree at $COMMIT verified (pinned source + branding + pinned Forge patch chain); no firmware built"
  exit 0
fi

echo "Building env $ENV_NAME (this downloads the toolchain on first run)"
( cd "$SRC" && "$PIO" run -e "$ENV_NAME" )

BIN=$(ls -t "$SRC/.pio/build/$ENV_NAME"/firmware*.bin 2>/dev/null | head -1)
[ -n "$BIN" ] || fail "no firmware .bin produced under .pio/build/$ENV_NAME"
mkdir -p dist
OUT="dist/GoatTech-Ender3V3SE-${BOARD}-v${GOATTECH_VERSION}.bin"
cp "$BIN" "$OUT"
echo "Artifact: $OUT"
command -v sha256sum >/dev/null && sha256sum "$OUT"
echo "$SD_NOTE"
echo "Reminder: compilation is not hardware validation. Flash only after board and MCU are physically confirmed."
