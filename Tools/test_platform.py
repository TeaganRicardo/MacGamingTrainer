#!/usr/bin/env python3
"""Select tracked test entrypoints by their top-level platform declaration."""
import argparse
import ast
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# Median seconds of the slow macOS tests on the hosted runner (Build 2 macOS,
# December 2026). --shard uses them only to balance the parts: a test missing
# here counts DEFAULT_SECONDS, so a stale table makes parts uneven, never
# skips a test. Refresh it from the per-test times that run_macos_checks.sh prints.
HOSTED_SECONDS = {
    'Modules/hades2/tests/test_hades2_save_editor_frontend.py': 31,
    'tests/test_core_host_lifecycle_macos.py': 30,
    'tests/test_backend_stderr_liveness.py': 29,
    'Modules/hades2/tests/test_hades2_lldb_breakpoint_lifetime.py': 28,
    'tests/test_multi_game_context_state.py': 26,
    'Modules/hades2/tests/test_hades2_advanced_save_frontend.py': 26,
    'tests/test_reference_fixture_session_integration.py': 25,
    'Modules/hades2/tests/test_hades2_model_flow.py': 25,
    'tests/test_core_generic_save_editor_macos.py': 24,
    'Modules/hades2/tests/test_hades2_repeated_actions_frontend.py': 20,
    'Modules/hades/tests/test_hades_frontend.py': 15,
    'tests/test_core_save_manager_lifecycle_u01_u02.py': 17,
    'Modules/hades2/tests/test_hades2_save_container_frontend.py': 16,
    'Modules/hades2/tests/test_hades2_save_record_frontend.py': 15,
    'tests/test_macos_fixture_worker_ownership.py': 14,
    'Modules/hades/tests/test_hades_save_editor_frontend.py': 13,
    'Modules/hades2/tests/test_hades2_backend_state_cleanup.py': 13,
    'Modules/hades2/tests/test_hades2_save_editor_player_journey.py': 10,
}
DEFAULT_SECONDS = 5


def platform_for_test(path):
    """Read literal test-lane declaration from the test itself."""
    tree = ast.parse(path.read_text(encoding='utf-8'), filename=str(path))
    platforms = []
    for node in tree.body:
        if isinstance(node, ast.AnnAssign):
            targets = [node.target]
        elif isinstance(node, ast.Assign):
            targets = node.targets
        else:
            continue
        for target in targets:
            if isinstance(target, ast.Name) and target.id == 'MGT_PLATFORM':
                platforms.append(node.value)
    if platforms and (
        len(platforms) != 1
        or not isinstance(platforms[0], ast.Constant)
        or platforms[0].value != 'macos'
    ):
        raise ValueError(f"{path}: expected one literal MGT_PLATFORM = 'macos' declaration")
    return 'macos' if platforms else 'linux'


def shard(paths, part, parts):
    """Return part ``part`` (1-based) of ``parts`` with similar hosted seconds, in input order."""
    loads = [0] * parts
    members = [set() for _ in range(parts)]
    for path in sorted(paths, key=lambda path: (-HOSTED_SECONDS.get(path, DEFAULT_SECONDS), path)):
        lightest = loads.index(min(loads))
        loads[lightest] += HOSTED_SECONDS.get(path, DEFAULT_SECONDS)
        members[lightest].add(path)
    return [path for path in paths if path in members[part - 1]]


def shard_argument(value):
    match = re.fullmatch(r'([1-9][0-9]*)/([1-9][0-9]*)', value)
    if not match or int(match[1]) > int(match[2]):
        raise argparse.ArgumentTypeError('expected K/N with 1 <= K <= N')
    return int(match[1]), int(match[2])


def estimated_seconds(paths):
    """Return estimated hosted macOS seconds for the given test paths."""
    return sum(HOSTED_SECONDS.get(path, DEFAULT_SECONDS) for path in paths)


def _scope_globs(scope):
    if scope == 'all':
        return [':(glob)tests/test_*.py', ':(glob)Modules/*/tests/test_*.py']
    if scope == 'core':
        return [':(glob)tests/test_*.py']
    if not re.fullmatch(r'[A-Za-z0-9_-]+', scope):
        raise ValueError(f'Invalid test scope: {scope!r}')
    return [f':(glob)Modules/{scope}/tests/test_*.py']


def tracked_tests(root=ROOT, scope='all'):
    globs = _scope_globs(scope)
    paths = subprocess.check_output(
        ['git', 'ls-files', '-z', '--', *globs],
        cwd=root, text=True,
    )
    return [path for path in paths.split('\0') if path]


def select_tests(platform, root=ROOT, scope='all'):
    """Discover one lane before sharding; a rename preserves its declarations."""
    selected = []
    for path in tracked_tests(root, scope=scope):
        if platform_for_test(Path(root) / path) == platform:
            selected.append(path)
    return selected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('platform', choices=('linux', 'macos'))
    parser.add_argument('--scope', default=None,
                        help='select only all, core, or a single game module id')
    parser.add_argument('--exclude', action='append', default=[], metavar='PATH',
                        help='leave out this test; may repeat')
    parser.add_argument('--shard', type=shard_argument, metavar='K/N',
                        help='select part K of N parts with similar hosted run time')
    parser.add_argument('--only', type=Path, metavar='FILE',
                        help='keep only the discovered tests listed in FILE, before sharding')
    args = parser.parse_args()
    scope = args.scope or os.environ.get('MGT_CI_SCOPE') or 'all'
    if scope not in ('all', 'core') and not (ROOT / 'Modules' / scope / 'module.json').is_file():
        print(f'Unknown test scope: {scope!r}', file=sys.stderr)
        return 2
    try:
        selected = select_tests(args.platform, scope=scope)
        if args.only is not None:
            listed = set(args.only.read_text(encoding='utf-8').splitlines())
            selected = [path for path in selected if path in listed]
    except (OSError, SyntaxError, ValueError, subprocess.CalledProcessError) as error:
        print(f'Test discovery failed: {error}', file=sys.stderr)
        return 2
    selected = [path for path in selected if path not in args.exclude]
    if args.shard:
        selected = shard(selected, *args.shard)
    if selected:
        print('\n'.join(selected))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
