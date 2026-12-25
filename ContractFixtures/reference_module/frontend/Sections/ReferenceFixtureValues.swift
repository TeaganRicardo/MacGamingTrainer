import Observation
import TrainerCore

/// Reference live numeric observations and draft ownership. A connection or
/// target reset retires only observations and advances its edit barrier.
@MainActor @Observable
final class ReferenceFixtureValues {
    enum MetricEdit {
        case gold(Int)
        case percent(ReferencePercent, Double)
    }

    private(set) var gold: Int?
    private(set) var percentObservations: [ReferencePercent: Double] = [:]
    private(set) var editGeneration: UInt64 = 0
    var metricRefresh: TrainerRefreshEdit<MetricEdit>?

    func advanceEditGeneration() { editGeneration &+= 1 }

    func retireObservation() {
        percentObservations.removeAll()
        advanceEditGeneration()
        gold = nil
    }

    func applyObservation(_ payload: [String: Any], connected: Bool) {
        for field in ReferencePercent.allCases {
            if let value = payload[field.definition.id] as? Double { percentObservations[field] = value }
        }
        if connected, let gold = payload["gold"] as? Int { self.gold = gold }
    }
}
