"""Modules own their source in Modules/<id>/, and Core discovers them generically."""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools"), str(ROOT / "tests")]

from core.module_manifest import GameModuleManifest  # noqa: E402
from core.registry import discover_manifests  # noqa: E402
from module_inventory import ModuleInventoryError, discover_module_ids, find_module_manifest  # noqa: E402
from reference_module_project import MODULE_ID, create_project, tool  # noqa: E402

with tempfile.TemporaryDirectory(prefix="mgt-module-layout-") as temp:
    checkout = Path(temp).resolve()
    source_module = create_project(checkout)
    second_module = checkout / "Modules/sample_two"
    shutil.copytree(source_module, second_module)
    for path in sorted(second_module.rglob("*")):
        if path.is_file() and path.suffix in (".json", ".py", ".swift"):
            text = (
                path.read_text(encoding="utf-8")
                .replace("ReferenceFixture", "SampleTwo")
                .replace("reference_fixture", "sample_two")
                .replace("Reference Fixture", "Sample Two")
                .replace("reference-fixture", "sample-two")
                .replace("reference-target", "sample-two-target")
                .replace("referenceFixture", "sampleTwo")
            )
            if path == second_module / "module.json":
                manifest = json.loads(text)
                manifest.pop("commandContract", None)
                text = json.dumps(manifest)
            path.write_text(text, encoding="utf-8")
            if "reference_fixture" in path.name or "ReferenceFixture" in path.name:
                new_name = path.name.replace("reference_fixture", "sample_two").replace("ReferenceFixture", "SampleTwo")
                path.replace(path.with_name(new_name))

    app_payload = {
        "schemaVersion": 1,
        "app": {
            "bundleIdentifier": "com.gao.macgamingtrainer.fixture",
            "displayName": "Mac Gaming Trainer Fixture",
        },
        "architectures": ["arm64"],
        "minimumMacOS": "26.0",
        "modules": [MODULE_ID, "sample_two"],
    }
    (checkout / "app.json").write_text(json.dumps(app_payload), encoding="utf-8")

    # A manifest left in the retired Backend/games/<id>/ layout is never a module.
    stale_manifest = checkout / "Backend/games/stale_sample/module.json"
    stale_manifest.parent.mkdir(parents=True)
    stale_manifest.write_text(json.dumps({"id": "stale_sample"}), encoding="utf-8")

    assert {gid: manifest.source_path for gid, manifest in discover_manifests(checkout / "Modules").items()} == {
        MODULE_ID: source_module / "module.json",
        "sample_two": second_module / "module.json",
    }
    assert discover_module_ids(checkout) == (MODULE_ID, "sample_two")
    assert find_module_manifest("stale_sample", checkout) == checkout / "Modules/stale_sample/module.json"
    assert find_module_manifest(MODULE_ID, checkout) == source_module / "module.json"

    runtime = GameModuleManifest.load(source_module / "module.json")
    assert runtime.id == MODULE_ID

    all_selection = json.loads(tool(checkout, "product_support.py", "all").stdout)
    assert [row["id"] for row in all_selection["modules"]] == [MODULE_ID, "sample_two"]
    single_selection = json.loads(tool(checkout, "product_support.py", MODULE_ID).stdout)
    assert [row["id"] for row in single_selection["modules"]] == [MODULE_ID]

    (second_module / "module.json").unlink()
    assert list(discover_manifests(checkout / "Modules")) == [MODULE_ID]
    assert discover_module_ids(checkout) == (MODULE_ID,)

    (source_module / "module.json").unlink()
    assert stale_manifest.is_file()
    assert discover_manifests(checkout / "Modules") == {}
    try:
        discover_module_ids(checkout)
    except ModuleInventoryError:
        pass
    else:
        raise AssertionError("discover_module_ids fell back to retired Backend/games/")

print("core_module_layout_ok")
