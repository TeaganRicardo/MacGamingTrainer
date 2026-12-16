"""Verify the Swift Workshop exporter refuses an exact destination collision."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/deadcells"
BACKEND = ROOT / "Sources/Backend"
RUNTIME = ROOT / "Sources/Core/Runtime"
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]
from offline_contract import pak  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402

HARNESS = r"""
import Darwin
import Foundation

// Fix only the staging suffix. File preparation, verification, exclusive
// publication and cleanup all run through the unmodified Swift implementation.
func mkdtemp(_ template: UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let pattern = String(cString: template)
    precondition(pattern.hasSuffix("XXXXXX"))
    let name = pattern.dropLast(6) + "Pinned"
    name.withCString { _ = strcpy(template, $0) }
    return mkdir(template, 0o700) == 0 ? template : nil
}

let args = CommandLine.arguments
let workshop = try DeadCellsWorkshop(rulesURL: URL(fileURLWithPath: args[1]))
let response: [String: Any]
do {
    let result = try workshop.export(["source": args[2], "destination": args[3], "changes": ["health": 2]])
    response = ["result": result.payload]
} catch let failure as WorkerFailure {
    let expected = String(describing: POSIXError(.EEXIST) as NSError)
    guard failure.diagnostic == expected else {
        fatalError("Expected \(expected), got \(String(describing: failure.diagnostic))")
    }
    response = ["error": failure.fields]
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: response))
"""


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-workshop-collision-") as tmp:
        root = Path(tmp).resolve()
        harness = root / "main.swift"
        harness.write_text(HARNESS)
        binary = root / "workshop"
        worker = MODULE / "worker"
        workshop = worker / "Workshop"
        sources = [workshop / name for name in (
            "CastleDatabase.swift", "DeadCellsPak.swift", "DeadCellsWorkshop.swift", "WorkshopRule.swift",
        )]
        sources += [
            worker / "DeadCellsJSON.swift", RUNTIME / "BackendWire.swift", RUNTIME / "TrainerJSON.swift",
            BACKEND / "WorkerAdapter.swift", BACKEND / "State/BackendFiles.swift",
            *sorted((BACKEND / "Save").glob("*.swift")),
        ]
        compile_swift_test(modules=[], flags=(), harness_sources=[harness, *sources], output=binary)

        document = b'{"sheets":[{"name":"hero","lines":[{"props":{"heroLife":%d}}]}]}'
        source = root / "source.pak"
        original = pak(document % 123, 0)
        source.write_bytes(original)
        rules = MODULE / "data/workshop/rules.json"

        def export(destination):
            completed = subprocess.run([binary, rules, source, destination], capture_output=True, timeout=10)
            assert completed.returncode == 0, completed.stderr.decode(errors="replace")
            return json.loads(completed.stdout)

        success = root / "success"
        success.mkdir()
        name = "Dead Cells Trainer Pinned"
        published = success / name
        assert export(success) == {"result": {
            "folder": str(published), "sourcePath": str(source), "changed": {"health": 1},
        }}
        assert set(success.iterdir()) == {published}
        assert {file.name for file in published.iterdir()} == {"res.pak", "settings.json"}
        assert (published / "res.pak").read_bytes() == pak(document % 246 + b"\n", 0)

        destination = root / "collision"
        occupied = destination / name
        occupied.mkdir(parents=True)
        inode = occupied.stat().st_ino
        sibling = destination / "Dead Cells Trainer existing"
        sibling.mkdir()
        sentinel = sibling / "res.pak"
        sentinel.write_bytes(b"keep")

        reply = export(destination)
        assert set(reply) == {"error"}, reply
        assert reply["error"]["code"] == "workshop_export_failed", reply
        assert reply["error"]["presentation"] == "deadcells.workshop.exportFailed", reply
        # Check exact membership, including any leaked hidden staging directory.
        assert set(destination.iterdir()) == {occupied, sibling}
        assert occupied.stat().st_ino == inode and not list(occupied.iterdir())
        assert sentinel.read_bytes() == b"keep"
        assert source.read_bytes() == original


if __name__ == "__main__":
    main()
