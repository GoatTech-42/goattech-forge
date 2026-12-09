#!/usr/bin/env python3
"""Exercise pin validation only on temporary copies, never the source tree."""
import importlib.util
import pathlib
import re
import shutil
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('pins', ROOT/'scripts/verify-patch-pins.py')
pins = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pins)


class PatchPins(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        shutil.copy(ROOT/'build.sh', self.root/'build.sh')
        shutil.copytree(ROOT/'patches', self.root/'patches')
        (self.root/'.github/workflows').mkdir(parents=True)
        shutil.copy(ROOT/'.github/workflows/patch-chain-tests.yml', self.root/'.github/workflows/patch-chain-tests.yml')
        shutil.copytree(ROOT/'tests', self.root/'tests', ignore=shutil.ignore_patterns('__pycache__'))
        self.workflow = self.root/'.github/workflows/patch-chain-tests.yml'
        self.build = self.root/'build.sh'
        self.patch = self.root/'patches/forge-diag-menu.patch'

    def edit(self, old, new):
        self.build.write_text(self.build.read_text().replace(old, new))

    def test_clean(self):
        self.assertEqual(pins.verify(self.root), 22)

    def test_e_step_remainder_last(self):
        # The planner patch is pinned as patch 7 and applied after the menu patch.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH7="patches/forge-e-step-remainder.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE6"'), build.index('apply "$PATCH_FILE7"'))

    def test_missing_patch7_declaration(self):
        self.edit('FORGE_PATCH7=', 'OLD_PATCH7=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch7_tamper(self):
        path = self.root/'patches/forge-e-step-remainder.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_fan_kickstart_last(self):
        # The fan kickstart patch is pinned as patch 8 and applied after patch 7.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH8="patches/forge-fan-kickstart-resync.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE7"'), build.index('apply "$PATCH_FILE8"'))

    def test_missing_patch8_declaration(self):
        self.edit('FORGE_PATCH8=', 'OLD_PATCH8=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch8_tamper(self):
        path = self.root/'patches/forge-fan-kickstart-resync.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_homing_current_last(self):
        # The homing current patch is pinned as patch 9 and applied after patch 8.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH9="patches/forge-homing-current-per-call.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE8"'), build.index('apply "$PATCH_FILE9"'))

    def test_missing_patch9_declaration(self):
        self.edit('FORGE_PATCH9=', 'OLD_PATCH9=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch9_tamper(self):
        path = self.root/'patches/forge-homing-current-per-call.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_parser_numbers_last(self):
        # The number parsing patch is pinned as patch 10 and applied after patch 9.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH10="patches/forge-parser-numbers.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE9"'), build.index('apply "$PATCH_FILE10"'))

    def test_missing_patch10_declaration(self):
        self.edit('FORGE_PATCH10=', 'OLD_PATCH10=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch10_tamper(self):
        path = self.root/'patches/forge-parser-numbers.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_queue_fetch_last(self):
        # The queue fetch patch is pinned as patch 11 and applied after patch 10.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH11="patches/forge-queue-fetch.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE10"'), build.index('apply "$PATCH_FILE11"'))

    def test_missing_patch11_declaration(self):
        self.edit('FORGE_PATCH11=', 'OLD_PATCH11=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch11_tamper(self):
        path = self.root/'patches/forge-queue-fetch.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_unscaled_e_move_last(self):
        # The extruder-only move patch is pinned as patch 12 and applied after patch 11.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH12="patches/forge-unscaled-e-move.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE11"'), build.index('apply "$PATCH_FILE12"'))

    def test_missing_patch12_declaration(self):
        self.edit('FORGE_PATCH12=', 'OLD_PATCH12=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch12_tamper(self):
        path = self.root/'patches/forge-unscaled-e-move.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_pause_purge_last(self):
        # The post-load purge patch is pinned as patch 13 and applied after patch 12.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH13="patches/forge-pause-purge.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE12"'), build.index('apply "$PATCH_FILE13"'))

    def test_missing_patch13_declaration(self):
        self.edit('FORGE_PATCH13=', 'OLD_PATCH13=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch13_tamper(self):
        path = self.root/'patches/forge-pause-purge.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_g30_home_first_last(self):
        # The G30 homing check patch is pinned as patch 14 and applied after patch 13.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH14="patches/forge-g30-home-first.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE13"'), build.index('apply "$PATCH_FILE14"'))

    def test_missing_patch14_declaration(self):
        self.edit('FORGE_PATCH14=', 'OLD_PATCH14=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch14_tamper(self):
        path = self.root/'patches/forge-g30-home-first.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_thermal_watch_handoff_last(self):
        # The heater watch hand-off patch is pinned as patch 15 and applied after patch 14.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH15="patches/forge-thermal-watch-handoff.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE14"'), build.index('apply "$PATCH_FILE15"'))

    def test_missing_patch15_declaration(self):
        self.edit('FORGE_PATCH15=', 'OLD_PATCH15=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch15_tamper(self):
        path = self.root/'patches/forge-thermal-watch-handoff.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_pause_temp_wait_last(self):
        # The pause temperature wait patch is pinned as patch 16 and applied after patch 15.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH16="patches/forge-pause-temp-wait.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE15"'), build.index('apply "$PATCH_FILE16"'))

    def test_missing_patch16_declaration(self):
        self.edit('FORGE_PATCH16=', 'OLD_PATCH16=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch16_tamper(self):
        path = self.root/'patches/forge-pause-temp-wait.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_heater_settle_last(self):
        # The M109/M190 settle wait patch is pinned as patch 17 and applied after patch 16.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH17="patches/forge-heater-settle.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE16"'), build.index('apply "$PATCH_FILE17"'))

    def test_missing_patch17_declaration(self):
        self.edit('FORGE_PATCH17=', 'OLD_PATCH17=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch17_tamper(self):
        path = self.root/'patches/forge-heater-settle.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_ftm_shaper_gains_last(self):
        # The FT Motion shaper gains patch is pinned as patch 18 and applied after patch 17.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH18="patches/forge-ftm-shaper-gains.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE17"'), build.index('apply "$PATCH_FILE18"'))

    def test_missing_patch18_declaration(self):
        self.edit('FORGE_PATCH18=', 'OLD_PATCH18=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch18_tamper(self):
        path = self.root/'patches/forge-ftm-shaper-gains.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_sd_abort_gcode_last(self):
        # The SD abort G-code patch is pinned as patch 19 and applied after patch 18.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH19="patches/forge-sd-abort-gcode.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE18"'), build.index('apply "$PATCH_FILE19"'))

    def test_missing_patch19_declaration(self):
        self.edit('FORGE_PATCH19=', 'OLD_PATCH19=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch19_tamper(self):
        path = self.root/'patches/forge-sd-abort-gcode.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_shared_enable_trust_last(self):
        # The shared stepper enable pin patch is pinned as patch 20 and applied after patch 19.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH20="patches/forge-shared-enable-trust.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE19"'), build.index('apply "$PATCH_FILE20"'))

    def test_missing_patch20_declaration(self):
        self.edit('FORGE_PATCH20=', 'OLD_PATCH20=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch20_tamper(self):
        path = self.root/'patches/forge-shared-enable-trust.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_eeprom_init_last(self):
        # The EEPROM init fallback patch is pinned as patch 21 and applied after patch 20.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH21="patches/forge-eeprom-init.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE20"'), build.index('apply "$PATCH_FILE21"'))

    def test_missing_patch21_declaration(self):
        self.edit('FORGE_PATCH21=', 'OLD_PATCH21=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch21_tamper(self):
        path = self.root/'patches/forge-eeprom-init.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_manual_pid_floor_last(self):
        # The manual PID editor floor patch is pinned as patch 22 and applied after patch 21.
        build = self.build.read_text()
        self.assertIn('FORGE_PATCH22="patches/forge-manual-pid-floor.patch"', build)
        self.assertLess(build.index('apply "$PATCH_FILE21"'), build.index('apply "$PATCH_FILE22"'))

    def test_missing_patch22_declaration(self):
        self.edit('FORGE_PATCH22=', 'OLD_PATCH22=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_patch22_tamper(self):
        path = self.root/'patches/forge-manual-pid-floor.patch'
        path.write_bytes(path.read_bytes() + b'\n')
        with self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
            pins.verify(self.root)

    def test_ci_order_matches(self):
        pins.verify_ci_order(self.root)

    def test_ci_missing_reordered_duplicate(self):
        original = self.workflow.read_text()
        first = 'forge-dwin-input-shaping-menu'
        second = 'forge-74-sdclose-guard'
        variants = (original.replace(first+' ', '', 1),
                    original.replace(first+' '+second, second+' '+first, 1),
                    original.replace(first+' ', first+' '+first+' ', 1))
        for changed in variants:
            with self.subTest(workflow=changed):
                self.workflow.write_text(changed)
                with self.assertRaisesRegex(ValueError, 'CI patch sequence'):
                    pins.verify_ci_order(self.root)
        self.workflow.write_text(original)

    def test_ci_duplicate_loop(self):
        self.workflow.write_text(self.workflow.read_text()+'\n          for p in extra; do\n')
        with self.assertRaisesRegex(ValueError, 'exactly one patch loop'):
            pins.verify_ci_order(self.root)

    def test_each_patch_tamper(self):
        for path in (self.root/'patches').glob('*.patch'):
            original = path.read_bytes()
            path.write_bytes(original + b'\n')
            with self.subTest(path=path.name), self.assertRaisesRegex(ValueError, 'SHA256 mismatch'):
                pins.verify(self.root)
            path.write_bytes(original)

    def test_declaration_past_count(self):
        self.build.write_text(self.build.read_text()+'\nFORGE_PATCH23="patches/forge-diag-menu.patch"\n')
        with self.assertRaisesRegex(ValueError, 'FORGE_PATCH23: declared past'):
            pins.verify(self.root)
        self.build.write_text(self.build.read_text().replace('FORGE_PATCH23=', 'EXPECTED_PATCH23_SHA256='))
        with self.assertRaisesRegex(ValueError, 'EXPECTED_PATCH23_SHA256: declared past'):
            pins.verify(self.root)

    def test_unpinned_patch_file(self):
        (self.root/'patches/forge-extra.patch').write_bytes(self.patch.read_bytes())
        with self.assertRaisesRegex(ValueError, 'forge-extra.patch: patch file not pinned'):
            pins.verify(self.root)

    def edit_workflow(self, old, new):
        text = self.workflow.read_text()
        self.assertIn(old, text)
        self.workflow.write_text(text.replace(old, new, 1))

    def test_ci_gates_clean(self):
        pins.verify_ci_gates(self.root)

    def test_ci_stage_step_missing(self):
        self.edit_workflow(pins.STAGE_STEP, 'true')
        with self.assertRaisesRegex(ValueError, 'stage-only'):
            pins.verify_ci_gates(self.root)

    def test_ci_one_board(self):
        self.edit_workflow('board: [c13, c14]', 'board: [c13]')
        with self.assertRaisesRegex(ValueError, 'c13 and c14'):
            pins.verify_ci_gates(self.root)

    def test_ci_skips_a_test(self):
        for name in ('test-eeprom-init.sh', 'test-menu-source.sh', 'test-harness-real-planner.sh', 'test-build-gates.sh'):
            with self.subTest(test=name):
                original = self.workflow.read_text()
                self.workflow.write_text(original.replace('bash tests/'+name, 'echo tests/'+name))
                with self.assertRaisesRegex(ValueError, 'CI does not run tests/'+name):
                    pins.verify_ci_gates(self.root)
                self.workflow.write_text(original)

    def test_ci_commented_test(self):
        for name, prefix in (('test-eeprom-init.sh', '# '), ('test-harness-real-planner.sh', '# run: ')):
            with self.subTest(test=name):
                original = self.workflow.read_text()
                changed = re.sub(r'^( +)(run: )?bash tests/' + re.escape(name), lambda m: m.group(1) + prefix + 'bash tests/' + name, original, count=1, flags=re.M)
                self.assertNotEqual(changed, original)
                self.workflow.write_text(changed)
                with self.assertRaisesRegex(ValueError, 'CI does not run tests/'+name):
                    pins.verify_ci_gates(self.root)
                self.workflow.write_text(original)

    def test_ci_skipped_or_dropped_job(self):
        stage = '        run: |\n          set -euo pipefail\n          ' + pins.STAGE_STEP
        cases = (
            (stage, '        if: false\n' + stage, 'if'),
            (stage, '        continue-on-error: true\n' + stage, 'continue-on-error'),
            ('board: [c13, c14]', 'board: [c13, c14]\n        exclude:\n          - board: c13', 'exclude'),
            ('board: [c13, c14]', 'board: [c13, c14]\n        include:\n          - board: c15', 'include'),
            ('    runs-on: ubuntu-24.04', "    if: github.event_name == 'push'\n    runs-on: ubuntu-24.04", 'if'),
        )
        for old, new, key in cases:
            with self.subTest(key=key, new=new):
                original = self.workflow.read_text()
                self.assertIn(old, original)
                self.workflow.write_text(original.replace(old, new, 1))
                with self.assertRaisesRegex(ValueError, 'CI must not use '+key):
                    pins.verify_ci_gates(self.root)
                self.workflow.write_text(original)

    def test_ci_no_tests_found(self):
        for path in (self.root/'tests').glob('test-*.sh'):
            path.unlink()
        with self.assertRaisesRegex(ValueError, 'no tests'):
            pins.verify_ci_gates(self.root)

    def test_ci_unpinned_action(self):
        for ref in ('v4', 'main', '11d5960'):
            with self.subTest(ref=ref):
                original = self.workflow.read_text()
                self.workflow.write_text(re.sub(r'actions/checkout@[0-9a-f]{40}', 'actions/checkout@'+ref, original))
                with self.assertRaisesRegex(ValueError, 'not pinned to a commit'):
                    pins.verify_ci_gates(self.root)
                self.workflow.write_text(original)

    def test_ci_floating_runner(self):
        self.edit_workflow('runs-on: ubuntu-24.04', 'runs-on: ubuntu-latest')
        with self.assertRaisesRegex(ValueError, 'runner image not pinned'):
            pins.verify_ci_gates(self.root)

    def test_missing_patch(self):
        self.patch.unlink()
        with self.assertRaisesRegex(ValueError, 'regular file'):
            pins.verify(self.root)

    def test_duplicate_declaration(self):
        self.build.write_text(self.build.read_text()+'\nFORGE_PATCH6="patches/forge-diag-menu.patch"\n')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_missing_declaration(self):
        self.edit('FORGE_PATCH6=', 'OLD_PATCH6=')
        with self.assertRaisesRegex(ValueError, 'exactly one'):
            pins.verify(self.root)

    def test_malformed_hash(self):
        self.edit('EXPECTED_PATCH6_SHA256="', 'EXPECTED_PATCH6_SHA256="z')
        with self.assertRaisesRegex(ValueError, 'invalid SHA256'):
            pins.verify(self.root)

    def test_dynamic_declaration(self):
        self.edit('FORGE_PATCH6="patches/forge-diag-menu.patch"', 'FORGE_PATCH6=$(exit 9)')
        with self.assertRaisesRegex(ValueError, 'unsupported declaration'):
            pins.verify(self.root)

    def test_parent_path(self):
        self.edit('patches/forge-diag-menu.patch', '../forge-diag-menu.patch')
        with self.assertRaisesRegex(ValueError, 'invalid patch path'):
            pins.verify(self.root)

    def test_symlink(self):
        self.patch.unlink()
        self.patch.symlink_to(self.root/'patches/forge-diag-generator.patch')
        with self.assertRaisesRegex(ValueError, 'regular file'):
            pins.verify(self.root)


if __name__ == '__main__':
    unittest.main()
