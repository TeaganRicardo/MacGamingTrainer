import TrainerCore

extension DaveTheDiverModel {
    /// Persistent blockers only. A transient refusal or a normal disconnected
    /// state stays in the original feedback/connection channel.
    var hostCurrentIssues: [TrainerCurrentIssue] {
        var issues: [TrainerCurrentIssue] = []
        // Core owns the target-restart admission fence; the module only
        // reports a worker-detected restart requirement when Core has not.
        if restartRequired && !admission.requiresTargetRestart {
            issues.append(.init(id: "daveTheDiver.restartRequired", text: .init(key: "host.status.restartRequired")))
        }
        if !settingsAvailable {
            issues.append(.init(id: "daveTheDiver.settingsUnavailable",
                                text: .init(key: "daveTheDiver.status.settings")))
        }
        switch preparation {
        case "conflict", "repair":
            issues.append(.init(id: "daveTheDiver.preparation",
                                text: .init(key: "daveTheDiver.status.conflict")))
        case "newer":
            issues.append(.init(id: "daveTheDiver.preparation",
                                text: .init(key: "daveTheDiver.status.newerBackupRecord")))
        default: break
        }
        return issues
    }
}
