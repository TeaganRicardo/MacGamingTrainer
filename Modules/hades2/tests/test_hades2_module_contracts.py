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
    assert_no_global_defaults_mutation,
    check_module_layout,
    check_module_localization,
    check_module_test_isolation,
    check_single_module_production_isolation,
    check_supported_build_contract,

)
from numeric_catalog_fixtures import worker_preference_sources
from offline_xctest import run_offline_xctest
from manifest_contract import GameModuleManifest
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
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-feature-bindings-") as temporary:
        isolated = Path(temporary)
        module = isolated / "Modules/hades2"
        for relative in (generator, data, lua):
            staged = module / relative
            staged.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source / relative, staged)
        subprocess.run(
            [sys.executable, "-I", "-B", "-S", str(module / generator),
             "--lua-source", str(module / lua)],
            cwd=isolated, check=True,
        )
        assert (module / lua).read_bytes() == (source / lua).read_bytes(), lua


check_feature_bindings_codegen()


# 4. Generated Swift admission flags, deadlines, and every offline Save route.
assert not (ROOT / "Modules/hades2/tools/generate_hades2_command_binding.py").exists()
check_command_contract_codegen("hades2")
declared = {row["name"]: row for row in load_command_rows(ROOT / "Modules/hades2/module.json")}
assert {name for name, row in declared.items() if row.get("pureObservation")} == {
    "observe_status", "catalog", "runtime_reset", "diagnostics_passive", "list_profiles",
    "save_editor_inventory", "save_editor_open", "save_editor_query", "save_editor_detail",
    "save_editor_review", "save_editor_preview_recovery",
}
assert declared["diagnostics"]["requiresTrustedTarget"]
for name in ("observe_status", "catalog", "diagnostics_passive"):
    assert not declared[name]["requiresTrustedTarget"] and not declared[name]["requiresTargetOwnership"]
for name in ("local_disconnect", "local_disable_all", "local_quit"):
    assert not declared[name]["requiresTrustedTarget"] and not declared[name]["supportsOfflineIntent"]
assert not declared["local_disconnect"]["requiresTargetOwnership"]
for operation in ("inventory", "open", "target", "query", "detail", "stage", "unstage",
                  "review", "cancel", "apply", "close", "preview_recovery", "confirm_recovery"):
    row = declared[f"save_editor_{operation}"]
    assert not row["requiresTrustedTarget"] and not row["requiresTargetOwnership"], row["name"]
    assert row["timeoutSeconds"] > 0, row["name"]

with tempfile.TemporaryDirectory(prefix="mgt-hades2-worker-admission-") as temporary:
    sources = worker_preference_sources("hades2", "Hades2", Path(temporary))
    run_offline_xctest("hades2_command_flags", test_sources=[*sources,
        ROOT / "Modules/hades2/tests/fixtures/Hades2CommandFlagTests.swift"],
        methods=["testCommandFlags"], inputs={"COMMANDS": ROOT / "Modules/hades2/commands.json"}, cwd=ROOT)

# 5. Fixture preference isolation and module boundaries.
assert_no_global_defaults_mutation(ROOT / "Modules/hades2/tests")
assert not check_module_test_isolation(ROOT, "hades2"), check_module_test_isolation(ROOT, "hades2")
assert not check_single_module_production_isolation(ROOT, "hades2"), (
    check_single_module_production_isolation(ROOT, "hades2")
)

# 6. The standalone declaration preserves every packaged Worker input and its own platform.
module = ROOT / "Modules/hades2"
raw = json.loads((module / "module.json").read_bytes())
assert raw["buildRequirements"]["architectures"] == ["arm64"]
assert raw["buildRequirements"]["minimumMacOS"] == "26.0"
assert raw["buildRequirements"]["swiftWorker"] and raw["buildRequirements"]["processTimeWarp"]
assert "lldbPython" not in raw["buildRequirements"]
runtime = GameModuleManifest.load(module / "module.json")
for destination, source in (
    ("backend/runtime/hades.lua", "runtime/hades.lua"),
    ("backend/symbols.json", "runtime/symbols.json"),
    ("data/SAVE_FORMAT_NOTICE.md", "data/SAVE_FORMAT_NOTICE.md"),
):
    assert runtime.module_resource_path(destination).read_bytes() == (module / source).read_bytes()
assert runtime.module_resource_path("ui_terminology.json").is_file()
assert all(not resource.destination.endswith(".py") for resource in runtime.app_resources)
assert not any(resource.destination == "backend/SAVE_FORMAT_NOTICE.md" for resource in runtime.app_resources)

# The generic profile/diagnostic and Save views now consume this declaration;
# their actual management journeys are covered by Hades2PackParity.
workbench = json.loads((module / "workbench.json").read_bytes())
management = workbench["management"]
assert {"profiles", "diagnostics", "saveEditor"} <= management.keys()
assert management["diagnostics"]["passive"] == {"command": "diagnostics_passive"}
assert {item["action"]["command"] for item in management["maintenance"]} == {"prepare", "restore"}
assert all(route in declared for route in ("list_profiles", "save_profile", "load_profile", "delete_profile", "manage_newer_profile"))
rows = [row for section in workbench["sections"] for group in section["groups"] for row in group.get("rows", [])]
rarity = next(row for row in rows if row["id"] == "boonRarityEnabled")
assert rarity["action"]["command"] == "set_desired"
assert {row["id"] for row in rarity["options"]} == {"boonForceLegendary", "boonForceDuo", "boonMinimumRarity"}
assert all(row["action"]["command"] == "set_boon_rarity_desired" and "multiplier" not in row["action"].get("params", {})
           and row["action"]["valueParam"] != "multiplier" for row in rarity["options"])
print("hades2_module_contracts_ok")
