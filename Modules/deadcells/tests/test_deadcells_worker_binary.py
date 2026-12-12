"""Swift binary slot codec against generated Python fixtures. No real game data or Save service."""

import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
import zlib

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))
from games.deadcells.editor.binary.save_container import SaveContainer, SaveFormatError  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402
from test_deadcells_binary_editor import _save, slot  # noqa: E402

HARNESS = r'''
import Foundation
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let count = Int(CommandLine.arguments[2])!
var observations = [String]()
for i in 0..<count {
    let data = try Data(contentsOf: directory.appendingPathComponent("in-\(i)"))
    do {
        let decoded = try DeadCellsSaveContainer(data)
        let unchanged = try decoded.encoded(replacing: decoded.chunks)
        precondition(unchanged == data)
        let result = try decoded.encoded(replacing: [1: decoded.chunks[1]! + Data([0x0, 0xde, 0xad])])
        try result.write(to: directory.appendingPathComponent("out-\(i)"))
        observations.append("ok")
    } catch let error as DeadCellsSaveError {
        observations.append(error.description)
    }
}
FileHandle.standardOutput.write(try JSONEncoder().encode(observations))
'''


def signed(flags, compressed):
    raw = _save({1: b""})[:5] + bytes(20) + _save({1: b""})[25:55] + struct.pack("<I", flags) + compressed
    return raw[:5] + hashlib.sha1(raw).digest() + raw[25:]


header = struct.pack("<I", 3)
data = zlib.compress(header + b"abc")
inputs = [
    slot(), slot(opaque_game=True), slot(checkpoint=False), slot(active_scene=True),
    _save({1: bytes(range(256)) * 513, 2: b"opaque", 4: b"", 8: b"more", 128: b"future", 256: b"tail"}),
    b"", slot()[:-1], signed(0, data), signed(0x201, data), signed(1, data[:-1]), signed(1, data + data),
    signed(1, b"xyz"), signed(1, zlib.compress(b"")), signed(1, zlib.compress(header)),
    signed(1, zlib.compress(header + b"abcd")), signed(1, zlib.compress(struct.pack("<I", 2**32 - 1))),
]
with tempfile.TemporaryDirectory(prefix="mgt-slot-codec-") as temporary:
    directory = Path(temporary)
    for i, payload in enumerate(inputs):
        (directory / f"in-{i}").write_bytes(payload)
    harness, binary = directory / "main.swift", directory / "codec"
    harness.write_text(HARNESS)
    compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
        ROOT / "Modules/deadcells/worker/Save/DeadCellsSaveContainer.swift", harness,
    ])
    response = launch_fixture([binary, directory, str(len(inputs))], journey="deadcells_swift_slot",
                              provisional=True, capture_output=True, check=True)
    observed = json.loads(response.stdout)
    assert len(observed) == len(inputs)
    for i, payload in enumerate(inputs):
        try:
            original = SaveContainer.decode(payload)
        except SaveFormatError as error:
            assert observed[i] == str(error), (i, observed[i], error)
            continue
        assert observed[i] == "ok", (i, observed[i])
        output = (directory / f"out-{i}").read_bytes()
        assert output[:5] == payload[:5] and output[25:59] == payload[25:59]
        expected = {**original.chunks, 1: original.chunks[1] + b"\0\xde\xad"}
        assert SaveContainer.decode(output).chunks == expected
    print(f"Dead Cells: {len(inputs)} Swift vs Python PC save container comparisons")
