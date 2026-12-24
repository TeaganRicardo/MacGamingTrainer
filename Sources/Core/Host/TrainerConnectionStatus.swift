/// Common connection presentation is owned by Core. A game can contribute a
/// token only for its own distinct state (a particular scene or refusal).
package enum TrainerConnectionStatus: Hashable {
    case connected, disconnected, running, notRunning, notInstalled, incompatible
    case restartRequired, backendStopped, exiting, operable, awaitingScene, loading, mainMenu, inRun
    case module(TrainerTextToken)

    package var title: TrainerTextToken {
        let key: String
        switch self {
        case .connected: key = "host.connected"
        case .disconnected: key = "host.disconnected"
        case .running: key = "host.status.running"
        case .notRunning: key = "host.status.notRunning"
        case .notInstalled: key = "host.status.notInstalled"
        case .incompatible: key = "host.status.incompatible"
        case .restartRequired: key = "host.status.restartRequired"
        case .backendStopped: key = "host.status.backendStopped"
        case .exiting: key = "host.status.exiting"
        case .operable: key = "host.status.operable"
        case .awaitingScene: key = "host.status.awaitingScene"
        case .loading: key = "host.status.loading"
        case .mainMenu: key = "host.status.mainMenu"
        case .inRun: key = "host.status.run"
        case .module(let text): return text
        }
        return TrainerTextToken(key: key)
    }

    package enum DetailKind { case build, version }

    /// Preserve the module's observed identity (build number or bundle version).
    /// Read PID only when that identity makes it visible to the player.
    package static func detail(_ kind: DetailKind, value: String, pid: @autoclosure () -> Int?) -> TrainerTextToken {
        guard !value.isEmpty else { return .init(key: "host.status.awaitingDetect") }
        let (identityKey, processKey): (String, String) = switch kind {
        case .build: ("host.status.buildDetail", "host.status.buildDetailWithPID")
        case .version: ("host.status.versionDetail", "host.status.versionDetailWithPID")
        }
        guard let pid = pid() else { return .init(key: identityKey, arguments: [value]) }
        return .init(key: processKey, arguments: [value, String(pid)])
    }
}
