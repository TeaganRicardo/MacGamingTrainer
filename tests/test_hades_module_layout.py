"""Hades I and Hades II source modules each own one module directory."""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "Tools"))

from core.module_manifest import GameModuleManifest
from core.registry import discover_manifests
from module_inventory import discover_module_ids, find_module_manifest
from module_support import load_manifest
from product_support import load_selection

hades_root = ROOT / "Modules/hades"
hades2_root = ROOT / "Modules/hades2"
hades_manifest_path = hades_root / "module.json"
hades2_manifest_path = hades2_root / "module.json"

assert hades_manifest_path.is_file()
assert hades2_manifest_path.is_file()
assert (ROOT / "Backend/games/hades/__init__.py").is_file()
assert (ROOT / "Backend/games/hades2/__init__.py").is_file()
for game_id, old_root in (
    ("hades", ROOT / "Backend/games/hades"),
    ("hades2", ROOT / "Backend/games/hades2"),
):
    assert not (old_root / "module.json").exists()
    assert not (old_root / "native").exists()
assert not (ROOT / "Sources/Hades").exists()
assert not (ROOT / "Sources/Hades2").exists()
assert not (ROOT / "Tools/games/hades").exists()
assert not (ROOT / "Tools/games/hades2").exists()
assert not (ROOT / "docs/reference/hades").exists()
assert not (ROOT / "docs/reference/hades2").exists()

assert {"hades", "hades2"} <= set(discover_module_ids())
assert find_module_manifest("hades") == hades_manifest_path
assert find_module_manifest("hades2") == hades2_manifest_path
discovered = discover_manifests()
assert discovered["hades"].source_path == hades_manifest_path
assert discovered["hades2"].source_path == hades2_manifest_path

from games.hades import adapter as imported_hades_adapter
from games.hades2 import adapter as imported_hades2_adapter
assert Path(imported_hades_adapter.__file__).resolve().parent == hades_root / "backend"
assert Path(imported_hades2_adapter.__file__).resolve().parent == hades2_root / "backend"

hades_raw = __import__("json").loads(hades_manifest_path.read_text(encoding="utf-8"))
hades2_raw = __import__("json").loads(hades2_manifest_path.read_text(encoding="utf-8"))
assert hades_raw["backend"]["sourceDirectory"] == "backend"
assert hades_raw["frontend"]["sourceDirectory"] == "frontend"
assert hades_raw["frontend"]["swiftModule"] == "Hades"
assert hades_raw["buildRequirements"]["entitlements"] == "backend/trainer-entitlements.plist"
assert hades_raw["supportedBuild"]["referenceDirectory"] == "evidence"
assert hades2_raw["backend"]["sourceDirectory"] == "backend"
assert hades2_raw["frontend"]["sourceDirectory"] == "frontend"
assert hades2_raw["frontend"]["swiftModule"] == "Hades2"
assert hades2_raw["buildRequirements"]["entitlements"] == "backend/trainer-entitlements.plist"
assert hades2_raw["supportedBuild"]["referenceDirectory"] == "evidence/1.143476-25481925"

hades = load_manifest("hades")
hades2 = load_manifest("hades2")
assert hades.module_directory == "Modules/hades"
assert hades.manifest_relative_path == "Modules/hades/module.json"
assert hades.backend_source_directory == "Modules/hades/backend"
assert hades.frontend.source_directory == "Modules/hades/frontend"
assert hades.frontend.swift_module == "Hades"
assert hades.requirements.entitlements == "Modules/hades/backend/trainer-entitlements.plist"
assert hades.requirements.lua_scripts == ("runtime.lua",)
assert (hades_root / "backend/runtime.lua").is_file()
assert (hades_root / "native/CommandMailbox.c").is_file()
assert (hades_root / "native/SupportedBuildIdentity.h").is_file()
assert (hades_root / "evidence/save_editor.md").is_file()

assert hades2.module_directory == "Modules/hades2"
assert hades2.manifest_relative_path == "Modules/hades2/module.json"
assert hades2.backend_source_directory == "Modules/hades2/backend"
assert hades2.frontend.source_directory == "Modules/hades2/frontend"
assert hades2.frontend.swift_module == "Hades2"
assert hades2.requirements.entitlements == "Modules/hades2/backend/trainer-entitlements.plist"
assert hades2.requirements.lua_scripts == ("runtime/hades.lua",)
assert (hades2_root / "backend/runtime/hades.lua").is_file()
assert (hades2_root / "backend/symbols.json").is_file()
assert (hades2_root / "native/CommandMailbox.c").is_file()
assert (hades2_root / "native/EffectBlockQuery.c").is_file()
assert (hades2_root / "native/SupportedBuildIdentity.h").is_file()
assert (hades2_root / "evidence/1.143476-25481925/ui_terminology.json").is_file()
assert (hades2_root / "evidence/1.143476-25481925/installed_source_hashes.json").is_file()

for module_root, manifest_path in (
    (hades_root, hades_manifest_path),
    (hades2_root, hades2_manifest_path),
):
    runtime = GameModuleManifest.load(manifest_path)
    for resource in runtime.app_resources:
        resolved = runtime.module_resource_path(resource.destination)
        assert resolved.is_file(), (manifest_path, resource.destination, resolved)
        assert resolved.is_relative_to(module_root.resolve()), resolved

for selection in ("hades", "hades2", "all"):
    selected = load_selection(selection)
    assert "hades" in selected.ids
    assert "hades2" in selected.ids

print("single_folder_game_module_layout_ok")
