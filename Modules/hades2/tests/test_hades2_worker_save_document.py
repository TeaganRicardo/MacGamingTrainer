"""Replay independent and Python-authored Hades II SGB1 saves through the Swift codec."""

from pathlib import Path
import shutil
import struct
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from core import lz4_block
from games.hades2.save_document import Hades2SaveDocument, Hades2SaveHeader, HadesSaveError, LuaTable, _encode_luabins
import hades2_raw_corpus as corpus
from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

HARNESS = r"""
import Foundation

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
for name in names.sorted() {
    let file = dir.appendingPathComponent(name)
    let raw = try Data(contentsOf: file)
    do {
        var doc = try Hades2SaveDocument(raw)
        precondition(!name.hasPrefix("reject-"), name)
        let original = try doc.encoded()
        precondition(raw == original, name)
        if name.hasPrefix("physical-") {
            let range = doc.header.scalarRanges["timestamp"]!
            let stamped = try doc.encoded(headerEdits: [range: Data(repeating: 0xff, count: 8)])
            precondition(raw[8..<12] == stamped[8..<12] && raw[20...] == stamped[20...])
            let reopened = try Hades2SaveDocument(stamped)
            precondition(reopened.header.timestamp == UInt64.max)
            for key in ["Echo", 1] as [Any] {
                do {
                    try doc.setScalar(.boolean(false), path: [key], createParent: false)
                    fatalError("Accepted ambiguous key")
                } catch Hades2SaveDocument.Lookup.ambiguous {}
            }
            let afterRefusals = try doc.encoded()
            precondition(afterRefusals == raw)
            try doc.setNumber(1.25, path: ["GameState", "GameplayTime"])
            try doc.encoded().write(to: file.appendingPathExtension("edited"))
        } else if name.hasPrefix("edit-") {
            try doc.setNumber(1.25, path: ["GameState", "GameplayTime"])
            try doc.setNumber(53, path: ["GameState", "TotalRequiredEnemyKills"])
            try doc.encoded().write(to: file.appendingPathExtension("edited"))
        }
    } catch {
        if !name.hasPrefix("reject-") { throw error }
    }
}
"""


def header(version):
    return Hades2SaveHeader(version, 0xffff, 2**64 - 1, "Home", 7, 6, 5, 4,
                            0xffffffff if version == 18 else None, 255, 1, ("GameState", "🌙"), "Hub_Main", "End")


def table(entries, array=0):
    return LuaTable(array, len(entries) - array, entries)


def synthetic(version):
    state = table([("Unknown", "🦄" * 14000), ("GameplayTime", 7.25), ("Future", "\udcff\x00")])
    root = table([("GameState", state), ("Echo", 7.25), ("Echo", 7.25), (1, True), (True, False)], 1)
    nan = struct.unpack("<d", bytes.fromhex("121234560000f87f"))[0]
    return Hades2SaveDocument(header(version), [root, None, -0.0, nan, "\udc80", table([(False, "abc")])])


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-h2-save-document-") as directory:
        base = Path(directory)
        cases = base / "cases"
        cases.mkdir()
        for version in (17, 18):
            (cases / f"edit-{version}").write_bytes(synthetic(version).to_bytes())
        main, binary = base / "main.swift", base / "codec"
        main.write_text(HARNESS)
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            ROOT / "Sources/Backend/Save/SaveFiles.swift", MODULE / "worker/Hades2SaveHeader.swift",
            MODULE / "worker/Hades2SaveDocument.swift", main,
        ])
        # A copied stdlib driver generates and exercises this corpus without
        # importing either save implementation. Keep Python's comparison afterward.
        raw = base / "raw"
        driver = shutil.copy2(corpus.__file__, base / "raw_corpus.py")
        launch_fixture([sys.executable, "-I", "-S", driver, binary, raw],
                       journey="hades2.save_document_worker", provisional=True, check=True)
        accepted = refusals = 0
        for case in sorted(raw.iterdir()):
            if case.suffix == ".edited":
                continue
            if case.name.startswith("reject-"):
                try:
                    Hades2SaveDocument.load(case)
                except HadesSaveError:
                    refusals += 1
                else:
                    raise AssertionError(f"Python accepted {case.name}")
            else:
                assert Hades2SaveDocument.load(case).to_bytes() == case.read_bytes(), case.name
                accepted += 1
        for version in (17, 18):
            edited = (raw / f"physical-{version}.edited").read_bytes()
            corpus.check_edit(version, edited, decompress=lz4_block.decompress)
        launch_fixture([binary, cases], journey="hades2.save_document_worker", provisional=True, check=True)
        for version in (17, 18):
            expected = synthetic(version)
            expected.lua_state["GameState"]["GameplayTime"] = 1.25
            expected.lua_state["GameState"]["TotalRequiredEnemyKills"] = 53
            actual = Hades2SaveDocument.load(cases / f"edit-{version}.edited")
            assert actual.header == expected.header
            assert _encode_luabins(actual.lua_values) == _encode_luabins(expected.lua_values)
            assert len(actual.to_bytes()) < 5000
        print(f"Hades II Swift SGB1: {accepted} shared valid, {refusals} shared refusals, and Python-authored edits")
