
import Foundation
import XCTest

extension FixtureContracts {
    func testWorkbenchPercent() throws {
        let scale: Set<String> = [
            "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed",
            "castRadius", "attackRange", "specialRange", "enemyHealth", "enemyProjectileSpeed",
        ]
        let zero: Set<String> = ["enemyDamage", "manaCost"]
        let absolute: Set<String> = ["dodge", "crit"]
        let declaration = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(contentsOf: URL(fileURLWithPath:
            try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_WORKBENCH"]))))
        let values = try XCTUnwrap(declaration.sections.first { $0.id == "values" })
        let metrics = values.groups.flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let cards, _) = group { return cards }; return []
        }
        var stats: [String: TrainerPercentField] = [:]
        var factors: [String: TrainerPercentField] = [:]
        // The native command identity is the basis selector; Core intentionally has no Hades vocabulary.
        let bases: [String: String] = [
            "attackRange":"attackRange", "attackSpeed":"inverseNativeAttackPeriod", "castRadius":"nativeCastRadius",
            "chargeSpeed":"chargeSpeed", "dashSpeed":"nativeDashSpeed", "enemyDamage":"eligibleEnemyDamage",
            "enemyHealth":"eligibleEnemyHealth", "enemyProjectileSpeed":"enemyProjectileSpeedCoefficient",
            "manaCost":"eligibleOmegaMagickCost", "moveSpeed":"nativeMoveSpeed", "specialRange":"specialRange",
            "sprintSpeed":"nativeSprintSpeed", "damageMultiplier":"eligibleOutgoingDamage",
            "moneyMultiplier":"eligibleGoldGain", "resourceMultiplier":"eligibleMaterialGain", "gameSpeed":"normal game time",
        ]
        func checkRoute(_ request: GamePackWorkbench.Request, command: String, key: String, id: String, parameter: String? = "value") {
            XCTAssertEqual(request.command, command)
            XCTAssertEqual(request.params[key], .string(id))
            XCTAssertEqual(request.valueParam, parameter)
        }
        func matrixField(_ id: String, _ field: TrainerPercentField) -> TrainerPercentField {
            .init(field.meaning, encodedAs: field.unit, basis: bases[id]!, percent: field.bounds, step: field.step)
        }
        for metric in metrics {
            guard let edit = metric.edit, case .percent(let declared) = edit.bounds else { continue }
            let field = try XCTUnwrap(declared.editor)
            if metric.id == "damageMultiplier" {
                checkRoute(edit.action.live, command: "set_desired", key: "feature", id: metric.id)
                XCTAssertEqual(declared.reset, 1)
                XCTAssertEqual(metric.resetTitle, "host.control.reset")
                factors[metric.id] = field
                let lock = try XCTUnwrap(metric.lock)
                XCTAssertEqual(lock.id, "damageMultiplierLock")
                checkRoute(lock.action.live, command: "set_desired", key: "feature", id: "damageMultiplierLocked")
            } else {
                checkRoute(edit.action.live, command: "set_stat", key: "stat", id: metric.id)
                let lock = try XCTUnwrap(metric.lock)
                checkRoute(lock.action.live, command:"set_stat", key:"stat", id:metric.id, parameter:"locked")
                if declared.meaning == .relativeScale {
                    XCTAssertEqual(declared.reset, 100, metric.id)
                    XCTAssertEqual(metric.resetTitle ?? metric.relative?.resetTitle, "host.control.reset", metric.id)
                }
                stats[metric.id] = field
            }
        }
        for row in declaration.rows {
            guard let rate = row.multiplier else { continue }
            checkRoute(rate.action.live, command:"set_desired", key:"feature", id:rate.id)
            checkRoute(row.action.live, command:"set_desired", key:"feature", id:rate.id + "Enabled")
            factors[rate.id] = try XCTUnwrap(rate.percent.editor)
            XCTAssertEqual(rate.preset, Hades2Preferences.multipliers[rate.id])
        }
        let speed = try XCTUnwrap(declaration.speed)
        checkRoute(speed.action.live, command:"set_desired", key:"feature", id:"gameSpeed")
        let gameSpeed = try XCTUnwrap(speed.speedPercent?.editor)
        XCTAssertEqual(Set(metrics.map(\.id)), scale.union(zero).union(absolute).union([
            "health", "mana", "armor", "primedMana", "spellCharge", "money", "rerolls", "grasp", "biomeTime",
            "castDuration", "dashInterval", "manaRegen", "damageMultiplier"
        ]))
        XCTAssertEqual(Set(metrics.filter { $0.lock != nil }.map(\.id)), Set(metrics.map(\.id)).subtracting(["spellCharge"]))
        XCTAssertEqual(metrics.first { $0.id == "spellCharge" }?.feature, "hexAlwaysReady")
        XCTAssertEqual(Hades2Preferences.multipliers, ["damageMultiplier":1,"moneyMultiplier":2,"resourceMultiplier":2,"gameSpeed":1])
        XCTAssertEqual(Set(factors.keys), ["damageMultiplier", "moneyMultiplier", "resourceMultiplier"])
        XCTAssertEqual(Set(stats.keys), scale.union(zero).union(absolute))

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
            let preset = id == "damageMultiplier" ? "100%" : "200%"
            XCTAssertEqual(field.display(try XCTUnwrap(Hades2Preferences.multipliers[id])), preset)
            XCTAssertTrue(field.display(3.75) == "375%" && field.display(100) == "10000%")
            for (input, expected) in [("100", 1.0), ("150%", 1.5), ("375", 3.75), ("10000%", 100.0)] {
                try expect(field, input, expected, id)
            }
            for input in ["99.99%", "10000.01%"] { try rejects(field, input, id) }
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
        let damage = try XCTUnwrap(factors["damageMultiplier"])
        let enemyDamage = try XCTUnwrap(stats["enemyDamage"])
        let version = Hades2Preferences.versions.upperBound
        let goodFactor = try damage.parse("150%")
        let goodPercent = try XCTUnwrap(stats["enemyHealth"]).parse("150%")
        // Independently decoded Worker profile units and values; the swapped units do not survive.
        let valid = try Hades2Preferences.normalize([
            "damageMultiplier": goodFactor, "statLocks": ["enemyHealth": goodPercent],
        ], version)
        XCTAssertTrue(valid["damageMultiplier"] as? Double == 1.5)
        let old = try Hades2Preferences.normalize(["damageMultiplier": goodFactor], 15)
        XCTAssertEqual(old["damageMultiplierLocked"] as? Bool, true)
        let released = try Hades2Preferences.applying(.setDesired, ["feature": "damageMultiplierLocked", "value": false], to: old)
        XCTAssertEqual(released["damageMultiplierLocked"] as? Bool, false)
        XCTAssertEqual(released["damageMultiplier"] as? Double, 1.5)
        XCTAssertThrowsError(try Hades2Preferences.applying(.setDesired, ["feature": "damageMultiplierLocked", "value": 1], to: old))
        XCTAssertThrowsError(try Hades2Preferences.normalize(["damageMultiplierLocked": 1], version))
        XCTAssertThrowsError(try Hades2Preferences.normalize(["damageMultiplierLocked": false], 15))
        XCTAssertTrue((valid["statLocks"] as? [String: Double])?["enemyHealth"] == 150)
        let swapped = try Hades2Preferences.normalize([
            "damageMultiplier": 150, "statLocks": ["enemyHealth": 1.5],
        ], 14)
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

        for id in ["castRadius", "moveSpeed", "sprintSpeed", "dashSpeed", "attackSpeed"] {
            let metric = try XCTUnwrap(metrics.first { $0.id == id })
            let clear = try XCTUnwrap(metric.relative?.clear)
            checkRoute(clear.action.live, command:"set_stat", key:"stat", id:id, parameter:nil)
            XCTAssertEqual(clear.action.live.params["locked"], .bool(false))
            XCTAssertEqual(clear.action.live.params["preserveValue"], .bool(false))
            if case .percent(let percent) = metric.edit?.bounds { XCTAssertEqual(percent.reset, 100) }
            else { XCTFail("relative metric has no percent editor: " + id) }
        }
        let projectile = try XCTUnwrap(stats["enemyProjectileSpeed"])
        guard case .coefficientOverride = projectile.meaning else {
            return XCTFail("projectile speed wrongly treated as a scale")
        }
        var migrated = stats.filter { !absolute.contains($0.key) }.mapValues { $0 }
        for (key, field) in factors { migrated[key] = field }
        migrated["gameSpeed"] = gameSpeed
        migrated = Dictionary(uniqueKeysWithValues: migrated.map { ($0.key, matrixField($0.key, $0.value)) })
        let matrix = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_MATRIX"])
        try checkWorkbenchMatrix("hades2", fields: migrated, matrixPath: matrix) { condition, diagnostic in
            XCTAssertTrue(condition, diagnostic)
        }
    }
}
