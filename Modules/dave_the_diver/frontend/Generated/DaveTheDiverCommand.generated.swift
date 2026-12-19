// Generated from commands.json. Do not edit.
import Foundation
import TrainerCore

enum DaveTheDiverCommand: String, TrainerCommandContract {
    case status = "status"
    case diagnostics = "diagnostics"
    case connect = "connect"
    case disconnect = "disconnect"
    case setFeature = "set_feature"

    var timeout: TimeInterval {
        return 6.0
    }

    var supportsOfflineIntent: Bool {
        return false
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .connect, .disconnect, .setFeature: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .status, .diagnostics: return false
        default: return true
        }
    }

    func offlineIntent(connected: Bool) -> Bool {
        !connected && supportsOfflineIntent
    }

    func requiresTrustedTarget(connected: Bool) -> Bool {
        baseRequiresTrustedTarget && !offlineIntent(connected: connected)
    }
}
