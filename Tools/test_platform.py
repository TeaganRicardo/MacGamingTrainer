#!/usr/bin/env python3
"""Select tracked test entrypoints by their top-level platform declaration."""
import argparse
import ast
import json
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
    'Modules/hades2/tests/test_hades2_save_journeys_macos.py': 65,
    'Modules/hades2/tests/test_hades2_repeated_actions_frontend.py': 38,
    'Modules/hades2/tests/test_hades2_save_editor_frontend.py': 38,
    'Modules/hades2/tests/test_hades2_backend_state_cleanup.py': 32,
    'Modules/hades/tests/test_hades_frontend.py': 31,
    'Modules/hades2/tests/test_hades2_lldb_breakpoint_lifetime.py': 29,
    'tests/test_core_host_lifecycle_macos.py': 29,
    'tests/test_core_save_manager_macos.py': 28,
    'Modules/hades2/tests/test_hades2_model_flow.py': 21,
    'Modules/hades2/tests/test_hades2_panels_frontend.py': 17,
    'Modules/hades/tests/test_hades_save_editor_frontend.py': 12,
    'tests/test_core_generic_save_editor_macos.py': 11,
    'tests/test_multi_game_context_state.py': 10,
    'tests/test_reference_module_section_observation.py': 9,
    'tests/test_reference_fixture_session_integration.py': 8,
    'tests/test_reference_module_save_editor_macos.py': 8,
    'Modules/hades/tests/test_hades_rosetta_mailbox_macos.py': 7,
    'tests/test_macos_fixture_worker_ownership.py': 13,
    'tests/test_backend_stderr_liveness.py': 5,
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
        or platforms[0].value not in ('macos', 'both')
    ):
        raise ValueError(f"{path}: expected one literal MGT_PLATFORM = 'macos' or 'both' declaration")
    return platforms[0].value if platforms else 'linux'


def windows_for_test(path):
    """Read a test's literal window declaration; undeclared means it may use windows.

    ``MGT_MACOS_WINDOWS = 'none'`` states that the test and every process it
    starts open no window, panel or menu, activate no app and need no focus.
    Only such tests may share the Mac with a test that does.
    """
    tree = ast.parse(path.read_text(encoding='utf-8'), filename=str(path))
    values = [
        node.value
        for node in tree.body
        if isinstance(node, (ast.Assign, ast.AnnAssign))
        for target in (node.targets if isinstance(node, ast.Assign) else [node.target])
        if isinstance(target, ast.Name) and target.id == 'MGT_MACOS_WINDOWS'
    ]
    if values and (len(values) != 1 or not isinstance(values[0], ast.Constant) or values[0].value != 'none'):
        raise ValueError(f"{path}: expected one literal MGT_MACOS_WINDOWS = 'none' declaration")
    return 'none' if values else 'may-use'


def windowless_jobs(jobs, root=ROOT):
    """Return the planned macOS shards whose every test declares it opens no windows.

    Uses the same discovery and sharding as run_macos_checks.sh for a module or
    core scope. An empty shard, an `all` scope or any undeclared test is not
    windowless.
    """
    eligible = []
    for job in jobs:
        scope, (part, parts) = job['scope'], shard_argument(job['shard'])
        if scope == 'all':
            continue
        tests = shard(select_tests('macos', root, scope=scope), part, parts)
        if tests and all(windows_for_test(Path(root) / path) == 'none' for path in tests):
            eligible.append(job)
    return eligible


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
        if platform_for_test(Path(root) / path) in (platform, 'both'):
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
    parser.add_argument('--windowless-jobs', metavar='JSON',
                        help='print the JSON list of these planned macOS shards that open no windows')
    args = parser.parse_args()
    if args.windowless_jobs is not None:
        try:
            jobs = json.loads(args.windowless_jobs)
            if not isinstance(jobs, list) or not all(
                    isinstance(job, dict) and set(job) == {'scope', 'shard'} for job in jobs):
                raise ValueError('expected a JSON list of {"scope", "shard"} objects')
            for job in jobs:
                if job['scope'] != 'core' and not (ROOT / 'Modules' / str(job['scope']) / 'module.json').is_file():
                    raise ValueError(f"unknown test scope: {job['scope']!r}")
            print(json.dumps(windowless_jobs(jobs), separators=(',', ':')))
        except (OSError, SyntaxError, ValueError, TypeError, argparse.ArgumentTypeError,
                subprocess.CalledProcessError) as error:
            print(f'Windowless shard selection failed: {error}', file=sys.stderr)
            return 2
        return 0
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
