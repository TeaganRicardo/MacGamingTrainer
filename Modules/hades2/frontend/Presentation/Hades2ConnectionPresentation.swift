import TrainerCore

@MainActor
enum Hades2ConnectionPresentation {
    // Read observable inputs only in branches where they affect the presentation.
    /// Version plus PID as one token. An undetected version is its own key so
    /// the awaiting-detection state survives a language switch.
    static func detail(version: String, pid: @autoclosure () -> Int?) -> Hades2Presentation.Text {
        guard !version.isEmpty else {
            return Hades2Presentation.token("hades2.status.awaitingDetect")
        }
        guard let pid = pid() else {
            return Hades2Presentation.token("hades2.status.versionDetail", arguments: [version])
        }
        return Hades2Presentation.token("hades2.status.detailWithPID", arguments: [version, String(pid)])
    }

    /// Language-neutral status key. The Host renders it, so switching language
    /// updates the connection card without a backend round trip.
    static func title(
        status: @autoclosure () -> String,
        scene: @autoclosure () -> String,
        exiting: Bool,
        startFailed: @autoclosure () -> Bool
    ) -> Hades2Presentation.Text {
        if exiting { return Hades2Presentation.token("hades2.manage.exiting") }
        if startFailed() {
            return Hades2Presentation.token("hades2.status.backendStopped")
        }
        let currentStatus = status()
        switch currentStatus {
        case "ready":
            let currentScene = scene()
            if currentScene == "crossroads" { return Hades2Presentation.token("hades2.status.crossroads") }
            if currentScene == "run" { return Hades2Presentation.token("hades2.status.run") }
            return Hades2Presentation.token("hades2.status.operable")
        case "waiting":
            let currentScene = scene()
            if currentScene == "loading" { return Hades2Presentation.token("hades2.status.loading") }
            if currentScene == "main_menu" { return Hades2Presentation.token("hades2.status.mainMenu") }
            return Hades2Presentation.token("hades2.status.awaitingScene")
        case "not_running": return Hades2Presentation.token("hades2.status.notRunning")
        case "not_installed": return Hades2Presentation.token("hades2.status.notInstalled")
        case "incompatible": return Hades2Presentation.token("hades2.status.incompatible")
        case "restart_required": return Hades2Presentation.token("hades2.status.restartRequired")
        case "backend_stopped": return Hades2Presentation.token("hades2.status.backendStopped")
        case "disconnected": return Hades2Presentation.token("hades2.status.disconnected")
        // An unknown status is backend-owned machine identity, not copy, so it
        // is reported as-is instead of being looked up as a presentation key.
        default: return TrainerTextToken(key: currentStatus)
        }
    }
}
