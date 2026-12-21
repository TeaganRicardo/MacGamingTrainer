import TrainerCore

enum DeadCellsWorkbenchPercent {
    static let cells = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "new enemy cell drops",
                                          percent: 100...2000, step: 100, reset: 100,
                                          binding: .init(valueID: "cellsMultiplier"))
    static let movement = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "normal movement speed",
                                              percent: 25...300, step: 1, reset: 100,
                                              binding: .init(valueID: "movementSpeed"))
    static let damage = TrainerPercentField(.cappedScale, encodedAs: .factor, basis: "eligible outgoing damage",
                                            percent: 25...300, step: 1, reset: 100,
                                            binding: .init(valueID: "damageMultiplier"))
}

/// The three workbench-only multiplier lanes share the same numeric
/// declarations for editor text, receipts and the existing diagnostic detail.
enum DeadCellsWorkbenchMultiplier: String, CaseIterable {
    case movementSpeed, damageMultiplier, cellsMultiplier

    var field: TrainerPercentField {
        switch self {
        case .movementSpeed: DeadCellsWorkbenchPercent.movement
        case .damageMultiplier: DeadCellsWorkbenchPercent.damage
        case .cellsMultiplier: DeadCellsWorkbenchPercent.cells
        }
    }

    var titleKey: String { "deadcells.field.\(rawValue)" }
    var helpKey: String { "deadcells.\(rawValue).help" }

    func receiptValue(_ result: [String: Any], liveOwner: (pid: Int32, runID: Int)?) -> Double? {
        if let liveOwner {
            guard result["connected"] as? Bool == true,
                  let live = result["live"] as? [String: Any], live["phase"] as? String == "ready",
                  live["pid"] as? Int32 == liveOwner.pid, live["runId"] as? Int == liveOwner.runID,
                  let rows = live["rows"] as? [[String: Any]] else { return nil }
            let matches = rows.filter { $0["id"] as? String == rawValue }
            guard matches.count == 1 else { return nil }
            return field.receiptFactor(matches[0]["value"])
        }
        let desired = result["desired"] as? [String: Any]
        return field.receiptFactor(desired?[rawValue])
    }
}
