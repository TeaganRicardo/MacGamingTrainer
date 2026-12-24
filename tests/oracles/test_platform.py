"""Independent discovery oracle, including historical pre-header revisions."""
import ast
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# Median seconds of the slow macOS tests on the hosted runner (Build 2 macOS,
# December 2026). --shard and CI lane grouping use them only to balance the
# parts: a test missing here counts DEFAULT_SECONDS, so a stale table makes
# parts uneven, never skips a test. Refresh from run_macos_checks.sh output.
HOSTED_SECONDS = json.loads((ROOT / "Tools/test_platform_weights.json").read_text(encoding="utf-8"))
DEFAULT_SECONDS = 5


def platform_for_test(path):
    """Read literal test-lane declaration from the test itself."""
    return platform_for_source(path.read_text(encoding='utf-8'), str(path))


def header_for_source(source, filename):
    lines = source.splitlines()
    index = int(bool(lines and lines[0].startswith("#!")))
    prefix = "# mgt-test:"
    if len(lines) <= index or not lines[index].startswith(prefix):
        return None
    fields = lines[index][len(prefix):].split()
    if (len(fields) not in (1, 3) or fields[0] not in ("macos", "both")
            or any(not re.fullmatch(r"[A-Za-z0-9_.-]+", part) for part in fields[1:])):
        raise ValueError(f"{filename}: expected # mgt-test: macos|both [journey completion_marker]")
    return fields[0], tuple(fields[1:])


def platform_for_source(source, filename):
    # Historical comparisons also read source from before the switch to headers.
    header = header_for_source(source, filename)
    return header[0] if header else _platform_for_tree(ast.parse(source, filename=filename), filename)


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
        source = path.read_text(encoding='utf-8')
        header = header_for_source(source, str(path))
        tree = None if header else ast.parse(source, filename=str(path))
        detected = header[0] if header else _platform_for_tree(tree, str(path))
        if detected in (platform, 'both'):
            yield relative, header, tree


def select_tests(platform, root=ROOT, scope='all'):
    """Discover one lane before sharding; a rename preserves its declarations."""
    return [relative for relative, _, _ in _selected_test_trees(platform, root, scope)]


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
        for relative, header, tree in selected:
            if header is not None:
                if header[1]:
                    contracts.append((relative, *header[1]))
                continue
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
