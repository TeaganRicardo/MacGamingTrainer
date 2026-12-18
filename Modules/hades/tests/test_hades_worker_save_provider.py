"""Verify the Hades Swift Save provider and SGB1 codec against an independent byte oracle."""

import shutil
import sys
import tempfile
from pathlib import Path

MGT_PLATFORM = "macos"
TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parents[2]
sys.path[:0] = [str(ROOT / "tests"), str(TESTS), str(TESTS / "fixtures")]
from hades_save_provider_contract import CREATED, MARKERS, NAMES, cases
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
let documents = root.deletingLastPathComponent().appendingPathComponent("documents")
var statuses = [String]()
for file in try FileManager.default.contentsOfDirectory(atPath: documents.path).sorted() {
    let path = documents.appendingPathComponent(file).path
    let input = try Data(contentsOf: URL(fileURLWithPath: path))
    do {
        var document = try HadesSaveDocument(decoding: input)
        let raw = try document.encoded()
        precondition(raw == input)
        document.header.completedRuns += 1
        try document.encoded().write(to: URL(fileURLWithPath: path + ".header"))
        document.values.append(.string(Data([0xff, 0x81, 0x00])))
        let edited = try document.encoded()
        let reread = try HadesSaveDocument(decoding: edited)
        let roundtrip = try reread.encoded()
        precondition(roundtrip == edited)
        try edited.write(to: URL(fileURLWithPath: path + ".edited"))
        statuses.append("ok")
    } catch let failure as SaveFailure {
        statuses.append(failure.code + " " + failure.presentation)
    }
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["cases": results, "statuses": statuses]))
'''

inputs = [data for data, _ in cases()]

with tempfile.TemporaryDirectory(prefix="mgt-hades-slots-") as folder:
    root = Path(folder)
    slots = root / "cases"
    harness, binary = root / "main.swift", root / "provider"
    harness.write_text(HARNESS)
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        ROOT / "Sources/Backend/Save/SaveFiles.swift",
        ROOT / "Modules/hades/worker/HadesSaveProvider.swift", ROOT / "Modules/hades/worker/HadesSaveDocument.swift", harness,
    ])
    for index, marker in enumerate(MARKERS):
        case = slots / f"{index:02}"
        case.mkdir(parents=True)
        if marker is not None:
            (case / "activeProfile").write_bytes(marker)
    documents = root / "documents"
    documents.mkdir()
    paths = [documents / f"{index:02}" for index in range(len(inputs))]
    for path, data in zip(paths, inputs):
        path.write_bytes(data)
    result = launch_fixture([binary, slots, CREATED, *NAMES], journey="hades.save_provider",
                            budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
    independent = root / "oracle"
    independent.mkdir()
    for name in ("hades_save.py", "hades_save_provider_contract.py"):
        shutil.copy2(TESTS / "fixtures" / name, independent)
    (root / "results.json").write_bytes(result.stdout)
    launch_fixture([sys.executable, "-I", "-S", str(independent / "hades_save_provider_contract.py"), root],
                   cwd=independent, journey="hades.save_provider", budgets=JOURNEY_BUDGETS, check=True)
