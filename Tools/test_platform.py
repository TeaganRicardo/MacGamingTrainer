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
# December 2026). --shard and CI lane grouping use them only to balance the
# parts: a test missing here counts DEFAULT_SECONDS, so a stale table makes
# parts uneven, never skips a test. Refresh from run_macos_checks.sh output.
HOSTED_SECONDS = {
    'Modules/hades/tests/test_hades_workbench_availability.py': 170,
    'Modules/hades2/tests/test_hades2_model_flow.py': 124,
    'Modules/hades/tests/test_hades_frontend.py': 115,
    'Modules/hades/tests/test_hades_direct_session.py': 100,
    'Modules/hades/tests/test_hades_worker_catalog.py': 90,
    'Modules/hades2/tests/test_hades2_worker_reads.py': 90,
    'Modules/hades2/tests/test_hades2_save_journeys_macos.py': 72,
    'Modules/deadcells/tests/test_deadcells_live_lifecycle_macos.py': 76,
    'tests/test_mailbox_rendezvous_macos.py': 28,
    'Modules/hades2/tests/test_hades2_worker_save_selection.py': 25,
    'tests/test_core_host_lifecycle_macos.py': 25,
    'tests/test_reference_fixture_session_integration.py': 25,
    'Modules/hades2/tests/test_hades2_direct_attach_macos.py': 24,
    'tests/test_core_save_manager_macos.py': 23,
    'tests/test_backend_request_outcomes.py': 20,
    'Modules/deadcells/tests/test_deadcells_worker_offline_contract.py': 16,
    'Modules/hades/tests/test_hades_worker_save_replay.py': 16,
    'Modules/deadcells/tests/test_deadcells_direct_session.py': 14,
    'tests/test_multi_game_context_state.py': 10,
    'Modules/deadcells/tests/test_deadcells_worker_offline.py': 10,
    'tests/test_core_generic_save_editor_macos.py': 8,
    'Modules/hades/tests/test_hades_rosetta_mailbox_macos.py': 6,
}
DEFAULT_SECONDS = 5


def platform_for_test(path):
    """Read literal test-lane declaration from the test itself."""
    return platform_for_source(path.read_text(encoding='utf-8'), str(path))


def platform_for_source(source, filename):
    return _platform_for_tree(ast.parse(source, filename=filename), filename)


def _platform_for_tree(tree, filename):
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
        raise ValueError(f"{filename}: expected one literal MGT_PLATFORM = 'macos' or 'both' declaration")
    return platforms[0].value if platforms else 'linux'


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


def _selected_test_trees(platform, root, scope):
    for relative in tracked_tests(root, scope=scope):
        path = Path(root) / relative
        tree = ast.parse(path.read_text(encoding='utf-8'), filename=str(path))
        if _platform_for_tree(tree, str(path)) in (platform, 'both'):
            yield relative, tree


def select_tests(platform, root=ROOT, scope='all'):
    """Discover one lane before sharding; a rename preserves its declarations."""
    return [relative for relative, _ in _selected_test_trees(platform, root, scope)]


def native_numeric_coverage(root=ROOT, scope='all'):
    """Find the declared journey and completion marker on selected macOS tests."""
    if scope == 'all':
        from module_inventory import discover_module_ids
        scopes = ["core", *sorted(discover_module_ids(root))]
    else:
        scopes = [scope]
    contracts = []
    for owner in scopes:
        start = len(contracts)
        selected = list(_selected_test_trees('macos', root, owner))
        for relative, tree in selected:
            declared = [
                node.value
                for node in tree.body
                if isinstance(node, ast.Assign)
                and any(isinstance(target, ast.Name) and target.id == "MGT_NATIVE_NUMERIC_COVERAGE"
                        for target in node.targets)
            ]
            if not declared:
                continue
            try:
                contract = ast.literal_eval(declared[0]) if len(declared) == 1 else None
            except (ValueError, SyntaxError):
                contract = None
            if not (
                isinstance(contract, tuple) and len(contract) == 2
                and all(isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9_.-]+", value) for value in contract)
            ):
                raise ValueError(f"{relative}: expected MGT_NATIVE_NUMERIC_COVERAGE = (journey, completion_marker)")
            contracts.append((relative, *contract))
        if len(contracts) == start:
            raise ValueError(
                f"{owner}: no tracked macOS test declares required numeric coverage; "
                "register a native fixture journey and completion marker with MGT_NATIVE_NUMERIC_COVERAGE"
            )
    return contracts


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
    parser.add_argument('--native-numeric-coverage', action='store_true',
                        help='require native coverage in every selected scope and list its test contracts')
    args = parser.parse_args()
    if args.native_numeric_coverage and (args.platform != 'macos' or args.exclude or args.shard or args.only):
        parser.error('--native-numeric-coverage requires an unfiltered macOS scope')
    scope = args.scope or os.environ.get('MGT_CI_SCOPE') or 'all'
    if scope not in ('all', 'core') and not (ROOT / 'Modules' / scope / 'module.json').is_file():
        print(f'Unknown test scope: {scope!r}', file=sys.stderr)
        return 2
    try:
        if args.native_numeric_coverage:
            for contract in native_numeric_coverage(scope=scope):
                print('	'.join(contract))
            return 0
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
