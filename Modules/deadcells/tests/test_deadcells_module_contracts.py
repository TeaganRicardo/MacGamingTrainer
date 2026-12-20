"""Dead Cells module-owned manifest, contract, localization and isolation checks."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from build_swift_worker import trusted_diagnostic_worker_cache  # noqa: E402
from command_metadata import load_command_rows  # noqa: E402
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

# 1. The checkout resolves the module from its manifest, with no bridge files.
manifest = module_support.load_manifest("deadcells")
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
# Only the active overlay ships in either Swift product.
module_dir = ROOT / "Modules/deadcells"
overlay = Path("data/direct_overlay_patch.json")
with tempfile.TemporaryDirectory(prefix="mgt-deadcells-runtime-inventory-") as work:
    for app in (selection, unified):
        resources = Path(work) / f"{app.selection_id}.app/Contents/Resources"
        stage_runtime(app.normalized(), ROOT, resources)
        staged = resources / "Modules/deadcells"
        assert not tuple(staged.rglob("live_boot_patch.json"))
        assert (staged / overlay).read_bytes() == (module_dir / overlay).read_bytes()

# 2. The same module-owned command rows drive the checked-in Host enum and worker.
check_command_contract_codegen("deadcells")
commands = {row["name"]: row for row in load_command_rows(module_dir / "module.json")}
assert {"item_description_catalog", "workshop_catalog", "export_workshop"} <= commands.keys()
save_editor = {"save_editor_" + verb for verb in (
    "inventory", "open", "target", "query", "detail", "stage", "unstage", "review", "cancel", "apply", "close",
)}
assert save_editor == {name for name in commands if name.startswith("save_editor_")}
for name in save_editor:
    row = commands[name]
    assert not row["requiresTrustedTarget"] and not row["requiresTargetOwnership"] and not row["supportsOfflineIntent"]
    assert row["timeoutSeconds"] == {"save_editor_open": 35, "save_editor_close": 10}.get(name, 30), name

# Polling and launch have distinct admission flags and budgets; edits must never be offline intents.
for name, row in commands.items():
    if name.startswith("live_"):
        assert not row["supportsOfflineIntent"]
        assert row["requiresTrustedTarget"] == (name not in {"live_state", "live_launch"}), name
        assert row["requiresTargetOwnership"] == (name == "live_launch"), name
        assert row["timeoutSeconds"] == {"live_launch": 35, "live_state": 120}.get(name, 15), name
assert not commands["status"]["requiresTrustedTarget"]
for name in ("set_desired", "restore_desired", "disable_all", "load_profile"):
    assert commands[name]["requiresTrustedTarget"] and commands[name]["supportsOfflineIntent"], name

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

# 5. Only a main-push App job can pass the diagnostic worker cache to Dead Cells.
cache = Path("/ci-fixture/main-diagnostic-swift-cache")
trusted_env = {
    "MGT_MAIN_DIAGNOSTIC_SWIFT_CACHE": str(cache),
    "GITHUB_ACTIONS": "true",
    "GITHUB_EVENT_NAME": "push",
    "GITHUB_REF": "refs/heads/main",
}
assert trusted_diagnostic_worker_cache("deadcells", trusted_env) == cache
assert trusted_diagnostic_worker_cache("other_game", trusted_env) is None
for field, value in (
    ("MGT_MAIN_DIAGNOSTIC_SWIFT_CACHE", ""),
    ("GITHUB_ACTIONS", ""),
    ("GITHUB_EVENT_NAME", "pull_request"),
    ("GITHUB_EVENT_NAME", "pull_request_target"),
    ("GITHUB_EVENT_NAME", "workflow_dispatch"),
    ("GITHUB_REF", "refs/heads/untrusted"),
    ("GITHUB_REF", "refs/pull/123/merge"),
):
    assert trusted_diagnostic_worker_cache("deadcells", {**trusted_env, field: value}) is None, (field, value)

print("deadcells_module_contracts_ok")
