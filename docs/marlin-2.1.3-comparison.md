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
4. Fan kickstart sync and fan output source (planner.cpp, fans.h). Upstream re-syncs
   fan speeds when the kickstart time ends; the port only synced when the speed
   changed, so a kicked fan stayed at `FAN_KICKSTART_POWER` until the next speed
   change. The port's kick also never ended when its end time landed on 0 (no
   `next_millis`), and with `FAN_KICKSTART_LINEAR` the kick time rounded to 0 ms and
   never repeated on a speed increase. Separately, the port's `Fan::sync()` always
   wrote the latest M106 value (`speed`), even from the planner, where upstream's
   `sync<use_tail_speed>()` / `sync_speeds<true>()` writes the executing block's
   `tail_speed`. Patch 8 (`patches/forge-fan-kickstart-resync.patch`) ports all of this
   from 2.1.3 exactly: `kicking`, `kick_out()`, `pwm(target)`, `sync<use_tail_speed>()`,
   `sync_speeds<use_tail_speed>()`, the planner resync and `next_millis()`.

   The output source change is live on the shipped config: `LASER_SYNCHRONOUS_M106_M107`
   is disabled, so `HAS_TAIL_FAN_SPEED` is on, and M106 only sets `fans[].speed` while
   the planner's sync writes the pin. `FAN_MIN_PWM` is 50 and `FAN_KICKSTART_TIME` is
   off. `tests/test-fan-tail-trace.sh` runs M106 S0 / G1 A / M106 S255 / G1 B /
   M106 S128 / G1 C (200 ms blocks, all queued by t=10 ms) through each tree's own Fan
   class and planner fan code. Each row is a PWM change:

   | Tree | t (ms) | Block | Block fan | `speed` | `tail_speed` | PWM |
   |---|---|---|---|---|---|---|
   | Port before patch 8 | 0 | A | 0 | 0 | 0 | 0 |
   | Port before patch 8 | 200 | B | 255 | 128 | 255 | 152 |
   | Patch 8 and 2.1.3 | 0 | A | 0 | 0 | 0 | 0 |
   | Patch 8 and 2.1.3 | 200 | B | 255 | 128 | 255 | 255 |
   | Patch 8 and 2.1.3 | 400 | C | 128 | 128 | 128 | 152 |

   Before patch 8, the port wrote S128 one block early and never output S255. With
   kickstart on, patch 8 and 2.1.3 kick from 200 to 299 ms, run S255, and then drop to
   S128 at C. `tests/test-fan-kickstart.sh` covers the kick end, M107 during a kick
   followed by M106 (queued and idle), the millis() wrap, and the linear kick.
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

9. Fan output after M107 then M106 during a kick (fans.h, planner.cpp; upstream
   2.1.3 behavior, kept as is). Upstream Marlin 2.1.3 may leave a fan off after
   M107 then M106 during a kick. Unverified; only with `FAN_KICKSTART_TIME`, which is
   disabled in the shipped config. Raised in review on #28: a kick-only sync could write
   0 and clear `kicking`, and with the planner's `tail_speed` unchanged nothing would
   sync again. Patch 8 keeps the exact 2.1.3 code, so the port and upstream behave the
   same here. In the host model (`tests/fan-kickstart-driver.cpp`, M106/M107 only set
   `fans[].speed` as in the pinned `Temperature::set_fan_speed()`), the planner's sync
   writes the executing block's `tail_speed`, so the fan stays on S128 and the sequence
   does not leave it off. Other `Fan::sync_speeds()` callers that write `speed` (the
   MPC and autotune paths in temperature.cpp) are not modelled. Not verified on hardware.

10. Fan pause override with queued fan speeds (fans.h, planner.cpp; upstream 2.1.3
    behavior, kept as is). Upstream Marlin 2.1.3 may run a paused fan at a queued block's
    speed until the queue empties. This is unverified, and it only applies with
    `ADVANCED_PAUSE_FANS_PAUSE` enabled and `PARK_HEAD_ON_PAUSE` disabled. The shipped
    config disables `ADVANCED_PAUSE_FANS_PAUSE` (and enables `PARK_HEAD_ON_PAUSE`), so it
    cannot happen there. Raised in review on #28: `M25` calls `Fan::all_pause()`, which
    sets `speed` to 0 but leaves queued block fan speeds as they are. The planner's
    `sync_speeds<true>()` then writes a queued block's `tail_speed`. Patch 8 keeps the
    exact 2.1.3 code, so the port matches upstream here. It is not tested on the host or
    on hardware.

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
