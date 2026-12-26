import CoreFoundation
import Foundation
import TrainerCore
import XCTest
@testable import DeadCellsPercentFixture

final class DeadCellsPreferenceTestsLegacy: XCTestCase {
    func testEachMultiplierRequiresItsOwnExactReceiptAndLiveOwner() throws {
        func result(_ json: String) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        }
        let desired = try result(#"{"desired":{"movementSpeed":1.25,"damageMultiplier":2.675,"cellsMultiplier":2}}"#)
        let fields: [(DeadCellsWorkbenchMultiplier, Double, String)] = [
            (.movementSpeed, 1.25, "125%"), (.damageMultiplier, 2.675, "267.5%"), (.cellsMultiplier, 2, "200%"),
        ]
        for (field, factor, expected) in fields {
            XCTAssertEqual(field.receiptValue(desired, liveOwner: nil), factor)
            XCTAssertEqual(field.field.display(factor), expected)
            XCTAssertNil(field.receiptValue(desired, liveOwner: (1234, 12)))
            XCTAssertNil(field.receiptValue(["desired": [field.rawValue: true]], liveOwner: nil))
            XCTAssertNil(field.receiptValue(["desired": [field.rawValue: "1.25"]], liveOwner: nil))
            XCTAssertNil(field.receiptValue(["desired": [:]], liveOwner: nil))
        }
        let applied = try result(#"{"connected":true,"live":{"phase":"ready","pid":1234,"runId":12,"rows":[{"id":"movementSpeed","value":1.25},{"id":"damageMultiplier","value":2.675},{"id":"cellsMultiplier","value":2}]}}"#)
        for (field, factor, _) in fields {
            XCTAssertEqual(field.receiptValue(applied, liveOwner: (1234, 12)), factor)
            XCTAssertNil(field.receiptValue(applied, liveOwner: (1235, 12)))
            XCTAssertNil(field.receiptValue(applied, liveOwner: (1234, 13)))
        }
        let ambiguous = try result(#"{"connected":true,"live":{"phase":"ready","pid":1234,"runId":12,"rows":[{"id":"movementSpeed","value":1.25},{"id":"movementSpeed","value":1.25}]}}"#)
        XCTAssertNil(DeadCellsWorkbenchMultiplier.movementSpeed.receiptValue(ambiguous, liveOwner: (1234, 12)))
        print("deadcells_workbench_multiplier_receipt_lanes_ok")
    }

    func testOfflineNumericSchemaAndHistoricalPreferences() throws {
        let controls = [("movementSpeed", DeadCellsWorkbenchPercent.movement),
                        ("damageMultiplier", DeadCellsWorkbenchPercent.damage),
                        ("cellsMultiplier", DeadCellsWorkbenchPercent.cells)]
        let nativeChances: [String: NumericCatalogUnit] = [
            "equipmentDropChance": .nativeIntegerProbability, "extraFoodDropChance": .nativeIntegerProbability,
            "extraGemDropChance": .nativeIntegerProbability, "blueprintDropChance": .nativeIntegerProbability,
        ]
        let actualChances = Set(DeadCellsCheats.runSettings.map(\.id))
        XCTAssertTrue(actualChances == Set(nativeChances.keys),
                     "deadcells: occurrence inventory; expected \(nativeChances.keys.sorted()), got \(actualChances.sorted())")
        let percent = Dictionary(uniqueKeysWithValues: controls + [("gameSpeed", .wholeGameSpeed)])
        let host = DeadCellsCheats.catalog
        checkNumericCatalog("deadcells", host, percent: percent, other: nativeChances)
        let hostSettings = Set(host.definitions(ofKind: .value).map(\.id))
        let workerSettings = Set(DeadCellsPreferences.defaults.compactMap { key, raw -> String? in
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return key
        })
        XCTAssertTrue(hostSettings == workerSettings,
                     "deadcells: numeric settings; Host \(hostSettings.sorted()), Worker \(workerSettings.sorted()).")
        var preferences = DeadCellsPreferences()
        for id in nativeChances.keys.sorted() {
            XCTAssertTrue(preferences.desired[id] as? Int == -1, "\(id): missing native default")
            _ = try preferences.set(["feature": id, "value": 0])
            XCTAssertTrue(preferences.desired[id] as? Int == 0, "\(id): zero was conflated with native")
            _ = try preferences.set(["feature": id, "value": -1])
            XCTAssertTrue(preferences.desired[id] as? Int == -1, "\(id): native was not restored")
        }
        let move = try DeadCellsWorkbenchPercent.movement.parse("150%")
        _ = try preferences.set(["feature": "movementSpeed", "value": move])
        XCTAssertTrue(preferences.desired["movementSpeed"] as? Double == 1.5)
        for (id, wrong) in [("movementSpeed", 150.0), ("cellsMultiplier", 1.5)] {
            do {
                _ = try preferences.set(["feature": id, "value": wrong])
                XCTFail("deadcells: \(id) accepted \(wrong) in its stored units")
            } catch let error as WorkerFailure {
                XCTAssertTrue(error.code == "invalid_value")
            }
        }
        for (id, field) in controls {
            XCTAssertTrue(field.binding?.valueID == id && field.binding?.toggleID == nil)
        }
        for field in [DeadCellsWorkbenchPercent.movement, DeadCellsWorkbenchPercent.damage] {
            for (input, encoded) in [("25%", 0.25), ("", 1), ("125%", 1.25), ("300%", 3)] {
                let actual = try field.parse(input)
                XCTAssertTrue(actual == encoded)
                if !input.isEmpty { XCTAssertTrue(field.display(encoded) == input) }
            }
            for text in ["24%", "125.5%", "301%", "2×"] { XCTAssertTrue((try? field.parse(text)) == nil) }
            XCTAssertTrue(field.display(1.125) == "112.5%")
            XCTAssertTrue(field.display(2.675) == "267.5%")
        }
        let cells = DeadCellsWorkbenchPercent.cells
        for (input, encoded) in [("", 1), ("100%", 1), ("200%", 2), ("2000%", 20)] {
            let actual = try cells.parse(input)
            XCTAssertTrue(Int(exactly: actual) == encoded)
        }
        for text in ["99%", "150%", "2100%"] { XCTAssertTrue((try? cells.parse(text)) == nil) }
        var migrated = Dictionary(uniqueKeysWithValues: controls)
        migrated["gameSpeed"] = .wholeGameSpeed
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let matrix = root.appendingPathComponent("tests/fixtures/percent_migration_paths.tsv").path
        try checkWorkbenchMatrix("deadcells", fields: migrated, matrixPath: matrix)
        try checkHistoricalPercentPreferences()
        print("deadcells_workbench_percent_ok")
    }
}
