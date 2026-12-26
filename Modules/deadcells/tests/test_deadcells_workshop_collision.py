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


def main():
    rules = MODULE / "data/workshop/rules.json"
    inventory = json.loads(rules.read_text(encoding="utf-8"), parse_float=Decimal)
    check_workshop_inventory(inventory)
    with TestCase().assertRaisesRegex(AssertionError, r"deadcells Workshop uncoveredScale: operation/range coverage"):
        check_workshop_inventory([*inventory, {"name": "uncoveredScale", "operation": "scale", "minimum": 0, "maximum": 2}])

    with tempfile.TemporaryDirectory(prefix="mgt-workshop-collision-") as tmp:
        root = Path(tmp).resolve()
        harness = root / "main.swift"
        harness.write_text((Path(__file__).with_name("fixtures") / "WorkshopCollision/main.swift").read_text())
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
        core = SwiftModule("TrainerCore", (
            ROOT / "Sources/Core/Input/TrainerPercentField.swift",
            ROOT / "Sources/Core/Input/TrainerFileTransformCatalog.swift",
            ROOT / "Sources/Core/Input/TrainerJSONNumericInput.swift",
            RUNTIME / "TrainerJSON.swift",
        ))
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
