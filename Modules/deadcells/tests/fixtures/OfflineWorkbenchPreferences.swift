import Foundation

func checkHistoricalPercentPreferences() throws {
    var legacy = DeadCellsPreferences.defaults
    legacy["movementSpeed"] = 1.125
    legacy["damageMultiplier"] = 2.675
    legacy["cellsMultiplier"] = 2

    func expectHistorical(_ desired: [String: Any]) {
        precondition(desired["movementSpeed"] as? Double == 1.12,
                     "rounding a pre-scaled product or rounding ties away would change 1.125")
        precondition(desired["damageMultiplier"] as? Double == 2.67,
                     "rounding an intermediate product would change 2.675")
        precondition(desired["cellsMultiplier"] as? Int == 2)
    }

    expectHistorical(try DeadCellsPreferences.normalizeProfile(legacy, version: 1))
    var preferences = DeadCellsPreferences()
    _ = try preferences.restore(legacy)
    expectHistorical(preferences.desired)
    precondition(!preferences.preferencesPending, "passive restoration scheduled a new change")
    expectHistorical(preferences.observation().payload["desired"] as! [String: Any])
    precondition(!preferences.preferencesPending, "observation scheduled a new change")

    for (feature, value) in [("movementSpeed", 1.25), ("damageMultiplier", 1.25)] {
        let reply = try preferences.set(["feature": feature, "value": value])
        let desired = reply.payload["desired"] as! [String: Any]
        precondition(desired[feature] as? Double == 1.25)
    }
    do {
        _ = try preferences.set(["feature": "cellsMultiplier", "value": 1.5])
        fatalError("accepted a fractional count factor")
    } catch let error as WorkerFailure {
        precondition(error.code == "invalid_value")
        precondition(preferences.desired["cellsMultiplier"] as? Int == 2)
    }
    print("deadcells_offline_historical_percent_rounding_ok")
}
