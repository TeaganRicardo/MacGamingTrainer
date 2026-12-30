"""Reusable per-module contract helpers shared across isolated module test suites."""

from __future__ import annotations

import ast
import io
from importlib.util import resolve_name
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import tokenize

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "Tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from module_inventory import discover_module_manifests, find_module_manifest  # noqa: E402

LANGUAGES = ("zh-CN", "en")
FILE_NAME = re.compile(r"\.(?:json|log|lua|py|strings|swift)$")
NOT_A_KEY_CONTEXT = re.compile(
    r"(?:(?:accessibilityIdentifier|forKey|\bid|\bsectionID)\s*:|(?:accessibilityIdentifier|trainerSectionTarget|\.emit)\s*\()\s*$"
)
SWIFT_TOKENS = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/')
LUA_TOKENS = re.compile(r'--\[\[[\s\S]*?\]\]|--[^\n]*|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'')
CJK_RE = re.compile(r"[\u3400-\u9fff]")
# Host and pack strings both use numbered brace arguments. Leave ordinary
# percentages and adjacent words alone, including "50% speed".
PRINTF_ARGUMENT = re.compile(r"%(?:[1-9]\d*\$)?[-+#]*\d*(?:\.\d+)?(?:hh|ll|[hlLztj])?(?:@|[diuoxXfFeEgGaAcCsSp](?![A-Za-z]))")


def load_strings_table(path: Path) -> dict[str, str]:
    rows: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("//"):
            continue
        match = re.fullmatch(r'"([^"]+)"\s*=\s*"(.*)";', line)
        assert match, f"invalid row: {path}: {raw}"
        assert match.group(1) not in rows, f"duplicate key: {path}: {match.group(1)}"
        rows[match.group(1)] = match.group(2)
    return rows


def load_json_localization_table(english_path: Path) -> tuple[str, dict[str, dict[str, str]]]:
    return _load_localization_pair({language: english_path.with_name(english_path.name.replace(".en.", f".{language}."))
                                    for language in LANGUAGES})


def load_declared_module_localization(manifest) -> tuple[str, dict[str, dict[str, str]]]:
    # The resource declaration, not a legacy frontend folder or a guessed
    # sibling source filename, owns the two tables packaged for this game.
    return _load_localization_pair({language: manifest.module_resource_path(f"{manifest.id}.{language}.json")
                                    for language in LANGUAGES})


def _load_localization_pair(paths: dict[str, Path]) -> tuple[str, dict[str, dict[str, str]]]:
    tables = {}
    for language, path in paths.items():
        payload = json.loads(path.read_text(encoding="utf-8"))
        assert set(payload) == {"schemaVersion", "entries"} and type(payload["schemaVersion"]) is int and payload["schemaVersion"] == 1, (
            f"{path}: unsupported localization table schema"
        )
        tables[language] = payload["entries"]
    namespaces = {key.split(".", 1)[0] for key in tables["en"]}
    assert len(namespaces) == 1, (paths["en"], namespaces)
    return namespaces.pop(), tables


def verify_language_pair_parity(tables: dict[str, dict[str, dict[str, str]]]) -> None:
    for namespace, pair in tables.items():
        zh, en = pair["zh-CN"], pair["en"]
        assert set(zh) == set(en), (namespace, sorted(set(zh) ^ set(en)))
        for key in zh:
            assert key.startswith(namespace + "."), (namespace, key)
            assert zh[key].strip() and en[key].strip(), f"{key} is blank"
            for language in LANGUAGES:
                if token := PRINTF_ARGUMENT.search(pair[language][key]):
                    raise AssertionError(f"{language} {key} uses {token.group()!r} instead of a numbered brace argument")
            assert set(re.findall(r"\{\d+\}", zh[key])) == set(re.findall(r"\{\d+\}", en[key])), key


def extract_code_literals(path: Path) -> list[str]:
    source = path.read_text(encoding="utf-8")
    if path.suffix == ".py":
        tree = ast.parse(source)
        docstrings = {
            id(node.body[0].value)
            for node in ast.walk(tree)
            if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef))
            and node.body
            and isinstance(node.body[0], ast.Expr)
            and isinstance(node.body[0].value, ast.Constant)
        }
        return [
            node.value
            for node in ast.walk(tree)
            if isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in docstrings
        ]
    found: list[str] = []
    for match in (SWIFT_TOKENS if path.suffix == ".swift" else LUA_TOKENS).finditer(source):
        token = match.group(0)
        if token.startswith(("//", "/*", "--")):
            continue
        if path.suffix == ".swift" and NOT_A_KEY_CONTEXT.search(source[max(0, match.start() - 60) : match.start()]):
            continue
        found.append(token.strip("\"'"))
    return found


def verify_source_keys(paths: list[Path], tables: dict[str, dict[str, dict[str, str]]], *, root: Path = ROOT) -> int:
    key_re = re.compile(r"(" + "|".join(map(re.escape, tables)) + r")\.[A-Za-z][A-Za-z0-9_.]*")
    missing: list[str] = []
    prefixes: set[tuple[str, str, str]] = set()
    for path in paths:
        for token in extract_code_literals(path):
            match = key_re.match(token)
            if not match or FILE_NAME.search(token):
                continue
            namespace = match.group(1)
            if match.end() < len(token) or token.endswith("."):
                prefixes.add((namespace, token[: match.end()].rsplit(".", 1)[0] + ".", path.name))
            elif token not in tables[namespace]["en"]:
                missing.append(f"{path.relative_to(root)}: {token}")
    assert not missing, "keys missing from the localization tables:\n" + "\n".join(sorted(set(missing)))
    for namespace, prefix, name in sorted(prefixes):
        assert any(key.startswith(prefix) for key in tables[namespace]["en"]), f"{name}: no entries for {prefix}*"
    return len(prefixes)


def check_swift_no_cjk(
    swift_dir: Path,
    *,
    root: Path = ROOT,
    excluded_subdirs: tuple[Path, ...] = (),
    worker: bool = False,
    native_identities: dict[str, set[str]] | None = None,
) -> None:
    from operator_diagnostic_checks import chinese_diagnostics

    allowed = native_identities or {}
    for path in sorted(swift_dir.rglob("*.swift")):
        if any(path.is_relative_to(excluded) for excluded in excluded_subdirs):
            continue
        # Unlike localization-key checking, Worker text checking also inspects
        # literals in identifier contexts; only module-declared exact native identities are exempt.
        source = path.read_text(encoding="utf-8")
        if path.is_relative_to(root / "Modules"):
            hits = chinese_diagnostics(source)
            assert not hits, f"{path.relative_to(root)} has authored Chinese operator messages at lines {hits}"
        literals = (m.group().strip('"') for m in SWIFT_TOKENS.finditer(source)
                    if not m.group().startswith(("//", "/*"))) if worker else extract_code_literals(path)
        declared = allowed.get(path.relative_to(swift_dir).as_posix(), set())
        for token in literals:
            assert not CJK_RE.search(token) or (worker and token in declared), (
                f"{path.relative_to(root)} hard-codes player text: {token!r}"
            )


def check_module_localization(
    game_id: str,
    *,
    expected_namespace: str | None = None,
    allow_term_placeholders: bool = False,
    worker_native_identities: dict[str, set[str]] | None = None,
    root: Path = ROOT,
) -> tuple[str, dict[str, dict[str, dict[str, str]]]]:
    from module_support import load_manifest

    manifest = load_manifest(game_id)
    namespace, module_tables = load_declared_module_localization(manifest.runtime)
    if expected_namespace is not None:
        assert namespace == expected_namespace, (namespace, expected_namespace)
    host_tables = {
        language: load_strings_table(root / f"Resources/Localization/{language}.lproj/Host.strings")
        for language in LANGUAGES
    }
    tables = {"host": host_tables, namespace: module_tables}
    verify_language_pair_parity(tables)
    if not allow_term_placeholders:
        for language, entries in module_tables.items():
            for key, value in entries.items():
                assert not re.findall(r"\{term:([^}]+)\}", value), (
                    f"{language} {key}: unresolved {{term:...}} placeholder in {game_id!r}"
                )
    module = root / manifest.module_directory
    paths = set((module / "worker").rglob("*.swift"))
    # Runtime Lua can live outside the old layout. Scan only its declared
    # source, never a tests/ tree or other directory beside a Swift manifest.
    paths.update(root / resource.source for resource in manifest.app_resources
                 if Path(resource.source).suffix == ".lua")
    verify_source_keys(sorted(path for path in paths if path.is_file()), tables, root=root)
    check_swift_no_cjk(module / "worker", root=root, worker=True, native_identities=worker_native_identities)
    return namespace, tables


def check_module_layout(game_id: str, *, expected_lua: tuple[str, ...], root: Path = ROOT) -> None:
    from module_support import load_manifest
    from supported_build import supported_reference_directory

    module = root / "Modules" / game_id
    manifest_path = module / "module.json"
    assert find_module_manifest(game_id, root=root) == manifest_path
    build = load_manifest(game_id)
    assert "frontend" not in build.normalized and not (module / "frontend").exists()
    assert build.requirements.swift_worker
    assert root / build.requirements.entitlements == module / "signing/trainer-entitlements.plist"
    assert build.requirements.lua_scripts == expected_lua
    for lua_rel in expected_lua:
        resource = next(resource for resource in build.app_resources if resource.destination == lua_rel)
        assert (root / resource.source).is_file()
    assert (module / "native/SupportedBuildIdentity.h").is_file()
    assert (module / "native/CommandMailbox.c").is_file()
    assert supported_reference_directory(game_id, root=root).is_relative_to(module / "evidence")
    for resource in build.runtime.app_resources:
        resolved = build.runtime.module_resource_path(resource.destination)
        assert resolved.is_file() and resolved.is_relative_to(module.resolve()), resolved


def check_command_contract_codegen(game_id: str, *, root: Path = ROOT) -> None:
    from build_support_fixture import compile_build_tool
    from module_support import load_manifest

    contract = load_manifest(game_id).command_contract
    assert contract is not None, f"{game_id}/module.json missing commandContract"
    with tempfile.TemporaryDirectory(prefix=f"mgt-cmd-{game_id}-") as tmp:
        native = compile_build_tool(Path(tmp) / "native")
        binding = Path(tmp) / "WorkerBinding.swift"
        # The production compiler recipe itself publishes the generated binding.
        subprocess.run([native, "prepare-worker-inputs", root, game_id, binding],
                       cwd=root, check=True, stdout=subprocess.DEVNULL)
        generated = binding.read_text()
        assert f"enum {contract.enum_name}: String" in generated
        assert f"typealias SelectedWorkerCommand = {contract.enum_name}" in generated
        rows = json.loads((root / "Modules" / game_id / "commands.json").read_bytes())
        assert all(f'= "{row["name"]}"' in generated for row in rows), game_id


def check_supported_build_contract(game_id: str, *, c_sources: tuple[str, ...] = (), root: Path = ROOT) -> dict:
    from module_support import load_manifest, normalized_manifest
    from supported_build import native_header, validate_supported_build

    manifest_path = root / "Modules" / game_id / "module.json"
    declaration = json.loads(manifest_path.read_text(encoding="utf-8"))
    module_root = manifest_path.parent
    supported = validate_supported_build(manifest_path)
    assert supported == declaration["supportedBuild"]
    resources = [item for item in declaration["appResources"] if item["destination"] == "backend/symbols.json"]
    assert len(resources) == 1
    symbol_data = json.loads((module_root / resources[0]["source"]).read_text(encoding="utf-8"))
    assert set(symbol_data).isdisjoint({"uuid", "steamBuildID", "architecture"})
    assert symbol_data["symbols"], game_id
    assert declaration["steamAppId"].isdigit()
    normalized = normalized_manifest(load_manifest(game_id))
    assert normalized["supportedBuild"] == supported

    header = module_root / supported["nativeUUIDHeader"]
    assert header.read_text(encoding="utf-8") == native_header(supported, game_name=declaration["displayName"])
    for c_rel in c_sources:
        c_text = (module_root / "native" / c_rel).read_text(encoding="utf-8")
        assert '#include "SupportedBuildIdentity.h"' in c_text
        assert "MGT_SUPPORTED_GAME_UUID_BYTES" in c_text
    return supported


def assert_no_global_defaults_mutation(directory: Path, *, exempt: tuple[str, ...] = ()) -> None:
    for path in sorted(directory.glob("*.py")):
        if path.name in exempt:
            continue
        text = path.read_text(encoding="utf-8")
        assert '"/usr/bin/defaults"' not in text, (
            f"{path.name}: a fixture must not mutate a global preference domain"
        )
        assert "defaults delete" not in text, (
            f"{path.name}: a fixture must not mutate a global preference domain"
        )


_FINDER_DUPLICATE_RE = re.compile(r"^(.+) [2-9]\d*$")

def git_tracked_paths(root: Path) -> frozenset[str] | None:
    if not (root / ".git").exists():
        return None
    result = subprocess.run(
        ["git", "-C", str(root), "ls-files", "-z"],
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    return frozenset(item.decode("utf-8", errors="replace") for item in result.stdout.split(b"\x00") if item)


def ignore_local_finder_duplicate(path: Path, root: Path, tracked: frozenset[str] | None) -> bool:
    """Ignore untracked Finder/iCloud `name 2.ext` copies whose base file exists alongside them."""
    if tracked is not None and path.relative_to(root).as_posix() in tracked:
        return False
    match = _FINDER_DUPLICATE_RE.fullmatch(path.stem)
    if not match:
        return False
    base = path.with_name(f"{match.group(1)}{path.suffix}")
    return base.is_file()


def iter_isolated_python_files(directory: Path, root: Path, tracked: frozenset[str] | None) -> list[Path]:
    if not directory.is_dir():
        return []
    return [p for p in sorted(directory.rglob("*.py")) if not ignore_local_finder_duplicate(p, root, tracked)]


def resolved_python_imports(path: Path) -> set[str]:
    """Find absolute imports, including constant dynamic module names."""
    targets = set()
    for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"), filename=str(path))):
        if isinstance(node, ast.Import):
            targets.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
            targets.add(node.module)
            targets.update(f"{node.module}.{alias.name}" for alias in node.names if alias.name != "*")
        elif isinstance(node, ast.Call):
            name = getattr(node.func, "id", getattr(node.func, "attr", None))
            if name in ("import_module", "__import__") and node.args:
                argument = node.args[0]
                if isinstance(argument, ast.Constant) and isinstance(argument.value, str):
                    target = argument.value
                    if name == "import_module" and target.startswith("."):
                        package = node.args[1] if len(node.args) > 1 else next(
                            (kw.value for kw in node.keywords if kw.arg == "package"), None)
                        if isinstance(package, ast.Constant) and isinstance(package.value, str):
                            targets.add(package.value)
                            try:
                                target = resolve_name(target, package.value)
                            except ImportError:
                                continue  # Invalid relative imports cannot reach another Pack.
                    targets.add(target)
                    if name == "__import__":
                        fromlist = next((kw.value for kw in node.keywords if kw.arg == "fromlist"),
                                        node.args[3] if len(node.args) > 3 else None)
                        if isinstance(fromlist, (ast.List, ast.Tuple)):
                            targets.update(f"{target}.{item.value}" for item in fromlist.elts
                                           if isinstance(item, ast.Constant) and isinstance(item.value, str))
    return targets


def _non_constant_dynamic_imports(py_path: Path) -> list[str]:
    tree = ast.parse(py_path.read_text(encoding="utf-8"), filename=str(py_path))
    found: list[str] = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Call):
            fn = node.func
            fn_name = fn.id if isinstance(fn, ast.Name) else (fn.attr if isinstance(fn, ast.Attribute) else None)
            if fn_name in ("import_module", "__import__"):
                mod_arg = node.args[0] if node.args else None
                if not (isinstance(mod_arg, ast.Constant) and isinstance(mod_arg.value, str)):
                    found.append(ast.unparse(node) if hasattr(ast, "unparse") else fn_name)
    return found


def non_docstring_string_literals(py_path: Path) -> list[str]:
    tree = ast.parse(py_path.read_text(encoding="utf-8"), filename=str(py_path))
    docstrings: set[int] = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and node.body:
            first = node.body[0]
            if (
                isinstance(first, ast.Expr)
                and isinstance(first.value, ast.Constant)
                and isinstance(first.value.value, str)
            ):
                docstrings.add(id(first.value))
    return [
        node.value
        for node in ast.walk(tree)
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in docstrings
    ]


def target_matches_game(target: str, game_id: str) -> bool:
    return any(target == owner or target.startswith(owner + ".") for owner in (game_id, f"Modules.{game_id}"))


def check_module_tool_isolation(root: Path, module_id: str) -> list[str]:
    """A game's data tools may use shared utilities, never another Pack."""
    manifests = discover_module_manifests(root)
    siblings = manifests.keys() - {module_id}
    tracked = git_tracked_paths(root)
    errors = []
    for path in iter_isolated_python_files(manifests[module_id].parent / "tools", root, tracked):
        rel = path.relative_to(root).as_posix()
        for target in resolved_python_imports(path):
            if any(target_matches_game(target, other) for other in siblings):
                errors.append(f"{rel}: module {module_id!r} imports foreign Pack {target!r}")
        for literal in non_docstring_string_literals(path):
            if any(target_matches_game(literal, other) or literal.startswith(f"Modules/{other}/") for other in siblings):
                errors.append(f"{rel}: module {module_id!r} references foreign Pack {literal!r}")
        for call in _non_constant_dynamic_imports(path):
            errors.append(f"{rel}: module {module_id!r} uses non-constant dynamic import {call!r}")
    return errors


def _non_comment_test_source(path: Path) -> str:
    src = path.read_text(encoding="utf-8")
    parts: list[str] = []
    for tok in tokenize.generate_tokens(io.StringIO(src).readline):
        if tok.type != tokenize.COMMENT:
            parts.append(tok.string)
    return " ".join(parts)


def check_module_test_isolation(root: Path, module_id: str) -> list[str]:
    """A Pack's tests may exercise Core fixtures, never sibling game code."""
    siblings = discover_module_manifests(root).keys() - {module_id}
    tracked = git_tracked_paths(root)
    errors = []
    for path in iter_isolated_python_files(root / "Modules" / module_id / "tests", root, tracked):
        rel = path.relative_to(root).as_posix()
        imports = resolved_python_imports(path)
        source = _non_comment_test_source(path)
        for other in siblings:
            if any(target_matches_game(target, other) for target in imports):
                errors.append(f"{rel}: imports sibling Pack {other!r}")
            if re.search(rf"(?<![A-Za-z0-9_./-])Modules/{re.escape(other)}(?![A-Za-z0-9_-])", source):
                errors.append(f"{rel}: references sibling module path Modules/{other}")
    return errors


def check_pack_contract(game_id: str, *, namespace: str, lua: tuple[str, ...] = (),
                        worker_native_identities: dict[str, set[str]] | None = None):
    """One set of ownership, packaging and localization rules for every Pack."""
    check_module_layout(game_id, expected_lua=lua)
    assert_no_global_defaults_mutation(ROOT / "Modules" / game_id / "tests")
    errors = check_module_tool_isolation(ROOT, game_id) + check_module_test_isolation(ROOT, game_id)
    assert not errors, errors
    check_command_contract_codegen(game_id)
    _, tables = check_module_localization(game_id, expected_namespace=namespace,
                                          worker_native_identities=worker_native_identities)
    pair = tables[namespace]
    # These are standard Core labels, not game concepts or arbitrary repeated verbs.
    for suffix in ("section.values", "section.runData", "section.common", "section.management", "section.expand",
                   "section.collapse", "workbench.search", "workbench.searchEmpty", "search.placeholder", "search.empty",
                   "manage.profiles", "manage.diagnostics", "diagnostics.title", "diagnostics.rerun", "diagnostics.export",
                   "saveEditor.title", "manage.daily", "manage.settings", "manage.maintenance",
                   "shortcut.decreaseGameSpeed", "shortcut.increaseGameSpeed"):
        assert f"{namespace}.{suffix}" not in pair["en"], (namespace, suffix)
    return tables
