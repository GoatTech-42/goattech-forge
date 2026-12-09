#!/usr/bin/env python3
"""Verify build.sh's twenty-one patch declarations and the CI gates without executing shell code."""
import hashlib
import pathlib
import re
import sys

PATCH_COUNT = 21


def verify(root):
    root = pathlib.Path(root).resolve()
    lines = (root / 'build.sh').read_text().splitlines()
    declared = set()
    for number in range(1, PATCH_COUNT + 1):
        suffix = '' if number == 1 else str(number)
        values = []
        for key in ('FORGE_PATCH' + suffix, 'EXPECTED_PATCH' + suffix + '_SHA256'):
            declarations = [line for line in lines if re.match(r'^\s*' + re.escape(key) + r'\s*=', line)]
            if len(declarations) != 1:
                raise ValueError(f'{key}: expected exactly one declaration')
            match = re.fullmatch(re.escape(key) + r'="([^"\r\n]+)"', declarations[0])
            if not match:
                raise ValueError(f'{key}: unsupported declaration syntax')
            values.append(match.group(1))
        name, expected = values
        if not re.fullmatch(r'patches/[A-Za-z0-9_-]+\.patch', name):
            raise ValueError(f'{name}: invalid patch path')
        if not re.fullmatch(r'[0-9a-f]{64}', expected):
            raise ValueError(f'{name}: invalid SHA256 pin')
        path = root / name
        if path.is_symlink() or not path.is_file() or not path.resolve().is_relative_to(root):
            raise ValueError(f'{name}: patch must be a regular file inside the repository')
        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        if actual != expected:
            raise ValueError(f'{name}: SHA256 mismatch')
        declared.add(name)
    # Nothing past the count: a patch 22 declared in build.sh but not counted
    # here would be applied by build.sh while CI checks only the first 21.
    pinned = {'' if n == 1 else str(n) for n in range(1, PATCH_COUNT + 1)}
    for line in lines:
        match = re.match(r'^\s*(FORGE_PATCH|EXPECTED_PATCH)(\d*)(_SHA256)?\s*=', line)
        if match and match.group(2) not in pinned:
            raise ValueError(f'{match.group(1)}{match.group(2)}{match.group(3) or ""}: declared past the {PATCH_COUNT} pinned patches')
    for path in sorted((root / 'patches').glob('*.patch')):
        if 'patches/' + path.name not in declared:
            raise ValueError(f'patches/{path.name}: patch file not pinned in build.sh')
    return PATCH_COUNT



def verify_ci_order(root):
    """Check the current literal workflow loop, not arbitrary shell syntax."""
    root = pathlib.Path(root)
    verify(root)
    build = (root / 'build.sh').read_text()
    expected = []
    for number in range(1, PATCH_COUNT + 1):
        suffix = '' if number == 1 else str(number)
        # verify() has already rejected duplicate or nonliteral declarations.
        name = re.search(r'^FORGE_PATCH' + suffix + r'="([^"\n]+)"$', build, re.M).group(1)
        expected.append(pathlib.PurePosixPath(name).stem)
    workflow = (root / '.github/workflows/patch-chain-tests.yml').read_text()
    loops = re.findall(r'^ *for p in (.*); do$', workflow, re.M)
    if len(loops) != 1:
        raise ValueError('CI must contain exactly one patch loop')
    if loops[0].split() != expected:
        raise ValueError('CI patch sequence differs from verified build declarations')


ACTION_PIN = re.compile(r'^\s*(?:- )?uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}(?: #.*)?$')
STAGE_STEP = 'bash build.sh "${{ matrix.board }}" --stage-only'


def verify_ci_gates(root):
    """CI must stage build.sh on both boards, run every test, and pin what it runs on."""
    root = pathlib.Path(root)
    workflow = (root / '.github/workflows/patch-chain-tests.yml').read_text()
    lines = workflow.splitlines()
    if len(re.findall(r'^ +board: \[c13, c14\]', workflow, re.M)) != 1:
        raise ValueError('CI matrix must cover exactly boards c13 and c14')
    # Nothing may drop a board job, skip a step or let a failing step pass.
    for line in lines:
        key = re.match(r'^\s*(?:- )?(include|exclude|if|continue-on-error)\s*:', line)
        if key:
            raise ValueError(f'CI must not use {key.group(1)}: {line.strip()}')
    if [line.strip() for line in lines].count(STAGE_STEP) != 1:
        raise ValueError('CI must run build.sh --stage-only once per matrix board')
    tests = sorted((root / 'tests').glob('test-*.sh'))
    if not tests:
        raise ValueError('no tests/test-*.sh found')
    for test in tests:
        # A line of a run block, or a one-line run: field; never a comment.
        pattern = r'^(?: +| +(?:- )?run: )bash tests/' + re.escape(test.name) + r'(?: |$)'
        if not re.search(pattern, workflow, re.M):
            raise ValueError(f'CI does not run tests/{test.name}')
    uses = [line for line in lines if re.match(r'^\s*(?:- )?uses:', line)]
    if not uses:
        raise ValueError('CI has no checkout step')
    for line in uses:
        if not ACTION_PIN.match(line):
            raise ValueError(f'CI action not pinned to a commit: {line.strip()}')
    runners = [line for line in lines if re.match(r'^\s*runs-on:', line)]
    if not runners:
        raise ValueError('CI has no runs-on')
    for line in runners:
        if not re.fullmatch(r'\s*runs-on: ubuntu-\d+\.\d+', line):
            raise ValueError(f'CI runner image not pinned: {line.strip()}')


def main():
    if len(sys.argv) != 1:
        print('usage: verify-patch-pins.py', file=sys.stderr)
        return 2
    try:
        root = pathlib.Path(__file__).resolve().parents[1]
        count = verify(root)
        verify_ci_order(root)
        verify_ci_gates(root)
    except (OSError, ValueError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 1
    print(f'PASS: {count} patch pins and CI sequence match build.sh; CI stages both boards, runs every test and is pinned')
    return 0


if __name__ == '__main__':
    sys.exit(main())
