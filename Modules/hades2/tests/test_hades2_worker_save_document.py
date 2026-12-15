"""Decode Python-authored Hades II SGB1 in Swift, then compare physical Lua bytes in Python."""

from pathlib import Path
import struct
import sys
import tempfile
import zlib

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from games.hades2.save_document import (
    Hades2SaveDocument, Hades2SaveHeader, HadesSaveError, LuaTable, _MAX_DECOMPRESSED_BYTES,
    _compress_lz4_block, _encode_container, _encode_luabins,
)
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


def malformed():
    raw = synthetic(18).to_bytes()
    yield raw[:-1]
    for body in (bytes([19]) + raw[9:], raw[8:] + b"extra", raw[8:-1]):
        yield b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body
    for block in (b"", b"\x00\x00\x00", b"\xff", b"\xf0\x00"):
        yield _encode_container(header(18), block)
    empty = b"T" + bytes(8)
    one = b"T" + struct.pack("<ii", 0, 1)
    for bad in [b"", b"\x00", b"\x011", b"\x01" + empty + b"-", b"\x01T" + struct.pack("<ii", -1, 1),
                b"\x01" + one + b"--", b"\x01" + one + empty + b"-",
                b"\x01" + one + b"N" + struct.pack("<d", float("nan")) + b"1",
                b"\x01" + one + b"1S" + struct.pack("<i", -1), b"\x01" + one + b"0X",
                b"\x01" + one + b"1N\x00", b"\x01" + (one + b"1") * 129 + empty]:
        yield _encode_container(header(18), _compress_lz4_block(bad))
    yield bounded_document(_MAX_DECOMPRESSED_BYTES + 1)


def bounded_document(size):
    # One literal-only raw block: table + binary string right at the decode boundary.
    chunks, last = divmod(size - 15, 255)
    lua = b"\x02T" + bytes(8) + b"S" + struct.pack("<i", size - 15) + bytes(size - 15)
    return _encode_container(header(18), b"\xf0" + b"\xff" * chunks + bytes([last]) + lua)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-h2-save-document-") as directory:
        base = Path(directory)
        cases = base / "cases"
        cases.mkdir()
        for version in (17, 18):
            (cases / f"physical-{version}").write_bytes(corpus.original(version))
            (cases / f"edit-{version}").write_bytes(synthetic(version).to_bytes())
        (cases / "max-length").write_bytes(bounded_document(_MAX_DECOMPRESSED_BYTES))
        (cases / "empty-root").write_bytes(Hades2SaveDocument(header(17), [LuaTable()]).to_bytes())
        (cases / "max-roots").write_bytes(Hades2SaveDocument(header(18), [LuaTable()] + [True] * 254).to_bytes())
        for index, raw in enumerate(malformed()):
            try:
                Hades2SaveDocument.from_bytes(raw)
            except HadesSaveError:
                (cases / f"reject-{index}").write_bytes(raw)
            else:
                raise AssertionError(index)
        main, binary = base / "main.swift", base / "codec"
        main.write_text(HARNESS)
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            ROOT / "Sources/Backend/Save/SaveFiles.swift", MODULE / "worker/Hades2SaveHeader.swift",
            MODULE / "worker/Hades2SaveDocument.swift", main,
        ])
        # #1525: replay raw vectors separately from the Python-authored cases.
        launch_fixture([sys.executable, "-I", "-S", corpus.__file__, binary],
                       journey="hades2.save_document_worker", provisional=True, check=True)
        launch_fixture([binary, cases], journey="hades2.save_document_worker", provisional=True, check=True)
        for version in (17, 18):
            corpus.check_edit(version, (cases / f"physical-{version}.edited").read_bytes())
            expected = synthetic(version)
            expected.lua_state["GameState"]["GameplayTime"] = 1.25
            expected.lua_state["GameState"]["TotalRequiredEnemyKills"] = 53
            actual = Hades2SaveDocument.load(cases / f"edit-{version}.edited")
            assert actual.header == expected.header
            assert _encode_luabins(actual.lua_values) == _encode_luabins(expected.lua_values)
            assert len(actual.to_bytes()) < 5000
        print(f"Hades II Swift SGB1: Python round trips and {index + 1} invalid cases passed")
