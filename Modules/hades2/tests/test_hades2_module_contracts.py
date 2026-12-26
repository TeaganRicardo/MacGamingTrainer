# mgt-test: both
"""Hades II module-owned structural, Swift command, localization, and packaging checks."""

from __future__ import annotations


import json
from pathlib import Path
import shutil
import subprocess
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
from fixture_worker_build import stage_worker_runtime  # noqa: E402
from product_support import load_selection  # noqa: E402
from supported_build import resolved_resource_source, supported_reference_directory  # noqa: E402

# 1. Single-folder module layout and declared resources.
check_module_layout("hades2", expected_swift_module="Hades2", expected_lua=("backend/runtime/hades.lua",))

# 2. Supported-build governance (bundleVersion, terminology, preparation, C sources).
hades2_supported = check_supported_build_contract(
    "hades2", c_sources=("EffectBlockQuery.c", "CommandMailbox.c")
)
assert "bundleVersion" in hades2_supported and "contentBuildInfo" not in hades2_supported
assert supported_reference_directory("hades2") == (
    ROOT / "Modules/hades2" / hades2_supported["referenceDirectory"]
)
terms = json.loads((supported_reference_directory("hades2") / "ui_terminology.json").read_text(encoding="utf-8"))
assert terms["target"]["gameVersion"] == "1." + hades2_supported["bundleVersion"]
assert terms["target"]["steamBuild"] == hades2_supported["steamBuildID"]
assert resolved_resource_source("@supportedBuild/ui_terminology.json", hades2_supported) == (
    hades2_supported["referenceDirectory"] + "/ui_terminology.json"
)
for c_name in ("EffectBlockQuery.c", "CommandMailbox.c"):
    assert "0x35,0xcd,0x2e,0x50" not in (ROOT / "Modules/hades2/native" / c_name).read_text(encoding="utf-8")
# 3. Localization completeness, backend error keys, and SJSON cleanup.
_, tables = check_module_localization(
    "hades2",
    expected_namespace="hades2",
    check_swift_cjk=True,
    # The resident returns this native display alias as a lookup identity, not authored copy.
    worker_native_identities={"Hades2CatalogRules.swift": {"卡戎之井"}},
)
assert {lang: tables["hades2"][lang]["hades2.gameSpeed.title"] for lang in ("zh-CN", "en")} == {
    "zh-CN": "游戏速度",
    "en": "Game Speed",
}

sys.path.insert(0, str(ROOT / "Modules/hades2/tools"))
import generate_hades2_runtime_errors as runtime_error_codegen  # noqa: E402

registry = runtime_error_codegen.load_registry()
for key in {rule["key"] for rule in registry["rules"]} | {registry["fallbackKey"]}:
    for language in ("en", "zh-CN"):
        assert key in tables["hades2"][language], f"Hades II runtime key {key} is not localized in {language}"

with tempfile.TemporaryDirectory(prefix="mgt-hades2-runtime-errors-") as temporary:
    module = Path(temporary) / "hades2"
    inputs = {
        "tools/generate_hades2_runtime_errors.py": Path(runtime_error_codegen.__file__),
        "data/runtime_error_registry.json": runtime_error_codegen.REGISTRY,
        "worker/Hades2RuntimeErrorPresentation.generated.swift": runtime_error_codegen.OUTPUT,
    }
    for relative, source in inputs.items():
        copy = module / relative
        copy.parent.mkdir(exist_ok=True, parents=True)
        shutil.copy2(source, copy)
    subprocess.run(
        [sys.executable, "-I", "-B", "-S", str(module / "tools/generate_hades2_runtime_errors.py"), "--check"],
        cwd=module, check=True,
    )


def check_feature_bindings_codegen():
    source = ROOT / "Modules/hades2"
    generator = "tools/generate_hades2_feature_bindings.py"
    data = "data/feature_bindings.json"
    lua = "runtime/hades.lua"
    swift = "frontend/Generated/Hades2Feature.generated.swift"
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-feature-bindings-") as temporary:
        isolated = Path(temporary)
        module = isolated / "Modules/hades2"
        for relative in (generator, data, lua):
            staged = module / relative
            staged.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source / relative, staged)
        subprocess.run(
            [sys.executable, "-I", "-B", "-S", str(module / generator),
             "--swift-output", str(module / swift), "--lua-source", str(module / lua)],
            cwd=isolated, check=True,
        )
        for relative in (swift, lua):
            assert (module / relative).read_bytes() == (source / relative).read_bytes(), relative


check_feature_bindings_codegen()


# 4. Generated Swift admission flags, deadlines, and every offline Save route.
assert not (ROOT / "Modules/hades2/tools/generate_hades2_command_binding.py").exists()
check_command_contract_codegen("hades2")
declared = {row["name"]: row for row in load_command_rows(ROOT / "Modules/hades2/module.json")}
for operation in ("inventory", "open", "target", "query", "detail", "stage", "unstage",
                  "review", "cancel", "apply", "close", "preview_recovery", "confirm_recovery"):
    row = declared[f"save_editor_{operation}"]
    assert not row["requiresTrustedTarget"] and not row["requiresTargetOwnership"], row["name"]
    assert row["timeoutSeconds"] > 0, row["name"]

verify_command_swift_flags(
    "Hades2",
    [
        ROOT / "Modules/hades2/frontend/Hades2API.swift",
        ROOT / "Modules/hades2/frontend/Hades2Types.swift",
        ROOT / "Modules/hades2/frontend/Generated/Hades2Command.generated.swift",
        ROOT / "Modules/hades2/frontend/Generated/Hades2Feature.generated.swift",
    ],
    ROOT / "Modules/hades2/tests/fixtures/Hades2CommandFlagTests.swift",
    contract_file=ROOT / "Modules/hades2/commands.json",
)

# 5. Fixture preference isolation and module boundaries.
check_module_fixture_preference_isolation(
    "hades2",
    model_file="test_hades2_model_flow.py",
    harness_file="fixtures/Hades2ModelFlow.swift",
    model_ctor="Hades2Model",
    defaults_label="shortcutDefaults",
)
assert not check_module_test_isolation(ROOT, "hades2"), check_module_test_isolation(ROOT, "hades2")
assert not check_single_module_production_isolation(ROOT, "hades2"), (
    check_single_module_production_isolation(ROOT, "hades2")
)

# 6. The default App uses the Swift worker and Direct for Hades II in both standalone and unified builds.
for selection in ("hades2", "all"):
    default = load_selection(selection)
    candidate = load_selection(selection, swift_worker="hades2")
    assert default == candidate and "hades2" in default.swift_ids
    assert "hades2" not in default.python_ids
    assert "hades2" in default.normalized()["swiftWorkerIDs"]
    with tempfile.TemporaryDirectory() as directory:
        resources = Path(directory) / "Contents/Resources"
        plan = candidate.normalized()
        stage_worker_runtime(ROOT, selection, resources)
        assert (resources / "Backend/core/server.py").exists() == bool(candidate.python_ids)
        assert not (resources / "Backend/debugger").exists()
        assert (resources / "Modules/hades2/backend/runtime/hades.lua").read_bytes() == (ROOT / "Modules/hades2/runtime/hades.lua").read_bytes()
        assert (resources / "Modules/hades2/backend/symbols.json").read_bytes() == (ROOT / "Modules/hades2/runtime/symbols.json").read_bytes()
        assert (resources / "Modules/hades2/ui_terminology.json").is_file()
        notice = "Modules/hades2/data/SAVE_FORMAT_NOTICE.md"
        assert (resources / notice).read_bytes() == (ROOT / notice).read_bytes()
        assert not (resources / "Modules/hades2/backend/SAVE_FORMAT_NOTICE.md").exists()
        assert plan["buildRequirements"]["processTimeWarp"] is True
        assert "lldbPython" not in plan["buildRequirements"]
        assert not any((resources / "Modules/hades2/backend").rglob("*.py"))

# The Materials picker passes the workbench locale to its read-only grouping projection.
resource_view = (ROOT / "Modules/hades2/frontend/Views/Hades2ResourcesSection.swift").read_text(encoding="utf-8")
picker_groups = resource_view[resource_view.index("private func resourceGroups(") : resource_view.index("private var gainMultipliers")]
assert "model.materials.display.groups(options, language: localization.language," in picker_groups
material_display = (ROOT / "Modules/hades2/frontend/Hades2MaterialDisplayCatalog.swift").read_text(encoding="utf-8")
group_projection = material_display[material_display.index("func groups(") :]
assert "options.sorted(by: { $0.sortOrder < $1.sortOrder })" in group_projection
assert "language == .en ? item.englishSectionTitle : item.sectionTitle" in group_projection

def test_hades2_management_views_contract() -> None:
    # Hades2ManagementViews Profile manager binds TrainerProfileManagerView and shortcut warnings.
    hades2 = (ROOT / "Modules/hades2/frontend/Views/Hades2ManagementViews.swift").read_text(encoding="utf-8")
    adapter_slice = hades2[hades2.index("struct Hades2ProfileManagerView") : hades2.index("struct Hades2DiagnosticsView")]
    assert "TrainerProfileManagerView(" in adapter_slice
    assert "Picker(" not in adapter_slice and "TrainerSheetScaffold(" not in adapter_slice
    workbench = (ROOT / "Modules/hades2/frontend/Hades2View.swift").read_text(encoding="utf-8")
    sheet = workbench[workbench.index(".sheet(isPresented: $profiles") : workbench.index(".sheet(isPresented: Bindable(model.management).diagnostics")]
    for command in ("model.listProfiles", "model.saveProfile", "model.loadProfile", "model.deleteProfile", "model.manageNewerProfile"):
        assert command in sheet
    assert "enabled: { model.canUseLocalManagement }" in sheet
    assert "loadEnabled: { model.canEditDesired }" in sheet
    assert "entries: section.entries" in adapter_slice
    assert "activity.error.map" in adapter_slice
    assert "section.warning.map" in adapter_slice
    assert ".onDisappear { section.clearWarning() }" in adapter_slice


test_hades2_management_views_contract()

# Stage both the incumbent App and the independent Pack. The original
# frontend assertions above remain required until the atomic source cutover.
module = ROOT / "Modules/hades2"
raw = json.loads((module / "module.json").read_bytes())
if raw.get("hostCapabilities", {}).get("workbench"):
    # The generic profile/diagnostic and Save views now consume this declaration;
    # their actual management journeys are covered by Hades2PackParity.
    workbench = json.loads((module / "workbench.json").read_bytes())
    management = workbench["management"]
    assert {"profiles", "diagnostics", "saveEditor"} <= management.keys()
    assert {item["action"]["command"] for item in management["maintenance"]} == {"prepare", "restore"}
    assert all(route in declared for route in ("list_profiles", "save_profile", "load_profile", "delete_profile", "manage_newer_profile"))
    rows = [row for section in workbench["sections"] for group in section["groups"] for row in group.get("rows", [])]
    rarity = next(row for row in rows if row["id"] == "boonRarityEnabled")
    assert rarity["action"]["command"] == "set_desired"
    assert {row["id"] for row in rarity["options"]} == {"boonForceLegendary", "boonForceDuo", "boonMinimumRarity"}
    assert all(row["action"]["command"] == "set_boon_rarity_desired" and "multiplier" not in row["action"].get("params", {})
               and row["action"]["valueParam"] != "multiplier" for row in rarity["options"])

print("hades2_module_contracts_ok")
