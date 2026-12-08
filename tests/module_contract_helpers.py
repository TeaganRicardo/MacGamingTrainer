"""Reusable per-module contract helpers shared across isolated module test suites."""

from __future__ import annotations

import ast
import io
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import tokenize

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "Tools"
BACKEND = ROOT / "Backend"
for entry in (str(TOOLS), str(BACKEND)):
    if entry not in sys.path:
        sys.path.insert(0, entry)

from core.module_manifest import GameModuleManifest  # noqa: E402
from core.registry import create_adapter, discover_manifests  # noqa: E402
from module_inventory import discover_module_manifests, find_module_manifest  # noqa: E402
from module_support import load_manifest, normalized_manifest  # noqa: E402
from product_support import load_selection  # noqa: E402
from supported_build import native_header, supported_reference_directory, validate_supported_build  # noqa: E402

LANGUAGES = ("zh-CN", "en")
FILE_NAME = re.compile(r"\.(?:json|log|lua|py|strings|swift)$")
NOT_A_KEY_CONTEXT = re.compile(
    r"(?:(?:accessibilityIdentifier|forKey|\bid|\bsectionID)\s*:|(?:accessibilityIdentifier|trainerSectionTarget|\.emit)\s*\()\s*$"
)
SWIFT_TOKENS = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/')
LUA_TOKENS = re.compile(r'--\[\[[\s\S]*?\]\]|--[^\n]*|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'')
CJK_RE = re.compile(r"[\u3400-\u9fff]")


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
    tables = {
        language: json.loads(
            english_path.with_name(english_path.name.replace(".en.", f".{language}.")).read_text(encoding="utf-8")
        )["entries"]
        for language in LANGUAGES
    }
    namespaces = {key.split(".", 1)[0] for key in tables["en"]}
    assert len(namespaces) == 1, (english_path, namespaces)
    return namespaces.pop(), tables


def verify_language_pair_parity(tables: dict[str, dict[str, dict[str, str]]]) -> None:
    for namespace, pair in tables.items():
        zh, en = pair["zh-CN"], pair["en"]
        assert set(zh) == set(en), (namespace, sorted(set(zh) ^ set(en)))
        for key in zh:
            assert key.startswith(namespace + "."), (namespace, key)
            assert zh[key].strip() and en[key].strip(), f"{key} is blank"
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


def check_swift_no_cjk(swift_dir: Path, *, root: Path = ROOT, excluded_subdirs: tuple[Path, ...] = ()) -> None:
    for path in sorted(swift_dir.rglob("*.swift")):
        if any(path.is_relative_to(excluded) for excluded in excluded_subdirs):
            continue
        for token in extract_code_literals(path):
            assert not CJK_RE.search(token), f"{path.relative_to(root)} hard-codes player text: {token!r}"


def check_module_localization(
    game_id: str, *, expected_namespace: str | None = None, check_swift_cjk: bool = False, root: Path = ROOT
) -> tuple[str, dict[str, dict[str, dict[str, str]]]]:
    manifest = load_manifest(game_id)
    english_files = sorted((root / manifest.frontend.source_directory / "Presentation/Localization").glob("*.en.json"))
    assert len(english_files) == 1, english_files
    namespace, module_tables = load_json_localization_table(english_files[0])
    if expected_namespace is not None:
        assert namespace == expected_namespace, (namespace, expected_namespace)
    host_tables = {
        language: load_strings_table(root / f"Resources/Localization/{language}.lproj/Host.strings")
        for language in LANGUAGES
    }
    tables = {"host": host_tables, namespace: module_tables}
    verify_language_pair_parity(tables)
    source_paths = [
        path
        for subtree in (root / manifest.backend_source_directory, root / manifest.frontend.source_directory)
        for path in sorted(subtree.rglob("*"))
        if path.suffix in (".swift", ".py", ".lua") and path.is_file()
    ]
    verify_source_keys(source_paths, tables, root=root)
    if check_swift_cjk:
        check_swift_no_cjk(root / manifest.frontend.source_directory, root=root)
    return namespace, tables


def check_module_layout(
    game_id: str, *, expected_swift_module: str, expected_lua: tuple[str, ...], root: Path = ROOT
) -> None:
    module = root / "Modules" / game_id
    manifest_path = module / "module.json"
    bridge = root / "Backend/games" / game_id
    assert not (bridge / "__init__.py").exists(), "The checkout must not need a per-game import bridge"
    assert not (bridge / "module.json").exists()
    assert not (bridge / "native").exists()
    assert not (root / "Sources" / expected_swift_module).exists()
    assert not (root / "Tools/games" / game_id).exists()
    assert not (root / "docs/reference" / game_id).exists()

    assert find_module_manifest(game_id, root=root) == manifest_path
    discovered = discover_manifests(root / "Modules")
    assert game_id in discovered and discovered[game_id].source_path == manifest_path

    adapter_pkg = __import__(f"games.{game_id}.adapter", fromlist=["adapter"])
    assert Path(adapter_pkg.__file__).resolve().parent == module / "backend"
    assert adapter_pkg.__package__ == f"games.{game_id}"
    with tempfile.TemporaryDirectory(prefix=f"mgt-{game_id}-adapter-") as home:
        instance = create_adapter(game_id, root / "Modules", home=Path(home))
        try:
            assert instance.metadata()["id"] == game_id
            assert instance.context.module_dir == module
            assert type(instance).__module__ == adapter_pkg.__name__
        finally:
            instance.close()

    build = load_manifest(game_id)
    assert root / build.backend_source_directory == module / "backend"
    assert root / build.frontend.source_directory == module / "frontend"
    assert build.frontend.swift_module == expected_swift_module
    assert root / build.requirements.entitlements == module / "backend/trainer-entitlements.plist"
    assert build.requirements.lua_scripts == expected_lua
    for lua_rel in expected_lua:
        assert (module / "backend" / lua_rel).is_file()
    assert (module / "native/SupportedBuildIdentity.h").is_file()
    assert (module / "native/CommandMailbox.c").is_file()
    assert supported_reference_directory(game_id, root=root).is_relative_to(module / "evidence")

    runtime = GameModuleManifest.load(manifest_path)
    for resource in runtime.app_resources:
        resolved = runtime.module_resource_path(resource.destination)
        assert resolved.is_file(), (manifest_path, resource.destination, resolved)
        assert resolved.is_relative_to(module.resolve()), resolved
    assert load_selection(game_id).ids == (game_id,)


def check_command_contract_codegen(game_id: str, *, root: Path = ROOT) -> None:
    generator = root / "Tools/generate_module_commands.py"
    manifest = load_manifest(game_id)
    contract = manifest.command_contract
    assert contract is not None, f"{game_id}/module.json missing commandContract"
    checked_in = root / manifest.frontend.source_directory / "Generated" / f"{contract.enum_name}.generated.swift"
    assert checked_in.is_file(), f"missing checked-in generated file {checked_in}"
    with tempfile.TemporaryDirectory(prefix=f"mgt-cmd-{game_id}-") as tmp:
        out = Path(tmp) / f"{contract.enum_name}.generated.swift"
        subprocess.run([sys.executable, str(generator), game_id, str(out)], cwd=root, check=True)
        assert out.read_bytes() == checked_in.read_bytes(), f"{game_id} generated command contract drifted"


def check_command_budget_audit(game_id: str, *, root: Path = ROOT) -> None:
    cmd_contract = __import__(f"games.{game_id}.command_contract", fromlist=["command_budget_audit"])
    rows = cmd_contract.command_budget_audit()
    assert rows, game_id
    for row in rows:
        outer = float(row["timeoutSeconds"])
        inner = float(row["worstCaseInnerSeconds"])
        assert outer > inner, f"{game_id}.{row['name']}: outer {outer}s <= worst-case inner {inner}s"


def check_supported_build_contract(game_id: str, *, c_sources: tuple[str, ...] = (), root: Path = ROOT) -> dict:
    manifest_path = root / "Modules" / game_id / "module.json"
    declaration = json.loads(manifest_path.read_text(encoding="utf-8"))
    module_root = manifest_path.parent
    backend_rel = declaration.get("backend", {}).get("sourceDirectory")
    backend_dir = module_root / backend_rel if backend_rel else module_root
    supported = validate_supported_build(manifest_path)
    assert supported == declaration["supportedBuild"]
    symbol_data = json.loads((backend_dir / "symbols.json").read_text(encoding="utf-8"))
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


def check_native_tool_paths(expected_by_file: dict[str, dict[str, list[str]]], *, root: Path = ROOT) -> None:
    for relative, expected_by_method in expected_by_file.items():
        path = root / relative
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        calls = {method: [] for method in expected_by_method}
        for node in ast.walk(tree):
            if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Attribute):
                continue
            if not isinstance(node.func.value, ast.Name) or node.func.value.id != "subprocess":
                continue
            method = node.func.attr
            assert method in calls, f"{relative}:{node.lineno}: unexpected subprocess.{method} tool call"
            assert node.args and isinstance(node.args[0], (ast.List, ast.Tuple)), (
                f"{relative}:{node.lineno}: subprocess.{method} must use an argv sequence"
            )
            argv = node.args[0]
            assert argv.elts and isinstance(argv.elts[0], ast.Constant), (
                f"{relative}:{node.lineno}: tool executable must be a literal absolute path"
            )
            executable = argv.elts[0].value
            assert isinstance(executable, str) and executable.startswith("/usr/bin/"), (
                f"{relative}:{node.lineno}: PATH-searching executable {executable!r}"
            )
            shell = next((kw.value for kw in node.keywords if kw.arg == "shell"), None)
            assert isinstance(shell, ast.Constant) and shell.value is False, (
                f"{relative}:{node.lineno}: subprocess.{method} must explicitly set shell=False"
            )
            calls[method].append(executable)
        assert calls == expected_by_method, f"{relative}: unexpected subprocess tool paths: {calls!r}"


def _parenthesized_calls(source: str, opener: str) -> list[str]:
    found: list[str] = []
    start = 0
    while True:
        index = source.find(opener, start)
        if index < 0:
            return found
        depth = 0
        for position in range(index + len(opener) - 1, len(source)):
            if source[position] == "(":
                depth += 1
            elif source[position] == ")":
                depth -= 1
                if depth == 0:
                    found.append(source[index : position + 1])
                    start = position + 1
                    break
        else:
            return found


def verify_command_swift_flags(
    swift_module_name: str, swift_sources: list[Path], checks_swift: str, *, root: Path = ROOT
) -> None:
    from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test, resolve_swiftc

    swiftc = resolve_swiftc()
    with tempfile.TemporaryDirectory(prefix="mgt-cmd-swift-") as tmp:
        work = Path(tmp)
        stub = work / "Stub.swift"
        stub.write_text(
            """
import Foundation

package struct GameModuleDescriptor: Identifiable, Hashable, Sendable {
    package let id: String
    package let displayName: String
    package let targetProcessName: String
    package let targetBundleIdentifier: String
    let targetExecutablePathSuffix: String
    package let expectedHostProtocolVersion: Int
    package let expectedModuleProtocolVersion: Int
    let supportsSaveManagement: Bool
    package init(id: String, displayName: String, targetProcessName: String, targetBundleIdentifier: String,
                 targetExecutablePathSuffix: String = "", expectedHostProtocolVersion: Int,
                 expectedModuleProtocolVersion: Int, supportsSaveManagement: Bool) {
        self.id = id; self.displayName = displayName
        self.targetProcessName = targetProcessName; self.targetBundleIdentifier = targetBundleIdentifier
        self.targetExecutablePathSuffix = targetExecutablePathSuffix
        self.expectedHostProtocolVersion = expectedHostProtocolVersion
        self.expectedModuleProtocolVersion = expectedModuleProtocolVersion
        self.supportsSaveManagement = supportsSaveManagement
    }
}
""",
            encoding="utf-8",
        )
        main = work / "main.swift"
        main.write_text(checks_swift, encoding="utf-8")
        binary = work / "cmd-contract-check"
        compile_swift_test(
            modules=[
                SwiftModule(
                    SWIFT_CORE_MODULE,
                    [
                        root / "Sources/Core/Runtime/TrainerJSON.swift",
                        root / "Sources/Core/Runtime/BackendProcess.swift",
                        root / "Sources/Core/Runtime/BackendClient.swift",
                        root / "Sources/Core/Runtime/TrainerBackendSession.swift",
                        root / "Sources/Core/Host/TrainerTargetOwnership.swift",
                        stub,
                    ],
                ),
                SwiftModule(swift_module_name, swift_sources, (SWIFT_CORE_MODULE,)),
            ],
            harness_sources=[main],
            output=binary,
            flags=(),
            swiftc=swiftc,
            cwd=root,
        )
        subprocess.run([str(binary)], check=True)


def check_packaged_worker_imports(game_id: str, worker_modules: tuple[str, ...], *, root: Path = ROOT) -> None:
    with tempfile.TemporaryDirectory(prefix=f"mgt-{game_id}-packaged-") as temporary:
        contents = Path(temporary) / "Contents"
        backend = contents / "Resources/Backend"
        selection_manifest = Path(temporary) / "selection.json"
        selection_manifest.write_text(
            json.dumps(load_selection(game_id).normalized()),
            encoding="utf-8",
        )
        subprocess.run(
            [
                sys.executable,
                str(root / "Tools/package_app.py"),
                "stage-runtime",
                str(selection_manifest),
                str(root),
                str(contents / "Resources"),
            ],
            check=True,
        )
        imports = "; ".join(f"import {name}" for name in worker_modules)
        imported = subprocess.run(
            [
                sys.executable,
                "-I",
                "-c",
                f"import pathlib, sys; sys.path.insert(0, sys.argv[1]); {imports}; assert 'lldb' not in sys.modules",
                str(backend),
            ],
            cwd=temporary,
            text=True,
            capture_output=True,
        )
        assert imported.returncode == 0, imported.stdout + "\n" + imported.stderr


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


def check_module_fixture_preference_isolation(
    game_id: str,
    *,
    model_file: str,
    model_ctor: str,
    defaults_arg: str,
    require_localization: bool = True,
    root: Path = ROOT,
) -> None:
    module_tests = root / "Modules" / game_id / "tests"
    assert_no_global_defaults_mutation(module_tests)
    source = (module_tests / model_file).read_text(encoding="utf-8")
    assert "InMemoryDefaults()" in source, f"{model_file}: fixture must construct InMemoryDefaults()"
    models = _parenthesized_calls(source, model_ctor)
    assert models, f"{model_file}: fixture no longer exercises {model_ctor}"
    for call in models:
        assert defaults_arg in call, call
    if require_localization:
        localizations = _parenthesized_calls(source, "TrainerLocalizationStore(")
        assert localizations, f"{model_file}: fixture no longer constructs a localization store"
        for call in localizations:
            assert "defaults: InMemoryDefaults()" in call, call
    assert '"CFFIXED_USER_HOME"' in source, f"{model_file}: fixture must isolate CFFIXED_USER_HOME"


def _non_comment_test_source(path: Path) -> str:
    src = path.read_text(encoding="utf-8")
    parts: list[str] = []
    for tok in tokenize.generate_tokens(io.StringIO(src).readline):
        if tok.type != tokenize.COMMENT:
            parts.append(tok.string)
    return " ".join(parts)


def check_module_test_isolation(root: Path, module_id: str) -> list[str]:
    """Verify tests under `Modules/<module_id>/tests/` never import or reference sibling modules."""
    manifests = discover_module_manifests(root)
    siblings: list[tuple[str, str]] = []
    for other_id, manifest_path in sorted(manifests.items()):
        if other_id == module_id:
            continue
        raw = json.loads(manifest_path.read_text(encoding="utf-8"))
        swift_module = str(raw.get("frontend", {}).get("swiftModule", "") or "")
        siblings.append((other_id, swift_module))

    tests_dir = root / "Modules" / module_id / "tests"
    if not tests_dir.is_dir() or not siblings:
        return []

    errors: list[str] = []
    for path in sorted(tests_dir.rglob("*.py")):
        rel = path.relative_to(root).as_posix()
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source, filename=str(path))
        non_comment = _non_comment_test_source(path)
        for other_id, swift_module in siblings:
            for node in ast.walk(tree):
                if isinstance(node, ast.Import):
                    for alias in node.names:
                        if alias.name == f"games.{other_id}" or alias.name.startswith(f"games.{other_id}."):
                            errors.append(f"{rel}: imports sibling game package {alias.name!r}")
                elif isinstance(node, ast.ImportFrom) and node.module:
                    if node.module == f"games.{other_id}" or node.module.startswith(f"games.{other_id}."):
                        errors.append(f"{rel}: imports from sibling game package {node.module!r}")
                elif isinstance(node, ast.Call):
                    fn = node.func
                    fn_name = fn.id if isinstance(fn, ast.Name) else (fn.attr if isinstance(fn, ast.Attribute) else None)
                    if fn_name in ("import_module", "__import__") and node.args:
                        arg = node.args[0]
                        if isinstance(arg, ast.Constant) and isinstance(arg.value, str):
                            if arg.value == f"games.{other_id}" or arg.value.startswith(f"games.{other_id}."):
                                errors.append(f"{rel}: dynamically imports sibling game package {arg.value!r}")
            if re.search(rf"(?<![A-Za-z0-9_./-])Modules/{re.escape(other_id)}(?![A-Za-z0-9_-])", non_comment):
                errors.append(f"{rel}: references sibling module path Modules/{other_id}")
            if re.search(rf"(?<![A-Za-z0-9_.-])games\.{re.escape(other_id)}(?![A-Za-z0-9_])", non_comment):
                errors.append(f"{rel}: references sibling module package games.{other_id}")
            if swift_module:
                swift_patterns = (
                    rf"(?m)^\s*(?:@testable\s+)?import\s+{re.escape(swift_module)}\b",
                    rf"\b{re.escape(swift_module)}(?:\.[A-Z_a-z]|(?:Command|Feature|Request|GameModule|TrainerModel|API)\b)",
                )
                for pattern in swift_patterns:
                    if re.search(pattern, non_comment):
                        errors.append(f"{rel}: references sibling Swift module {swift_module}")
                        break
    return errors
