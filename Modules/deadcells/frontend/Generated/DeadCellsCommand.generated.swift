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
    case workshopCatalog = "workshop_catalog"
    case liveLaunch = "live_launch"
    case liveState = "live_state"
    case liveSet = "live_set"
    case liveDisable = "live_disable"
    case liveEncounter = "live_encounter"
    case liveMutation = "live_mutation"
    case liveResetMutations = "live_reset_mutations"
    case liveGrantRune = "live_grant_rune"
    case liveCompleteCollector = "live_complete_collector"
    case liveBlueprintDiscovery = "live_blueprint_discovery"
    case liveAffix = "live_affix"
    case liveAddScroll = "live_add_scroll"
    case liveRefillFlasks = "live_refill_flasks"
    case liveRefreshShop = "live_refresh_shop"
    case liveRestockShop = "live_restock_shop"
    case liveGearLevel = "live_gear_level"
    case liveGearQuality = "live_gear_quality"
    case liveReforge = "live_reforge"
    case liveReplaceEquipment = "live_replace_equipment"
    case liveOutfit = "live_outfit"
    case liveHead = "live_head"
    case liveMakeLegendary = "live_make_legendary"

    var timeout: TimeInterval {
        switch self {
        case .exportWorkshop: return 30.0
        case .workshopCatalog: return 15.0
        case .liveLaunch: return 12.0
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
        case .setDesired, .disableAll, .loadProfile, .liveLaunch: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .listProfiles, .saveProfile, .deleteProfile, .diagnostics, .exportWorkshop, .workshopCatalog, .liveLaunch, .liveState: return false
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
