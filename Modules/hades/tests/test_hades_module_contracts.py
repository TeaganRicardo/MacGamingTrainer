# mgt-test: both
"""Hades I module-owned structural, Swift command, localization and packaging checks."""

from __future__ import annotations


import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]

from command_metadata import load_command_rows  # noqa: E402
from module_contract_helpers import (  # noqa: E402
    check_command_contract_codegen,
    assert_no_global_defaults_mutation,
    check_module_layout,
    check_module_localization,
    check_module_test_isolation,
    check_single_module_production_isolation,
    check_supported_build_contract,
)
from hades_pack_fixture import seal_hades_pack  # noqa: E402
from module_support import load_manifest  # noqa: E402
from product_support import load_selection  # noqa: E402

# 1. Single-folder module layout and declared resources.
check_module_layout("hades", expected_swift_module="Hades", expected_lua=("backend/runtime.lua",))
# The resident script and its reward definitions must agree with the next Worker.
resident = load_manifest("hades").runtime.host_capabilities.resident_resources
assert {"backend/runtime.lua", "data/world_catalog.json"}.issubset(resident)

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
assert {name for name, row in declared.items() if row.get("pureObservation")} == {
    "catalog", "observe_status", "list_profiles",
    "save_editor_inventory", "save_editor_open", "save_editor_query", "save_editor_detail",
    "save_editor_review", "save_editor_preview_recovery",
}
for operation in ("inventory", "open", "close", "target", "query", "detail", "stage", "unstage",
                  "review", "cancel", "apply", "preview_recovery", "confirm_recovery"):
    route = declared[f"save_editor_{operation}"]
    assert route["requiresTrustedTarget"] is False and route["requiresTargetOwnership"] is False, route["name"]
    assert route["timeoutSeconds"] > 0, route["name"]

# Flag semantics are compiled against the actual generated Worker enum by
# HadesPreferenceTests.testCommandFlags (existing portable numeric entry).
# The native generator's exact output is compared above, not a second
# checked-in frontend stub.

# 5. Fixture preference isolation and module boundaries. The actual
# TrainerPackShortcut store uses InMemoryDefaults in HadesPreferenceTests;
# the mounted four-pack harness also injects one isolated defaults owner.
assert_no_global_defaults_mutation(ROOT / "Modules/hades/tests")
assert not check_module_test_isolation(ROOT, "hades"), check_module_test_isolation(ROOT, "hades")
assert not check_single_module_production_isolation(ROOT, "hades"), (
    check_single_module_production_isolation(ROOT, "hades")
)

# 6. One independent Pack, no legacy App adapter. Every old runtime and
# data byte is independently checked through the native sealing tool.
module = ROOT / "Modules/hades"
manifest = load_manifest("hades")
assert manifest.frontend is None
assert manifest.requirements.swift_worker
assert "lldbPython" not in manifest.raw["buildRequirements"]
assert "hades" not in load_selection("all").ids
with tempfile.TemporaryDirectory(prefix="hades-module-contract-") as directory:
    pack = Path(directory) / "Hades.pack"
    sealed = seal_hades_pack(module, pack)
    assert sealed["id"] == "hades" and sealed["worker"]["path"] == "worker/hades-worker"
    assert {path.name for path in pack.iterdir() if path.name.casefold() == "backend"} == {"backend"}
    backend = pack / "backend"
    assert {path.name for path in backend.rglob("*") if path.is_file()} == {"symbols.json", "runtime.lua"}
    assert (backend / "symbols.json").read_bytes() == (module / "runtime/symbols.json").read_bytes()
    assert (backend / "runtime.lua").read_bytes() == (module / "runtime/hades.lua").read_bytes()
    data = pack / "data"
    assert {path.name for path in data.iterdir()} == {
        "catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json", "SAVE_FORMAT_NOTICE.md",
    }
    for asset in data.iterdir():
        assert asset.read_bytes() == (module / "data" / asset.name).read_bytes()
    assert not (pack / "resource_catalog.json").exists()
    assert (pack / "workbench.json").read_bytes() == (module / "workbench.json").read_bytes()
    assert set(sealed["resources"]) == ({row["destination"] for row in manifest.raw["appResources"]} |
                                        {"native/" + row["filename"] for row in manifest.raw["nativeLibraries"]})
    assert {rule["name"] for rule in sealed["commands"]} == set(declared)

# The declared page uses Core's single management surface and existing
# offline command contract. Mounted HadesPackParity exercises the real
# profile/diagnostic routes, not a game-specific sheet implementation.
workbench = json.loads((module / "workbench.json").read_bytes())
management = workbench["management"]
assert management["profiles"]["help"] == "hades.profile.explanation"
assert management["diagnostics"]["passive"] == {"command": "observe_status", "params": {"diagnostics": True}}
for command in ("list_profiles", "save_profile", "load_profile", "delete_profile", "manage_newer_profile"):
    assert command in declared
assert "diagnostics" in declared and "observe_status" in declared
core_diagnostics = (ROOT / "Sources/Core/Host/TrainerDiagnosticsService.swift").read_text(encoding="utf-8")
assert 'case "factor": return argument.number.flatMap' in core_diagnostics
assert "TrainerPercentField.gameSpeed.display($0)" in core_diagnostics

print("hades_module_contracts_ok")
