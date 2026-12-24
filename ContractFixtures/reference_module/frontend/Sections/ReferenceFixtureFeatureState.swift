import Foundation
import Observation
import TrainerCore

/// Desired intent belongs to the feature section; it is not a numeric
/// observation and may remain editable offline.
@MainActor @Observable
final class ReferenceFixtureFeatureState {
    private(set) var enabled = false
    private(set) var active = false
    private(set) var pending: TrainerDesiredIntents<Bool>?
    var visible: Bool { pending?.visible ?? enabled }

    func enqueue(_ value: Bool) -> UUID {
        TrainerDesiredIntents.enqueue(value, in: &pending, acknowledged: enabled)
    }

    func settle(_ id: UUID) { TrainerDesiredIntents.settle(id, in: &pending) }

    func observe(_ value: Bool) { enabled = value }

    func applyObservation(_ payload: [String: Any], connected: Bool) {
        if let active = payload["active"] as? Bool { self.active = connected && active }
        if !connected { active = false }
        if let enabled = payload["enabled"] as? Bool { self.enabled = enabled }
    }

    func backendStopped() {
        enabled = false
        active = false
        pending = nil
    }
}
