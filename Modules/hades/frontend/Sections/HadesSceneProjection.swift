import Foundation
import TrainerCore

extension HadesModel {
    /// A new request is not by itself a new observation. If the completion
    /// marker was missed, a different owner on a playable read also suffices.
    struct RetiredScene {
        var scene: String
        var hero: String?
        var room: String?
        var loaded = false

        mutating func admits(_ state: HadesObservation) -> Bool {
            guard state.connected, let scene = state.scene else { return false }
            if scene == "main_menu" {
                self.scene = scene
                loaded = false
                return false
            }
            // Missing log markers: a live read that explicitly dropped the
            // old owners during loading also permits reuse on a *later* read.
            if scene == "loading", !state.heroReady, state.target == nil, state.world == nil {
                self.scene = scene
                loaded = true
                return false
            }
            guard state.status == nil || state.status == "ready",
                  scene == "run" || HadesScenePolicy(scene: scene).isHub,
                  state.heroReady, let newHero = state.target?.heroId, !newHero.isEmpty else { return false }
            let newRoom = state.world?.roomId
            if loaded { return true }
            // On Trainer startup the first stale snapshot is our baseline,
            // not proof that the player has left the menu.
            if let hero, !hero.isEmpty, hero != newHero { return true }
            if let room, !room.isEmpty, let newRoom, !newRoom.isEmpty, room != newRoom { return true }
            hero = newHero
            room = newRoom ?? room
            return false
        }
    }
}

/// The selected owner and the last visible sample are independent while a room loads.
struct HadesSceneProjection {
    let heroReady: Bool
    let resourcesReady: Bool
    let status: String
    let scene: String
    let roomName: String?
    let lastHero: HadesLastRuntimeObservation?
    let lastResources: [String: Double]?

    init(_ state: HadesObservation, waitingScene: String?, loaded: Bool, ownerRead: Bool,
         hadReadyResources: Bool, recovering: Bool, requiresTargetRestart: Bool) {
        let acceptsHero = state.connected && waitingScene == nil
            && state.scene != "main_menu" && state.scene != "loading"
        heroReady = acceptsHero && state.heroReady
        // A loaded save can be observed before the Hero. A retired room's
        // resourcesReady bit is not proof: wait for a separate post-load read.
        let freshSave = loaded && !state.heroReady && (ownerRead || hadReadyResources)
        resourcesReady = state.connected && state.scene != "main_menu" && state.resourcesReady == true
            && (waitingScene == nil || freshSave)
        if waitingScene != nil {
            status = "waiting"
        } else if recovering && !state.connected {
            status = "restart_required"
        } else if let decodedStatus = state.status, !decodedStatus.isEmpty {
            status = decodedStatus
        } else {
            status = state.connected
                ? (state.heroReady ? "ready" : "waiting")
                : (requiresTargetRestart ? "restart_required" : "disconnected")
        }
        scene = waitingScene ?? (state.scene?.isEmpty == false ? state.scene : nil) ?? "unknown"
        roomName = acceptsHero ? state.roomName : nil
        let last = waitingScene == nil ? state.lastRuntimeObservation : nil
        lastHero = state.connected && last?.heroReady == true ? last : nil
        lastResources = last?.resourcesReady == true ? last?.resources : nil
    }
}
