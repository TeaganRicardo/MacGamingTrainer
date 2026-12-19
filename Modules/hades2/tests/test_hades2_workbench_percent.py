#!/usr/bin/env python3
"""Hades II desired factors vs. stat percentages, tested without a game or Worker."""
import json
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
@testable import Hades2PercentFixture

@main struct CheckHades2Percents {
    static func main() throws {
        let scale: Set<String> = [
            "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed",
            "castRadius", "attackRange", "specialRange", "enemyHealth", "enemyProjectileSpeed",
        ]
        let zero: Set<String> = ["enemyDamage", "manaCost"]
        let absolute: Set<String> = ["dodge", "crit"]
        let stats = Hades2WorkbenchPercent.stats
        let factors = Hades2WorkbenchPercent.factors
        precondition(Set(factors.keys) == [.damageMultiplier, .moneyMultiplier, .resourceMultiplier])
        precondition(Set(stats.keys) == scale.union(zero).union(absolute))

        func expect(_ field: TrainerPercentField, _ input: String, _ value: Double, _ name: String) throws {
            let encoded = try field.parse(input)
            precondition(encoded == value, "\(name): \(input) became \(encoded), expected \(value)")
            let back = try field.parse(field.editable(encoded))
            precondition(back == value, "\(name): readback changed \(value)")
        }
        func rejects(_ field: TrainerPercentField, _ input: String, _ name: String) throws {
            do { _ = try field.parse(input); fatalError("\(name) accepted \(input)") }
            catch TrainerPercentField.InputError.outsideRange {}
        }
        for (id, field) in factors {
            let preset = id == .damageMultiplier ? "100%" : "200%"
            let toggle: String?
            switch id {
            case .damageMultiplier: toggle = nil
            case .moneyMultiplier: toggle = "moneyMultiplierEnabled"
            case .resourceMultiplier: toggle = "resourceMultiplierEnabled"
            case .gameSpeed: fatalError("game speed belongs to its own migration")
            }
            precondition(field.binding?.valueID == id.rawValue && field.binding?.toggleID == toggle)
            precondition(field.display(id.defaultValue) == preset)
            precondition(field.display(3.75) == "375%" && field.display(100) == "10000%")
            for (input, expected) in [("100", 1.0), ("150%", 1.5), ("375", 3.75), ("10000%", 100.0)] {
                try expect(field, input, expected, id.rawValue)
            }
            for input in ["99.99%", "10000.01%"] { try rejects(field, input, id.rawValue) }
        }
        for id in stats.keys.sorted() {
            let field = stats[id]!
            let range = absolute.contains(id) ? 0...100 : ((zero.contains(id) ? 0 : 10)...1000)
            for value in [Double(range.lowerBound), Double(range.upperBound), 80.1234] {
                try expect(field, "\(value)%", value, id)
            }
            try rejects(field, "\(range.lowerBound - 1)", id)
            try rejects(field, "\(range.upperBound + 1)%", id)
            if absolute.contains(id) {
                precondition(field.meaning == .absoluteProbability)
            } else if id != "enemyProjectileSpeed" {
                precondition(field.meaning == .relativeScale)
            }
        }
        let damage = factors[.damageMultiplier]!
        let enemyDamage = stats["enemyDamage"]!
        // Old identical text "100" passed factor 100 or percent 100, not identical factors.
        precondition(80 * 100 == 8000 && 80 * 100 / 100 == 80)
        for (text, factor, pct, expectation) in [("100%", 1.0, 100.0, 80.0),
                                                ("150", 1.5, 150.0, 120.0),
                                                ("200%", 2.0, 200.0, 160.0)] {
            let out = try damage.parse(text), incoming = try enemyDamage.parse(text)
            precondition(out == factor && incoming == pct)
            precondition(80 * out == expectation && 80 * incoming / 100 == expectation)
        }
        let attackSpeed = try stats["attackSpeed"]!.parse("200%")
        precondition(attackSpeed == 200 && 0.8 / (attackSpeed / 100) == 0.4)
        let manaCost = try stats["manaCost"]!.parse("80.1234%")
        precondition(stats["manaCost"]!.editable(manaCost) == "80.1234")

        let edit = Hades2WorkbenchPercent.editorValue
        for id in ["castRadius", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed"] {
            // The merged lock snapshot supplies the neutral editor value even
            // while its distinct measured property still includes native bonuses.
            precondition(edit(id, 100, nil) == 100)
            precondition(edit(id, 130, 130) == 130)
            precondition(edit(id, nil, 130) == nil)
        }
        guard case .coefficientOverride = stats["enemyProjectileSpeed"]!.meaning else {
            fatalError("projectile speed wrongly treated as a scale")
        }
        precondition(edit("enemyProjectileSpeed", 42, nil) == 42)
        precondition(edit("enemyProjectileSpeed", 100, 100) == 100)
        precondition(edit("crit", 20, 15) == 20 && edit("dodge", 20, 15) == 20)
        print("hades2_workbench_percent_ok")
    }
}
"""

if __name__ == "__main__":
    module = ROOT / "Modules/hades2"
    bindings = json.loads((module / "data/feature_bindings.json").read_bytes())
    assert {"moneyMultiplierEnabled", "resourceMultiplierEnabled"} <= set(bindings["toggles"])
    for field, default in {"damageMultiplier": 1.0, "moneyMultiplier": 2.0, "resourceMultiplier": 2.0}.items():
        assert bindings["multipliers"][field] == {"default": default, "min": 1.0, "max": 100.0, "runtime": "resident"}
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-workbench-percent-") as temp:
        directory = Path(temp)
        main = directory / "main.swift"
        main.write_text(HARNESS, encoding="utf-8")
        binary = compile_swift_test(
            modules=[
                SwiftModule(SWIFT_CORE_MODULE, (ROOT / "Sources/Core/Input/TrainerPercentField.swift",)),
                SwiftModule("Hades2PercentFixture", (
                    module / "frontend/Generated/Hades2Feature.generated.swift",
                    module / "frontend/Sections/Hades2WorkbenchPercent.swift",
                ), (SWIFT_CORE_MODULE,)),
            ],
            harness_sources=[main], output=directory / "test", cwd=ROOT,
        )
        subprocess.run([binary], check=True)
