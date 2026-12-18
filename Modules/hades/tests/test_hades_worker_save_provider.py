"""Verify the Hades Swift Save provider against independent marker and slot expectations."""

import sys
import tempfile
from pathlib import Path

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(TESTS), str(TESTS / "fixtures")]
from hades_save_provider_contract import CREATED, MARKERS, NAMES
from macos_fixture_policy import launch_fixture
from hades_journey_budgets import JOURNEY_BUDGETS
from hades_worker_save_codec import verify_oracle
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

with tempfile.TemporaryDirectory(prefix="mgt-hades-slots-") as folder:
    root = Path(folder)
    slots = root / "cases"
    harness, binary = root / "main.swift", root / "provider"
    harness.write_text(HARNESS)
    linux = sys.platform == "linux"
    compile_swift_test(modules=[], flags=("-I", ROOT / "Native/LinuxWorker") if linux else (), output=binary, harness_sources=[
        ROOT / "Sources/Backend/Save/SaveFiles.swift",
        *([ROOT / "Sources/Backend/State/LinuxSHA256.swift"] if linux else []),
        ROOT / "Modules/hades/worker/HadesSaveProvider.swift", harness,
    ])
    for index, marker in enumerate(MARKERS):
        case = slots / f"{index:02}"
        case.mkdir(parents=True)
        if marker is not None:
            (case / "activeProfile").write_bytes(marker)
    result = launch_fixture([binary, slots, CREATED, *NAMES], journey="hades.save_provider",
                            budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
    verify_oracle("provider", root, result.stdout)
