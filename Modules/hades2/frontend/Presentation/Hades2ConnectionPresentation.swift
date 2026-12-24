import TrainerCore

@MainActor
enum Hades2ConnectionPresentation {
    // Read observable inputs only in branches where they affect the presentation.
    static func state(
        status: @autoclosure () -> String,
        scene: @autoclosure () -> String,
        exiting: Bool,
        startFailed: @autoclosure () -> Bool
    ) -> TrainerConnectionStatus {
        if exiting { return .exiting }
        if startFailed() {
            return .backendStopped
        }
        let currentStatus = status()
        switch currentStatus {
        case "ready":
            let currentScene = scene()
            if currentScene == "crossroads" { return .module(.init(key: "hades2.status.crossroads")) }
            if currentScene == "run" { return .inRun }
            return .operable
        case "waiting":
            let currentScene = scene()
            if currentScene == "loading" { return .loading }
            if currentScene == "main_menu" { return .mainMenu }
            return .awaitingScene
        case "not_running": return .notRunning
        case "not_installed": return .notInstalled
        case "incompatible": return .incompatible
        case "restart_required": return .restartRequired
        case "backend_stopped": return .backendStopped
        case "disconnected": return .disconnected
        // An unknown status is backend-owned machine identity, not copy, so it
        // is reported as-is instead of being looked up as a presentation key.
        default: return .module(.init(key: currentStatus))
        }
    }
}
