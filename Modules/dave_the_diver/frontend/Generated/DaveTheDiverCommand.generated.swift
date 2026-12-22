// Generated from commands.json. Do not edit.
import Foundation
import TrainerCore

enum DaveTheDiverCommand: String, TrainerCommandContract {
    case status = "status"
    case observeScene = "observe_scene"
    case diagnostics = "diagnostics"
    case prepare = "prepare"
    case restore = "restore"
    case launch = "launch"
    case connect = "connect"
    case disconnect = "disconnect"
    case disableAll = "disable_all"
    case resetDesired = "reset_desired"
    case setValue = "set_value"
    case setFeature = "set_feature"
    case setLock = "set_lock"
    case setGameSpeed = "set_game_speed"
    case listItems = "list_items"
    case setItemCount = "set_item_count"
    case slice3Action = "slice3_action"

    var timeout: TimeInterval {
        switch self {
        case .prepare: return 30.0
        case .restore: return 30.0
        case .launch: return 15.0
        case .connect: return 15.0
        default: return 6.0
        }
    }

    var supportsOfflineIntent: Bool {
        switch self {
        case .disableAll, .resetDesired, .setFeature, .setGameSpeed: return true
        default: return false
        }
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .prepare, .restore, .launch, .connect, .disconnect, .disableAll, .resetDesired, .setValue, .setFeature, .setLock, .setGameSpeed, .setItemCount, .slice3Action: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .status, .observeScene, .diagnostics, .launch: return false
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
