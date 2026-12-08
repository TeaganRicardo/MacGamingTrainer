"""Modules own their source in Modules/<id>/, and Core discovers them generically."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools")]

from core.module_manifest import GameModuleManifest  # noqa: E402
from core.registry import discover_manifests  # noqa: E402
from module_inventory import discover_module_ids, find_module_manifest  # noqa: E402
from product_support import load_selection  # noqa: E402

discovered_ids = discover_module_ids()
assert discovered_ids, "expected at least one module under Modules/"
assert set(load_selection("all").ids) <= set(discovered_ids)
for game_id in discovered_ids:
    assert find_module_manifest(game_id) == ROOT / "Modules" / game_id / "module.json"

with tempfile.TemporaryDirectory(prefix="mgt-module-layout-") as temp:
    checkout = Path(temp).resolve()
    (checkout / "app.json").write_text(json.dumps({"modules": ["sample_a"]}), encoding="utf-8")
    # A manifest left in the retired Backend/games/<id>/ layout is never a module.
    stale_manifest = checkout / "Backend/games/sample_b/module.json"
    stale_manifest.parent.mkdir(parents=True)
    stale_manifest.write_text(json.dumps({"id": "sample_b"}), encoding="utf-8")
    source_manifest = checkout / "Modules/sample_a/module.json"
    source_manifest.parent.mkdir(parents=True)
    source_manifest.write_bytes((ROOT / "ContractFixtures/reference_module/module.json").read_bytes().replace(
        b"reference_fixture", b"sample_a"
    ))

    assert set(discover_manifests(checkout / "Modules")) == {"sample_a"}
    assert discover_module_ids(checkout) == ("sample_a",)
    assert find_module_manifest("sample_b", checkout) == checkout / "Modules/sample_b/module.json"
    runtime = GameModuleManifest.load(source_manifest)
    assert runtime.id == "sample_a"
    source_manifest.unlink()
    assert not discover_manifests(checkout / "Modules")

print("core_module_layout_ok")
