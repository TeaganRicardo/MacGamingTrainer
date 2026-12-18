"""Hades I module-owned structural, contract, budget, localization, and packaging checks."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools"), str(ROOT / "tests")]

from games.hades import (  # noqa: E402
    operation_budgets as hades_budgets,
    simulation_time_warp as hades_time_warp,
)
from games.hades.command_contract import command_metadata as hades_command_metadata  # noqa: E402
from command_metadata import load_command_rows  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    check_command_contract_codegen,
    check_module_fixture_preference_isolation,
    check_module_layout,
    check_module_localization,
    check_module_test_isolation,
    check_native_tool_paths,
    check_single_module_production_isolation,
    check_supported_build_contract,
    verify_command_swift_flags,
)
import module_support  # noqa: E402
from legacy_module_contract_helpers import check_command_budget_audit, check_legacy_adapter_resolution  # noqa: E402
from package_app import stage_runtime  # noqa: E402
from product_support import load_selection  # noqa: E402

# 1. Single-folder module layout, adapter resolution, and declared resources.
check_module_layout("hades", expected_swift_module="Hades", expected_lua=("runtime.lua",))
check_legacy_adapter_resolution("hades")

# 2. Supported-build governance (contentBuildInfo, catalog.json, UUID header, transport).
hades_supported = check_supported_build_contract("hades", c_sources=("CommandMailbox.c",))
assert "contentBuildInfo" in hades_supported and "bundleVersion" not in hades_supported
hades_catalog = json.loads((ROOT / "Modules/hades/data/catalog.json").read_text(encoding="utf-8"))
assert hades_catalog["steamBuildID"] == hades_supported["steamBuildID"]
assert "0xba,0x8c,0xe5,0x10" not in (ROOT / "Modules/hades/native/CommandMailbox.c").read_text(encoding="utf-8")
assert "self.supported_build['uuid']" in (ROOT / "Modules/hades/backend/transport.py").read_text(encoding="utf-8")

# 3. Localization completeness and Lua requirements.
check_module_localization("hades", expected_namespace="hades", check_swift_cjk=False)
assert module_support.load_manifest("hades").requirements.lua_scripts == ("runtime.lua",)

# 4. Command contract codegen parity, Swift flag check, and watchdog aggregate budgets.
check_command_contract_codegen("hades")
declared = load_command_rows(ROOT / "Modules/hades/module.json")
assert "catalog" in {row["name"] for row in declared}
assert [row for row in declared if row["name"] != "catalog"] == json.loads(json.dumps(hades_command_metadata()))
check_command_budget_audit("hades")

hades_timeouts = {row["name"]: float(row["timeoutSeconds"]) for row in hades_command_metadata()}
assert (
    hades_time_warp.HadesSimulationTimeWarp.BOUNDED_TIMEOUT_SECONDS
    == hades_budgets.PROCESS_CONTROL_TIMEOUT_SECONDS
)
assert hades_budgets.CONNECT_OPERATION_BUDGET_SECONDS == (
    hades_budgets.PROCESS_QUERY_TIMEOUT_SECONDS
    + hades_budgets.PROCESS_IDENTITY_TIMEOUT_SECONDS
    + hades_budgets.SIDECAR_CONNECT_TIMEOUT_SECONDS
    + 4 * hades_budgets.SIDECAR_DEFAULT_TIMEOUT_SECONDS
)
assert hades_budgets.LOAD_PROFILE_OPERATION_BUDGET_SECONDS == (5 * hades_budgets.SIDECAR_DEFAULT_TIMEOUT_SECONDS)
assert hades_budgets.MUTATION_WITH_ROLLBACK_BUDGET_SECONDS == (2 * hades_budgets.SIDECAR_DEFAULT_TIMEOUT_SECONDS)
assert hades_timeouts["connect"] > hades_budgets.CONNECT_OPERATION_BUDGET_SECONDS
assert hades_timeouts["load_profile"] > hades_budgets.LOAD_PROFILE_OPERATION_BUDGET_SECONDS
assert hades_timeouts["set_feature"] > hades_budgets.MUTATION_WITH_ROLLBACK_BUDGET_SECONDS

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
precondition(HadesCommand.launch.timeout > 32.0)
precondition(HadesCommand.launch.requiresTargetOwnership && HadesCommand.reloadPreferences.requiresTargetOwnership)
precondition(HadesCommand.setFeature.requiresTargetOwnership && HadesCommand.loadProfile.requiresTargetOwnership)
precondition(!HadesCommand.diagnostics.requiresTargetOwnership && !HadesCommand.addTrait.requiresTargetOwnership)
""",
)

# 5. Native tool paths, fixture preference isolation and module boundaries.
check_native_tool_paths({"Modules/hades/backend/transport.py": {}})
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
