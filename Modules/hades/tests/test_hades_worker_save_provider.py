"""The Swift Hades provider must select the same documents and bilingual names as Python."""

import json
import struct
import sys
import tempfile
from pathlib import Path

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from core.save_resolution import ResolvedSaveFile, SaveProviderContext
from games.hades.save_provider import HadesSaveProvider, editor_files
from macos_fixture_policy import launch_fixture
from hades_journey_budgets import JOURNEY_BUDGETS
from swift_test_compiler import compile_swift_test

HARNESS = r'''
import Foundation
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let names = CommandLine.arguments.dropFirst(3)
let cases = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
var results = [[String: Any]]()
for path in cases {
    let home = root.appendingPathComponent(path)
    let files = names.map {
        SaveFile(key: SaveKey(rootID: "main", relativePath: $0), url: home.appendingPathComponent($0))
    }
    let provider: any SaveProvider = HadesSaveProvider()
    let snapshot = try provider.describeSnapshot(files: files, createdAt: CommandLine.arguments[2])
    results.append(["snapshot": snapshot as Any, "editor": HadesSaveProvider.editorFiles(files),
                    "members": try provider.resolve(roots: ["main": home], declared: files).map(\.relativePath)])
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: results))
'''

names = ["Profile1.sav", "Profile23_Temp.sav", "Profile1.v.sav", "Profile1.v2.sav", "Profile4__.sav",
         "Profile1.sjson", "Profile1.ctrls", "Profile1_.sav", "Profile2.old.bak.sav", "Profile６.sav", "activeProfile"]
created = "2026-12-13T03:45:12Z"
values = [b"Profile23", b"Profile007", b"Profile", b"Profile2.v", b"Xprofile1", b"Profile\x00", b"Profile" + b"4" * 58]
markers = [b"SGB1" + struct.pack("<I", len(v)) + v + b"trailer" for v in values]
markers += [b"", b"SGB1\x09\0\0\0Profile", b"bad!", None]

with tempfile.TemporaryDirectory(prefix="mgt-hades-slots-") as folder:
    root = Path(folder)
    cases = root / "cases"
    harness, binary = root / "main.swift", root / "provider"
    harness.write_text(HARNESS)
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        ROOT / "Sources/Backend/Save/SaveFiles.swift",
        ROOT / "Modules/hades/worker/HadesSaveProvider.swift", harness,
    ])
    expected = []
    provider = HadesSaveProvider(SaveProviderContext(ROOT / "Modules/hades"))
    for index, marker in enumerate(markers):
        case = cases / f"{index:02}"
        case.mkdir(parents=True)
        if marker is not None:
            (case / "activeProfile").write_bytes(marker)
        files = tuple(ResolvedSaveFile("main", name, case / name) for name in names)
        expected.append({"editor": editor_files(files), "snapshot": provider.describe_snapshot(files, created),
                         "members": [name for _, name in provider.resolve({"main": case}, files)]})
    result = launch_fixture([binary, cases, created, *names], journey="hades.save_provider",
                            budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
    assert json.loads(result.stdout) == expected
    print(f"Hades Swift Save: {len(markers)} active-profile cases match")
