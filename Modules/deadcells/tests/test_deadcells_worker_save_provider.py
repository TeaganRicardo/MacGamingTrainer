"""Compare Swift and Python Core Save selections on a synthetic multi-account installation."""

import json
import os
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from core.module_manifest import GameModuleManifest
from core.save_resolution import SaveProviderContext, resolve_save_files
from games.deadcells.save_provider import DeadCellsSaveProvider
from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

HARNESS = r'''
import Foundation
let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
struct Manifest: Decodable { let id: String; let saveManagement: SaveManagement }
let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: home.appendingPathComponent("module.json")))
let service = try CoreSaveService(gameID: manifest.id, spec: manifest.saveManagement, dataDirectory: home,
                                  home: home, provider: DeadCellsSaveProvider(), running: { false })
let members = try service.resolve().map { $0.key.identity }
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: members))
'''

with tempfile.TemporaryDirectory(prefix="mgt-deadcells-member-") as temporary:
    home = Path(temporary)
    manifest = GameModuleManifest.load(ROOT / "Modules/deadcells/module.json", layout="source")
    (home / "module.json").write_bytes(manifest.source_path.read_bytes())
    provider = DeadCellsSaveProvider(SaveProviderContext(manifest.source_path.parent))
    app = manifest.steam_app_id
    filenames = ["user_0.dat", "user_012.dat", "user_0.dat.bak", "user_.dat", "user_３.dat", "user_bak.dat",
                 "dc_options.json", "customGameData_3.json", "customGameData_0_customPreset_09.json",
                 "customGameData_8_extra.json", "customGameData_0_customPreset_.json"]
    with patch.dict(os.environ, {"HOME": temporary}):
        for root in manifest.save_management.roots:
            paths = [""] if root.id == "local" else [f"{key}/{app}/remote" for key in ("12", "003", "shared", "１")]
            for relative in paths:
                folder = Path(root.path).expanduser() / relative
                folder.mkdir(parents=True)
                for name in filenames:
                    (folder / name).write_bytes(b"fixture")
        expected = resolve_save_files(manifest.save_management, lambda _: provider)
    harness, binary = home / "main.swift", home / "provider"
    harness.write_text(HARNESS)
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        ROOT / "Sources/Backend/Save/SaveFiles.swift",
        ROOT / "Modules/deadcells/worker/DeadCellsSaveProvider.swift", harness,
    ])
    result = launch_fixture([binary, home], journey="deadcells_worker_save_provider",
                            provisional=True, capture_output=True, check=True)
    assert len(expected) == 15
    assert json.loads(result.stdout) == [{"rootId": f.root_id, "relativePath": f.relative_path} for f in expected]
    print(f"Dead Cells Swift Save: {len(expected)} local and Steam members match")
