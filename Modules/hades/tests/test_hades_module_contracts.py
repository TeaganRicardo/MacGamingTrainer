"""Hades I module-owned structural, Swift command, localization and packaging checks."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from command_metadata import load_command_rows  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    check_command_contract_codegen,
    check_module_fixture_preference_isolation,
    check_module_layout,
    check_module_localization,
    check_module_test_isolation,
    check_single_module_production_isolation,
    check_supported_build_contract,
    verify_command_swift_flags,
)
from package_app import stage_runtime  # noqa: E402
from product_support import load_selection  # noqa: E402

# 1. Single-folder module layout and declared resources.
check_module_layout("hades", expected_swift_module="Hades", expected_lua=("runtime.lua",))

# 2. Supported-build governance (contentBuildInfo, catalog.json, generated UUID header).
hades_supported = check_supported_build_contract("hades", c_sources=("CommandMailbox.c",))
assert "contentBuildInfo" in hades_supported and "bundleVersion" not in hades_supported
hades_catalog = json.loads((ROOT / "Modules/hades/data/catalog.json").read_text(encoding="utf-8"))
assert hades_catalog["steamBuildID"] == hades_supported["steamBuildID"]
assert "0xba,0x8c,0xe5,0x10" not in (ROOT / "Modules/hades/native/CommandMailbox.c").read_text(encoding="utf-8")

# 3. Localization completeness.
check_module_localization("hades", expected_namespace="hades", check_swift_cjk=False)

# 4. Generated flags, active timeouts and the native offline-editor routes.
check_command_contract_codegen("hades")
declared = {row["name"]: row for row in load_command_rows(ROOT / "Modules/hades/module.json")}
assert "catalog" in declared
for operation in ("inventory", "open", "close", "target", "query", "detail", "stage", "unstage",
                  "review", "cancel", "apply", "preview_recovery", "confirm_recovery"):
    route = declared[f"save_editor_{operation}"]
    assert route["requiresTrustedTarget"] is False and route["requiresTargetOwnership"] is False, route["name"]
    assert route["timeoutSeconds"] > 0, route["name"]

verify_command_swift_flags(
    "Hades",
    [
        ROOT / "Modules/hades/frontend/HadesAPI.swift",
        ROOT / "Modules/hades/frontend/Generated/HadesCommand.generated.swift",
    ],
    """
import Foundation

precondition(HadesCommand.setFeature.offlineIntent(connected: false))
precondition(!HadesCommand.setFeature.offlineIntent(connected: true))
precondition(!HadesCommand.setFeature.requiresTrustedTarget(connected: false))
precondition(HadesCommand.setFeature.requiresTrustedTarget(connected: true))
precondition(!HadesCommand.catalog.requiresTrustedTarget(connected: true))
precondition(!HadesCommand.saveEditorOpen.requiresTrustedTarget(connected: true))
precondition(HadesCommand.addTrait.requiresTrustedTarget(connected: false))
precondition(HadesCommand.connect.timeout == 190.0)
precondition(HadesCommand.loadProfile.timeout == 120.0)
precondition(HadesCommand.setFeature.timeout == 55.0)
precondition(HadesCommand.launch.timeout > 32.0)
precondition(HadesCommand.launch.requiresTargetOwnership && HadesCommand.reloadPreferences.requiresTargetOwnership)
precondition(HadesCommand.setFeature.requiresTargetOwnership && HadesCommand.loadProfile.requiresTargetOwnership)
precondition(!HadesCommand.diagnostics.requiresTargetOwnership && !HadesCommand.addTrait.requiresTargetOwnership)
""",
)

# 5. Fixture preference isolation and module boundaries.
check_module_fixture_preference_isolation(
    "hades",
    model_file="test_hades_frontend.py",
    model_ctor="HadesTrainerModel",
    defaults_label="defaults",
)
assert not check_module_test_isolation(ROOT, "hades"), check_module_test_isolation(ROOT, "hades")
assert not check_single_module_production_isolation(ROOT, "hades"), (
    check_single_module_production_isolation(ROOT, "hades")
)

# 6. The default App has exactly one Hades adapter, even in a mixed product.
for selection in ("hades", "all"):
    default = load_selection(selection)
    candidate = load_selection(selection, swift_worker="hades")
    assert default == candidate and "hades" in default.swift_ids
    assert "hades" not in default.python_ids
    assert "hades" in default.normalized()["swiftWorkerIDs"]
    with tempfile.TemporaryDirectory() as directory:
        resources = Path(directory) / "Contents/Resources"
        plan = candidate.normalized()
        stage_runtime(plan, ROOT, resources)
        assert (resources / "Backend").exists() == bool(candidate.python_ids)
        assert plan["buildRequirements"]["lldbPython"] == any(
            item.requirements.lldb_python for item in default.modules if item.id != "hades"
        )
        backend = resources / "Modules/hades/backend"
        assert {path.name for path in backend.rglob("*") if path.is_file()} == {"symbols.json", "runtime.lua"}
        assert (backend / "symbols.json").read_bytes() == (ROOT / "Modules/hades/runtime/symbols.json").read_bytes()
        assert (backend / "runtime.lua").read_bytes() == (ROOT / "Modules/hades/runtime/hades.lua").read_bytes()
        data = backend.parent / "data"
        assert {path.name for path in data.iterdir()} == {
            "catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json",
        }
        for asset in data.iterdir():
            assert asset.read_bytes() == (ROOT / "Modules/hades/data" / asset.name).read_bytes()
        assert not (backend.parent / "resource_catalog.json").exists()

# HadesManagement Profile manager uses Core's TrainerProfileManagerView directly.
mg_source = (ROOT / "Modules/hades/frontend/HadesManagement.swift").read_text(encoding="utf-8")
adapter_slice = mg_source[mg_source.index("struct HadesProfileManagerView") : mg_source.index("struct HadesDiagnosticsView")]
assert "TrainerProfileManagerView(" in adapter_slice
assert "Picker(" not in adapter_slice and "TrainerSheetScaffold(" not in adapter_slice
workbench = (ROOT / "Modules/hades/frontend/HadesTrainerView.swift").read_text(encoding="utf-8")
profile_sheet = workbench[workbench.index(".sheet(isPresented: $profiles") : workbench.index(".sheet(isPresented: $model.diagnostics")]
for command in ("model.listProfiles", "model.saveProfile", "model.loadProfile", "model.deleteProfile", "model.manageNewerProfile"):
    assert command in profile_sheet
assert "enabled: { model.canUseBackend && model.canAcceptRuntimeAction }" in profile_sheet
assert "observationIssue: model.observationIssue" in profile_sheet
assert "activity.error.map" in adapter_slice

print("hades_module_contracts_ok")
