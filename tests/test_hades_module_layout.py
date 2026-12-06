"""The two Hades modules own their source and feed the existing runtime layout."""

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools")]

from core.module_manifest import GameModuleManifest
from core.registry import create_adapter, discover_manifests
from games.hades import adapter as hades_adapter
from games.hades2 import adapter as hades2_adapter
from module_inventory import discover_module_ids, find_module_manifest
from module_support import load_manifest
from product_support import load_selection
from supported_build import supported_reference_directory

discovered = discover_manifests()
assert discover_module_ids() == ("hades", "hades2")
for game_id, swift_module, adapter, lua in (
    ("hades", "Hades", hades_adapter, "runtime.lua"),
    ("hades2", "Hades2", hades2_adapter, "runtime/hades.lua"),
):
    module = ROOT / "Modules" / game_id
    manifest_path = module / "module.json"
    bridge = ROOT / "Backend/games" / game_id
    # A reused checkout may still contain an untracked __pycache__ directory.
    assert not (bridge / "__init__.py").exists(), "The checkout must not need a per-game import bridge"
    assert not (bridge / "module.json").exists()
    assert not (bridge / "native").exists()
    assert not (ROOT / "Sources" / swift_module).exists()
    assert not (ROOT / "Tools/games" / game_id).exists()
    assert not (ROOT / "docs/reference" / game_id).exists()

    assert find_module_manifest(game_id) == manifest_path
    assert discovered[game_id].source_path == manifest_path
    assert Path(adapter.__file__).resolve().parent == module / "backend"
    assert adapter.__package__ == f"games.{game_id}"
    with tempfile.TemporaryDirectory(prefix=f"mgt-{game_id}-adapter-") as home:
        instance = create_adapter(game_id, home=Path(home))
        try:
            assert instance.metadata()["id"] == game_id
            assert instance.context.module_dir == module
            assert type(instance).__module__ == adapter.__name__
        finally:
            instance.close()

    build = load_manifest(game_id)
    assert ROOT / build.backend_source_directory == module / "backend"
    assert ROOT / build.frontend.source_directory == module / "frontend"
    assert build.frontend.swift_module == swift_module
    assert ROOT / build.requirements.entitlements == module / "backend/trainer-entitlements.plist"
    assert build.requirements.lua_scripts == (lua,)
    assert (module / "backend" / lua).is_file()
    assert (module / "native/SupportedBuildIdentity.h").is_file()
    assert (module / "native/CommandMailbox.c").is_file()
    assert supported_reference_directory(game_id).is_relative_to(module / "evidence")

    runtime = GameModuleManifest.load(manifest_path)
    for resource in runtime.app_resources:
        resolved = runtime.module_resource_path(resource.destination)
        assert resolved.is_file(), (manifest_path, resource.destination, resolved)
        assert resolved.is_relative_to(module.resolve()), resolved
    assert load_selection(game_id).ids == (game_id,)

assert load_selection("all").ids == ("hades2", "hades")

with tempfile.TemporaryDirectory(prefix="mgt-module-layout-") as temp:
    checkout = Path(temp).resolve()
    (checkout / "app.json").touch()
    games = checkout / "Backend/games"
    old_manifest = games / "hades2/module.json"
    old_manifest.parent.mkdir(parents=True)
    old_manifest.write_text(json.dumps({"id": "hades2"}))
    source_manifest = checkout / "Modules/hades/module.json"
    source_manifest.parent.mkdir(parents=True)
    source_manifest.write_bytes((ROOT / "Modules/hades/module.json").read_bytes())

    assert set(discover_manifests(games)) == {"hades"}
    assert discover_module_ids(checkout) == ("hades",)
    assert find_module_manifest("hades2", checkout) == checkout / "Modules/hades2/module.json"
    source_manifest.unlink()
    assert not discover_manifests(games)

    resources = checkout / "Trainer.app/Contents/Resources"
    bundle_games = resources / "Backend/games"
    packaged_manifest = bundle_games / "hades/module.json"
    packaged_manifest.parent.mkdir(parents=True)
    packaged_manifest.write_bytes((ROOT / "Modules/hades/module.json").read_bytes())
    ordinary_resource = resources / "Modules/hades/module.json"
    ordinary_resource.parent.mkdir(parents=True)
    ordinary_resource.write_text("{}")
    assert discover_manifests(bundle_games)["hades"].source_path == packaged_manifest

print("single_folder_game_module_layout_ok")
