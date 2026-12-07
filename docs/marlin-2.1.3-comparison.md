# Port vs upstream Marlin 2.1.3

Scope: a source comparison, not a hardware or firmware validation. Nothing here
says the port is safe or unsafe to run on a printer, and no binary is built or
published by this document.

Compared trees
- Upstream: MarlinFirmware/Marlin tag `2.1.3` (commit `1f3bcf236341b088251353026ab3757dd101e4d4`).
- Port: navaismo/Marlin_bugfix_2.1_E3V3SE branch `c13_sd` at the commit pinned in
  `build.sh` (`efc211e87aa74c16587cc6f15899b3206aa3295c`), without the Forge patches.
  The port's Marlin base predates 2.1.3 and carries Creality/DWIN changes, so most of the
  file-level differences are upstream changes the port never received plus board and UI code.

How it was done: `diff -r` of `Marlin/src` between the two trees, then reading the
hunks in the motion path. Changed-line counts for the core files (added plus removed,
from `diff`): planner.cpp 53, G0_G1.cpp 6, parser.cpp 53, gcode.cpp 81, stepper.cpp 460,
motion.cpp 600, temperature.cpp 611, settings.cpp 718. Only the items below were read
closely. stepper.cpp, temperature.cpp, settings.cpp and the HAL/LCD trees were NOT
reviewed line by line, so an absence from this list is not a clean bill.

## Where the port differs, and reads as a risk

1. E step remainder is dropped (planner.cpp). Upstream 2.1.3 rounds the scaled E steps
   to whole steps per block and carries the fraction in `Planner::e_step_remainder[]`
   into the next block. The port truncates (`ABS(esteps_float)`), so with flow below
   100% or volumetric extrusion up to one E step per block is lost, which matters most
   on short segments. Patch 7 (`patches/forge-e-step-remainder.patch`, PR #27) ports
   the upstream carry exactly, and `harness-real --flow N` with test section 19 checks
   it at reduced flow (the replay file itself still only accepts the `M221 S100` and
   `M200 S0` resets). Upstream stores the fraction before the `MIN_STEPS_PER_SEGMENT`
   drop, so a dropped block's fraction appears to be counted twice; test 19b pins those
   upstream totals as a documented expected deviation (unverified on hardware).
2. Number parsing (parser.cpp). Upstream 2.1.3 has its own saturating `dec_to_long`,
   `dec_to_ulong` and `dec_to_float` (9 significant digits, saturation instead of
   wraparound). The port uses the older conversion, so out-of-range or very long
   numbers can parse differently. The replay harness refuses positive F values outside
   finite binary32 rather than guess; a negative F outside binary32 is accepted and keeps
   the previous feed rate.
3. `buffer_e_move()` is missing in the port's planner. Upstream 2.1.3 queues an E-only
   move through it. Any code path that relies on it behaves differently in the port.
4. Fan kickstart sync (planner.cpp, fans.h). Upstream re-syncs fan speeds when the
   kickstart time ends; the port only syncs when the speed changed, so a kicked fan
   stays at `FAN_KICKSTART_POWER` until the next speed change. The port's kick also
   never ends when its end time lands on 0 (no `next_millis`), and with
   `FAN_KICKSTART_LINEAR` the kick time rounds to 0 ms and never repeats on a speed
   increase. `FAN_KICKSTART_TIME` is disabled in this printer's config, so none of
   this runs on the shipped build. Patch 8 (`patches/forge-fan-kickstart-resync.patch`)
   ports upstream's `kicking` flag, `kick_out()` and planner resync exactly, and
   `tests/test-fan-kickstart.sh` compiles the tree's own Fan class and planner fan
   block with kickstart enabled on the host only. One part is kept as the port has it:
   the fan output follows `speed`, while upstream's planner sync
   (`sync_speeds<true>()`) drives the planner's `tail_speed`. That source change
   affects the shipped config and is item 8.
5. Input shaping step sum (planner.cpp). Upstream sums X and Y steps for the shaping
   block check unconditionally; the port gates each on `INPUT_SHAPING_X/Y`.
6. G29 failure handling (gcode.cpp). Both trees call `event_probe_failure()`
   (which honors `G29_HALT_ON_FAILURE`) and run `G29_SUCCESS_COMMANDS` after a successful
   probe. After failed retries the port shows the Creality popup and returns
   unconditionally; upstream can continue to its completion callbacks when halt is disabled.
   `G29_SUCCESS_COMMANDS` is processed with the older `process_subcommands_now_P`.
7. Homing current and hybrid threshold (motion.cpp). Upstream saves currents per call
   (`saved` argument) and adds `apply_homing_hybrid_thrs()`; the port keeps one global
   `saved_current_mA` and has no hybrid-threshold application. The port also maps only
   X, Y on CORE restores where upstream maps X, X2, Y, Y2.
8. Planner fan output source (fans.h). The port's planner records each block's fan
   speed in `tail_speed`, but `Fan::sync()` always writes the current `speed`, so the
   planner's sync re-applies the latest M106 value rather than the executing block's.
   Upstream 2.1.3 templates `sync<use_tail_speed>()` and the planner calls
   `sync_speeds<true>()`. Not ported in patch 8.

   This path is live on the shipped config. `LASER_SYNCHRONOUS_M106_M107` is disabled,
   so `HAS_TAIL_FAN_SPEED` is on. `FAN_MIN_PWM` is 50 and `FAN_MAX_PWM` is 255, and
   `FAN_KICKSTART_TIME` is off. M106 only sets `fans[].speed`; the pin is written by the
   planner's sync (and by MPC autotune). `tests/test-fan-tail-trace.sh` builds each
   tree's own Fan class and planner fan code against a host block queue. Program:
   M106 S0, G1 A, M106 S255, G1 B, M106 S128, G1 C, with 200 ms blocks and all three
   queued by t=10 ms. Each row is a PWM change:

   | Path | t (ms) | Block | Block fan | `speed` | `tail_speed` | PWM |
   |---|---|---|---|---|---|---|
   | Port, shipped | 0 | A | 0 | 0 | 0 | 0 |
   | Port, shipped | 200 | B | 255 | 128 | 255 | 152 |
   | 2.1.3, shipped | 0 | A | 0 | 0 | 0 | 0 |
   | 2.1.3, shipped | 200 | B | 255 | 128 | 255 | 255 |
   | 2.1.3, shipped | 400 | C | 128 | 128 | 128 | 152 |
   | Port + patch 8, kickstart on | 200 | B | 255 | 128 | 255 | 180 (kick) |
   | Port + patch 8, kickstart on | 300 | B | 255 | 128 | 255 | 152 |
   | 2.1.3, kickstart on | 200 | B | 255 | 128 | 255 | 180 (kick) |
   | 2.1.3, kickstart on | 300 | B | 255 | 128 | 255 | 255 |
   | 2.1.3, kickstart on | 400 | C | 128 | 128 | 128 | 152 |

   `tail_speed` differs from `speed` whenever a later M106 has been parsed but its
   block is not executing yet. Then the port writes the newer value one block early and
   never outputs the intermediate S255 at all. Upstream follows the executing block.
   Kickstart start and end times are the same in both (200 to 299 ms); only the
   post-kick target differs. So the timing difference is real, and the port's side is
   the one that drops a commanded speed. Without patch 8, the port's kickstart row at
   300 ms is missing: the fan holds 180 until C starts at 400 ms.

## Port-only additions (not in upstream 2.1.3)

- `M8015` (Z offset one-key), commented `G212`, ProUI Z-feedrate item, the Level_faild QR popup.
- Missing from the port relative to upstream: CREALITY_RTS and SERMOON `M72/M79/M224/M225`,
  `M930`, `M2900`, `M587`, `M960`, `M7422` entries, extra HAL trees (AT32, parts of ESP32,
  GD32_MFL, HC32). These do not apply to this printer's build, so they are listed
  only so nothing looks like a regression.

## Feed rate (G0/G1 F) and the F1 follow-up

Both trees read the feed rate in `get_destination_from_command()` (gcode.cpp) with
`if (parser.floatval('F') > 0)`. That is identical in the port. For a word with no number
`floatval()` returns 0, so a valueless, zero or negative F leaves the previous feed rate
and the move still runs. By contrast a valueless X/Y/Z/E word is read with `seenval()`
and leaves that axis where it is.

The host replay harness and its Python model used to refuse a valueless F as "not
modelled". They now model Marlin's reading: the previous feed rate is kept and the move
runs. `tests/test-harness-gcode-replay.sh` section 13 checks `G1 X20 F`, `G0 X20 F`,
`G1 X20 F600 F` and `G1 X20 F F600 F` in both programs; F0 and negative F were
covered already.

## Not claimed

No firmware was built or flashed, no hardware ran, and the host harness only exercises the
real planner on a PC. The Forge patch set was not compared here.
