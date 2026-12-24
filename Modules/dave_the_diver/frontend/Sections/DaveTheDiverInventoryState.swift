import Foundation
import Observation

/// Loaded-save actions and item counts. An absent store is not an empty store.
/// The coordinator schedules reads and admits writes using the recorded scene.
@MainActor @Observable
final class DaveTheDiverInventoryState {
    private(set) var actions: Set<String> = []
    private(set) var counts: [String: [String: Int]] = [:]
    @ObservationIgnored private(set) var itemScene: UInt32?
    @ObservationIgnored private(set) var stale = true
    @ObservationIgnored private(set) var reading = false
    var search = ""

    func retireObservation() {
        actions = []
        counts = [:]
        itemScene = nil
        stale = true
    }

    func applyCounts(_ payload: [String: Any]) {
        if let items = payload["items"] as? [String: [String: Int]], counts != items { counts = items }
        if let update = payload["itemUpdate"] as? [String: Any], let store = update["store"] as? String,
           let item = update["item"] as? Int, let count = update["count"] as? Int {
            counts[store]?[String(item)] = count
        }
    }

    /// Returns whether the loaded store now needs an independent read.
    func applyObservation(_ payload: [String: Any], connected: Bool, sceneChanged: Bool) -> Bool {
        let work = connected ? Set(payload["actions"] as? [String] ?? []) : []
        if actions != work { actions = work }
        if sceneChanged || !work.contains("storage") { stale = true }
        if !work.contains("storage") {
            if !counts.isEmpty { counts = [:] }
            return false
        }
        return stale
    }

    func markStale() { stale = true }

    func beginRead() {
        stale = false
        reading = true
    }

    func acknowledgeRead(hasItems: Bool, generation: UInt32?) {
        if hasItems { itemScene = generation } else { stale = true }
    }

    func finishRead() { reading = false }

    func suppressRetry() { stale = false }
}
