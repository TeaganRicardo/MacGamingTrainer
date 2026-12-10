"""Hades I module-owned structural, contract, budget, localization, and packaging checks."""

from __future__ import annotations

import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools"), str(ROOT / "tests")]

from games.hades import (  # noqa: E402
    operation_budgets as hades_budgets,
    simulation_time_warp as hades_time_warp,
)
from games.hades.command_contract import command_metadata as hades_command_metadata  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    check_command_budget_audit,
    check_command_contract_codegen,
    check_module_fixture_preference_isolation,
    check_module_layout,
    check_module_localization,
    check_module_test_isolation,
    check_native_tool_paths,
    check_packaged_worker_imports,
    check_single_module_production_isolation,
    check_supported_build_contract,
    verify_command_swift_flags,
)
import module_support  # noqa: E402

# 1. Single-folder module layout, adapter resolution, and declared resources.
check_module_layout("hades", expected_swift_module="Hades", expected_lua=("runtime.lua",))

# 2. Supported-build governance (contentBuildInfo, catalog.json, UUID header, transport).
hades_supported = check_supported_build_contract("hades", c_sources=("CommandMailbox.c",))
assert "contentBuildInfo" in hades_supported and "bundleVersion" not in hades_supported
hades_catalog = json.loads((ROOT / "Modules/hades/backend/catalog.json").read_text(encoding="utf-8"))
assert hades_catalog["steamBuildID"] == hades_supported["steamBuildID"]
assert "0xba,0x8c,0xe5,0x10" not in (ROOT / "Modules/hades/native/CommandMailbox.c").read_text(encoding="utf-8")
assert "self.supported_build['uuid']" in (ROOT / "Modules/hades/backend/transport.py").read_text(encoding="utf-8")

# 3. Localization completeness and Lua requirements.
check_module_localization("hades", expected_namespace="hades", check_swift_cjk=False)
assert module_support.load_manifest("hades").requirements.lua_scripts == ("runtime.lua",)

# 4. Command contract codegen parity, Swift flag check, and watchdog aggregate budgets.
check_command_contract_codegen("hades")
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

# 5. Native tool paths, fixture preference isolation, and packaged worker import check.
check_native_tool_paths({"Modules/hades/backend/transport.py": {}})
check_module_fixture_preference_isolation(
    "hades",
    model_file="test_hades_frontend.py",
    model_ctor="HadesTrainerModel",
    defaults_label="defaults",
)
check_packaged_worker_imports("hades", ("games.hades.time_warp_worker",))
assert not check_module_test_isolation(ROOT, "hades"), check_module_test_isolation(ROOT, "hades")
assert not check_single_module_production_isolation(ROOT, "hades"), (
    check_single_module_production_isolation(ROOT, "hades")
)

print("hades_module_contracts_ok")
