// Generated from commands.json. Do not edit.
import Foundation
import TrainerCore

enum DaveTheDiverCommand: String, TrainerCommandContract {
    case status = "status"
    case diagnostics = "diagnostics"
    case prepare = "prepare"
    case restore = "restore"
    case launch = "launch"
    case connect = "connect"
    case disconnect = "disconnect"
    case disableAll = "disable_all"
    case setValue = "set_value"
    case setFeature = "set_feature"

    var timeout: TimeInterval {
        switch self {
        case .prepare: return 30.0
        case .restore: return 30.0
        case .launch: return 15.0
        default: return 6.0
        }
    }

    var supportsOfflineIntent: Bool {
        return false
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .prepare, .restore, .launch, .connect, .disconnect, .disableAll, .setValue, .setFeature: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .status, .diagnostics, .launch: return false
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
