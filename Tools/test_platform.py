#!/usr/bin/env python3
"""Select tracked test entrypoints by their top-level platform declaration."""
import argparse
import ast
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
    'Modules/hades/tests/test_hades_frontend.py': 182,
    'tests/test_viewport_feedback.py': 52,
    'tests/test_trainer_text_field_appearance.py': 35,
    'Modules/hades2/tests/test_hades2_save_editor_frontend.py': 31,
    'tests/test_core_host_lifecycle_macos.py': 30,
    'tests/test_backend_stderr_liveness.py': 29,
    'tests/test_cross_module_geometry_macos.py': 29,
    'Modules/hades2/tests/test_hades2_lldb_breakpoint_lifetime.py': 28,
    'tests/test_multi_game_context_state.py': 26,
    'Modules/hades2/tests/test_hades2_advanced_save_frontend.py': 26,
    'tests/test_reference_fixture_session_integration.py': 25,
    'tests/test_core_generic_save_editor_macos.py': 24,
    'Modules/hades2/tests/test_hades2_repeated_actions_frontend.py': 20,
    'tests/test_core_save_manager_lifecycle_u01_u02.py': 17,
    'Modules/hades2/tests/test_hades2_save_container_frontend.py': 16,
    'Modules/hades2/tests/test_hades2_save_record_frontend.py': 15,
    'tests/test_macos_fixture_worker_ownership.py': 14,
    'Modules/hades/tests/test_hades_save_editor_frontend.py': 13,
    'Modules/hades2/tests/test_hades2_backend_state_cleanup.py': 13,
    'Modules/hades2/tests/test_hades2_model_flow.py': 11,
    'Modules/hades2/tests/test_hades2_save_editor_player_journey.py': 10,
}
DEFAULT_SECONDS = 5


def platform_for_test(path):
    tree = ast.parse(path.read_text(encoding='utf-8'), filename=str(path))
    declarations = []
    for node in tree.body:
        if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            if node.target.id == 'MGT_PLATFORM':
                declarations.append(node.value)
        elif isinstance(node, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id == 'MGT_PLATFORM' for target in node.targets
        ):
            declarations.append(node.value)
    if declarations and (
        len(declarations) != 1
        or not isinstance(declarations[0], ast.Constant)
        or declarations[0].value != 'macos'
    ):
        raise ValueError(f"{path}: expected one literal MGT_PLATFORM = 'macos' declaration")
    return 'macos' if declarations else 'linux'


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


def tracked_tests(root=ROOT):
    paths = subprocess.check_output(
        ['git', 'ls-files', '-z', '--', ':(glob)tests/test_*.py', ':(glob)Modules/*/tests/test_*.py'],
        cwd=root, text=True,
    )
    return [path for path in paths.split('\0') if path]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('platform', choices=('linux', 'macos'))
    parser.add_argument('--exclude', action='append', default=[], metavar='PATH',
                        help='leave out this test; may repeat')
    parser.add_argument('--shard', type=shard_argument, metavar='K/N',
                        help='select part K of N parts with similar hosted run time')
    args = parser.parse_args()
    try:
        selected = [path for path in tracked_tests() if platform_for_test(ROOT / path) == args.platform]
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
