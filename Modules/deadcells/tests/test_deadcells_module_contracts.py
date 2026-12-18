"""Dead Cells module-owned manifest, contract, localization and isolation checks."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools"), str(ROOT / "tests")]

from command_metadata import load_command_rows  # noqa: E402
from core.command_contract import save_editor_command_specs  # noqa: E402
from core.registry import create_adapter  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    check_command_contract_codegen,
    check_module_fixture_preference_isolation,
    check_module_localization,
    check_module_test_isolation,
    check_single_module_production_isolation,
)
import module_support  # noqa: E402
import product_support  # noqa: E402
from package_app import stage_runtime  # noqa: E402
from legacy_module_contract_helpers import check_command_budget_audit  # noqa: E402
from games.deadcells.adapter import DESIRED_DEFAULTS  # noqa: E402
from games.deadcells.command_contract import command_metadata  # noqa: E402
from games.deadcells.runtime.session import _LIVE_BOOT_RECIPE  # noqa: E402
from games.deadcells.cheats import DEAD_CELLS_CHEAT_CATALOG  # noqa: E402

# Derive coverage from the actual runtime profile fields, including differently named native flags.
settings = [entry for entry in DEAD_CELLS_CHEAT_CATALOG.definitions if entry.kind in ("toggle", "value")]
assert len(settings) == len(DESIRED_DEFAULTS)
assert {entry.action.fixed_params["feature"]: entry.default_value for entry in settings} == DESIRED_DEFAULTS
for entry in settings:
    assert entry.action.command == "set_desired" and entry.action.value_param == "value"
    assert (entry.kind == "toggle") == isinstance(DESIRED_DEFAULTS[entry.action.fixed_params["feature"]], bool)


# 1. The checkout resolves the module from its manifest, with no bridge files.
manifest = module_support.load_manifest("deadcells")
assert ROOT / manifest.backend_source_directory == ROOT / "Modules/deadcells/backend"
assert ROOT / manifest.frontend.source_directory == ROOT / "Modules/deadcells/frontend"
assert manifest.frontend.swift_module == "DeadCells"
assert manifest.requirements.swift_worker is True
assert manifest.requirements.debugger_entitlement is True
assert manifest.requirements.entitlements == "Modules/deadcells/signing/trainer-entitlements.plist"
assert (ROOT / manifest.requirements.entitlements).is_file()
selection = product_support.load_selection("deadcells")
assert selection.swift_ids == ("deadcells",) and selection.python_ids == (), selection
unified = product_support.load_selection("all")
assert "deadcells" in unified.swift_ids and unified.python_ids == (), unified
assert not (ROOT / "Backend/games/deadcells").exists()
assert not (ROOT / "Sources/DeadCells").exists()
with tempfile.TemporaryDirectory(prefix="mgt-deadcells-adapter-") as home:
    adapter = create_adapter("deadcells", ROOT / "Modules", home=Path(home))
    try:
        assert adapter.metadata()["id"] == "deadcells"
        assert "saveManagement" not in adapter.metadata() and adapter.context.save_management is None
        assert adapter.context.module_dir == ROOT / "Modules/deadcells"
    finally:
        adapter.close()

# The launch-only Python recipe remains available to development tests but is
# not part of either Swift product. The active overlay still ships unchanged.
module_dir = ROOT / "Modules/deadcells"
assert _LIVE_BOOT_RECIPE == module_dir / "tools/legacy/live_boot_patch.json"
assert _LIVE_BOOT_RECIPE.is_file()
overlay = Path("data/direct_overlay_patch.json")
with tempfile.TemporaryDirectory(prefix="mgt-deadcells-runtime-inventory-") as work:
    for app in (selection, unified):
        resources = Path(work) / f"{app.selection_id}.app/Contents/Resources"
        stage_runtime(app.normalized(), ROOT, resources)
        staged = resources / "Modules/deadcells"
        assert not tuple(staged.rglob(_LIVE_BOOT_RECIPE.name))
        assert (staged / overlay).read_bytes() == (module_dir / overlay).read_bytes()

# 2. Generated Swift bindings match the backend command contract, within budget.
check_command_contract_codegen("deadcells")
declared = load_command_rows(ROOT / "Modules/deadcells/module.json")
swift_only = {"item_description_catalog", "workshop_catalog", "export_workshop"}
assert swift_only <= {row["name"] for row in declared}
save_editor = {spec.name for spec in save_editor_command_specs(
    open_timeout=35.0, open_inner=0.0, operation_timeout=30.0, operation_inner=0.0,
    default_timeout=30.0, close_timeout=10.0,
)}
assert save_editor == {row["name"] for row in declared if row["name"].startswith("save_editor_")}
legacy_rows = [row for row in declared if row["name"] not in (swift_only | save_editor)]
assert legacy_rows == json.loads(json.dumps(command_metadata()))
check_command_budget_audit("deadcells")
# A readiness poll cannot write; restoring is a trusted command even before connection.
commands = {command["name"]: command for command in command_metadata()}
assert not commands["status"]["requiresTrustedTarget"]
assert not commands["live_state"]["requiresTrustedTarget"]
assert commands["live_apply_preferences"]["requiresTrustedTarget"]
assert not commands["live_apply_preferences"]["supportsOfflineIntent"]
# The Swift editor budgets opening and releasing a workspace separately.
for command in declared:
    name = command["name"]
    if name in save_editor:
        assert command["timeoutSeconds"] == {"save_editor_open": 35, "save_editor_close": 10}.get(name, 30), name

# 3. Every key the module uses exists in English and Simplified Chinese.
check_module_localization("deadcells", expected_namespace="deadcells", check_swift_cjk=True)

# 4. Fixtures use in-memory preferences, and the module stays inside its own folder.
check_module_fixture_preference_isolation(
    "deadcells",
    model_file="test_deadcells_model_flow.py",
    model_ctor="DeadCellsModel",
    defaults_label="defaults",
)
assert not check_module_test_isolation(ROOT, "deadcells"), check_module_test_isolation(ROOT, "deadcells")
assert not check_single_module_production_isolation(ROOT, "deadcells"), (
    check_single_module_production_isolation(ROOT, "deadcells")
)

print("deadcells_module_contracts_ok")
