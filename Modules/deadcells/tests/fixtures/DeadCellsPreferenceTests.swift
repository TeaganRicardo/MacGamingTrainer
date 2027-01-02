import CoreFoundation
import Foundation
import XCTest

final class DeadCellsPreferenceTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_XCTEST_ROOT"]!, isDirectory: true)
    }

    private func declaration() throws -> GamePackWorkbench {
        try JSONDecoder().decode(GamePackWorkbench.self,
            from: Data(contentsOf: root.appendingPathComponent("Modules/deadcells/workbench.json")))
    }

    private func metrics(_ workbench: GamePackWorkbench) -> [GamePackWorkbench.Metric] {
        workbench.sections.flatMap(\.groups).flatMap { group in
            if case let .metrics(metrics, _) = group { return metrics }
            return []
        }
    }

    private func report(live: DeadCellsLiveState?, desired: [String: Any],
                        preEntry: MetricPreEntry? = nil) throws -> WorkbenchState {
        let projection = DeadCellsPackWorkbench(live: live, desired: desired, waiting: false,
                                                descriptions: [:], statusKey: nil, preEntry: preEntry)
        return try JSONDecoder().decode(WorkbenchState.self, from: JSONSerialization.data(withJSONObject: projection.report))
    }

    func testEachMultiplierRequiresItsOwnExactReceiptAndLiveOwner() throws {
        let fields: [(String, Double, String)] = [
            ("movementSpeed", 1.25, "125%"), ("damageMultiplier", 2.675, "267.5%"), ("cellsMultiplier", 2, "200%"),
        ]
        let desired = Dictionary(uniqueKeysWithValues: fields.map { ($0.0, $0.1 as Any) })
        let offline = try report(live: nil, desired: desired)
        let observedValues = Dictionary(uniqueKeysWithValues: fields.map { ($0.0, DeadCellsLiveValue.number($0.1)) })
        let live = deadCellsFixtureState(pid: 1234, run: 12, values: observedValues)
        let observed = try report(live: live, desired: desired)
        var unlocked = desired
        for (id, _, _) in fields { unlocked[id + "Locked"] = false }
        let stock = Dictionary(uniqueKeysWithValues: fields.map { ($0.0, DeadCellsLiveValue.number(1)) })
        let unlockedState = deadCellsFixtureState(pid: 1234, run: 12, values: stock,
            locks: Dictionary(uniqueKeysWithValues: fields.map { ($0.0, 0) }))
        let released = try report(live: unlockedState, desired: unlocked)
        let workbench = try declaration()
        for (id, factor, expected) in fields {
            let entry = try XCTUnwrap(metrics(workbench).first { $0.id == id })
            guard let edit = entry.edit, case let .percent(percent) = edit.bounds else { return XCTFail(id) }
            XCTAssertEqual(edit.receiptFeedback?.waiting, "deadcells.multiplierReceipt.waiting")
            XCTAssertEqual(edit.receiptFeedback?.saved, "deadcells.multiplierReceipt.saved")
            XCTAssertEqual(edit.receiptFeedback?.applied, "deadcells.multiplierReceipt.applied")
            let field = try XCTUnwrap(percent.editor)
            XCTAssertEqual(offline.controls[id]?.value?.number, factor)
            XCTAssertEqual(offline.controls[id]?.readback?.kind, .setting)
            XCTAssertNil(offline.controls[id]?.binding)
            XCTAssertEqual(observed.controls[id]?.value?.number, factor)
            XCTAssertEqual(observed.controls[id]?.readback?.kind, .coefficient)
            XCTAssertEqual(observed.controls[id]?.readback?.value?.number, factor)
            XCTAssertEqual(released.controls[id]?.value?.number, factor)
            XCTAssertEqual(released.controls[id]?.readback?.kind, .setting)
            XCTAssertNil(released.controls[id]?.readback?.value)
            XCTAssertEqual(observed.controls[id]?.binding?["pid"]?.number, 1234)
            XCTAssertEqual(observed.controls[id]?.binding?["runId"]?.number, 12)
            XCTAssertEqual(field.display(factor), expected)
            let missing = deadCellsFixtureState(pid: 1234, run: 12, values: observedValues.filter { $0.key != id })
            // An observed run's missing field must not consume the detached preference.
            XCTAssertNil(try report(live: missing, desired: desired).controls[id]?.value)
        }
        let replacement = deadCellsFixtureState(pid: 1235, run: 13, values: observedValues)
        let next = try report(live: replacement, desired: desired)
        for (id, _, _) in fields {
            XCTAssertNotEqual(observed.controls[id]?.binding, next.controls[id]?.binding)
        }
        // The actual Worker report must neither fake a reading/binding before
        // the first owner nor lend a provisional grant to selected equipment.
        let grant = UUID()
        let waiting = try report(live: nil, desired: DeadCellsPreferences.defaults,
                                 preEntry: .init(token: grant, phase: .awaitingOwner))
        let values = ["health", "maxHealth", "cells", "gold", "flasks", "brutality", "tactics", "survival", "curse",
                      "scrollFragments", "levelTime", "extraJumps"]
        let locks = ["brutalityLock", "tacticsLock", "survivalLock", "curseLock", "scrollFragmentsLock"]
        for id in values + locks {
            XCTAssertEqual(waiting.controls[id]?.preEntry?.token, grant, id)
            XCTAssertNil(waiting.controls[id]?.binding, id)
            XCTAssertNil(waiting.controls[id]?.value, id)
            XCTAssertNil(waiting.controls[id]?.issue, id)
        }
        for id in ["ammo", "ammoSecondary", "malaise", "areaKills", "activeBossCells", "bossStemCells", "forgeLevel",
                   "forgeInvestedPlusPlus", "forgeInvestedS", "recyclingLevel", "goldReservesLevel", "damageMultiplierLock"] {
            XCTAssertNil(waiting.controls[id]?.preEntry, id)
        }
        let native = deadCellsFixtureState(pid: 1234, run: 12, values: ["curseCounter": .integer(0)],
                                           metricOwner: 71, locks: ["curseCounter": 0])
        let ready = try report(live: native, desired: DeadCellsPreferences.defaults,
                               preEntry: .init(token: grant, phase: .eligibleOwner))
        XCTAssertEqual(ready.controls["curse"]?.preEntry?.token, grant)
        XCTAssertEqual(ready.controls["curseLock"]?.preEntry?.token, grant)
        XCTAssertEqual(ready.controls["curse"]?.binding?["metricOwner"]?.number, 71)
        XCTAssertEqual(ready.controls["curse"]?.value?.number, 0)
        XCTAssertNil(ready.controls["flasks"]?.preEntry) // no actual Heal skill
        XCTAssertNil(ready.controls["flasks"]?.binding)
        XCTAssertNotNil(ready.controls["flasks"]?.issue)
        print("deadcells_workbench_multiplier_receipt_lanes_ok")
    }

    func testOfflineNumericSchemaAndHistoricalPreferences() throws {
        let workbench = try declaration()
        var controls: [String: GamePackWorkbench.Percent] = [:]
        for entry in metrics(workbench) {
            if let edit = entry.edit, case let .percent(percent) = edit.bounds {
                XCTAssertEqual(entry.resetTitle, "host.control.reset")
                controls[entry.id] = percent
            }
        }
        XCTAssertEqual(Set(controls.keys), Set(["movementSpeed", "damageMultiplier", "cellsMultiplier"]))
        let chanceRows = workbench.rows.compactMap { row -> (String, GamePackWorkbench.Percent)? in
            if case let .percent(percent) = row.kind { return (row.id, percent) }; return nil
        }
        let chanceIDs = Set(chanceRows.map(\.0))
        XCTAssertEqual(chanceIDs, Set(DeadCellsLiveFields.dropChances))
        XCTAssertEqual(chanceIDs, Set(["equipmentDropChance", "extraFoodDropChance", "extraGemDropChance", "blueprintDropChance"]))
        let settings = Set(DeadCellsPreferences.defaults.compactMap { key, raw -> String? in
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }; return key
        })
        XCTAssertEqual(settings, Set(controls.keys).union(chanceIDs).union(["gameSpeed"]))
        var preferences = DeadCellsPreferences()
        for (id, percent) in chanceRows {
            XCTAssertEqual(percent.meaning, .absoluteProbability)
            XCTAssertEqual(percent.reset, -1)
            let editor = try XCTUnwrap(percent.editor)
            XCTAssertEqual(try editor.parse("0%"), 0)
            XCTAssertEqual(try editor.parse("100%"), 100)
            XCTAssertEqual(editor.step, 1)
            XCTAssertEqual(try editor.parse("37%"), 37)
            XCTAssertThrowsError(try editor.parse("37.5%"))
            XCTAssertThrowsError(try preferences.set(["feature": id, "value": 37.5]))
            XCTAssertThrowsError(try editor.parse("101%"))
            XCTAssertEqual(preferences.desired[id] as? Int, -1)
            _ = try preferences.set(["feature": id, "value": 0])
            XCTAssertEqual(preferences.desired[id] as? Int, 0)
            _ = try preferences.set(["feature": id, "value": -1])
            XCTAssertEqual(preferences.desired[id] as? Int, -1)
        }
        for (id, percent) in controls {
            XCTAssertTrue(percent.factor)
            XCTAssertEqual(percent.reset, 1)
            let field = try XCTUnwrap(percent.editor)
            if id == "cellsMultiplier" {
                XCTAssertEqual(percent.meaning, .relativeScale)
                XCTAssertEqual(field.bounds, 100...2000)
                XCTAssertEqual(field.step, 100)
                for (text, expected) in [("100%", 1.0), ("200%", 2), ("2000%", 20)] {
                    XCTAssertEqual(try field.parse(text), expected); XCTAssertEqual(field.display(expected), text)
                }
                for text in ["99%", "150%", "2100%"] { XCTAssertThrowsError(try field.parse(text)) }
            } else {
                XCTAssertEqual(percent.meaning, id == "damageMultiplier" ? .cappedScale : .relativeScale)
                XCTAssertEqual(field.bounds, 25...300)
                XCTAssertEqual(field.step, 1)
                for (text, expected) in [("25%", 0.25), ("125%", 1.25), ("300%", 3)] {
                    XCTAssertEqual(try field.parse(text), expected); XCTAssertEqual(field.display(expected), text)
                }
                for text in ["24%", "125.5%", "301%", "2×"] { XCTAssertThrowsError(try field.parse(text)) }
                XCTAssertEqual(field.display(1.125), "112.5%")
                XCTAssertEqual(field.display(2.675), "267.5%")
            }
        }
        let speed = try XCTUnwrap(workbench.speed).speedField
        XCTAssertEqual(String(describing: speed.meaning), "relativeScale")
        XCTAssertEqual(speed.bounds, 25...300)
        XCTAssertEqual(speed.step, 1)
        XCTAssertEqual(try speed.parse("150%"), 1.5)
        _ = try preferences.set(["feature": "movementSpeed", "value": try XCTUnwrap(controls["movementSpeed"]?.editor).parse("150%")])
        XCTAssertEqual(preferences.desired["movementSpeed"] as? Double, 1.5)
        for (id, wrong) in [("movementSpeed", 150.0), ("cellsMultiplier", 1.5)] {
            XCTAssertThrowsError(try preferences.set(["feature": id, "value": wrong])) {
                XCTAssertEqual(($0 as? WorkerFailure)?.code, "invalid_value")
            }
        }
        try checkHistoricalPercentPreferences()
        print("deadcells_workbench_percent_ok")
    }
}
