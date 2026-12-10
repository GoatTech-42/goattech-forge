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
2. Number parsing (parser.cpp, parser.h, queue.cpp). Every numeric G-code parameter on the shipped config is
   read through `value_float()`, `value_long()` and `value_ulong()`. Patch 10
   (`patches/forge-parser-numbers.patch`) ports these readers from 2.1.3 exactly.
   - Before patch 10 the port read values with `strtof`, `strtol` and `strtoul`, after cutting a
     float at the first `E` or `X`. Reachable from a G-code line on the shipped config: a float
     with 8 or more significant digits can round differently. For example `X216.08271` reads as
     216.082703 in the port and 216.082718 in 2.1.3, one float step apart. The port's
     `strtof` gives the nearer float, and 2.1.3's own comment documents the difference. About one in ten
     random 5-decimal coordinates differ this way. 3-decimal coordinates read the same. A
     negative out-of-range unsigned value reads differently too (item 11).
   - At the reader level, `strtof` also accepts `nan`, `inf`, a leading tab and other
     whitespace, which 2.1.3 reads as 0. A G-code parameter does not reach the readers that
     way: `GCodeParser::valid_number()` requires the value to start with a digit, `.` or a
     sign, and `GCODE_QUOTED_STRINGS` is off in the shipped config.
   - Upstream 2.1.3 reads optional spaces, an optional sign, digits and one decimal point, and
     stops at anything else. `nan` and `inf` read as 0, only spaces are skipped, integers
     saturate at the type limits, and a float keeps 9 significant digits.
   - Patch 10 copies upstream's `dec_sign()`, `dec_digits()`, `dec_to_ulong()`, `dec_to_long()`
     and `dec_to_float()` into parser.cpp, and upstream's declarations, comment and value
     readers into parser.h. Those parts of both files now match 2.1.3. The rest of
     parser.cpp is the port's own, which differs only by a SERMOON M72/M79 case that does not apply.
   - As in 2.1.3, queue.cpp now reads the serial line number, the checksum and a stopped G
     command's number with `parser.dec_to_long()`, replacing `strtol()`.
   - `tests/test-parser-numbers.sh` builds the tree's own readers on the host and checks the
     values they return, plus `dec_to_long()` on queue.cpp-style input and the three queue.cpp
     calls. `strtol` and `strtoul` are modelled with the 32-bit `long` of the printer's MCU.
     Pinned base: 39 pass, 17 fail. Patch 10 and upstream 2.1.3: 63 pass. Host simulation
     only, not run on hardware.
   - The replay harness refuses positive F values outside finite binary32 rather than guess; a
     negative F outside binary32 is accepted and keeps the previous feed rate.
3. Extruder-only moves (planner.cpp, planner.h, motion.cpp, motion.h, mmu3_marlin1.cpp). Patch 12
   (`patches/forge-unscaled-e-move.patch`) ports `Planner::buffer_e_move()` and
   `Motion::unscaled_e_move(length, fr_mm_s, noreset=false)` from 2.1.3 exactly.
   - Before patch 12 the port had no `buffer_e_move()`, and its `unscaled_e_move()` added the
     length to `motion.position.e` and called `goto_current_position()`. That re-plans every axis
     from `motion.position` through `buffer_line()`, so leveling and the other position modifiers
     are applied again. 2.1.3 queues the E change with `buffer_e_move()`, which starts from the
     planner's own end position in machine space and changes only E. No other axis moves, whatever
     leveling is active or the last move was. In the port, when the planner's end position differed
     from `motion.position` (for example after a leveling or fade height change since the last
     planned move, or another pending offset), the E move also moved X, Y or Z to close the gap.
   - Reachable on the shipped config. This item used to say only that `buffer_e_move()` was missing,
     and it was treated as MMU3-only and unreachable. That was wrong. `ADVANCED_PAUSE_FEATURE` is on
     and `FILAMENT_RUNOUT_SCRIPT` is `"M600"`, so filament load, unload and purge, the park retract
     and the resume prime in pause.cpp all go through `unscaled_e_move()`. Whether a gap between the
     two positions exists at those points on the printer was not measured.
   - `noreset`: 2.1.3 adds it so MMU3's `extruder_move()` can move E without resetting the runout
     sensor. Patch 12 ports that caller too: with `sync` it calls `unscaled_e_move(delta, fr, true)`,
     otherwise it queues the move with `buffer_e_move()`. `MMU_MODEL` is off on the shipped config,
     so this caller is not compiled. No pause.cpp call passes `noreset`, in either tree.
   - Patch 12 does not change pause.cpp. Its calls pass the same arguments as 2.1.3, except the
     purge after loading, where the port extruded a fixed 40 mm instead of `purge_len`. Patch 13
     fixes that (item 15).
   - The new and changed code in planner.cpp, planner.h, motion.cpp, motion.h and MMU3's
     `extruder_move()` is byte for byte the 2.1.3 code. What it depends on (`mm_per_step`,
     `last_extruder`, `position_cart`, `HAS_DIST_MM_ARG` and the `buffer_segment()` signature)
     already matched 2.1.3, so nothing else changed.
   - `tests/test-unscaled-e-move.sh` checks the source against the exact 2.1.3 text
     (`tests/fixtures/unscaled-e-move-2.1.3.json`). It then cuts `goto_current_position()`,
     `unscaled_e_move()` and, when present, `buffer_e_move()` from the tree and builds them on the
     host twice: against a stub planner, and against the tree's real planner.cpp with
     harness/config (no leveling compiled in, so the planner end is set apart from
     `motion.position` with `set_machine_position_mm()`). It checks that the queued move has no X,
     Y or Z steps and the expected E steps, with the two positions equal and set apart, at 80% flow
     and for a retract, and that `noreset=true` skips `runout.reset()`. With the positions set
     apart, the port's old code queued 1 X step and 40 Z steps on the real planner. Pinned base and
     patches 1 to 11: 21 pass, 15 fail. Patch 12: 36 pass. Upstream 2.1.3: 27 pass, and the 9
     real-planner checks are skipped because 2.1.3 rejects the port's host config. Host simulation
     only, not run on hardware.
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
7. Homing current and hybrid threshold (motion.cpp, motion.h, tmc_util.h, G28.cpp,
   delta.cpp, scara.cpp, probe.cpp). Homing current is ported from 2.1.3 by patch 9
   (`patches/forge-homing-current-per-call.patch`). Hybrid threshold is not.
   - Before patch 9 the port kept one global `saved_current_mA` and paired explicit
     `set_homing_current()` / `restore_homing_current()` calls. Two returns in `homeaxis()`
     (a failed BLTouch intermediate deploy in low-speed mode, and a failed Z probe stow) skipped
     the restore and left the motor at homing current. On CoreXY and Markforged the restore
     mapped only X and Y, so X2 and Y2 stayed at homing current after every home.
   - Patch 9 copies upstream's code: `set_homing_current(axis, saved)` and
     `restore_homing_current(axis, saved)` with a caller-owned `homing_current_t`, the
     `TemporaryHomingCurrent` scope guard in tmc_util.h, the X, X2, Y, Y2 CORE restore map,
     and the scoped callers in `homeaxis()`, `quick_home_xy()`, `home_delta()`,
     `home_TPARA()` and `Probe::probe_at_point()`, plus upstream's tmc_util.h include guards.
     The homing current code in these files now matches 2.1.3. As upstream does,
     `homeaxis()` restores the current when its homing scope ends, before the
     `HOMING_BACKOFF_POST_MM` backoff. Before patch 9 the port restored it after that backoff.
   - `HOMING_HYBRID_THRESHOLD` (`apply_homing_hybrid_thrs()`, `TemporaryHomingHybridThreshold`,
     its M913 and menu parts) is a separate upstream feature and is still not ported. Upstream's
     `TERN_(HOMING_HYBRID_THRESHOLD, ...)` lines are kept verbatim in the copied functions.
     They compile to nothing unless the option is defined, and defining it in the port fails
     to compile. Nothing here sets it.
   - Shipped config: `X/Y/Z_CURRENT_HOME` equal the run currents, `EDITABLE_HOMING_CURRENT`,
     `SENSORLESS_HOMING` and `PROBING_USE_CURRENT_HOME` are off, so `HAS_HOMING_CURRENT` is
     undefined and none of this code is compiled for the printer.
   - `tests/test-homing-current.sh` builds the tree's own set/restore functions and
     `TemporaryHomingCurrent` on the host with stub drivers (Cartesian and CoreXY, single and
     dual). It checks that leaving a guard scope, including by an early return and from
     nested scopes, restores every run current, and that a build with the guard's destructor
     emptied fails. It also checks the homing-current callers' source for exits that skip the
     restore. Pinned base: 60 pass, 7 fail. Patch 9 and upstream 2.1.3: 173 pass. No suspected upstream bug was found for this item. Host
     simulation only, not run on hardware.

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

11. Negative out-of-range unsigned values (parser.cpp; upstream 2.1.3 behavior, kept as
    is). Upstream Marlin 2.1.3 may read a large negative value as a small one. Unverified.
    `dec_to_ulong()` saturates the digits at 4294967295 before applying the minus sign, so
    `-4294967296` (or any larger negative) reads as 1. Its comment says it matches
    `strtoul`, but `strtoul` returns 4294967295 for that input, and so did the port before
    patch 10. `value_ulong()` and `value_millis()` read this way, for example `G4 P`. Patch
    10 keeps the exact 2.1.3 code, and `tests/test-parser-numbers.sh` pins the 2.1.3
    result as a documented deviation. Not tested on hardware.

12. G-code queue fetch and enqueue (queue.cpp). Patch 11 (`patches/forge-queue-fetch.patch`)
    replaces the port's queue.cpp with the 2.1.3 file, so queue.cpp now matches 2.1.3 byte for
    byte. queue.h already matched.
    - Serial M410. When a serial line starts with `M410`, the reader's "critical commands"
      check ran `motion.quickstop_stepper()` (quick stop, `planner.synchronize()`, then resync of
      the current and planner positions) from inside the serial reader. 2.1.3 calls only
      `planner.quick_stop()` there and leaves the rest to the queued M410. Reachable on the
      shipped config: any host that sends M410. `EMERGENCY_PARSER` is on, so it also sets
      `quickstop_by_M410` and `Temperature` calls `motion.quickstop_stepper()` from `idle()`; that
      path is unchanged.
    - `enqueue_now_P()` multi-line strings. The port did not reset the scan index after each
      line, so a later line was cut at the previous line's length. For example
      `"G1 F200 Z0.0\nG28\nM84"` queued `G1 F200 Z0.0` and then `G28\nM84` as one command, and
      the scan could read past the string's end. 2.1.3 resets it (`i = 0`). No caller is
      compiled on the shipped config: the callers with multi-line strings are in sovol_rts
      (`enqueue_now()`), and the others (malyan, the MKS DGUS screen, mmu3) pass single lines.
    - The file also carries 2.1.3's `CREALITY_RTS` lines verbatim (the `lcd/rts/lcd_rts.h`
      include, a full-queue check in `enqueue_now_P()`, and `RTS_FileHasFinished()` at end of
      file). `CREALITY_RTS` is off in the shipped config and `lcd/rts` is not in the port, so
      these compile to nothing. The unused globals `SD_ReadTimeout`, `SD_Card_status` and
      `sd_printing_autopause` and upstream's comments come across as well. sovol_rts.h also
      declares `sd_printing_autopause`; sovol_rts is not compiled on the shipped config.
    - `tests/test-74-sdclose.sh` checked the end of file call in the port's one-line form,
      `if (card.eof()) card.fileHasFinished();`. 2.1.3 braces it and adds the
      `RTS_FileHasFinished()` hook, so the check now accepts that braced form as well and
      still requires the `card.fileHasFinished()` call under `card.eof()`.
      `tests/test-74-sdclose-contract.sh` checks that removing the call fails it in both forms.
    - Items 13 and 14 are two more changes in the same file that look like upstream bugs.
    - `tests/test-queue-fetch.sh` cuts `enqueue_now_P()`, `enqueue_one_now()`, the critical
      command check and the head of `get_sdcard_commands()` from the tree's queue.cpp, and
      `Motion::quickstop_stepper()` from motion.cpp, and builds them on the host with stubs.
      The `CREALITY_RTS` lines and the SD globals are not compiled on the shipped config, so
      they get a source-contract check only. Pinned base: 11 pass, 10 fail. Patch 11 and
      upstream 2.1.3: 21 pass. Host simulation only, not run on hardware.

13. Enqueue gives up on a full queue (queue.cpp; upstream 2.1.3 behavior, kept as is).
    Upstream Marlin 2.1.3 may drop a command when the queue stays full. Unverified.
    `enqueue_one_now(const char *)` calls `idle()` while the queue is full, and after 502
    calls it prints `echo:_full` and returns without queuing the command. The caller is
    not told. The port waited until there was room. The `FSTR_P` overload still waits.
    Reachability on the shipped config: no compiled caller was found. The callers are in
    sovol_rts, malyan and the DGUS screens, and `enqueue_now_P()` (item 12) reaches it with
    the same callers. Patch 11 keeps the exact 2.1.3 code, and `tests/test-queue-fetch.sh`
    pins the 2.1.3 result (502 idles, one `_full`, command dropped) as a documented
    deviation. Not tested on hardware.

14. SD card removed during a print (queue.cpp; upstream 2.1.3 behavior, kept as is).
    Upstream Marlin 2.1.3 may skip the card-removed abort when the card is removed mid-print.
    Unverified. In 2.1.3's own ordering, `get_sdcard_commands()` returns early when
    `!card.isSDCardInserted()` (the guard), before its own `HAS_SD_DETECT` "card removed,
    abort print" block. Raised in review on #31. With no USB flash drive,
    `card.isInserted()` equals `card.isSDCardInserted()`, so that block can no longer run for
    an SD card: the file stops being read, and the print is not aborted or reported here. The
    port aborted the print and printed `SD card removed`. Reachable on the shipped config by
    source reading: the board's pins define `SD_DETECT_PIN` (PC7) and `NO_SD_DETECT` is off,
    so `HAS_SD_DETECT` is on, and `USB_FLASH_DRIVE_SUPPORT` is off. What else reacts to the
    removal (the media change check in `CardReader::manage_media()`, the DWIN screen) was not
    traced. Patch 11 keeps the exact 2.1.3 code, and `tests/test-queue-fetch.sh` pins the
    2.1.3 result (no read, no abort, no message) as a documented deviation. Not tested on
    hardware.

15. Post-load purge length (pause.cpp). Patch 13 (`patches/forge-pause-purge.patch`) makes the
    purge after loading in `load_filament()` extrude the requested `purge_length`, as 2.1.3 does.
    - The port's purge block called `motion.unscaled_e_move(40, ADVANCED_PAUSE_PURGE_FEEDRATE)`,
      a fixed 40 mm whatever length the caller asked for. 2.1.3 extrudes `purge_len`, which on the
      first pass is `purge_length`. Reachable on the shipped config: `ADVANCED_PAUSE_FEATURE` is on,
      `ADVANCED_PAUSE_CONTINUOUS_PURGE` is off, `FILAMENT_RUNOUT_SENSOR` is on with
      `FILAMENT_RUNOUT_SCRIPT` `"M600"`, and M600 resumes with `ADVANCED_PAUSE_PURGE_LENGTH`
      (50 mm). So a runout or an M600 purged 40 mm where 2.1.3 purges 50 mm.
    - Not a byte-for-byte copy of the 2.1.3 block. The change is the length argument of the two
      port purge moves (`40` to `purge_length`) and nothing else. The port wraps 2.1.3's Purge More
      loop in a local `serial_connection_active = false`, so the live path is a single purge
      with no prompt. 2.1.3's loop is not copied, because on this printer it could wait forever:
      `EMERGENCY_PARSER` and `HOST_PROMPT_SUPPORT` are on, so `M600_PURGE_MORE_RESUMABLE` is 1,
      and with `show_lcd` (M600 passes true) 2.1.3 sets `pause_menu_response` to
      `PAUSE_RESPONSE_WAIT_FOR` and loops in `idle_no_sleep()` until it changes. The shipped screen
      is `DWIN_CREALITY_LCD`, which is not in 2.1.3's list of UIs that show the Purge More / Resume
      menu, and its code does not set `pause_menu_response`, so only a host answering the prompt
      (M876) would end the wait. An SD print with no host attached would stop after the purge.
      This was found by source reading and not run.
      Line refs, 2.1.3 `Marlin/src/feature/pause.cpp`: `purge_len` at 282, the purge move at 293, the
      `PAUSE_RESPONSE_WAIT_FOR` wait loop at about 312-325, `while (purge_more)` at 329.
      `Conditionals-5-post.h:3032` defines `M600_PURGE_MORE_RESUMABLE`; `M600.cpp:169-176` passes
      `show_lcd` true. Port `pause.cpp:306` sets `serial_connection_active = false`. Deviation
      from 2.1.3, on purpose: only the first-pass `purge_length` is ported, and the Purge More
      repeat pass is not, because it would wait on a host prompt and stall SD prints. The dead `serial_connection_active` branch
      also uses `purge_length` now; 2.1.3's Purge More pass with a zero requested length (it then
      purges `ADVANCED_PAUSE_PURGE_LENGTH`, an MMU case) is not ported, and `MMU_MODEL` is off.
    - With `purge_more` false, 2.1.3's `purge_len` equals `purge_length`, so the live purge now
      moves the same length at the same feed rate as 2.1.3's first pass.
    - `tests/test-pause-purge.sh` cuts the purge section of `load_filament()` (from the
      `ADVANCED_PAUSE_CONTINUOUS_PURGE` check to `TERN_(MPCTEMP`) from the tree and builds it on
      the host with stubs and the port's shipped flags, recording every purge move. The stub idle
      loop answers 2.1.3's prompt with Resume, as a host would. M600's purge length, the
      `resume_print()` hand-off and the shipped config get a source-contract check only. Pinned
      base and patch 12: 6 pass, 5 fail. Patch 13: 11 pass. Upstream 2.1.3: 8 pass, 3 skipped
      (its config ships with `ADVANCED_PAUSE_FEATURE` off). Host simulation only, not run on
      hardware.

16. G30 requires homing first (gcode/probe/G30.cpp). Patch 14 (`patches/forge-g30-home-first.patch`)
    adds 2.1.3's homing check to the start of `GcodeSuite::G30()`, so G30.cpp now matches 2.1.3
    byte for byte.
    - 2.1.3's G30 starts with `if (motion.homing_needed_error()) return;` when
      `VERBOSE_SINGLE_PROBE` is off. With any of X, Y or Z not homed it prints
      `echo:Home XYZ First` (naming the axes still needed), shows the same text on the status line,
      and returns without moving or probing. The port's G30 had no check: it turned leveling off,
      moved to the probe point and probed from wherever the firmware thought the head was.
    - Reachable on the shipped config: `BLTOUCH` is on, so G30 is compiled and dispatched from
      gcode.cpp. The screen is `DWIN_CREALITY_LCD`, so `VERBOSE_SINGLE_PROBE` (defined in G30.cpp only
      for `DWIN_CREALITY_LCD_JYERSUI` or `EXTENSIBLE_UI`) is off and the check is compiled in.
      `NO_MOTION_BEFORE_HOMING` and `HOME_AFTER_DEACTIVATE` are off, so nothing else stopped the move.
      Any host or G-code file that sends G30 before G28 reaches it. The DWIN screen code has no G30
      call, so the screen is not affected. What the BLTouch and Z do when G30 runs unhomed on the
      printer was not tested.
    - Exact copy of the 2.1.3 lines, with nothing changed for this printer. `homing_needed_error()`
      and `axes_should_home()` in motion.cpp already matched 2.1.3. With `HOME_AFTER_DEACTIVATE` off,
      an axis counts as homed once G28 has homed it, as in 2.1.3. No suspected upstream bug was found
      for this item.
    - `tests/test-g30-home-first.sh` cuts `G30()` from the tree's G30.cpp, and `axes_should_home()`
      and `homing_needed_error()` from its motion.cpp, and builds them on the host with stubs and the
      port's shipped flags. It records every probe, move, leveling change and message for no axes
      homed, X and Y only, Z only, and all homed (current XY, `X50 Y60 E0`, out of reach and a failed
      probe). The dispatch in gcode.cpp, the byte-for-byte match and the shipped config get a
      source-contract check only. Pinned base and patch 13: 8 pass, 5 fail. Patch 14: 13 pass.
      Upstream 2.1.3: 10 pass, 3 skipped (its config ships with no probe and no DWIN screen). Host
      simulation only, not run on hardware.

17. Heating watchdog hands off to thermal runaway protection (module/temperature.h,
    module/temperature.cpp). Patch 15 (`patches/forge-thermal-watch-handoff.patch`) ports 2.1.3's
    `HeaterWatch::restart()`, the watch typedefs and the first-heating step of
    `tr_state_machine_t::run()`. The `HeaterWatch` block in temperature.h now matches 2.1.3 byte for
    byte, and `run()` differs from 2.1.3 only by its screen calls (`DWIN_Popup_Temperature()` in the
    port, `dwinPopupTemperature()` and `CREALITY_RTS` in 2.1.3).
    - Two checks guard a heater. The heating watchdog (`WATCH_TEMP_*`, `WATCH_BED_TEMP_*`) raises
      "Heating failed" when a heater does not rise by the watch increase within the watch period.
      Thermal runaway protection (`THERMAL_PROTECTION_*`) raises "Thermal Runaway" when a heater
      stays more than its hysteresis below the target for the protection period.
    - 2.1.3 keeps the watchdog running until the heater is within the thermal protection hysteresis
      of its target, capping the watch target there, and arms runaway protection at that same point.
      The port stopped the watchdog once the next watch target would come within `TEMP_HYSTERESIS + 1`
      (or `TEMP_BED_HYSTERESIS + 1`) of the target, so between 4 and 6 C short for both the hotend and
      the bed on the shipped config, and armed runaway protection
      only when the target itself was reached. A heater that came close but never reached its target
      had neither check, so a reading that then fell away (a heater failing, or a thermistor coming
      loose) raised no error.
    - Reachable on the shipped config: `THERMAL_PROTECTION_HOTENDS` and `THERMAL_PROTECTION_BED` are
      on, with watch 40 s / 2 C and runaway 40 s / 4 C for the hotend, and watch 180 s / 2 C and
      runaway 180 s / 2 C for the bed. `THERMAL_PROTECTION_VARIANCE_MONITOR` and
      `ADAPTIVE_FAN_SLOWING` are off. Every M104, M109, M140, M190 and screen preheat goes through
      both checks.
    - Behaviour change on this printer: a hotend that settles 5 C short of its target (outside the
      4 C band) now raises "Heating failed", as in 2.1.3, where the port raised nothing. A bed that
      settles more than 2 C short does the same. Whether the printer's heaters settle that far short
      was not measured.
    - Exact copy of the 2.1.3 lines, with nothing changed for this printer. `next_millis()` and
      `_MIN()` were already in the port. The DWIN screen code does not call the watch or the state
      machine. No suspected upstream bug was found for this item.
    - `tests/test-thermal-handoff.sh` cuts the `HeaterWatch` block from the tree's temperature.h and
      `tr_state_machine_t::run()` from its temperature.cpp, and builds them on the host with stubs
      and the port's shipped values. The `manage_heater()` steps around them are modelled in the same
      order as both trees. Temperature profiles in 100 ms steps: hotend and bed heat-ups that hold at
      the target, a hotend stall at 120 C, a hotend that holds at 197 C (target 200) and a bed at
      58.5 C (target 60), the same two then falling away, and a hotend that stops at 195 C. In the
      falling cases 2.1.3 raises thermal runaway about 40 s (hotend) and 180 s (bed) after leaving
      the band, and the port raised nothing. The byte-for-byte match, the `manage_heater()` calls and
      the shipped config get a source-contract check only. Pinned base and patch 14: 11 pass, 7
      fail. Patch 15: 18 pass. Upstream 2.1.3: 15 pass, 3 skipped (its config ships with no DWIN
      screen). Host simulation only, not run on hardware.

18. Temperature wait before filament moves (feature/pause.cpp, module/temperature.h). Patch 16
    (`patches/forge-pause-temp-wait.patch`) ports 2.1.3's `ensure_safe_temperature()` wait and the
    two helpers it comes with, `Temperature::hotendOnTarget()` and `hotendReachedTarget()`.
    `ensure_safe_temperature()` in pause.cpp and the two helpers now match 2.1.3 byte for byte.
    - 2.1.3 waits only while the nozzle is still heating up: `hotendReachedTarget()` is true when the
      target is 0 or the nozzle is no more than `TEMP_WINDOW` (1 C) below it, however much hotter it
      is. The port waited until the rounded nozzle temperature was within `TEMP_WINDOW` of the target
      either way, so a nozzle hotter than its target held the move until it had cooled to the target
      plus 1.5 C. A nozzle that held 1.5 C or more above its target never ended the wait without M108.
    - Reachable on the shipped config: `ADVANCED_PAUSE_FEATURE` and `FILAMENT_LOAD_UNLOAD_GCODES` are
      on, so the wait runs in `load_filament()` and `unload_filament()` (M600, M701, M702, and M600
      from the filament runout script) and when `wait_for_confirmation()` reheats after a heater
      timeout. `PREVENT_COLD_EXTRUSION` is on with `EXTRUDE_MINTEMP` 170, so a target below that is
      still raised to 170 C first, as in both trees. The `wait=true` path in `resume_print()` goes to
      `wait_for_hotend()` and is unchanged.
    - Behaviour change on this printer: with the nozzle above its target (for example M104 S200
      while the nozzle is at 240 C, then M702), filament now loads or unloads at once, as in 2.1.3,
      instead of waiting about 40 s for the nozzle to cool. Heat-ups from below the target end at the
      same point as before. A dry run (M111 S8) with no target no longer waits for the nozzle to reach
      0 C.
    - Exact copy of the 2.1.3 lines, with nothing changed for this printer. The `#if
      DISABLED(CREALITY_RTS)` guard comes with them; `CREALITY_RTS` is off in the shipped config, so
      the wait always runs, and the 2.1.3 `lcd_rts.h` include it pairs with was not added. The two
      helpers sit after `isCoolingHotend()` as in 2.1.3; the port's own `isHeatingHotend()` and
      `isCoolingHotend()` are unchanged. `hotendOnTarget()` has no caller in the port yet. The DWIN
      screen code does not call this wait. No suspected upstream bug was found for this item.
    - `tests/test-pause-temp-wait.sh` cuts `ensure_safe_temperature()` from the tree's pause.cpp and,
      where present, the two helpers from its temperature.h, and builds them on the host with stubs
      and the port's shipped flags. The thermal manager reads and the heat-up flag are modelled as
      both trees write them. Nozzle temperatures in 100 ms steps: heat-ups from 150 C and from 25 C
      (target raised to 170 C), a nozzle at 200, 201, 202 and 205 C for target 200, a nozzle cooling
      from 240 C, M108, M302, a dry run with no target, and the `wait=true` hand-off. In the 202 C,
      205 C and dry-run cases the port was still waiting at the 300 s cap, and from 240 C it waited
      38.5 s; 2.1.3 did not wait in any of them. The byte-for-byte match, the callers, the modelled
      text and the shipped config get a source-contract check only. Pinned base and patch 15: 16
      pass, 6 fail. Patch 16: 22 pass. Upstream 2.1.3: 19 pass, 3 skipped (its config ships with no
      DWIN screen and `ADVANCED_PAUSE_FEATURE` off). Host simulation only, not run on hardware.

19. M109 and M190 settle wait (module/temperature.h, temperature.cpp, inc/Conditionals-5-post.h,
    inc/SanityCheck.h). Patch 17 (`patches/forge-heater-settle.patch`) ports 2.1.3's heater range
    tracking and the waits built on it. `HeaterInfo`'s range tracking (`track_range()`,
    `is_in_range()`, `secs_in_range()`, `settled()`), the `now_sec()`, `hotend_settled()`,
    `bed_settled()`, `heaters_settled()` and `wait_for_settle()` block, the tracking lines at the
    top of `manage_hotends()` and `manage_heated_bed()`, `wait_for_bed()`, `wait_for_bed_heating()`,
    `wait_for_hotend_heating()`, the `preheat_for_probing()` wait, and the `TEMP_SETTLE_BAND` /
    `TEMP_BED_SETTLE_BAND` defaults and sanity check now match 2.1.3 byte for byte.
    `wait_for_hotend()` matches 2.1.3 byte for byte from its start through the settle loop, up to
    the `// If wait_for_heatup is set` comment. Its end-of-wait block after that comment is not a
    byte-for-byte copy; it keeps the port's context, listed below.
    - 2.1.3: each heater notes when it came within `TEMP_SETTLE_BAND` (default `TEMP_HYSTERESIS`,
      3 C here) of its target, and keeps that time until the target changes or the temperature
      moves more than `TEMP_HYSTERESIS` away. M109 and M190 wait until the heater has been in range
      for more than `TEMP_RESIDENCY_TIME` / `TEMP_BED_RESIDENCY_TIME` (10 s here), counting time it
      has already spent there. The G29 preheat waits for both heaters the same way with one
      `wait_for_settle()`, and the separate `wait_for_heat_soak()` is gone (the heat soak is part of
      `wait_for_settle()`).
    - The port started its own residency timer inside each wait, only once the heater came within
      `TEMP_WINDOW` (1 C), and kept nothing between waits. A heater already within 1 C when the wait
      started got a start time a third of the residency in the future, which the three-argument
      `PENDING()` reads as elapsed, so the wait ended after one loop with no residency at all. A
      heater that held 1 to 3 C off its target never started the timer, so the wait only ended with
      M108.
    - Reachable on the shipped config: every M109 and M190 (slicer start G-code) and the other
      `wait_for_hotend()` callers (such as the pause `wait=true` path), and G29, since `PREHEAT_BEFORE_LEVELING` is on (120 C nozzle,
      50 C bed). `LEVELING_HEAT_SOAK_TIME`, `WAIT_FOR_HOTEND` and `WAIT_FOR_BED_HEATER` are off, so
      the heat soak and the between-probes waits do not run.
    - Behaviour change on this printer: a normal heat-up now ends 10 to 11 s after the heater comes
      within 3 C of its target, a few seconds sooner than before. M109 or M190 right after the
      heater reached its target now waits out the rest of the 10 s, where the port skipped it; once
      the heater has been in range that long there is no wait. A heater that holds 1 to 3 C off its
      target now ends the wait after 10 to 11 s instead of waiting forever. G29 now waits for both
      heaters to settle (10 to 11 s in range each, together), including a higher target already set,
      where the port only waited for a heater below the leveling temperature. Host serial output
      shows ` W:?` while the heater is out of range. Not checked on hardware.
    - The end-of-wait block in `wait_for_hotend()` (after `// If wait_for_heatup is set`) is the
      port's, not 2.1.3's. Same as 2.1.3: the two comment lines, the `if (marlin.is_heating())`
      guard, `marlin.heatup_done()`, the `DWIN_CREALITY_LCD` lines that clear the heat flag and
      store `dwin_heat_time` from `print_job_timer`, the `SOVOL_SV06_RTS` branch, the
      `PRINTER_EVENT_LEDS` call and the `return true` / `return false`. Port-specific: the flag is
      the port's `HMI_flag.heat_flag` (2.1.3 renamed it `hmiFlag`); the port has no
      `CREALITY_RTS` branch; and the port calls `ui.reset_status()` only in an `#else` branch, so
      under `DWIN_CREALITY_LCD` it skips the call that 2.1.3 makes for every screen. The closing
      brace also lacks 2.1.3's `// Temperature::wait_for_hotend` comment. These lines do not
      affect when the wait ends; they are unchanged by patch 17 and outside this item. The port's chamber, cooler and
      probe waits still set `marlin.wait_for_heatup` directly, which 2.1.3 writes as
      `heatup_start()` / `heatup_done()`; they do the same thing. The DWIN screen code (lcd/dwin/creality) does not call these
      waits. Suspected upstream issues in the copied lines are listed in item 20.
    - `tests/test-heater-settle.sh` cuts `wait_for_hotend()`, `wait_for_bed()`,
      `wait_for_bed_heating()` and `preheat_for_probing()` from the tree's temperature.cpp and,
      where present, its range tracking, settle helpers and the tracking lines from
      `manage_hotends()` and `manage_heated_bed()`, and builds them on the host with stubs and the
      port's shipped flags. Each `idle()` is 100 ms: the scripted heaters move, then the tree's own
      tracking runs. Cases: heat-ups from 150 C (nozzle) and 40 C (bed) at 0.5 C/s, a heater
      settled for 60 s or for 4 s, heaters holding 2 C low, a new target, a 6 C dip, M109 R180 while
      cooling, M109/M190 S below the current temperature, M108, `wait_for_bed_heating()`, and the
      G29 preheat settled, 2 C low and from cold. On the port the 2 C low cases were still waiting at
      the 600 s cap and the 4 s case returned after one step; the heat-ups took 14 s after the band
      (108 s from 150 C). The byte-for-byte match, the M109/M190/G29 callers, the modelled text and
      the shipped config get a source-contract check only. Pinned base and patch 16: 16 pass, 23
      fail. Patch 17: 39 pass. Upstream 2.1.3: 36 pass, 3 skipped (its config ships with no DWIN
      screen). Host simulation only, not run on hardware.

20. Suspected upstream issues in the 2.1.3 settle code that patch 17 copies (module/temperature.h,
    temperature.cpp). CodeRabbit raised eight Minor findings on b9d63f9. Every line they point at is
    a byte-for-byte copy of 2.1.3, so the port keeps them exactly and none of them is changed here.
    Each one below is a suspected upstream issue, read from the source only: unverified, not run,
    not verified on hardware, and not fixed. Reachability is judged from the shipped config
    (`TEMP_RESIDENCY_TIME` and `TEMP_BED_RESIDENCY_TIME` 10, `LEVELING_HEAT_SOAK_TIME` off, so the
    G29 preheat runs `wait_for_settle()` with no soak).
    - (a) `wait_for_settle()` starts its report deadline `next_temp_ms` at 0, not `millis()`. With
      the signed `ELAPSED()`, a wait that starts when uptime is 0x80000001 ms or more would print
      no progress lines until the millisecond clock wraps. Only the reports; the wait still ends.
      Reachable in principle: G29's preheat uses this wait, after about 24.9 days of uptime.
      (2.1.3's and the port's `wait_for_hotend()` and `wait_for_bed()` start at 0 the same way.)
    - (b) M190 can print a negative wait such as ` W:-50`. `wait_for_bed()` is a `do` loop, so a
      bed that has been in range for 60 s prints one report before the settled test ends the wait.
      Serial output only. Reachable on the shipped config.
    - (c) With `TEMP_RESIDENCY_TIME` 0, `M109 R` below the current temperature returns without
      cooling, because the loop condition is first tested before `wants_to_cool` is set. NOT
      reachable on the shipped config (`TEMP_RESIDENCY_TIME` is 10).
    - (d) The residency record is not cleared when the target changes and changes back before the
      next temperature sample (`track_range()` runs only after a fresh sample). For example
      `M104 S0` then `M109 R200` with no sample in between keeps the old 200 C credit, so M109 can
      return without a new residency. Reachable on the shipped config, timing dependent.
    - (e) `settle_secs()` adds residency and soak in 16 bits, so a soak near 65535 s wraps to a
      short wait. NOT reachable on the shipped config (`LEVELING_HEAT_SOAK_TIME` off, the sum is 10).
    - (f) `in_range_sec` ages are clamped near 32767 s, so a soak longer than that would never
      finish. NOT reachable on the shipped config (no soak; the longest need is 10 s).
    - (g) Elapsed residency is not kept across the `millis()` rollover (about 49.7 days). The
      16-bit second counter jumps from 35127 to 0, so a heater that came into range just before
      the rollover reads about 30409 s in range and passes the 10 s check at once. Reachable on
      the shipped config only after about 49.7 days of uptime.
    - (h) A second counter of 0 means "not in range", so a heater that comes into range in the
      second the counter wraps (every 65536 s, about 18.2 hours of uptime) is stored as second 1,
      reads as 65535 s in range, and passes the residency at once. Reachable on the shipped config
      in that one-second window.

21. FT Motion input shaper gains (module/ft_motion/shaping.cpp). Patch 18
    (`patches/forge-ftm-shaper-gains.patch`) ports 2.1.3's `AxisShaping::set_axis_shaping_A()`.
    shaping.cpp now matches 2.1.3 byte for byte.
    - 2.1.3: the 2HEI shaper keeps its vibration tolerance at 0.001 or more inside
      `set_axis_shaping_A()` (`sq(_MAX(vtol, 0.001f))`), and the MZV shaper damps each impulse by
      `K^0.75`, because its impulses are 0.375 periods apart (as in Klipper's `get_mzv_shaper`).
    - The port used `vtol` as given for 2HEI. With `vtol` 0, `X` is 0 and `Ai[0]` is 0/0, so all four
      2HEI gains were NaN, and the centroid used for the delay indices was NaN too. For MZV the port
      damped each impulse by `K`, the factor for impulses half a period apart, so with damping above 0
      the gains were wrong (at zeta 0.1: 0.390, 0.402, 0.207 instead of 0.365, 0.407, 0.227) and the
      shaper left residual vibration at its own design frequency.
    - Reachable on the shipped config: `FT_MOTION` and `FTM_IS_DEFAULT_MOTION` are on, so every move
      goes through FT Motion, and all nine shapers are compiled in. `M493 C6` selects 2HEI for X and Y
      and `M493 Q` accepts a vibration tolerance from 0.0 to 1.0 (`goodVtol()`), so `M493 C6 Q0` from a
      host or a G-code file reaches the NaN gains. `M493 C8` and the DWIN input shaping screen select
      MZV. The shipped defaults (X off, Y 3HEI at 42 Hz, zeta 0.1, vtol 0.05) use neither case.
    - Behaviour change on this printer: 2HEI with a vtol below 0.001 now shapes with vtol 0.001, as in
      2.1.3. With `Q0` that replaces the NaN gains; a vtol between 0 and 0.001 (for example `Q0.0005`,
      which M493 accepts and stores as given) also gets slightly different gains. M493 still reports
      the stored value. MZV with damping above 0 now uses the 2.1.3 gains, with no residual vibration
      at the design frequency (at zeta 0.1 the port left 2.5 %, at 0.25 it left 3.8 %). At zeta 0 MZV
      is unchanged. ZV, ZVD, ZVDD, ZVDDD, EI, 3HEI, and 2HEI with vtol at or above 0.001 are
      unchanged. What the steppers did with NaN gains on the printer was not traced or tested, and the
      effect of the MZV change on print quality was not measured.
    - Exact copy of the 2.1.3 lines, with nothing changed for this printer. The patch also brings
      2.1.3's comment that external calibration tools mirror these formulas, and drops `FTM_SHAPER_MZV`
      from the `K2` condition, since MZV no longer uses `K2`. `set_axis_shaping_N()` already matched
      2.1.3. The DWIN screen code does not call these functions. No suspected upstream bug was found for
      this item.
    - `tests/test-ftm-shaper-gains.sh` cuts `set_axis_shaping_A()`, `set_axis_shaping_N()` and the
      shaper enum from the tree's shaping.cpp and shaping.h, and builds them on the host with the port's
      shipped flags. Every shaper at zeta 0, 0.1 and 0.25, and the EI shapers at vtol 0, 0.05 and 1:
      gains finite, not negative, summing to 1 and equal to an independent reference (Klipper's
      formulas, the binomial extension of ZVD for ZVDD and ZVDDD), delay indices at 42 Hz and 20 Hz,
      and zero residual vibration at the 42 Hz design frequency for ZV to ZVDDD and MZV. On the host the
      port's NaN centroid rounded to a delay index of 0; what `lroundf()` of NaN gives on the printer's
      MCU was not checked. The byte-for-byte match, the `update_shaping_params()` calls, M493's shaper
      numbers and vtol range, the modelled struct and the shipped config get a source-contract check
      only. Pinned base and patch 17: 137 pass, 16 fail. Patch 18: 153 pass. Upstream 2.1.3: 149 pass,
      4 skipped (its config ships with `FT_MOTION` off and no DWIN screen). Host simulation only, not
      run on hardware.

22. SD abort G-code (MarlinCore.cpp). Patch 19 (`patches/forge-sd-abort-gcode.patch`) ports 2.1.3's
    `#ifdef EVENT_GCODE_SD_ABORT` block in `abortSDPrinting()`, and that block now matches 2.1.3 byte
    for byte. The rest of the function was already the same: the whole of `abortSDPrinting()` (25
    lines, from its opening line to its closing brace) was diffed against 2.1.3 after the patch and
    is identical.
    - 2.1.3: the abort G-code is queued with `queue.enqueue_now()`, which puts each line in the command
      ring as its own command, and then `motion.report_position()` prints the position.
    - The port used `queue.inject()`. An injected string is held as a single pointer, and `inject_P()`
      replaces it (queue.h: "Aborts the current PROGMEM queue"). So a screen command injected while the
      abort G-code was still running replaced the rest of it, and a command injected before Stop that
      had not run yet was replaced by the abort G-code. No position was reported.
    - Reachable on the shipped config: `EVENT_GCODE_SD_ABORT` is `"G28XY\nG1 X0 Y215\nM84"`, and
      every SD print stop runs `abortSDPrinting()`: the DWIN Stop button on the print screen and on the
      filament-runout screen, and M524. While the G28XY of the abort runs, the DWIN screens can inject
      `G28` (Prepare > Home and Prepare > Move) or `M84` (Prepare > Disable steppers), and the pause
      screens inject `G1 F1200 X0 Y0`. On the host, an inject during the G28XY dropped
      `G1 X0 Y215`, and a `G28` inject dropped `M84` as well, so the bed was not brought forward
      and the steppers stayed on until the idle timeout. How often a screen inject lands in that
      window on the printer was not measured.
    - Behaviour change on this printer: on a plain Stop the same three lines run once each, in the
      same order. They now wait in the 16-entry command ring, which `abortSDPrinting()` clears just
      before. With no serial host sending commands during the Stop, the ring still has room and
      queueing them does not wait; item 23 covers a host that refills the ring first. A screen
      command injected while they run now runs first (injected commands go ahead of the ring), and
      then the rest of the abort G-code still runs. A
      command injected before Stop that has not run yet now runs before the abort G-code instead of
      being dropped. After every SD abort the serial port now prints one position report
      (`report_logical_position()` and `stepper.report_positions()`). It is printed after the
      quickstop and before the abort G-code moves the head, so it gives the position where the print
      stopped, not the parked position. Nothing changes on the DWIN screen.
    - Exact copy of the 2.1.3 lines. The `TERN_(CREALITY_RTS, RTS_UpdatePosition());` line is copied
      too; `CREALITY_RTS` is off on the shipped config, so it compiles to nothing. The rest of
      `abortSDPrinting()` already matched 2.1.3. `enqueue_now_P()` and `enqueue_one_now()` match 2.1.3
      (items 12-14, including the 500-idle `_full` bound). The suspected upstream issue CodeRabbit
      raised on the copied `enqueue_now()` line (the ring can be refilled from serial before it runs)
      is item 23; the line is kept exactly as 2.1.3 has it.
    - Not in this patch: a pulled SD card is still never released (`manage_media()` tests `stat`
      where 2.1.3 tests `old_real`), so the DWIN's card-removed abort in `HMI_SDCardUpdate()` does not
      reach `abortSDPrinting()`; the DWIN pauses the print with M25 instead.
    - `tests/test-sd-abort-gcode.sh` cuts `abortSDPrinting()` from the tree's MarlinCore.cpp,
      `enqueue_now_P()`, `enqueue_one_now()`, `process_injected_command_P()` and
      `process_injected_command()` from its queue.cpp, and the `inject_P()`, `inject()` and
      `enqueue_now()` lines from its queue.h, and builds them on the host with the port's shipped
      flags and abort G-code. It checks that each abort line runs once and in order on a plain Stop,
      with a `G28` or `M84` inject during the abort G28XY, and with a `G1 F1200 X0 Y0` inject already
      waiting; that the steps before the abort G-code keep their order; and that the position is
      reported once, after the quickstop and before the first abort line runs. The ring, parser and
      the rest of Marlin are stubs, and the driver's `advance()` copies the tree's order (injected
      commands first). The host build does not model serial commands arriving during the quickstop
      (item 23). The byte-for-byte match of the whole function (by sha256), that order in the tree's
      `advance()`, the main loop call, `Motion::report_position()`, `CREALITY_RTS` off, the shipped
      abort G-code and the DWIN Stop and inject sites get a source-contract check only. Pinned base
      and patch 18: 19 pass, 8 fail. Patch 19: 27 pass. Upstream 2.1.3: 24 pass, 3 skipped (its config
      sets `"G28XY"` and has no DWIN screen). Host simulation only, not run on hardware.

23. Suspected upstream issue in the 2.1.3 SD abort G-code queueing that patch 19 copies
    (MarlinCore.cpp `abortSDPrinting()`). CodeRabbit raised one Major finding on fcb59b7, on the
    `queue.enqueue_now(F(EVENT_GCODE_SD_ABORT));` line. That line is a byte-for-byte copy of 2.1.3, so
    the port keeps it exactly and it is not changed here. This is a suspected upstream issue, read
    from the source only: unverified, not run, not verified on hardware, and not fixed.
    - The finding: `abortSDPrinting()` clears the command ring, then `motion.quickstop_stepper()` waits
      in `planner.synchronize()`, which calls `idle()`. `idle()` calls `manage_inactivity()`, which
      calls `queue.get_available_commands()` (the port's MarlinCore.cpp and 2.1.3's both do), so serial
      lines that arrive during that wait go into the ring. Nothing drains the ring until
      `abortSDPrinting()` returns. If the ring is full, `enqueue_one_now()` retries through about 500
      `idle()` calls, prints `_full` and drops the line, for each abort line. The abort G-code
      (`G28XY`, `G1 X0 Y215`, `M84`) would then not run. The port's old `queue.inject()` needed no ring
      space, so this case is new on this printer with patch 19.
    - Checked in the source: the `manage_inactivity()` call to `get_available_commands()`, the 16-entry
      ring (`BUFSIZE 16`) and the bound in `enqueue_one_now()`. Not checked: how long the quickstop
      wait lasts on the printer, and whether any host sends that many lines in it.
    - Reachability on the shipped config: only with a serial host attached during an SD print stop
      that sends 14 or more commands without waiting for each `ok` while the quickstop runs (14 drops
      the last abort line, 16 drops all three). Marlin sends `ok` after each command runs and
      `ADVANCED_OK` is off, so a host that waits for `ok` before each line cannot fill the ring this
      way. NOT reachable from the DWIN screen alone, with no host sending.
    - The host test does not model serial input during the quickstop, so it does not cover this case.

24. Shared stepper enable pin and axis trust (module/stepper.cpp). Patch 20
    (`patches/forge-shared-enable-trust.patch`) ports 2.1.3's `_disable_axis_steppers()` and
    `_disable_overlapping_axes()` helpers and their calls in `disable_axis()` and `disable_extruder()`.
    After the patch, the tree's stepper.cpp from `void Stepper::enable_axis(` to the end of
    `disable_axis()` (helpers and doc comment included), and `enable_extruder()` with
    `disable_extruder()`, were diffed against 2.1.3 and are identical. The rest of stepper.cpp is
    not claimed to match.
    - Both shipped boards drive the X, Y, Z and E0 enable lines from one pin, PC3: C13
      (`pins_CREALITY_V3_GD303.h`) and C14 (`pins_CREALITY_F401_C14.h`, and `pins_CREALITY_F401.h`
      when `E3V3SE_C14` is off). `can_axis_disable()` only lets that pin go off once every axis on it is marked
      disabled, so the last axis disabled powers off all four motors.
    - 2.1.3: when the pin goes off, `_disable_overlapping_axes()` also runs `DISABLE_AXIS_<N>()` for
      every other axis on that pin, and `DISABLE_AXIS_<N>()` marks the axis untrusted
      (`motion.set_axis_untrusted()`).
    - The port ran `DISABLE_AXIS_<N>()` only for the axis that was being disabled when the pin went
      off. The other axes lost power but stayed trusted. After M84 (`disable_all_steppers()` disables
      E0 last, so no axis was marked untrusted) X, Y and Z all stayed trusted; with E0 never enabled,
      Z was marked untrusted and X and Y were not.
    - Reachable on the shipped config: M84 or M18 with no axes, the DWIN Prepare > Disable steppers
      item (injects M84), the shipped SD abort G-code (ends with M84), the DWIN screens that call
      `planner.finish_and_disable()`, M81, and M18/M84 with axes when the last enabled axis on the pin
      is among them (for example `M18 X Y Z E`). `M84 X Y E` leaves Z enabled, so the pin stays on
      and nothing changes there in either tree.
    - Behaviour change on this printer: when the shared enable pin goes off, X, Y and Z are now all
      marked untrusted, as in 2.1.3. They stay untrusted until they are homed again; powering the
      motors back on (M17 or the next move) does not restore it. Homed bits are not touched, so
      `G28 O` and `homing_needed()` behave as before (`HOME_AFTER_DEACTIVATE` is off). What reads
      trust on the shipped config: the DWIN position line now blinks blank for an untrusted axis (the
      reduced-accuracy warning; `DISABLE_REDUCED_ACCURACY_WARNING` is off), and a probe with Z
      untrusted may now go 10 mm further below the expected trigger point before it stops
      (`probe.cpp`, `z_probe_low_point`). `HOME_BEFORE_FILAMENT_CHANGE` and `EP_BABYSTEPPING` are off,
      so M600 and M293/M294 do not change. When the pin stays on (another axis on it is still
      enabled), nothing changes, and the M18/M84 shared-pin warnings print as before.
    - Exact copy of the 2.1.3 lines, including the `TERN_(EXTENSIBLE_UI, ...)` line, which compiles
      to nothing on the shipped config. No suspected upstream issue was found in the copied lines
      while reading them; none is listed.
    - `tests/test-shared-enable-trust.sh` cuts the tree's stepper.h enable-overlap block and its
      `axis_enabled`, `mark_axis_enabled()`, `mark_axis_disabled()` and `can_axis_disable()`, its
      indirection.h enable and disable macros for X, Y, Z and E0, its stepper.cpp `enable_axis()` to
      `disable_axis()` and `enable_extruder()` to `disable_all_steppers()`, and its
      `try_to_disable()` from M17_M18_M84.cpp, and builds them on the host with the shipped pins
      (all four enable lines on one pin) and flags. It checks M84 after a print, M84 with E0 never
      enabled, `M84 X Y E`, `M18 X Y Z E`, `M18 E`, `M18 Z`, `M18 X` then `M18 Y Z E`, and M84
      then M17: whether the pin is off, which axes are trusted, and the shared-pin warnings. The pin,
      the motion trust bits and serial are stubs. The byte-for-byte match (by sha256), the M18/M84
      and `finish_and_disable()` paths, the shipped pins and flags, the probe low point and the DWIN
      trust and Disable steppers sites get a source-contract check only. Pinned base and patch 19:
      39 pass, 21 fail. Patch 20: 60 pass. The same counts on the C14 tree staged by build.sh, before
      and after patch 20. Upstream 2.1.3: 56 pass, 4 skipped (its config is not the
      port's: no DWIN screen and no CREALITY_V3_GD303 pins file). Host simulation only, not run on
      hardware.

25. EEPROM init fallback (module/settings.cpp `MarlinSettings::load()`). Patch 21
    (`patches/forge-eeprom-init.patch`) ports 2.1.3's fallback lines in `load()`. After the patch,
    the tree's whole `load()` (24 lines) was diffed against 2.1.3 and is identical. `init_eeprom()`
    in settings.h already matched 2.1.3 and is not changed. The rest of settings.cpp is not claimed
    to match.
    - When the stored settings are not valid (`validate()` fails: version or CRC mismatch, such as
      the first boot after a new `EEPROM_VERSION`), `load()` falls back to the defaults. The shipped
      config has `EEPROM_SETTINGS` and `EEPROM_AUTO_INIT` on and `EEPROM_INIT_NOW` off.
    - 2.1.3: with `EEPROM_AUTO_INIT`, it calls `init_eeprom()` (`reset()`, then `save()`) and shows
      "EEPROM Initialized" on the LCD and serial only when `init_eeprom()` returns true. Without an
      init option it calls `reset()` alone.
    - The port called `reset()`, then `init_eeprom()` (a second `reset()`), and showed "EEPROM
      Initialized" whatever `init_eeprom()` returned.
    - Reachable on the shipped config: at boot (`first_load()`), with M501, and with the DWIN
      Control > Load item, each time the stored data is not valid. The second `reset()` runs on every
      such fallback. The message after a failed save needs `save()` to return false. On the shipped
      boards (BL24CXX I2C EEPROM, `access_start()` always returns true) that happens through the size
      check: `EEPROM_WRITE()` ignores `write_data()`'s result, but a byte that does not read back
      makes `write_data()` return before it advances the position, so the data size comes out short
      and `save()` returns false. So an EEPROM that does not take a data write is the case where the
      port showed "EEPROM Initialized" and 2.1.3 does not. How often that happens on a printer was
      not measured.
    - Behaviour change on this printer: when the stored settings are not valid, the defaults are now
      applied by one `reset()` instead of two. Read from the source, `reset()` only sets defaults, so
      the settings that result are expected to be the same; this was not checked line by line or
      run on hardware. When the save works, "EEPROM Initialized" shows once on the LCD and serial, as
      before. When the save fails, it no longer shows; the defaults are still in use, and nothing is
      stored, as before. Valid EEPROM data loads as before.
    - Exact copy of the 2.1.3 lines, including the `#else` branch, which compiles out on the shipped
      config. No suspected upstream issue was found in the copied lines; item 26 covers a suspected
      upstream issue in `save()`, which this patch does not change.
    - Not in this patch: 2.1.3 also returns `ERR_EEPROM_NOPROM` from `_load()` when `EEPROM_START()`
      fails and then skips the LCD alert for it in `validate()`. The port returns no error there. On
      the shipped boards `EEPROM_START()` does not fail (`access_start()` always returns true), so
      this is not reachable and is left as is.
    - `tests/test-eeprom-init.sh` cuts the tree's `load()` from settings.cpp and `init_eeprom()` from
      settings.h and builds them on the host twice, with `EEPROM_AUTO_INIT` (the shipped config) and
      with no init option. `validate()`, `_load()`, `reset()`, `save()` and `report()` are stubs that
      count calls, and the LCD and serial messages are recorded. It checks a valid EEPROM, a valid
      EEPROM with a failed read, and an invalid EEPROM with a working and with a failed save: the
      return value, how many times `reset()` and `save()` run and in what order, and the messages.
      The byte-for-byte match (by sha256) of `load()` and `init_eeprom()`, the callers, how `save()`
      can fail, the shipped config, the EEPROM type in the board's pins.h entry (C13 and C14), the
      BL24CXX HAL and the DWIN Load item get a source-contract check only. Pinned base and patch 20:
      28 pass, 5 fail. Patch 21: 33 pass. The same counts on the C13 and C14 trees staged by
      build.sh, before and after patch 21. Upstream 2.1.3: 28 pass, 5 skipped (its config is not the
      port's: no DWIN screen and no CREALITY_V3_GD303 pins file). Host simulation only, not run on
      hardware.

26. Suspected upstream issue in 2.1.3 `MarlinSettings::save()` (module/settings.cpp), which patch 21
    does not change. Read from the source only: unverified, not run, not verified on hardware, and
    not fixed.
    - `save()` takes the size check before it writes the header (`version_str`, then `final_crc`),
      and `EEPROM_WRITE()` ignores `write_data()`'s result. So a byte of the header that does not
      read back prints "Error writing to EEPROM!" but `save()` still returns true. M500 then reports
      the settings as stored, and with patch 21's copied `if (init_eeprom())` the fallback still
      shows "EEPROM Initialized". The port's `save()` and 2.1.3's have this order alike.
    - Reachability on the shipped config: only when the BL24CXX does not take one of the header
      bytes (the first 6 bytes written at offset 100) while the data bytes were written. The next
      boot then finds a version or CRC mismatch and falls back to the defaults again (item 25), so
      the settings are not silently corrupted. A failed data byte is caught by the size check.

27. Manual PID editor floor (lcd/dwin/creality/dwin.cpp `HMI_HM_PID_Value_Set()`). Patch 22
    (`patches/forge-manual-pid-floor.patch`). This is port-specific code. Marlin 2.1.3's
    `DWIN_CREALITY_LCD` screen has no manual PID editor, so there is nothing upstream to port. The
    fix is the smallest change that removes the bug. For reference only, 2.1.3's ProUI PID editor
    (`setKp()`, not compiled on this printer) has a floor of 0.
    - The editor is Control > Temperature > manual PID. Its six rows are nozzle P, I and D and bed
      P, I and D. The encoder changes the value in steps of 0.01. Fast turning multiplies the step by
      up to 100 (`EncoderRate` is on in this editor).
    - Before the patch the value had no lower bound. Turning down past 0.00 gave a negative value.
      The screen could not draw it correctly. On confirm, the negative value went into
      `HMI_ValueStruct.HM_PID_Value[]` and into the heater's live gain: `Kp` as is, `Ki` and `Kd`
      through `scalePID_i()` and `scalePID_d()`. Leaving the editor with Back calls
      `settings.save()`, so the negative gain was also stored in the EEPROM.
    - Reachable on the shipped config (`PIDTEMP` and `PIDTEMPBED` on, 320 px DWIN screen) on both
      boards. Nozzle I (3.93) and bed I (14.29) go below 0 after a few fast turns.
    - Read from the source (not run on a heater): `PID_t::get_pid_output()` (module/temperature.h)
      clamps the output to 0..`MAX_POW`, and the integral term to 0..`MAX_POW - MIN_POW`. Inside
      `PID_FUNCTIONAL_RANGE` the error is target minus current, so a negative gain can add heater
      output, not only lower it. A negative `Kp` adds output while the temperature is above the
      target. A negative `Kd` adds output while the temperature is rising. A negative `Ki` builds up
      the integral term while the temperature is above the target, up to full power, and brings it
      back down to 0 while below. So the heater can be driven past its target as well as held below
      it. Outside that band the output is full power or off, as before.
    - Patch 22 adds `NOLESS(HMI_ValueStruct.HM_PID_Temp_Value, 0)` in both paths of the editor:
      turning, and confirming. A value already stored below 0 (saved by the unpatched firmware)
      becomes 0.00 when its row is confirmed.
    - No ceiling was added. A gain above the screen's 999.99 can come from autotune or M301/M304,
      and it is kept as edited. Values from 0.00 up behave as before.
    - Not changed: the auto-PID target editor (`HMI_AUTO_PID_Value_Set()`) keeps its target in a
      `uint16_t`. A turn larger than the current value would wrap it and then clamp it to the
      maximum. On the shipped firmware the fast encoder rate is off for that editor (commented out
      there by Creality "to solve the problem of hot bed value jump"), so a single turn step is 1
      and the 60 °C / 100 °C minimums cannot wrap. Not reachable as shipped, so left as is.
    - `tests/test-manual-pid.sh` cuts the tree's `Apply_Encoder()`, `Set_HM_Value_PID()` and
      `HMI_HM_PID_Value_Set()` out of dwin.cpp and builds them on the host with the encoder, the
      screen and the heaters stubbed. For each of the six rows it checks four things: turning past
      0.00 at the fast rate stops at 0.00 on the screen; the confirmed value and the applied gain are
      0; an ordinary edit inside the range applies the edited value; a stored -5.00 confirmed
      unchanged applies no negative gain. It also checks that 1500.01 for bed D is kept. When the
      tree has the floor, the test also removes it again and requires the same 24 checks to fail.
      Counts: pinned base and patch 21, 7 pass and 24 fail; patch 22, 31 pass. The same counts hold
      on the C13 and C14 trees staged by build.sh, before and after patch 22. Upstream 2.1.3: no
      counterpart (not run). Host simulation only, not run on hardware.

28. M600 and runout park height (gcode/feature/pause/M600.cpp). Not patched; a documented
    divergence. 2.1.3 starts M600 with `xyz_pos_t park_point NOZZLE_PARK_POINT;`. The upstream 2.1.3
    `Configuration.h` has `NOZZLE_PARK_POINT { (X_MIN_POS + 10), (Y_MAX_POS - 10), 20 }`,
    `NOZZLE_PARK_Z_RAISE_MIN 2` and `Z_MAX_POS 200`. The port's shipped `Configuration.h` has
    `NOZZLE_PARK_POINT { (0), (0), 0 }`, `NOZZLE_PARK_Z_RAISE_MIN 5` and `Z_MAX_POS 250`. The
    port's M600 starts with `xyz_pos_t park_point { (0), (0), 40 };`. Numbers below are for the port's
    config unless a line says upstream.
    - `pause_print()` calls `Nozzle::park_mode_0_height(park_point.z)` (libs/nozzle.cpp, same code in
      both trees): `max(park_z, min(Z_MAX_POS, current_z + NOZZLE_PARK_Z_RAISE_MIN))`. `Z_MAX_POS`
      caps only the current-Z-plus-raise term, not the final height, so a `park_point.z` above
      `Z_MAX_POS` (for example `M600 Z300`) is still used as given.
    - Against the port's own config (Z0 park point, 5 mm raise, Z250), a 2.1.3 M600 with no `Z` word
      lifts the nozzle up to 5 mm from where it is. Near the Z limit the lift is smaller: from Z248 it
      parks at Z250, a 2 mm lift. The port lifts it to at least Z40, which matches that only when the
      nozzle is already at Z35 or higher. Below that the port lifts more.
    - An explicit `Z` on M600 gives the same result in both trees only when both use the same
      `NOZZLE_PARK_Z_RAISE_MIN` and `Z_MAX_POS`. With each tree's own shipped config, `M600 Z10` at
      current Z10 gives 12 upstream (2 mm raise) and 15 in the port (5 mm raise).
    - It also applies to filament runout, because the port's config sets `FILAMENT_RUNOUT_SCRIPT` to
      `"M600"`.
    - With the port's config, X and Y park at 0, 0 in both trees; the upstream config parks X and Y
      at X_MIN_POS + 10, Y_MAX_POS - 10. The 40 looks like a deliberate Creality-style choice, but no
      commit in this repo says so. Read from the source only; not run on a printer and no host test
      added.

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
