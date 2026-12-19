// Generated from commands.json. Do not edit.
import Foundation
import TrainerCore

enum DaveTheDiverCommand: String, TrainerCommandContract {
    case status = "status"
    case diagnostics = "diagnostics"

    var timeout: TimeInterval {
        return 6.0
    }

    var supportsOfflineIntent: Bool {
        return false
    }

    var requiresTargetOwnership: Bool {
        return false
    }

    private var baseRequiresTrustedTarget: Bool {
        return false
    }

    func offlineIntent(connected: Bool) -> Bool {
        !connected && supportsOfflineIntent
    }

    func requiresTrustedTarget(connected: Bool) -> Bool {
        baseRequiresTrustedTarget && !offlineIntent(connected: connected)
    }
}
