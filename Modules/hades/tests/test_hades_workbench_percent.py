#!/usr/bin/env python3
"""Hades I's workbench percentage contract, with independent legacy factor expectations."""
from pathlib import Path
import subprocess
import sys
import tempfile

MGT_PLATFORM = "both"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from numeric_catalog_fixtures import worker_preference_sources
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
        let percent = fields.merging(["gameSpeed": .gameSpeed]) { _, speed in speed }
        let other: [String: NumericCatalogUnit] = [
            "dashBonus": .count, "health": .count, "maxHealth": .count,
            "money": .count, "rerolls": .count, "godGauge": .count,
        ]
        let catalog = HadesCheatCatalog.catalog
        checkNumericCatalog("hades", catalog, percent: percent, other: other)
        let hostSettings = Set(catalog.definitions(ofKind: .value)
            .filter { $0.action.command == "set_feature" }.map(\.id))
        let workerSettings = HadesPreferences.featureKeys.subtracting(HadesPreferences.toggles).union(["gameSpeed"])
        precondition(hostSettings == workerSettings,
                     "hades: numeric settings; Host \(hostSettings.sorted()), Worker \(workerSettings.sorted()).")

        // Removing either side must fail even though the remaining fields agree.
        let unclassified = other.filter { $0.key != "dashBonus" }
        precondition(numericCatalogIssues("hades", catalog, percent: percent, other: unclassified)
            == ["hades: dashBonus: numeric classification; expected exactly one, got none."])
        let orphan = TrainerCheatCatalog(definitions: catalog.definitions.filter { $0.id != "dashBonus" })
        precondition(numericCatalogIssues("hades", orphan, percent: percent, other: other)
            == ["hades: dashBonus: Host numeric definition; expected value, got missing."])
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
        let stock = HadesPreferences.defaults
        for (valueID, toggleID) in expectedToggles {
            precondition((stock[valueID] as? NSNumber)?.doubleValue == 2 && stock[toggleID] as? Bool == false)
        }
        try checkUneditedFactors(stock, fields: fields)
        precondition(stock["fishingChance"] is NSNull)
        let chance = try HadesPreferences.edit(stock, action: .setFishingChance, params: ["chance": 0])
        precondition(chance["fishingChance"] as? Double == 0)
        let native = try HadesPreferences.edit(chance, action: .setFishingChance, params: ["chance": NSNull()])
        precondition(native["fishingChance"] is NSNull)
        let encoded = try fields["damageMultiplier"]!.parse("150%")
        let applied = try HadesPreferences.edit(stock, action: .setFeature,
                                                params: ["feature": "damageMultiplier", "value": encoded])
        precondition(applied["damageMultiplier"] as? Double == 1.5)
        do {
            _ = try HadesPreferences.edit(stock, action: .setFeature,
                                           params: ["feature": "damageMultiplier", "value": 150])
            fatalError("hades: damageMultiplier accepted 150 instead of factor 1.5")
        } catch let error as WorkerFailure {
            precondition(error.code == "invalid_value")
        }
        let incoming = try fields["incomingDamageMultiplier"]!.parse("50%")
        let speed = try fields["attackSpeedMultiplier"]!.parse("200")
        let interval = try fields["dashIntervalMultiplier"]!.parse("150")
        let duration = try fields["castDurationMultiplier"]!.parse("80")
        let gain = try fields["moneyMultiplier"]!.parse("150")
        precondition(80 * 0.8 * incoming == 32 && 0.8 / speed == 0.4)
        precondition(interval * 2 == 3 && duration * 5 == 4)
        precondition((3 * gain).rounded(.toNearestOrAwayFromZero) == 5)
        var migrated = fields.filter { !bonus.contains($0.key) }
        migrated["gameSpeed"] = .gameSpeed
        try checkWorkbenchMatrix("hades", fields: migrated)
        print("hades_workbench_percent_ok")
    }

    static func checkUneditedFactors(_ defaults: HadesPreferences.Fields,
                                     fields: [String: TrainerPercentField]) throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let preferences = VersionedDocumentStore(path: directory.appendingPathComponent("preferences.json"),
                                                 versions: HadesPreferences.versions)
        let profiles = HadesPreferences.profiles(in: directory.appendingPathComponent("profiles"))
        let factors: [String: (Double, String)] = [
            "damageMultiplier": (0.5, "50%"), "moneyMultiplier": (2, "200%"), "resourceMultiplier": (100, "10000%"),
        ]
        var original = defaults
        for (id, sample) in factors { original[id] = sample.0 }
        try preferences.save(["features": original]) // Seed the old factor representation directly.
        let originalPreferences = try Data(contentsOf: preferences.path)
        let loaded = try HadesPreferences.load(from: preferences)
        for (id, sample) in factors {
            precondition(loaded[id] as? Double == sample.0 && fields[id]!.display(sample.0) == sample.1)
        }
        let afterRead = try Data(contentsOf: preferences.path)
        precondition(afterRead == originalPreferences, "passive load rewrote preferences")
        _ = try profiles.save("Original", payload: loaded)
        _ = try profiles.save("Alternate", payload: defaults)
        let originalProfile = try Data(contentsOf: profiles.path("Original"))
        for (name, expected) in [("Original", original), ("Alternate", defaults), ("Original", original)] {
            let record = try profiles.load(name)
            let features = record["features"] as! HadesPreferences.Fields
            for id in factors.keys {
                precondition((features[id] as? NSNumber)?.doubleValue == (expected[id] as! NSNumber).doubleValue,
                             "profile switch changed the stored factor: " + id)
            }
        }
        let afterSwitch = try Data(contentsOf: profiles.path("Original"))
        precondition(originalProfile == afterSwitch, "passive profile switch rewrote the saved profile")
        try HadesPreferences.save(loaded, to: preferences)
        let afterSave = try Data(contentsOf: preferences.path)
        precondition(afterSave == originalPreferences, "saving untouched settings changed their representation")
        print("hades_unedited_preference_and_profile_factors_ok")
    }
}
"""

if __name__ == "__main__":
    frontend = ROOT / "Modules/hades/frontend"
    with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-percent-") as temp:
        directory = Path(temp)
        main = directory / "main.swift"
        main.write_text(HARNESS, encoding="utf-8")
        worker = worker_preference_sources("hades", "Hades", directory)
        state = ROOT / "Sources/Backend/State"
        worker.extend(state / f"{name}.swift" for name in (
            "BackendFiles", "VersionedDocumentStore", "ProfileStore", "OpaqueProfile", "LinuxSHA256",
        ))
        flags = ["-parse-as-library"]
        if sys.platform == "linux":
            flags.extend(("-I", str(ROOT / "Native/LinuxWorker")))
        binary = compile_swift_test(
            modules=[
                SwiftModule(SWIFT_CORE_MODULE, (
                    ROOT / "Sources/Core/Input/TrainerPercentField.swift",
                    ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift",
                    ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift",
                )),
                SwiftModule("HadesPercentFixture", (
                    frontend / "Sections/HadesWorkbenchPercent.swift", frontend / "HadesCheats.swift",
                ), (SWIFT_CORE_MODULE,)),
            ],
            harness_sources=[
                main, ROOT / "tests/fixtures/PercentPathExpectations.swift",
                ROOT / "tests/fixtures/swift/NumericCatalogCoverage.swift", *worker,
            ],
            output=directory / "test", cwd=ROOT, flags=flags,
        )
        subprocess.run([binary, ROOT / "tests/fixtures/percent_migration_paths.tsv", directory], check=True)
