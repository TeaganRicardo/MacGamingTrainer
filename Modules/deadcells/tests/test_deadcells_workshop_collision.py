"""Check passive Swift Workshop goldens, collision and nonfinite refusals."""

from decimal import Decimal
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest import TestCase

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/deadcells"
BACKEND = ROOT / "Sources/Backend"
RUNTIME = ROOT / "Sources/Core/Runtime"
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]
from offline_contract import pak  # noqa: E402
from workshop_cases import check_workshop_goldens, check_workshop_inventory, check_workshop_percent  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402
from swift_fixture_layout import SwiftModule  # noqa: E402

HARNESS = r"""
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

// Fix only the staging suffix. File preparation, verification, exclusive
// publication and cleanup all run through the unmodified Swift implementation.
func mkdtemp(_ template: UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    precondition(CommandLine.arguments.last != "--nonfinite", "Nonfinite input reached the staging boundary")
    if ["--catalog", "--export", "--percent"].contains(CommandLine.arguments.last!) {
        #if canImport(Darwin)
        return Darwin.mkdtemp(template)
        #else
        return Glibc.mkdtemp(template)
        #endif
    }
    let pattern = String(cString: template)
    precondition(pattern.hasSuffix("XXXXXX"))
    let name = pattern.dropLast(6) + "Pinned"
    name.withCString { _ = strcpy(template, $0) }
    return mkdir(template, 0o700) == 0 ? template : nil
}

let args = CommandLine.arguments
let workshop = try DeadCellsWorkshop(rulesURL: URL(fileURLWithPath: args[1]))
if args.last == "--percent" {
    let params = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! [String: Any]
    let result = try workshop.catalog(params)
    let json = try JSONSerialization.data(withJSONObject: result.payload)
    let catalog = try JSONDecoder().decode(DeadCellsWorkshopCatalog.self, from: json)
    let draft = DeadCellsWorkshopDraft(toggles: params["toggles"] as? [String: Bool] ?? [:],
                                      numbers: params["draft"] as! [String: String])
    let report: [String: Any]
    if let changes = draft.changes(for: catalog) {
        let payload = changes.mapValues(\.payload)
        if let action = params["action"] as? String, action == "preview" || action == "export" {
            guard !payload.isEmpty else {
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["changes": payload]))
                exit(0)
            }
            // Exercise the actual product encoder and Worker token decoder:
            // JSONSerialization alone does not preserve real vs integer kinds.
            let request: [String: Any] = action == "preview"
                ? ["source": catalog.sourcePath, "preview": payload]
                : ["source": catalog.sourcePath, "changes": payload, "destination": params["destination"] as! String]
            let command = action == "preview" ? "workshop_catalog" : "export_workshop"
            let envelope = BackendRequest(id: "workshop-percent", command: command,
                                          params: try request.mapValues(BackendValue.init))
            let object = try TrainerJSON.request(with: envelope.encoded()) as! [String: Any]
            let wire = object["params"] as! [String: Any]
            do {
                let applied = try action == "preview" ? workshop.catalog(wire) : workshop.export(wire)
                report = applied.payload
            } catch let failure as WorkerFailure {
                report = ["failure": failure.fields]
            }
        } else if params["render"] as? Bool == true {
            let entries = catalog.rules.compactMap { rule -> (String, [String])? in
                guard case .percent(let percent) = rule.control,
                      case .number(let factor)? = changes[rule.id] else { return nil }
                return (rule.id, [percent.input.editable(factor), percent.input.display(factor)])
            }
            report = ["changes": payload, "formatted": Dictionary(uniqueKeysWithValues: entries)]
        } else {
            report = ["changes": payload]
        }
    } else {
        report = ["invalidDraft": true]
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report))
    exit(0)
}
// Only serialize the direct Workshop return value/error; the scheduled offline
// contract separately checks real request IDs and exactly-once dispatch.
if let operation = args.last, operation == "--catalog" || operation == "--export" {
    let file = URL(fileURLWithPath: args[2])
    let params = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    let report: [String: Any]
    do {
        let actual = try operation == "--catalog" ? workshop.catalog(params) : workshop.export(params)
        report = ["payload": actual.payload, "target": actual.target]
    } catch let failure as WorkerFailure {
        report = ["failure": failure.fields]
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report))
    exit(0)
}
let nonfinite = args.last == "--nonfinite"
let changes: [String: Any] = nonfinite ? ["weaponDamage": Double.nan] : ["health": 2]
let response: [String: Any]
do {
    let result = try workshop.export(["source": args[2], "destination": args[3], "changes": changes])
    precondition(!nonfinite, "Accepted a nonfinite Workshop multiplier")
    response = ["result": result.payload]
} catch let failure as WorkerFailure {
    let expected = nonfinite ? "Invalid value for Workshop rule weaponDamage."
        : String(describing: POSIXError(.EEXIST) as NSError)
    guard failure.diagnostic == expected else {
        fatalError("Expected \(expected), got \(String(describing: failure.diagnostic))")
    }
    response = ["error": failure.fields]
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: response))
"""


def main():
    rules = MODULE / "data/workshop/rules.json"
    inventory = json.loads(rules.read_text(encoding="utf-8"), parse_float=Decimal)
    check_workshop_inventory(inventory)
    with TestCase().assertRaisesRegex(AssertionError, r"deadcells Workshop uncoveredScale: operation/range coverage"):
        check_workshop_inventory([*inventory, {"name": "uncoveredScale", "operation": "scale", "minimum": 0, "maximum": 2}])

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
            ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
            *sorted((BACKEND / "Save").glob("*.swift")),
        ]
        flags = []
        if sys.platform == "linux":
            sources.append(BACKEND / "State/LinuxSHA256.swift")
            flags = ["-I", str(ROOT / "Native/LinuxWorker")]
        core = SwiftModule("TrainerCore", (ROOT / "Sources/Core/Input/TrainerPercentField.swift",))
        catalog = MODULE / "frontend/DeadCellsWorkshopCatalog.swift"
        build_offline_fixture("deadcells_workshop_collision", modules=[core], flags=flags, harness_sources=[harness, catalog, *sources], output=binary)

        document = b'{"sheets":[{"name":"hero","lines":[{"props":{"heroLife":%d}}]}]}'
        source = root / "source.pak"
        original = pak(document % 123, 0)
        source.write_bytes(original)

        def export(destination, fixture=source, *, nonfinite=False):
            command = [binary, rules, fixture, destination]
            if nonfinite:
                command.append("--nonfinite")
            completed = subprocess.run(command, capture_output=True, timeout=10)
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

        # NaN has no JSON representation. Pass it to the same exporter in
        # memory, with a valid authored weapon field and a writable destination.
        nonfinite_source = root / "weapon-source.pak"
        weapon = b'{"sheets":[{"name":"weapon","lines":[{"strikeChain":[{"power":[25,35]}]}]}]}'
        before = pak(weapon, 0)
        nonfinite_source.write_bytes(before)
        empty = root / "nonfinite"
        empty.mkdir()
        reply = export(empty, nonfinite_source, nonfinite=True)
        assert set(reply) == {"error"}, reply
        assert reply["error"]["code"] == "workshop_export_failed", reply
        assert reply["error"]["presentation"] == "deadcells.workshop.exportFailed", reply
        assert not list(empty.iterdir()), "A refused multiplier left an output or staging directory"
        assert nonfinite_source.read_bytes() == before

        def invoke(operation, params):
            input_file = root / "workshop-input.json"
            input_file.write_text(json.dumps(params), encoding="utf-8")
            completed = subprocess.run(
                [binary, rules, input_file, "--" + operation], capture_output=True, timeout=10
            )
            assert completed.returncode == 0, completed.stderr.decode(errors="replace")
            return json.loads(completed.stdout)

        check_workshop_goldens(root, rules, invoke)
        check_workshop_percent(root, invoke)


if __name__ == "__main__":
    main()
