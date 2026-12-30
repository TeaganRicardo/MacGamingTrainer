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
from module_contract_helpers import (  # noqa: E402
    check_module_test_isolation,
    check_module_tool_isolation,
    git_tracked_paths,
    iter_isolated_python_files,
    non_docstring_string_literals,
    resolved_python_imports,
    target_matches_game,
)
from module_inventory import discover_module_manifests  # noqa: E402
from native_build_tool import native_run  # noqa: E402
from swift_module_layout import SWIFT_APP_MODULE, SWIFT_CORE_MODULE  # noqa: E402


def _non_comment_python_text(path: Path) -> str:
    src = path.read_text(encoding="utf-8")
    parts: list[str] = []
    for tok in tokenize.generate_tokens(io.StringIO(src).readline):
        if tok.type != tokenize.COMMENT:
            parts.append(tok.string)
    return " ".join(parts)


def check_python_import_boundaries(root: Path) -> list[str]:
    """Verify shared host tools do not import game-specific code."""
    tracked = git_tracked_paths(root)
    all_ids = discover_module_manifests(root).keys()
    errors: list[str] = []

    shared_py = iter_isolated_python_files(root / "Tools", root, tracked)

    for path in shared_py:
        rel = path.relative_to(root).as_posix()
        imports = resolved_python_imports(path)
        for target in sorted(imports):
            if any(target_matches_game(target, gid) for gid in all_ids):
                errors.append(f"{rel}: shared Python must not import game module ({target})")
        for literal in non_docstring_string_literals(path):
            if any(target_matches_game(literal, gid) or literal.startswith(f"Modules/{gid}/") for gid in all_ids):
                errors.append(f"{rel}: shared Python references game module string {literal!r}")

    return errors


# 1. The native Core App graph owns Swift isolation.
normalized = json.loads(native_run(ROOT, "product-selection", "all").stdout)
layout = {m["name"]: m for m in normalized["frontend"]["swift"]["modules"]}
assert list(layout) == [SWIFT_CORE_MODULE, SWIFT_APP_MODULE]
assert layout[SWIFT_CORE_MODULE]["dependencies"] == []
assert layout[SWIFT_APP_MODULE]["dependencies"] == [SWIFT_CORE_MODULE]
assert normalized == json.loads(native_run(ROOT, "product-selection", ":core").stdout)
assert normalized["id"] == "core-only" and normalized["moduleIDs"] == []
for game_id in discover_module_manifests(ROOT):
    rejected = native_run(ROOT, "product-selection", game_id, check=False)
    assert rejected.returncode == 2 and "standalone pack has no bundled App frontend" in rejected.stderr

with tempfile.TemporaryDirectory(prefix="mgt-core-source-layout-") as temporary:
    root = Path(temporary)
    plan, lists = root / "plan.json", root / "lists"
    plan.write_text(json.dumps(normalized))
    native_run(ROOT, "prepare-swift-inputs", plan, ROOT, lists)
    compiled = {name: [Path(line) for line in (lists / (name + ".txt")).read_text().splitlines()]
                for name in layout}
    assert all(path.is_relative_to(ROOT / "Sources/Core") for path in compiled[SWIFT_CORE_MODULE])
    assert set(compiled[SWIFT_APP_MODULE]) == {ROOT / "Sources/App.swift", ROOT / "Sources/ProductMigrations.swift"}
    product = json.loads((ROOT / "app.json").read_text())
    for game_id in discover_module_manifests(ROOT):
        (root / "app.json").write_text(json.dumps({**product, "modules": [game_id]}))
        rejected = native_run(root, "product-selection", "all", check=False)
        assert rejected.returncode == 2 and "cannot declare bundled modules" in rejected.stderr

# 2. Shared tools stay isolated. Each real
# module's scoped contract independently checks its imports, data and tests.
assert not check_python_import_boundaries(ROOT), check_python_import_boundaries(ROOT)


def check_test_isolation(root: Path) -> list[str]:
    """Verify Core tests in `tests/` reference no real module."""
    tracked = git_tracked_paths(root)
    ids = discover_module_manifests(root).keys()
    errors = []
    for path in iter_isolated_python_files(root / "tests", root, tracked):
        rel = path.relative_to(root).as_posix()
        imports = resolved_python_imports(path)
        source = _non_comment_python_text(path)
        for game_id in ids:
            if any(target_matches_game(target, game_id) for target in imports):
                errors.append(f"{rel}: Core test imports Pack {game_id!r}")
            if re.search(rf"\b{re.escape(game_id)}\b", source, flags=re.IGNORECASE):
                errors.append(f"{rel}: Core test references game identifier {game_id}")
    return errors


assert not check_test_isolation(ROOT), check_test_isolation(ROOT)

with tempfile.TemporaryDirectory(prefix="mgt-module-isolation-") as temporary:
    fixture = Path(temporary).resolve()
    for game_id in ("alpha", "beta"):
        module = fixture / "Modules" / game_id
        (module / "tools").mkdir(parents=True)
        (module / "tests").mkdir()
        (module / "module.json").write_text(json.dumps({"id": game_id}))
    alpha = fixture / "Modules/alpha"
    tool = alpha / "tools/probe.py"
    test = alpha / "tests/test_probe.py"
    tool.write_text("import json\n")
    test.write_text("import unittest\n")
    assert check_module_tool_isolation(fixture, "alpha") == []
    assert check_module_test_isolation(fixture, "alpha") == []
    for code in ("import beta", 'import_module("Modules.beta.data")',
                 'import_module(".data", package="Modules.beta")', '__import__("Modules", fromlist=["beta"])',
                 'importlib.import_module(choice)', 'path = "Modules/beta/source"'):
        tool.write_text(code + "\n")
        assert check_module_tool_isolation(fixture, "alpha"), code
    for code in ("import beta", 'from Modules.beta import data', 'path = "Modules/beta/data"'):
        test.write_text(code + "\n")
        assert check_module_test_isolation(fixture, "alpha"), code

print("cross_game_isolation_ok")
