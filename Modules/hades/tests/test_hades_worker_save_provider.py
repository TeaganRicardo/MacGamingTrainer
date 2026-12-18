"""Compare the Hades Swift provider and SGB1 codec with Python in a single fixture."""

import json
import shutil
import sys
import tempfile
from pathlib import Path

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from core import lz4_block
from save_conformance import check_bytes
from core.save_resolution import ResolvedSaveFile, SaveProviderContext
from games.hades.save_provider import HadesSaveProvider, editor_files
from games.hades.save_document import HadesSaveDocument, SaveFormatError, encode_lua
from hades_save import container, lua
from hades_save_provider_contract import APPENDED, CREATED, EXTRA_ROOTS, MARKERS, NAMES, PHYSICAL, PHYSICAL_SAVE, cases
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
    expected = []
    provider = HadesSaveProvider(SaveProviderContext(ROOT / "Modules/hades"))
    for index, marker in enumerate(MARKERS):
        case = slots / f"{index:02}"
        case.mkdir(parents=True)
        if marker is not None:
            (case / "activeProfile").write_bytes(marker)
        files = tuple(ResolvedSaveFile("main", name, case / name) for name in NAMES)
        snapshot = provider.describe_snapshot(files, CREATED)
        # The shipped worker uses English for the unlocalized manifest fields.
        if "localizedPresentation" in snapshot:
            english = snapshot["localizedPresentation"]["en"]
            snapshot.update(defaultName=english["name"], nameDetails=english["details"])
        expected.append({"editor": editor_files(files), "snapshot": snapshot,
                         "members": [name for _, name in provider.resolve({"main": case}, files)]})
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
        shutil.copy2(Path(__file__).parent / "fixtures" / name, independent)
    (root / "results.json").write_bytes(result.stdout)
    launch_fixture([sys.executable, "-I", "-S", str(independent / "hades_save_provider_contract.py"), root],
                   cwd=independent, journey="hades.save_provider", budgets=JOURNEY_BUDGETS, check=True)
    output = json.loads(result.stdout)
    assert output["cases"] == expected
    print(f"Hades Swift Save: {len(MARKERS)} active-profile cases match")
    for data, path, status in zip(inputs, paths, output["statuses"], strict=True):
        try:
            document = HadesSaveDocument.from_bytes(data)
        except SaveFormatError as error:
            assert data != PHYSICAL_SAVE, error
            assert status == f"{error.code} {error.presentation}", (path.name, status, error)
            continue
        assert status == "ok", (path.name, status)
        document.header.completed_runs += 1
        assert path.with_suffix(".header").read_bytes() == document.to_bytes()
        document.lua_values.append(APPENDED.decode("utf-8", "surrogateescape"))
        edited = path.with_suffix(".edited").read_bytes()
        if data == PHYSICAL_SAVE:
            offset = len(container(b"", compressed=b""))
            roots = (PHYSICAL, *EXTRA_ROOTS, APPENDED)
            expected_lua = bytes([len(roots)]) + b"".join(lua(root) for root in roots)
            check_bytes("preserved roots and append", lz4_block.decompress(edited[offset:], 4096), expected_lua)
        actual = HadesSaveDocument.from_bytes(edited)
        assert actual.header == document.header
        assert encode_lua(actual.lua_values) == encode_lua(document.lua_values)
    print(f"Hades Swift SGB1: {len(inputs)} full roundtrip and rejection cases match")
