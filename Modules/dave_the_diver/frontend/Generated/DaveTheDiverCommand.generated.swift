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
    case quit = "quit"
    case resetDesired = "reset_desired"
    case setValue = "set_value"
    case setFeature = "set_feature"
    case setLock = "set_lock"
    case setGameSpeed = "set_game_speed"
    case setMultiplier = "set_multiplier"
    case observeItems = "observe_items"
    case setItemCount = "set_item_count"
    case waterCrops = "water_crops"
    case ripenCrops = "ripen_crops"
    case breedFish = "breed_fish"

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
        case .disableAll, .resetDesired, .setFeature, .setGameSpeed, .setMultiplier: return true
        default: return false
        }
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .prepare, .restore, .launch, .connect, .disconnect, .disableAll, .quit, .resetDesired, .setValue, .setFeature, .setLock, .setGameSpeed, .setMultiplier, .setItemCount, .waterCrops, .ripenCrops, .breedFish: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .status, .observeScene, .diagnostics, .launch, .quit: return false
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
