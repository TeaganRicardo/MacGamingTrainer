"""Hades I is a single-folder source module while Hades II remains transitional."""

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

module_root = ROOT / "Modules/hades"
manifest_path = module_root / "module.json"

assert manifest_path.is_file()
assert (ROOT / "Backend/games/hades/__init__.py").is_file()
assert not (ROOT / "Backend/games/hades/module.json").exists()
assert not (ROOT / "Backend/games/hades/native").exists()
assert not (ROOT / "Sources/Hades").exists()
assert not (ROOT / "Tools/games/hades").exists()
assert not (ROOT / "docs/reference/hades").exists()

assert {"hades", "hades2"} <= set(discover_module_ids())
assert find_module_manifest("hades") == manifest_path
assert discover_manifests()["hades"].source_path == manifest_path
from games.hades import adapter as imported_hades_adapter
assert Path(imported_hades_adapter.__file__).resolve().parent == module_root / "backend"
assert find_module_manifest("hades2") == ROOT / "Backend/games/hades2/module.json"
assert (ROOT / "Sources/Hades2").is_dir()
assert (ROOT / "docs/reference/hades2").is_dir()

raw = __import__("json").loads(manifest_path.read_text(encoding="utf-8"))
assert raw["backend"]["sourceDirectory"] == "backend"
assert raw["frontend"]["sourceDirectory"] == "frontend"
assert raw["frontend"]["swiftModule"] == "Hades"
assert raw["buildRequirements"]["entitlements"] == "backend/trainer-entitlements.plist"
assert raw["supportedBuild"]["referenceDirectory"] == "evidence"

manifest = load_manifest("hades")
assert manifest.module_directory == "Modules/hades"
assert manifest.manifest_relative_path == "Modules/hades/module.json"
assert manifest.backend_source_directory == "Modules/hades/backend"
assert manifest.frontend.source_directory == "Modules/hades/frontend"
assert manifest.frontend.swift_module == "Hades"
assert manifest.requirements.entitlements == "Modules/hades/backend/trainer-entitlements.plist"
assert manifest.requirements.lua_scripts == ("runtime.lua",)
assert (ROOT / manifest.backend_source_directory / "runtime.lua").is_file()
assert (module_root / "native/CommandMailbox.c").is_file()
assert (module_root / "native/SupportedBuildIdentity.h").is_file()
assert (module_root / "evidence/save_editor.md").is_file()

runtime = GameModuleManifest.load(manifest_path)
for resource in runtime.app_resources:
    resolved = runtime.module_resource_path(resource.destination)
    assert resolved == (module_root / resource.source).resolve()
    assert resolved.is_file()

for selection in ("hades", "all"):
    selected = load_selection(selection)
    assert "hades" in selected.ids
assert "hades2" in load_selection("all").ids

print("hades_single_folder_layout_ok")
