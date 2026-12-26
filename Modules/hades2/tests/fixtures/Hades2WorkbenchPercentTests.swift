
import Foundation
import XCTest
import TrainerCore
@testable import Hades2PercentFixture

final class FixtureContracts: XCTestCase {
    func testWorkbenchPercent() throws {
        let scale: Set<String> = [
            "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed",
            "castRadius", "attackRange", "specialRange", "enemyHealth", "enemyProjectileSpeed",
        ]
        let zero: Set<String> = ["enemyDamage", "manaCost"]
        let absolute: Set<String> = ["dodge", "crit"]
        let stats = Hades2WorkbenchPercent.stats
        let factors = Hades2WorkbenchPercent.factors
        var percent = Dictionary(uniqueKeysWithValues: factors.map { ($0.key.rawValue, $0.value) })
        percent["gameSpeed"] = .gameSpeed
        for (name, field) in stats {
            guard percent.updateValue(field, forKey: name) == nil else {
                return XCTFail("Hades II catalog: duplicate factor and stat: \(name)")
            }
        }
        let catalogIssues = numericCatalogIssues("hades2", Hades2CheatCatalog.catalog, percent: percent, other: [
            "health": .amount, "mana": .amount, "armor": .amount, "spellCharge": .amount,
            "runGold": .count, "rerolls": .count, "grasp": .count, "biomeTime": .wholeSeconds,
            "castDuration": .seconds, "dashInterval": .seconds, "manaRegen": .perSecond,
        ])
        XCTAssertTrue(catalogIssues.isEmpty, catalogIssues.joined(separator: "\n"))
        XCTAssertTrue(Set(factors.keys).union([.gameSpeed]) == Set(Hades2MultiplierKey.allCases),
                     "hades2: multiplier inventory differs from the generated game settings")
        let generated = Dictionary(uniqueKeysWithValues: Hades2MultiplierKey.allCases.map { ($0.rawValue, $0.defaultValue) })
        XCTAssertTrue(Hades2Preferences.multipliers == generated,
                     "hades2: multiplier defaults; generated \(generated), Worker \(Hades2Preferences.multipliers).")
        XCTAssertTrue(Set(factors.keys) == [.damageMultiplier, .moneyMultiplier, .resourceMultiplier])
        XCTAssertTrue(Set(stats.keys) == scale.union(zero).union(absolute))

        func expect(_ field: TrainerPercentField, _ input: String, _ value: Double, _ name: String) throws {
            let encoded = try field.parse(input)
            XCTAssertTrue(encoded == value, "\(name): \(input) became \(encoded), expected \(value)")
            let back = try field.parse(field.editable(encoded))
            XCTAssertTrue(back == value, "\(name): readback changed \(value)")
        }
        func rejects(_ field: TrainerPercentField, _ input: String, _ name: String) throws {
            do {
                _ = try field.parse(input)
                XCTFail("\(name) accepted \(input)")
            } catch TrainerPercentField.InputError.outsideRange {}
        }
        for (id, field) in factors {
            let preset = id == .damageMultiplier ? "100%" : "200%"
            let toggle: String?
            switch id {
            case .damageMultiplier: toggle = nil
            case .moneyMultiplier: toggle = "moneyMultiplierEnabled"
            case .resourceMultiplier: toggle = "resourceMultiplierEnabled"
            case .gameSpeed:
                XCTFail("game speed belongs to its own migration")
                continue
            }
            XCTAssertTrue(field.binding?.valueID == id.rawValue && field.binding?.toggleID == toggle)
            XCTAssertTrue(field.display(id.defaultValue) == preset)
            XCTAssertTrue(field.display(3.75) == "375%" && field.display(100) == "10000%")
            for (input, expected) in [("100", 1.0), ("150%", 1.5), ("375", 3.75), ("10000%", 100.0)] {
                try expect(field, input, expected, id.rawValue)
            }
            for input in ["99.99%", "10000.01%"] { try rejects(field, input, id.rawValue) }
        }
        for id in stats.keys.sorted() {
            let field = try XCTUnwrap(stats[id], id)
            let range = absolute.contains(id) ? 0...100 : ((zero.contains(id) ? 0 : 10)...1000)
            for value in [Double(range.lowerBound), Double(range.upperBound), 80.1234] {
                try expect(field, "\(value)%", value, id)
            }
            try rejects(field, "\(range.lowerBound - 1)", id)
            try rejects(field, "\(range.upperBound + 1)%", id)
            if absolute.contains(id) {
                XCTAssertTrue(field.meaning == .absoluteProbability)
            } else if id != "enemyProjectileSpeed" {
                XCTAssertTrue(field.meaning == .relativeScale)
            }
        }
        let damage = try XCTUnwrap(factors[.damageMultiplier])
        let enemyDamage = try XCTUnwrap(stats["enemyDamage"])
        let version = Hades2Preferences.versions.upperBound
        let goodFactor = try damage.parse("150%")
        let goodPercent = try XCTUnwrap(stats["enemyHealth"]).parse("150%")
        // Independently decoded Worker profile units and values; the swapped units do not survive.
        let valid = try Hades2Preferences.normalize([
            "damageMultiplier": goodFactor, "statLocks": ["enemyHealth": goodPercent],
        ], version)
        XCTAssertTrue(valid["damageMultiplier"] as? Double == 1.5)
        XCTAssertTrue((valid["statLocks"] as? [String: Double])?["enemyHealth"] == 150)
        let swapped = try Hades2Preferences.normalize([
            "damageMultiplier": 150, "statLocks": ["enemyHealth": 1.5],
        ], version - 1)
        XCTAssertTrue(swapped["damageMultiplier"] as? Double == 1)
        XCTAssertTrue((swapped["statLocks"] as? [String: Double])?["enemyHealth"] == nil)
        XCTAssertThrowsError(try Hades2Preferences.normalize([
            "damageMultiplier": 150, "statLocks": ["enemyHealth": 1.5],
        ], version))
        for (id, field) in stats {
            let value = try field.parse("75.125%")
            let profile = try Hades2Preferences.normalize(["statLocks": [id: value]], version)
            XCTAssertTrue((profile["statLocks"] as? [String: Double])?[id] == 75.125,
                         "hades2: \(id): Worker lock encoding; expected 75.125 percent.")
        }
        let native = try Hades2Preferences.normalize([:], version)
        let explicitZero = try Hades2Preferences.normalize(["chaosGateProbability": 0], version)
        XCTAssertTrue(native["chaosGateProbability"] is NSNull && explicitZero["chaosGateProbability"] as? Double == 0)
        // Old identical text "100" passed factor 100 or percent 100, not identical factors.
        XCTAssertTrue(80 * 100 == 8000 && 80 * 100 / 100 == 80)
        for (text, factor, pct, expectation) in [("100%", 1.0, 100.0, 80.0),
                                                ("150", 1.5, 150.0, 120.0),
                                                ("200%", 2.0, 200.0, 160.0)] {
            let out = try damage.parse(text), incoming = try enemyDamage.parse(text)
            XCTAssertTrue(out == factor && incoming == pct)
            XCTAssertTrue(80 * out == expectation && 80 * incoming / 100 == expectation)
        }
        let attackSpeed = try XCTUnwrap(stats["attackSpeed"]).parse("200%")
        XCTAssertTrue(attackSpeed == 200 && 0.8 / (attackSpeed / 100) == 0.4)
        let manaCostField = try XCTUnwrap(stats["manaCost"])
        let manaCost = try manaCostField.parse("80.1234%")
        XCTAssertTrue(manaCostField.editable(manaCost) == "80.1234")

        let edit = Hades2WorkbenchPercent.editorValue
        for id in ["castRadius", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed"] {
            // The merged lock snapshot supplies the neutral editor value even
            // while its distinct measured property still includes native bonuses.
            XCTAssertTrue(edit(id, 100, nil) == 100)
            XCTAssertTrue(edit(id, 130, 130) == 130)
            XCTAssertTrue(edit(id, nil, 130) == nil)
        }
        let projectile = try XCTUnwrap(stats["enemyProjectileSpeed"])
        guard case .coefficientOverride = projectile.meaning else {
            return XCTFail("projectile speed wrongly treated as a scale")
        }
        XCTAssertTrue(edit("enemyProjectileSpeed", 42, nil) == 42)
        XCTAssertTrue(edit("enemyProjectileSpeed", 100, 100) == 100)
        XCTAssertTrue(edit("crit", 20, 15) == 20 && edit("dodge", 20, 15) == 20)
        var migrated = stats.filter { !absolute.contains($0.key) }
        for (key, field) in factors { migrated[key.rawValue] = field }
        migrated["gameSpeed"] = .gameSpeed
        let matrix = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_MATRIX"])
        try checkWorkbenchMatrix("hades2", fields: migrated, matrixPath: matrix) { condition, diagnostic in
            XCTAssertTrue(condition, diagnostic)
        }
    }
}
