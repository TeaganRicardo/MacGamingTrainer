#!/usr/bin/env python3
"""Hades I's workbench percentage contract, with independent legacy factor expectations."""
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
@testable import HadesPercentFixture

@main struct CheckHadesPercents {
    static func main() throws {
        let combat: Set<String> = [
            "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier",
            "dashIntervalMultiplier", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier",
            "attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier",
        ]
        let gains: Set<String> = ["moneyMultiplier", "resourceMultiplier"]
        let bonus: Set<String> = ["criticalBonus", "dodgeBonus"]
        let fields = HadesWorkbenchPercent.fields
        precondition(Set(fields.keys) == combat.union(gains).union(bonus))
        let expectedToggles = ["moneyMultiplier": "moneyMultiplierEnabled", "resourceMultiplier": "resourceMultiplierEnabled"]
        for (valueID, field) in fields {
            precondition(field.binding?.valueID == valueID)
            precondition(field.binding?.toggleID == expectedToggles[valueID])
        }
        for id in combat.union(gains).sorted() {
            let field = fields[id]!
            let minimum = gains.contains(id) ? 100 : 10
            let restore = HadesWorkbenchPercent.originalText(for: id)
            precondition(restore == "100%" && field.reset == nil)
            let original = try field.parse(restore!)
            precondition(original == 1)
            do { _ = try field.parse(""); fatalError("\(id): blank silently restored") }
            catch TrainerPercentField.InputError.invalid {}
            for (text, encoded) in [(String(minimum), Double(minimum) / 100), ("100%", 1),
                                    ("150", 1.5), ("137.5555%", 1.375555), ("9999.99%", 99.9999), ("10000%", 100)] {
                let value = try field.parse(text)
                precondition(value == encoded, "\(id): \(text) encoded as \(value), expected \(encoded)")
                let roundTrip = try field.parse(field.editable(value))
                precondition(roundTrip == encoded, "\(id): a display round trip changed the factor")
            }
            let old: [(Double, String)] = [(2, "200%"), (100, "10000%")] + (combat.contains(id) ? [(0.5, "50%")] : [])
            for (encoded, display) in old {
                precondition(field.display(encoded) == display, "\(id): wrong legacy display for \(encoded)")
            }
            for text in ["\(minimum - 1)%", "10000.1%"] {
                do { _ = try field.parse(text); fatalError("\(id): accepted \(text)") }
                catch TrainerPercentField.InputError.outsideRange {}
            }
            do { _ = try field.parse("2×"); fatalError("\(id): accepted a legacy factor") }
            catch TrainerPercentField.InputError.legacyFactor(let correction) { precondition(correction == "200") }
        }
        for id in bonus {
            precondition(HadesWorkbenchPercent.originalText(for: id) == nil)
            let field = fields[id]!
            let increase = try field.parse("10")
            precondition(increase == 10 && 20 + increase == 30)
        }
        precondition(HadesWorkbenchPercent.originalText(for: "fishingChance") == nil)
        precondition(HadesWorkbenchPercent.originalText(for: "chaosGateChance") == nil)
        // Independent synthetic outcome checks; no real game or runtime dispatch.
        let incoming = try fields["incomingDamageMultiplier"]!.parse("50%")
        let speed = try fields["attackSpeedMultiplier"]!.parse("200")
        let interval = try fields["dashIntervalMultiplier"]!.parse("150")
        let duration = try fields["castDurationMultiplier"]!.parse("80")
        let gain = try fields["moneyMultiplier"]!.parse("150")
        precondition(80 * 0.8 * incoming == 32 && 0.8 / speed == 0.4)
        precondition(interval * 2 == 3 && duration * 5 == 4)
        precondition((3 * gain).rounded(.toNearestOrAwayFromZero) == 5)
        print("hades_workbench_percent_ok")
    }
}
"""

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-percent-") as temp:
        directory = Path(temp)
        main = directory / "main.swift"
        main.write_text(HARNESS, encoding="utf-8")
        binary = compile_swift_test(
            modules=[
                SwiftModule(SWIFT_CORE_MODULE, (ROOT / "Sources/Core/Input/TrainerPercentField.swift",)),
                SwiftModule("HadesPercentFixture",
                            (ROOT / "Modules/hades/frontend/Sections/HadesWorkbenchPercent.swift",),
                            (SWIFT_CORE_MODULE,)),
            ],
            harness_sources=[main], output=directory / "test", cwd=ROOT,
        )
        subprocess.run([binary], check=True)
