"""Disposable Swift backend for the Core Generic Save Editor native journey."""

from __future__ import annotations

import json
from pathlib import Path
import shutil

from reference_module_project import MODULE_ID, ROOT, create_swift_project, tool


def prepare_generic_save_worker(base: Path) -> tuple[Path, Path]:
    checkout = base / "project"
    module = create_swift_project(checkout)
    fixture = ROOT / "tests/fixtures/reference_fixture/GenericSaveEditorWorker.swift"
    shutil.copy2(fixture, module / "worker/ReferenceWorker.swift")
    manifest = module / "module.json"
    raw = json.loads(manifest.read_bytes())
    saves = module / "saves"
    saves.mkdir()
    raw["saveManagement"]["roots"] = [{"id": "main", "path": str(saves), "include": ["Slot*.json"]}]
    manifest.write_text(json.dumps(raw), encoding="utf-8")
    (module / ".fixture-owned").touch()
    slot1 = {
        "formatVersion": 1,
        "player": {"heroName": "Astra", "hardcore": False, "difficulty": "normal"},
        "inventory": {"gold": 50, "speed": 1.25},
        "customStats": {"luckyCharm": True},
        "ephemeral": "remove-me",
        "opaqueNested": {"keep": [1, 2, {"tag": "preserved"}]},
    }
    slot2 = {
        "formatVersion": 1,
        "player": {"heroName": "OldHero", "hardcore": True, "difficulty": "hard"},
        "inventory": {"gold": 5, "speed": 1.0},
    }
    for name, document in (("Slot1.json", slot1), ("Slot2.json", slot2)):
        (saves / name).write_text(json.dumps(document, sort_keys=True), encoding="utf-8")
    worker = base / "generic-save-worker"
    tool(checkout, "build_swift_worker.py", MODULE_ID, "--development", "--output", worker)
    return worker, manifest
