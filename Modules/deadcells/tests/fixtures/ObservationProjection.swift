
import Foundation

func projectObservation(_ input: [String: Any], catalog: DeadCellsLiveCatalog) -> [String: Any] {
    let pid = Int32(input["pid"] as! Int)
    var presenter = DeadCellsLivePresenter()
    var steps = [[String: Any]]()
    for step in input["steps"] as! [[String: Any]] {
        if step["reset"] as? Bool == true {
            presenter.reset()
            steps.append(["reset": true])
            continue
        }
        let tokens = (step["receipt"] as! String)
            .split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
        let sequence = UInt64(step["sequence"] as! Int)
        guard var observation = DeadCellsLiveObservation(tokens: tokens, sequence: sequence) else {
            steps.append(["observation": NSNull(), "payload": NSNull()])
            continue
        }
        if let ids = step["blueprintDiscovery"] as? [String] { observation.blueprintDiscovery = ids }
        let payload = presenter.confirmed(observation, pid: pid, catalog: catalog)
        steps.append([
            "outcome": observation.outcome, "detail": observation.detail,
            "observation": observation.confirmedJSON(pid: pid).map { $0 as Any } ?? NSNull(),
            "payload": payload.map { $0 as Any } ?? NSNull(),
        ])
    }
    let fields: [[Any]] = DeadCellsLiveFields.fields.map { field in
        [field.id, field.category, field.kind.rawValue,
         field.minimum.map { $0.json } ?? NSNull(), field.maximum.map { $0.json } ?? NSNull()]
    }
    let areaKills: [Any] = [
        DeadCellsLiveFields.areaKills.id, DeadCellsLiveFields.areaKills.category,
        DeadCellsLiveFields.areaKills.kind.rawValue, DeadCellsLiveFields.areaKills.minimum!.json,
        DeadCellsLiveFields.areaKills.maximum!.json,
    ]
    return ["fields": fields, "areaKills": areaKills, "editable": DeadCellsLiveFields.editableFields.sorted(),
            "steps": steps]
}
