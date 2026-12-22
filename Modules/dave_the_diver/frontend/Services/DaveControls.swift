import Foundation
import Observation
import TrainerCore

extension DaveTheDiverModel {
    func featurePresentation(_ feature: TrainerCheatDefinition) -> TrainerFeaturePresentation {
        let issue = featureReason(feature.id)
        if feature.id == DaveShortcut.infiniteToolCharges.rawValue,
           let battery = switches[DaveShortcut.infiniteBattery.rawValue],
           let items = switches[DaveShortcut.infiniteItems.rawValue] {
            let desired = battery.enabled || items.enabled
            let obsActive = battery.active || items.active
            let canActivate = battery.available || items.available
            let pending = battery.isPending || items.isPending
            return TrainerFeaturePresentation(
                enabled: desired, supported: true, connected: connected, active: connected && obsActive,
                dormant: desired && !obsActive, activationPending: pending, canActivate: canActivate,
                canEditDesired: issue == nil, unavailableReason: issue)
        }
        return switches[feature.id]!.presentation(connected: connected, issue: issue)
    }
}

/// Unity can replace the room, player, equipment or service report while
/// the host is in the background and the process lifetime stays the same.
struct DaveScene: Equatable {
    let generation: UInt32
    let region: Int

    init?(_ payload: [String: Any]) {
        guard let raw = payload["generation"] as? Int, let generation = UInt32(exactly: raw),
              let region = payload["region"] as? Int, (0...3).contains(region) else { return nil }
        self.generation = generation
        self.region = region
    }

    var ready: Bool { region != 0 }
}

/// Per-row observation keeps an in-flight switch from disabling or repainting
/// the rest of the workbench. Only a verified snapshot can mark it active.
@MainActor @Observable
final class DaveSwitch {
    private(set) var desired = false
    private(set) var active = false
    private(set) var available = false
    private var pending: TrainerDesiredIntents<Bool>?
    var isPending: Bool { pending != nil }
    var enabled: Bool { pending?.visible ?? desired }

    func observe(desired: Bool?, available: Bool, active: Bool) {
        if let desired {
            if self.desired != desired { self.desired = desired }
            if pending != nil { pending?.acknowledged = desired }
        }
        if self.available != available { self.available = available }
        if self.active != active { self.active = active }
    }

    func enqueue(_ value: Bool) -> UUID {
        TrainerDesiredIntents.enqueue(value, in: &pending, acknowledged: desired)
    }

    func settle(_ id: UUID) {
        TrainerDesiredIntents.settle(id, in: &pending)
    }

    func discardPending() { pending = nil }

    func presentation(connected: Bool, issue: TrainerTextToken?) -> TrainerFeaturePresentation {
        TrainerFeaturePresentation(
            acknowledged: desired, pending: pending, connected: connected, observedActive: active,
            dormant: enabled && !active, canActivate: available, unavailableReason: issue)
    }
}

struct DaveRuntimeLog {
    private var previous: String?
    private static let reasons = ["scene", "owner", "protection", "weapon", "tool", "speed", "buffs", "control", "report"]
    private static let scenes = ["unavailable", "dive", "restaurant", "boat"]
    private static let issues: Set<String> = [
        "discovery", "restart", "recovery", "invalidSnapshot", "observation", "readback"
    ]

    // Log stable control names and readback transitions, never a raw reply,
    // a balance, a profile identity or an arbitrary string from the game.
    mutating func observation(_ payload: [String: Any]) -> String? {
        guard payload["connected"] as? Bool == true else {
            let issue = (payload["statusIssue"] as? String).flatMap { Self.issues.contains($0) ? $0 : nil }
            guard issue != nil || previous?.hasPrefix("DaveState scene=") == true else { return nil }
            let line = "DaveState disconnected cause=\(issue ?? "closed")"
            guard previous != line else { return nil }
            previous = line
            return line
        }
        let index = payload["region"] as? Int ?? 0
        let region = Self.scenes.indices.contains(index) ? Self.scenes[index] : "unavailable"
        let flags = payload["releases"] as? UInt32 ?? 0
        let reasons = Self.reasons.enumerated().compactMap { flags & (1 << $0.offset) != 0 ? $0.element : nil }
        let controls = Set(DaveTheDiverCheats.catalog.definitions.map(\.id))
        func ids(_ key: String) -> String {
            let list = Set(payload[key] as? [String] ?? []).intersection(controls)
            return list.sorted().joined(separator: ",")
        }
        let readings = payload["values"] as? [String: NSNumber] ?? [:]
        let tracked = region == "restaurant" ? ["wasabi"] : ["drones", "traps", "battery", "itemCount"]
        let supplies = tracked.map { id in
            let status = readings[id].map { $0.doubleValue > 0 ? "ready" : "empty" } ?? "absent"
            return "\(id)=\(status)"
        }.joined(separator: " ")
        let fishing = "frozen=\(payload["frozenFish"] as? UInt32 ?? 0) " +
            "removedStops=\(payload["removedStops"] as? UInt32 ?? 0)"
        let state = "DaveState scene=\(region) generation=\(payload["generation"] as? Int ?? 0) " +
            "desired=\(ids("desired")) active=\(ids("active")) locks=\(ids("locks")) " +
            "available=\(ids("available")) readOnly=\(ids("readOnly"))" +
            (region == "dive" ? " \(fishing) \(supplies)" : region == "restaurant" ? " \(supplies)" : "")
        guard previous != state || !reasons.isEmpty else { return nil }
        previous = state
        return state + (reasons.isEmpty ? "" : " released=\(reasons.joined(separator: ","))")
    }
}
