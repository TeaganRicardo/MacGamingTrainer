"""Compare the Hades Swift provider and SGB1 codec with Python in a single fixture."""

import json
import struct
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
from games.hades.save_document import HadesSaveDocument, SaveFormatError, encode_lua, MAX_LUA_BYTES
from hades_save import Entries, RawNumber, build_save, container, lua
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

names = ["Profile1.sav", "Profile23_Temp.sav", "Profile1.v.sav", "Profile1.v2.sav", "Profile4__.sav",
         "Profile1.sjson", "Profile1.ctrls", "Profile1_.sav", "Profile2.old.bak.sav", "Profile６.sav", "activeProfile"]
created = "2026-12-13T03:45:12Z"
values = [b"Profile23", b"Profile007", b"Profile", b"Profile2.v", b"Xprofile1", b"Profile\x00", b"Profile" + b"4" * 58]
markers = [b"SGB1" + struct.pack("<I", len(v)) + v + b"trailer" for v in values]
markers += [b"", b"SGB1\x09\0\0\0Profile", b"bad!", None]

physical = Entries([
    ("duplicate", 1), ("duplicate", 2), (True, b"\xff\x00"), (1, "numeric"),
    (1.0, "alias"), (Entries([("opaque", b"\xfe")]), RawNumber("010000000000f07f")),
    ("negative zero", RawNumber("0000000000000080")), ("array", [1, None, 2]),
], array=1)
physical_save = build_save(state=physical, extra=(b"\x81\x00", False, None))
deep = None
for _ in range(250):
    deep = Entries([("deeper", deep)])
ordinary = build_save()
reference = HadesSaveDocument.from_bytes(ordinary)
reference.lua_state["Another"] = "a" * 5000
compressed = reference.to_bytes()
empty = b"\x01" + lua({})
# One literal + an overlapping offset-1 match, then five final literals.
length = MAX_LUA_BYTES - 1 - 4 - 15 - 5
oversized = b"\x1fa\x01\x00" + b"\xff" * (length // 255) + bytes([length % 255]) + b"\x50aaaaa"
inputs = [
    ordinary, compressed, container(empty), physical_save,
    container(b"\x01" + lua(deep)), container(b"\x01" + lua({"tooDeep": deep})),
    container(b"\x01" + lua(Entries([(None, 1)]))),
    container(b"\x01" + lua(Entries([(RawNumber("010000000000f07f"), 1)]))),
    container(b"\x01T" + struct.pack("<Ii", 0, -1)), container(b"\x01T" + struct.pack("<Ii", 0xffffffff, 0)),
    container(empty + b"-"), container(empty, version=17), container(empty, compressed=b"\x00\x00\x00"),
    container(empty, compressed=oversized), container(empty, location=b"x" * 16384), container(b"\x01N"),
    container(b"\x00"), container(b"\x01-"), b"", b"SGB1", ordinary[:-1], ordinary + b"\0",
]

with tempfile.TemporaryDirectory(prefix="mgt-hades-slots-") as folder:
    root = Path(folder)
    cases = root / "cases"
    harness, binary = root / "main.swift", root / "provider"
    harness.write_text(HARNESS)
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        ROOT / "Sources/Backend/Save/SaveFiles.swift",
        ROOT / "Modules/hades/worker/HadesSaveProvider.swift", ROOT / "Modules/hades/worker/HadesSaveDocument.swift", harness,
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
    documents = root / "documents"
    documents.mkdir()
    paths = [documents / f"{index:02}" for index in range(len(inputs))]
    for path, data in zip(paths, inputs):
        path.write_bytes(data)
    result = launch_fixture([binary, cases, created, *names], journey="hades.save_provider",
                            budgets=JOURNEY_BUDGETS, capture_output=True, check=True)
    output = json.loads(result.stdout)
    assert output["cases"] == expected
    print(f"Hades Swift Save: {len(markers)} active-profile cases match")
    for data, path, status in zip(inputs, paths, output["statuses"], strict=True):
        try:
            document = HadesSaveDocument.from_bytes(data)
        except SaveFormatError as error:
            assert data != physical_save, error
            assert status == f"{error.code} {error.presentation}", (path.name, status, error)
            continue
        assert status == "ok", (path.name, status)
        document.header.completed_runs += 1
        assert path.with_suffix(".header").read_bytes() == document.to_bytes()
        document.lua_values.append(b"\xff\x81\x00".decode("utf-8", "surrogateescape"))
        edited = path.with_suffix(".edited").read_bytes()
        if data == physical_save:
            offset = len(container(b"", compressed=b""))
            roots = (physical, b"\x81\x00", False, None, b"\xff\x81\x00")
            expected_lua = bytes([len(roots)]) + b"".join(lua(root) for root in roots)
            check_bytes("preserved roots and append", lz4_block.decompress(edited[offset:], 4096), expected_lua)
        actual = HadesSaveDocument.from_bytes(edited)
        assert actual.header == document.header
        assert encode_lua(actual.lua_values) == encode_lua(document.lua_values)
    print(f"Hades Swift SGB1: {len(inputs)} full roundtrip and rejection cases match")
