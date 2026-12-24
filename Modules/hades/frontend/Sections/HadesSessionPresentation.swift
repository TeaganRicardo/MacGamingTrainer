import Foundation
import TrainerCore

extension HadesModel {
    // Busy describes a request; backend access describes which controls the
    // user may actually use. Offline controls observe only the latter.
    struct BackendAccess: Equatable {
        let admission: TrainerBackendAdmission
        let requiresExplicitReconnect: Bool
        let isStartFailure: Bool

        var available: Bool { admission.backendAvailable }
        var protocolCompatible: Bool { admission.protocolCompatible }
        var requiresTargetRestart: Bool { admission.requiresTargetRestart }

        init(_ status: TrainerBackendStatus) {
            admission = status.admission
            requiresExplicitReconnect = ["outcome_unknown", "restart_required", "debugger_protocol", "debugger_lost"]
                .contains(status.errorCode)
            isStartFailure = status.isStartFailure
        }
    }

    var backendAvailable: Bool { backendAccess.available }
    var operation: TrainerTextToken { backendStatus.operation }
    /// Backend-owned tools, such as Save documents, stay usable while a request runs.
    var canUseBackend: Bool { backendAvailable && backendAccess.protocolCompatible }
    var hostActionsEnabled: Bool { canUseBackend && !busy && pendingBlockingRequests == 0 }
    /// An activation probe can be in flight. The session still serializes
    /// commands and rechecks the target at dispatch.
    var canAcceptRuntimeAction: Bool {
        !blocksFollowingAction && pendingBlockingRequests == 0 && !backendAccess.requiresTargetRestart
    }
    // Sections observe only changes in durable eligibility. The native
    // controls which compete for the worker also observe the temporary
    // input barrier. This is deliberately not a computed "busy && ..." in
    // every row: that would still subscribe every section to every edit.
    var hostActionPause: TrainerActionPause? { settingPause }

    enum Availability { case admission, presentation }
    func permitsAction(_ use: Availability, repeatable: Bool = false) -> Bool {
        guard use == .presentation else { return repeatable ? canQueueAnotherSpawn : canAcceptRuntimeAction }
        guard !backendAccess.requiresTargetRestart else { return false }
        return !settingPause.visiblyBlocked || (repeatable && canQueueAnotherSpawn)
    }

    var canQueueAnotherSpawn: Bool {
        !backendAccess.requiresTargetRestart && (
            canAcceptRuntimeAction || (
                pendingRepeatableSpawns > 0 && pendingRepeatableSpawns == pendingBlockingRequests
            )
        )
    }
    static let workbenchUnavailable = TrainerTextToken(key: "hades.workbench.unavailable")

    /// Durable edits are allowed without a running game, but not from a
    /// second Host instance. Core still enforces that lease on transport.
    var intentUnavailableReason: TrainerTextToken? {
        if let issue = backendAccess.admission.issue(for: HadesCommand.setFeature, connected: connected) {
            return issue
        }
        if backendAccess.requiresExplicitReconnect && (connected || !backendAccess.requiresTargetRestart) {
            return Self.workbenchUnavailable
        }
        return nil
    }
    var canEditIntent: Bool { intentUnavailableReason == nil }
    var liveEditUnavailableReason: TrainerTextToken? {
        if let reason = intentUnavailableReason { return reason }
        if !connected { return TrainerTextToken(key: "hades.error.notConnected") }
        return heroReady ? nil : TrainerTextToken(key: "hades.error.heroNotReady")
    }
    var canMutate: Bool { liveEditUnavailableReason == nil }
    /// Speed belongs to the attached process, independently of the Hero and room.
    var gameSpeedDraftGeneration: UInt64 { profileDraftGeneration &+ speedTargetDraftGeneration }
    /// The House and the Courtyard keep the ended run's CurrentRun until the next run starts.
    var scenePolicy: HadesScenePolicy { HadesScenePolicy(scene: scene) }
    var isHubScene: Bool { scenePolicy.isHub }
    var requiresTargetRestart: Bool { backendAccess.requiresTargetRestart }
    var currentLaunch: TrainerTargetObservation { services.targetObservation }

    func showWorkbenchSection(_ section: HadesWorkbenchSection) {
        if section == .values { values.numericControlsExpanded = true }
        workbenchSearch = ""
    }

    private var needsGameRestart: Bool {
        backendAccess.requiresTargetRestart || recoveryText != nil || status == "restart_required"
    }

    var primaryConnectionAction: TrainerHostPrimaryActionState? {
        guard !connected, !exiting, backendAvailable, needsGameRestart, currentLaunch.isRunning else { return nil }
        return .action(title: .init(key: "hades.action.retryAfterRestart"), enabled: true,
                       help: .init(key: "hades.error.restartRequired"))
    }

    var statusTitle: TrainerTextToken {
        if exiting { return TrainerTextToken(key: "hades.manage.exiting") }
        if backendAccess.isStartFailure || !backendAvailable {
            return TrainerTextToken(key: "hades.status.backendStopped")
        }
        if needsGameRestart {
            return TrainerTextToken(key: showsLastRuntimeObservation
                ? "hades.status.restartRequiredLastObserved" : "hades.status.restartRequired")
        }
        switch status {
        case "ready":
            switch scene {
            case "house": return TrainerTextToken(key: "hades.status.house")
            case "courtyard": return TrainerTextToken(key: "hades.status.courtyard")
            case "run": return TrainerTextToken(key: "hades.status.run")
            default: return TrainerTextToken(key: "hades.status.operable")
            }
        case "waiting":
            switch scene {
            case "loading": return TrainerTextToken(key: "hades.status.loading")
            case "main_menu": return TrainerTextToken(key: "hades.status.mainMenu")
            default: return TrainerTextToken(key: "hades.status.awaitingScene")
            }
        case "not_running": return TrainerTextToken(key: "hades.status.notRunning")
        case "not_installed": return TrainerTextToken(key: "hades.status.notInstalled")
        case "incompatible": return TrainerTextToken(key: "hades.status.incompatible")
        case "backend_stopped": return TrainerTextToken(key: "hades.status.backendStopped")
        case "disconnected": return TrainerTextToken(key: "hades.status.disconnected")
        default: return TrainerTextToken(key: status)
        }
    }
    var connectionDetailText: TrainerTextToken {
        guard !version.isEmpty else {
            return TrainerTextToken(key: "hades.status.awaitingDetect")
        }
        guard let pid else {
            return TrainerTextToken(key: "hades.status.versionDetail", arguments: [version])
        }
        return TrainerTextToken(key: "hades.status.detailWithPID", arguments: [version, String(pid)])
    }
}
