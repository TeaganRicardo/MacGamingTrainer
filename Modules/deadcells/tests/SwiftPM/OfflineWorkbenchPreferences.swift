import Foundation
import XCTest

func checkHistoricalPercentPreferences() throws {
    var legacy = DeadCellsPreferences.defaults.filter { !$0.key.hasSuffix("Locked") }
    legacy["movementSpeed"] = 1.125
    legacy["damageMultiplier"] = 2.675
    legacy["cellsMultiplier"] = 2

    func expectHistorical(_ desired: [String: Any]) {
        XCTAssertTrue(desired["movementSpeed"] as? Double == 1.12,
                     "rounding a pre-scaled product or rounding ties away would change 1.125")
        XCTAssertTrue(desired["damageMultiplier"] as? Double == 2.67,
                     "rounding an intermediate product would change 2.675")
        XCTAssertTrue(desired["cellsMultiplier"] as? Int == 2)
    }

    for version in [1, 2] {
        let migrated = try DeadCellsPreferences.normalizeProfile(legacy, version: version)
        expectHistorical(migrated)
        for name in DeadCellsMetricLocks.factors { XCTAssertEqual(migrated[name + "Locked"] as? Bool, true) }
        XCTAssertThrowsError(try DeadCellsPreferences.normalizeProfile(migrated, version: version))
    }
    XCTAssertThrowsError(try DeadCellsPreferences.normalizeProfile(legacy, version: 3))
    var preferences = DeadCellsPreferences()
    _ = try preferences.restore(legacy)
    expectHistorical(preferences.desired)
    XCTAssertTrue(!preferences.preferencesPending, "passive restoration scheduled a new change")
    expectHistorical(preferences.observation().payload["desired"] as! [String: Any])
    XCTAssertTrue(!preferences.preferencesPending, "observation scheduled a new change")

    for (feature, value) in [("movementSpeed", 1.25), ("damageMultiplier", 1.25)] {
        let reply = try preferences.set(["feature": feature, "value": value])
        let desired = reply.payload["desired"] as! [String: Any]
        XCTAssertTrue(desired[feature] as? Double == 1.25)
    }
    do {
        _ = try preferences.set(["feature": "cellsMultiplier", "value": 1.5])
        XCTFail("accepted a fractional count factor")
    } catch let error as WorkerFailure {
        XCTAssertTrue(error.code == "invalid_value")
        XCTAssertTrue(preferences.desired["cellsMultiplier"] as? Int == 2)
    }
    print("deadcells_offline_historical_percent_rounding_ok")
}
