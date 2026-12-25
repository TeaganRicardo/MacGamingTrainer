import Foundation
import Observation
import TrainerCore

/// Desired intents are durable settings; live availability and activity
/// belong to the current target observation. Retiring one must not reset the
/// other, and the displayed pending target is never a Worker receipt.
@MainActor @Observable
final class DaveTheDiverFeatureState {
    private(set) var active: Set<String> = []
    private(set) var available: Set<String> = []
    let switches = Dictionary(uniqueKeysWithValues: DaveTheDiverCheats.toggles.map { ($0.id, DaveSwitch()) })
    private var acknowledgedSpeed: Double = 1
    private var pendingSpeed: TrainerDesiredIntents<Double>?
    var desiredSpeed: Double { pendingSpeed?.visible ?? acknowledgedSpeed }
    private(set) var acknowledgedRates: [DaveGain: Double] = [:]
    private var pendingRates: [DaveGain: TrainerDesiredIntents<Double>] = [:]
    private(set) var settingsAvailable = true

    func enqueueSpeed(_ value: Double) -> UUID {
        TrainerDesiredIntents.enqueue(value, in: &pendingSpeed, acknowledged: acknowledgedSpeed)
    }

    func settleSpeed(_ id: UUID) { TrainerDesiredIntents.settle(id, in: &pendingSpeed) }

    func rate(_ gain: DaveGain) -> Double {
        pendingRates[gain]?.visible ?? acknowledgedRates[gain] ?? 2
    }

    func enqueueRate(_ gain: DaveGain, _ value: Double) -> UUID {
        TrainerDesiredIntents.enqueue(value, in: &pendingRates[gain], acknowledged: rate(gain))
    }

    func settleRate(_ gain: DaveGain, id: UUID) {
        TrainerDesiredIntents.settle(id, in: &pendingRates[gain])
    }

    func retireObservation() {
        available = []
        active = []
        for control in switches.values { control.observe(desired: nil, available: false, active: false) }
    }

    func discardPending() {
        pendingSpeed = nil
        pendingRates = [:]
        for control in switches.values { control.discardPending() }
    }

    func applyDesired(_ payload: [String: Any]) {
        if let enabled = payload["settingsAvailable"] as? Bool, settingsAvailable != enabled { settingsAvailable = enabled }
        if let raw = payload["desiredSpeed"] as? NSNumber, let rate = DaveWorkbenchPercent.reading(raw),
           DaveWorkbenchPercent.encodedBounds(.gameSpeed, active: active).contains(rate), rate != acknowledgedSpeed {
            acknowledgedSpeed = rate
            pendingSpeed?.acknowledged = rate
        }
        for (name, raw) in payload["desiredRates"] as? [String: NSNumber] ?? [:] {
            guard let gain = DaveGain(rawValue: name), let rate = DaveWorkbenchPercent.reading(raw),
                  rate != acknowledgedRates[gain] else { continue }
            acknowledgedRates[gain] = rate
            pendingRates[gain]?.acknowledged = rate
        }
    }

    @discardableResult
    func applyObservation(_ payload: [String: Any], connected: Bool, ready: Bool) -> Bool {
        let reported = connected ? Set(payload["available"] as? [String] ?? []) : []
        let capabilities = ready ? reported : reported.intersection(DaveTheDiverCheats.everywhere)
        let running = Set(payload["active"] as? [String] ?? []).intersection(capabilities)
        let changed = capabilities != available || running != active
        if capabilities != available { available = capabilities }
        if running != active { active = running }
        return changed
    }

    func observeSwitches(_ payload: [String: Any]) {
        let desired = (payload["desired"] as? [String]).map(Set.init)
        guard desired != nil || payload["connected"] != nil else { return }
        for (id, control) in switches {
            control.observe(desired: desired?.contains(id), available: available.contains(id), active: active.contains(id))
        }
    }
}
