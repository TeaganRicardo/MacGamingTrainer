import Foundation
import Observation
import TrainerCore

/// Live readback owned by the numeric workbench, independently of durable
/// feature settings and the loaded save's item inventory.
@MainActor @Observable
final class DaveTheDiverNumericState {
    private(set) var readings: [DaveValue: Double] = [:]
    private(set) var locked: Set<DaveValue> = []
    private(set) var readOnly: Set<DaveValue> = []
    private(set) var maxWasabi = 0.0
    private(set) var baseRounds = 0.0
    var expanded = false

    func retireObservation() {
        readings.removeAll()
        locked = []
        readOnly = []
        maxWasabi = 0
        baseRounds = 0
    }

    func applyObservation(_ payload: [String: Any], ready: Bool) {
        let wasabi = ready ? (payload["maxWasabi"] as? NSNumber)?.doubleValue ?? 0 : 0
        let rounds = ready ? (payload["baseRounds"] as? NSNumber)?.doubleValue ?? 0 : 0
        if maxWasabi != wasabi { maxWasabi = wasabi }
        if baseRounds != rounds { baseRounds = rounds }
        var next = [DaveValue: Double]()
        if ready, let values = payload["values"] as? [String: NSNumber] {
            for (name, raw) in values {
                guard let key = DaveValue(rawValue: name), raw.doubleValue.isFinite else { continue }
                next[key] = key.usesIntegers ? raw.doubleValue : DaveWorkbenchPercent.reading(raw)
            }
        }
        if readings != next { readings = next }
        func fields(_ key: String) -> Set<DaveValue> {
            Set((payload[key] as? [String] ?? []).compactMap(DaveValue.init(rawValue:))).intersection(next.keys)
        }
        let protected = fields("readOnly")
        let locks = fields("locks").subtracting(protected)
        if locked != locks { locked = locks }
        if readOnly != protected { readOnly = protected }
    }
}
