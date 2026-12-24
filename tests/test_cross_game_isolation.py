"""Games stay isolated: Swift module graph, Python imports, and per-game storage keys and data folders."""

from __future__ import annotations

import io
import json
import re
import sys
import tempfile
import tokenize
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from generate_game_binding import generate_module_sources  # noqa: E402,I001
from module_contract_helpers import (  # noqa: E402
    check_module_fixture_preference_isolation,
    check_module_test_isolation,
    check_single_module_production_isolation,
    check_single_module_python_imports,
    check_single_module_storage_keys,
    discover_isolation_specs,
    git_tracked_paths,
    iter_isolated_python_files,
    literal_game_target,
    non_docstring_string_literals,
    resolved_python_imports,
    target_matches_any_games_pkg,
    target_matches_game,
)
from module_inventory import discover_module_manifests  # noqa: E402
import product_support  # noqa: E402
from product_support import load_selection, swift_module_sources  # noqa: E402
from swift_module_layout import SWIFT_APP_MODULE, SWIFT_CORE_MODULE  # noqa: E402


def _non_comment_python_text(path: Path) -> str:
    src = path.read_text(encoding="utf-8")
    parts: list[str] = []
    for tok in tokenize.generate_tokens(io.StringIO(src).readline):
        if tok.type != tokenize.COMMENT:
            parts.append(tok.string)
    return " ".join(parts)


def check_python_import_boundaries(root: Path) -> list[str]:
    """Verify Core imports no `games.*` and each game imports no other game (derived from manifests)."""
    tracked = git_tracked_paths(root)
    specs = discover_isolation_specs(root, verify_app_modules=True)
    all_ids = {spec[0] for spec in specs}
    backend_root = root / "Backend"
    errors: list[str] = []

    shared_py = (
        iter_isolated_python_files(backend_root / "core", root, tracked)
        + iter_isolated_python_files(backend_root / "debugger", root, tracked)
        + iter_isolated_python_files(root / "Tools", root, tracked)
    )

    for path in shared_py:
        rel = path.relative_to(root).as_posix()
        imports = resolved_python_imports(path, backend_root)
        for target in sorted(imports):
            pkg = target_matches_any_games_pkg(target)
            if pkg is not None or any(target_matches_game(target, gid) for gid in all_ids):
                errors.append(f"{rel}: shared Python must not import game module ({target})")
        for literal in non_docstring_string_literals(path):
            lit_gid = literal_game_target(literal)
            if lit_gid in all_ids:
                errors.append(f"{rel}: shared Python references game module string {literal!r}")

    for spec in specs:
        errors.extend(check_single_module_python_imports(root, spec[0], specs=specs, tracked=tracked))
    return errors


def check_module_storage_keys(root: Path) -> list[str]:
    """Enforce TrainerShortcutStorage moduleID ownership and Python context.data_dir isolation."""
    tracked = git_tracked_paths(root)
    specs = discover_isolation_specs(root, verify_app_modules=True)
    errors: list[str] = []
    for spec in specs:
        errors.extend(check_single_module_storage_keys(root, spec[0], specs=specs, tracked=tracked))
    return errors


# 1. Swift isolation is the compiler's (`product_support.swift_layout` + `swift_module_sources`).
selection = load_selection("all")
normalized = selection.normalized()
layout = {module["name"]: module for module in normalized["frontend"]["swift"]["modules"]}
games = [module.frontend.swift_module for module in selection.modules]
assert list(layout) == [SWIFT_CORE_MODULE, *games, SWIFT_APP_MODULE], list(layout)
assert layout[SWIFT_CORE_MODULE]["dependencies"] == []
for game in games:
    assert layout[game]["dependencies"] == [SWIFT_CORE_MODULE], (game, layout[game])
assert layout[SWIFT_APP_MODULE]["dependencies"] == [SWIFT_CORE_MODULE, *games]
for module in selection.modules:
    isolated = load_selection(module.id).normalized()["frontend"]["swift"]["modules"]
    assert [item["name"] for item in isolated] == [SWIFT_CORE_MODULE, module.frontend.swift_module, SWIFT_APP_MODULE]

# Only an explicit Core-only build has no games, and its marker differs from the product's.
core_only = load_selection(":core").normalized()
assert (normalized["id"], core_only["id"], core_only["moduleIDs"]) == ("all", "core-only", [])
emptied = {**product_support.load_product_declaration(), "modules": []}
with patch.object(product_support, "load_product_declaration", return_value=emptied):
    try:
        load_selection("all")
    except product_support.ManifestError:
        pass
    else:
        raise AssertionError("an emptied app.json built an App with no games")

with tempfile.TemporaryDirectory(prefix="mgt-swift-sources-") as tmp_gen:
    gen_dir = Path(tmp_gen)
    generate_module_sources(selection.modules, gen_dir)
    modules_payload = normalized["frontend"]["swift"]["modules"]
    compiled = {m["name"]: srcs for m, srcs in swift_module_sources(modules_payload, ROOT, gen_dir)}
    assert all(
        src.is_relative_to(ROOT / "Sources" / "Core") or src.is_relative_to(gen_dir / SWIFT_CORE_MODULE)
        for src in compiled[SWIFT_CORE_MODULE]
    )
    for module in selection.modules:
        mod_name = module.frontend.swift_module
        mod_dir = ROOT / module.frontend.source_directory
        assert all(
            src.is_relative_to(mod_dir) or src.is_relative_to(gen_dir / mod_name) for src in compiled[mod_name]
        ), f"{mod_name} compiled foreign sources: {compiled[mod_name]}"
    assert all(
        src == ROOT / "Sources" / "App.swift" or src.is_relative_to(gen_dir / SWIFT_APP_MODULE)
        for src in compiled[SWIFT_APP_MODULE]
    )

# 2. Python imports and storage keys stay inside their own game.
assert not check_python_import_boundaries(ROOT), check_python_import_boundaries(ROOT)
assert not check_module_storage_keys(ROOT), check_module_storage_keys(ROOT)


def check_test_isolation(root: Path) -> list[str]:
    """Verify Core tests in `tests/` reference no real module and module tests reference no sibling module."""
    tracked = git_tracked_paths(root)
    manifests = discover_module_manifests(root)
    errors: list[str] = []
    module_tokens: list[tuple[str, str]] = []
    for game_id, manifest_path in sorted(manifests.items()):
        raw = json.loads(manifest_path.read_text(encoding="utf-8"))
        swift_module = str(raw.get("frontend", {}).get("swiftModule", "") or "")
        module_tokens.append((game_id, swift_module))

    for path in iter_isolated_python_files(root / "tests", root, tracked):
        rel = path.relative_to(root).as_posix()
        imports = resolved_python_imports(path, None)
        for target in sorted(imports):
            pkg = target_matches_any_games_pkg(target)
            if pkg in manifests:
                errors.append(f"{rel}: Core test must not import game package {target!r}")
        non_comment = _non_comment_python_text(path)
        for game_id, swift_module in module_tokens:
            if re.search(rf"(?<![A-Za-z0-9_./-])Modules/{re.escape(game_id)}(?![A-Za-z0-9_-])", non_comment):
                errors.append(f"{rel}: Core test references Modules/{game_id}")
            if re.search(rf"(?<![A-Za-z0-9_.-])games\.{re.escape(game_id)}(?![A-Za-z0-9_])", non_comment):
                errors.append(f"{rel}: Core test references games.{game_id}")
            if swift_module and re.search(rf"\b{re.escape(swift_module)}\b", non_comment):
                errors.append(f"{rel}: Core test references Swift module {swift_module}")
            if re.search(rf"\b{re.escape(game_id)}\b", non_comment, flags=re.IGNORECASE):
                errors.append(f"{rel}: Core test references game identifier {game_id}")

    for game_id, _ in module_tokens:
        errors.extend(check_module_test_isolation(root, game_id))
    return errors


assert not check_test_isolation(ROOT), check_test_isolation(ROOT)

with tempfile.TemporaryDirectory(prefix="mgt-storage-syntax-") as temporary:
    fixture = Path(temporary).resolve()
    (fixture / "app.json").write_text(json.dumps({"modules": ["alpha"]}))
    manifest = fixture / "Modules/alpha/module.json"
    manifest.parent.mkdir(parents=True)
    manifest.write_text(
        json.dumps(
            {
                "id": "alpha",
                "frontend": {"sourceDirectory": "frontend", "moduleType": "AlphaModule"},
            }
        )
    )
    swift = fixture / "Modules/alpha/frontend/Probe.swift"
    swift.parent.mkdir(parents=True)
    for source in (
        'let note = "Do not use @AppStorage directly"',
        'let note = """\nDo not use @AppStorage directly\n"""',
        "// @AppStorage is mentioned in a comment",
    ):
        swift.write_text(source)
        assert check_module_storage_keys(fixture) == [], source
        assert check_single_module_production_isolation(fixture, "alpha") == [], source
    swift.write_text('@AppStorage("alpha.fixture") var fixture = false')
    errors = check_module_storage_keys(fixture)
    single_errors = check_single_module_production_isolation(fixture, "alpha")
    assert len(errors) == 1 and "must not use @AppStorage directly" in errors[0], errors
    assert single_errors == errors, (single_errors, errors)

assert not (ROOT / "Backend/games/reference_fixture").exists()
assert not (ROOT / "Modules/reference_fixture").exists()

with tempfile.TemporaryDirectory(prefix="mgt-single-module-isolation-") as temporary:
    fixture = Path(temporary).resolve()
    (fixture / "app.json").write_text(json.dumps({"modules": ["alpha", "beta"]}))
    for game_id, module_type in (("alpha", "AlphaModule"), ("beta", "BetaModule")):
        mod_dir = fixture / "Modules" / game_id
        (mod_dir / "backend").mkdir(parents=True)
        (mod_dir / "frontend").mkdir(parents=True)
        (mod_dir / "tests").mkdir(parents=True)
        (mod_dir / "module.json").write_text(
            json.dumps(
                {
                    "id": game_id,
                    "frontend": {"sourceDirectory": "frontend", "moduleType": module_type, "swiftModule": game_id.title()},
                }
            ),
            encoding="utf-8",
        )
        (mod_dir / "backend/__init__.py").write_text("")
    (fixture / "Modules/alpha/tests/test_bad.py").write_text("from games import beta\n", encoding="utf-8")
    test_errors = check_module_test_isolation(fixture, "alpha")
    assert any("imports sibling game package 'games.beta'" in err for err in test_errors), test_errors
    (fixture / "Modules/alpha/backend/leak_import.py").write_text("from games import beta\n", encoding="utf-8")
    (fixture / "Modules/alpha/backend/leak.py").write_text(
        'def path():\n    return trainer_data_directory("beta")\n', encoding="utf-8"
    )
    (fixture / "Modules/alpha/frontend/StorageLeak.swift").write_text(
        'let bad = TrainerShortcutStorage<Int>(moduleID: "beta")\n', encoding="utf-8"
    )
    prod_errors = check_single_module_production_isolation(fixture, "alpha")
    assert any("imports foreign game package 'games.beta'" in err for err in prod_errors), prod_errors
    assert any("accesses foreign data directory 'beta'" in err for err in prod_errors), prod_errors
    assert any("does not match module 'alpha'" in err for err in prod_errors), prod_errors

    # The Reference template is a module too: its frontend is declared, and its
    # host-side tools live next to that manifest rather than under Modules/.
    template = fixture / "ContractFixtures/reference_module"
    (template / "ui").mkdir(parents=True)
    (template / "tools").mkdir()
    (template / "module.json").write_text(json.dumps({
        "id": "reference_fixture", "frontend": {"sourceDirectory": "ui", "moduleType": "ReferenceModule"},
    }))
    (template / "ui/Storage.swift").write_text('let value = TrainerShortcutStorage<Int>(moduleID: "beta")')
    (template / "tools/catalog.py").write_text("from games import beta\n")
    reference_errors = check_single_module_production_isolation(fixture, "reference_fixture")
    assert any("ui/Storage.swift:" in err and "does not match module 'reference_fixture'" in err
               for err in reference_errors), reference_errors
    assert any("tools/catalog.py:" in err and "imports foreign game package 'games.beta'" in err
               for err in reference_errors), reference_errors

with tempfile.TemporaryDirectory(prefix="mgt-fixture-preferences-") as temporary:
    fixture = Path(temporary)
    module_tests = fixture / "Modules/alpha/tests"
    module_tests.mkdir(parents=True)
    driver = module_tests / "driver.py"
    harness = module_tests / "Harness.swift"
    isolated_home = 'env = {"CFFIXED_USER_HOME": "scratch"}\n'
    isolated_preferences = (
        "let model = FixtureModel(defaults: InMemoryDefaults())\n"
        "let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())\n"
    )

    def check_preferences(**arguments):
        check_module_fixture_preference_isolation(
            "alpha", model_file=driver.name, model_ctor="FixtureModel", defaults_label="defaults",
            root=fixture, **arguments,
        )

    # Preserve the original embedded-source contract and enforce both halves
    # after Swift moves into its own file.
    driver.write_text(isolated_home + repr(isolated_preferences))
    check_preferences()
    driver.write_text(isolated_home)
    harness.write_text(isolated_preferences)
    check_preferences(harness_file=harness.name)
    for source, home, message in (
        (isolated_preferences.replace("FixtureModel(defaults: InMemoryDefaults())", "FixtureModel(defaults: .standard)"),
         isolated_home, "must use in-memory defaults"),
        (isolated_preferences.replace("TrainerLocalizationStore(defaults: InMemoryDefaults())",
                                     "TrainerLocalizationStore(defaults: .standard)"),
         isolated_home, "localization must use in-memory defaults"),
        (isolated_preferences, "", "must isolate CFFIXED_USER_HOME"),
    ):
        harness.write_text(source)
        driver.write_text(home)
        try:
            check_preferences(harness_file=harness.name)
        except AssertionError as error:
            assert message in str(error), str(error)
        else:
            raise AssertionError(f"unsafe fixture accepted: {message}")

print("cross_game_isolation_ok")
