import Foundation

extension HadesColdConnect.Observation {
    /// Project a single receipt. A missing room, world or trait list never
    /// borrows anything from the previous run, Hero or save slot.
    func sceneReply() -> WorkerReply {
        var state = fields
        // A gain delta classifies this one receipt, not a persistent status field.
        state.removeValue(forKey: "gained")
        state["connected"] = true
        state["pid"] = pid
        state["target"] = ["heroId": heroID]
        for key in ["healthLock", "moneyLock", "rerollsLock"] {
            if state[key + "ed"] as? Bool != true { state[key] = NSNull() }
        }
        for key in ["fishingChance", "chaosGateChance"] where state[key] == nil { state[key] = NSNull() }
        for key in ["features", "activeFeatures", "dormantFeatures"] {
            guard let values = fields[key] as? [String: Any] else { continue }
            var canonical = [String: Any]()
            for (name, value) in values {
                let id = HadesPreferences.aliases[name] ?? name
                if HadesPreferences.featureKeys.contains(id) { canonical[id] = value }
            }
            state[key] = canonical
        }
        return WorkerReply(state, target: ["kind": "process", "pid": pid])
    }

    /// Scene-specific checks only. Installation, transport and speed checks
    /// require independent evidence from their owners.
    var sceneChecks: [[String: Any]] {
        let known = ["house", "courtyard", "run", "loading", "main_menu"].contains(scene)
        let label = known ? "hades.scene." + scene : "hades.scene.unknown"
        var location: [String: Any] = ["id": "currentScene", "name": "hades.diagnostics.check.currentScene",
                                       "ok": ["house", "courtyard", "run"].contains(scene), "detail": label]
        if !known { location["status"] = "unknown" }
        if let room = fields["roomName"] as? String, !room.isEmpty {
            location["detail"] = "hades.diagnostics.detail.sceneWithRoom"
            location["detailArguments"] = [label, room]
        }
        var hero: [String: Any] = ["id": "hero", "name": "hades.diagnostics.hero", "ok": !heroID.isEmpty,
                                   "detail": heroID.isEmpty ? "hades.diagnostics.detail.notAvailable" : heroID]
        if heroID.isEmpty { hero["status"] = "unknown" }
        return [location, hero]
    }
}
