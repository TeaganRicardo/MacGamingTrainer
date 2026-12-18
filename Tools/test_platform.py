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
    'Modules/hades2/tests/test_hades2_save_journeys_macos.py': 65,
    'Modules/hades/tests/test_hades_frontend.py': 31,
    'tests/test_core_host_lifecycle_macos.py': 29,
    'tests/test_core_save_manager_macos.py': 28,
    'Modules/hades2/tests/test_hades2_model_flow.py': 21,
    'tests/test_core_generic_save_editor_macos.py': 11,
    'tests/test_reference_fixture_session_integration.py': 8,
    'Modules/hades/tests/test_hades_rosetta_mailbox_macos.py': 7,
}
DEFAULT_SECONDS = 5


def platform_for_test(path):
    """Read literal test-lane declaration from the test itself."""
    return platform_for_source(path.read_text(encoding='utf-8'), str(path))


def platform_for_source(source, filename):
    tree = ast.parse(source, filename=filename)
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


WINDOW_DECLARATIONS = ('none', 'gui-session')


def windows_for_test(path):
    """Read a test's literal window declaration; undeclared means it may use windows.

    Returns 'none', 'may-use' (undeclared) or 'gui-session'.

    ``MGT_MACOS_WINDOWS = 'none'`` states that the test and every process it
    starts open no window, panel or menu, activate no app, need no focus, and
    start no fixture game process that the Host finds system-wide by name.
    Only such tests may run beside another job on the shared self-hosted Mac
    without the machine-wide window lock (Tools/ci_runner/window_lock.py).

    ``MGT_MACOS_WINDOWS = 'gui-session'`` states that the test needs a
    logged-in GUI (Aqua) session on the console: an app that becomes active, a
    key window, or AppKit services reached over XPC. It takes the window lock
    like an undeclared test. A runner without such a session, like the
    self-hosted Mac's LaunchDaemon, fails these tests although hosted runners
    pass them, so the Mac worker (.github/workflows/macos-local-tests.yml)
    leaves any test unit that selects one to its hosted twin; ask with
    ``--needs-gui-session``. Declare it, with the evidence beside it, only
    for a test seen to fail for that reason.
    """
    tree = ast.parse(path.read_text(encoding='utf-8'), filename=str(path))
    values = [
        node.value
        for node in tree.body
        if isinstance(node, (ast.Assign, ast.AnnAssign))
        for target in (node.targets if isinstance(node, ast.Assign) else [node.target])
        if isinstance(target, ast.Name) and target.id == 'MGT_MACOS_WINDOWS'
    ]
    if values and (len(values) != 1 or not isinstance(values[0], ast.Constant)
                   or values[0].value not in WINDOW_DECLARATIONS):
        raise ValueError(f"{path}: expected one literal MGT_MACOS_WINDOWS = 'none' or 'gui-session' declaration")
    return values[0].value if values else 'may-use'


def needs_gui_session(paths, root=ROOT):
    """The given tests that declare they need a logged-in GUI session, in input order."""
    return [path for path in paths if windows_for_test(Path(root) / path) == 'gui-session']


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
    parser.add_argument('--needs-gui-session', action='store_true',
                        help="after sharding, print only tests that declare MGT_MACOS_WINDOWS = 'gui-session'")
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
    if args.needs_gui_session:
        try:
            selected = needs_gui_session(selected)
        except (OSError, SyntaxError, ValueError) as error:
            print(f'Window declaration check failed: {error}', file=sys.stderr)
            return 2
    if selected:
        print('\n'.join(selected))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
