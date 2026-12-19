#!/usr/bin/env python3
"""Dead Cells structured numeric inputs: declared UI units and untouched legacy storage."""
from pathlib import Path
import subprocess
import sys
import tempfile

MGT_PLATFORM = "both"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

HARNESS = r"""
import Foundation
import TrainerCore
@testable import DeadCellsPercentFixture

@main struct CheckDeadCellsPercents {
    static func main() throws {
        let controls = [("movementSpeed", DeadCellsWorkbenchPercent.movement),
                        ("damageMultiplier", DeadCellsWorkbenchPercent.damage),
                        ("cellsMultiplier", DeadCellsWorkbenchPercent.cells)]
        for (id, field) in controls {
            precondition(field.binding?.valueID == id && field.binding?.toggleID == nil)
        }
        for field in [DeadCellsWorkbenchPercent.movement, DeadCellsWorkbenchPercent.damage] {
            for (input, encoded) in [("25%", 0.25), ("", 1), ("125%", 1.25), ("300%", 3)] {
                let actual = try field.parse(input)
                precondition(actual == encoded)
                if !input.isEmpty { precondition(field.display(encoded) == input) }
            }
            for text in ["24%", "125.5%", "301%", "2×"] { precondition((try? field.parse(text)) == nil) }
            precondition(field.display(1.125) == "112.5%")
            precondition(field.display(2.675) == "267.5%")
        }
        let cells = DeadCellsWorkbenchPercent.cells
        for (input, encoded) in [("", 1), ("100%", 1), ("200%", 2), ("2000%", 20)] {
            let actual = try cells.parse(input)
            precondition(Int(exactly: actual) == encoded)
        }
        for text in ["99%", "150%", "2100%"] { precondition((try? cells.parse(text)) == nil) }
        print("deadcells_workbench_percent_ok")
    }
}
"""

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-workbench-percent-") as temp:
        directory = Path(temp)
        main = directory / "main.swift"
        main.write_text(HARNESS, encoding="utf-8")
        binary = compile_swift_test(
            modules=[
                SwiftModule(SWIFT_CORE_MODULE, (ROOT / "Sources/Core/Input/TrainerPercentField.swift",)),
                SwiftModule("DeadCellsPercentFixture",
                            (ROOT / "Modules/deadcells/frontend/Sections/DeadCellsWorkbenchPercent.swift",),
                            (SWIFT_CORE_MODULE,)),
            ],
            harness_sources=[main], output=directory / "test", cwd=ROOT,
        )
        subprocess.run([binary], check=True)
