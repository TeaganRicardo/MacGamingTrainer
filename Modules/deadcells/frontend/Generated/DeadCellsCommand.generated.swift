// Generated from games.deadcells.command_contract. Do not edit.
import Foundation
import TrainerCore

enum DeadCellsCommand: String, TrainerCommandContract {
    case status = "status"
    case setDesired = "set_desired"
    case disableAll = "disable_all"
    case listProfiles = "list_profiles"
    case saveProfile = "save_profile"
    case loadProfile = "load_profile"
    case deleteProfile = "delete_profile"
    case diagnostics = "diagnostics"
    case exportWorkshop = "export_workshop"

    var timeout: TimeInterval {
        switch self {
        case .exportWorkshop: return 30.0
        default: return 6.0
        }
    }

    var supportsOfflineIntent: Bool {
        switch self {
        case .setDesired, .disableAll, .loadProfile: return true
        default: return false
        }
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .setDesired, .disableAll, .loadProfile: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .listProfiles, .saveProfile, .deleteProfile, .diagnostics, .exportWorkshop: return false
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
