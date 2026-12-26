// Generated from commands.json. Do not edit.
import Foundation
import TrainerCore

enum DeadCellsCommand: String, TrainerCommandContract {
    case status = "status"
    case setDesired = "set_desired"
    case restoreDesired = "restore_desired"
    case disableAll = "disable_all"
    case listProfiles = "list_profiles"
    case saveProfile = "save_profile"
    case loadProfile = "load_profile"
    case deleteProfile = "delete_profile"
    case manageNewerProfile = "manage_newer_profile"
    case diagnostics = "diagnostics"
    case exportWorkshop = "export_workshop"
    case workshopCatalog = "workshop_catalog"
    case itemDescriptionCatalog = "item_description_catalog"
    case liveLaunch = "live_launch"
    case liveState = "live_state"
    case liveObserve = "live_observe"
    case liveApplyPreferences = "live_apply_preferences"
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
    case liveSpawnEquipment = "live_spawn_equipment"
    case liveOutfit = "live_outfit"
    case liveHead = "live_head"
    case liveMakeLegendary = "live_make_legendary"
    case saveEditorInventory = "save_editor_inventory"
    case saveEditorOpen = "save_editor_open"
    case saveEditorTarget = "save_editor_target"
    case saveEditorQuery = "save_editor_query"
    case saveEditorDetail = "save_editor_detail"
    case saveEditorStage = "save_editor_stage"
    case saveEditorUnstage = "save_editor_unstage"
    case saveEditorReview = "save_editor_review"
    case saveEditorCancel = "save_editor_cancel"
    case saveEditorApply = "save_editor_apply"
    case saveEditorClose = "save_editor_close"
    case packStatus = "pack_status"
    case packConnect = "pack_connect"
    case packLaunch = "pack_launch"
    case packDisconnect = "pack_disconnect"
    case packQuit = "pack_quit"
    case packDisableAll = "pack_disable_all"
    case packResetDesired = "pack_reset_desired"
    case packRestore = "pack_restore"
    case packSetDesired = "pack_set_desired"
    case packSelectEquipment = "pack_select_equipment"
    case packAction = "pack_action"

    var timeout: TimeInterval {
        switch self {
        case .exportWorkshop: return 30.0
        case .workshopCatalog: return 15.0
        case .liveLaunch: return 35.0
        case .liveState: return 120.0
        case .liveObserve: return 15.0
        case .liveApplyPreferences: return 15.0
        case .liveSet: return 15.0
        case .liveDisable: return 15.0
        case .liveEncounter: return 15.0
        case .liveMutation: return 15.0
        case .liveResetMutations: return 15.0
        case .liveGrantRune: return 15.0
        case .liveCompleteCollector: return 15.0
        case .liveBlueprintDiscovery: return 15.0
        case .liveAffix: return 15.0
        case .liveAddScroll: return 15.0
        case .liveRefillFlasks: return 15.0
        case .liveRefreshShop: return 15.0
        case .liveRestockShop: return 15.0
        case .liveGearLevel: return 15.0
        case .liveGearQuality: return 15.0
        case .liveReforge: return 15.0
        case .liveSpawnEquipment: return 15.0
        case .liveOutfit: return 15.0
        case .liveHead: return 15.0
        case .liveMakeLegendary: return 15.0
        case .saveEditorInventory: return 30.0
        case .saveEditorOpen: return 35.0
        case .saveEditorTarget: return 30.0
        case .saveEditorQuery: return 30.0
        case .saveEditorDetail: return 30.0
        case .saveEditorStage: return 30.0
        case .saveEditorUnstage: return 30.0
        case .saveEditorReview: return 30.0
        case .saveEditorCancel: return 30.0
        case .saveEditorApply: return 30.0
        case .saveEditorClose: return 10.0
        case .packStatus: return 15.0
        case .packConnect: return 120.0
        case .packLaunch: return 35.0
        case .packDisconnect: return 15.0
        case .packQuit: return 15.0
        case .packDisableAll: return 15.0
        case .packAction: return 15.0
        default: return 6.0
        }
    }

    var supportsOfflineIntent: Bool {
        switch self {
        case .setDesired, .restoreDesired, .disableAll, .loadProfile, .packResetDesired, .packRestore, .packSetDesired: return true
        default: return false
        }
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .setDesired, .restoreDesired, .disableAll, .loadProfile, .liveLaunch, .packConnect, .packLaunch, .packDisconnect, .packQuit, .packDisableAll, .packResetDesired, .packRestore, .packSetDesired, .packSelectEquipment, .packAction: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .status, .listProfiles, .saveProfile, .deleteProfile, .manageNewerProfile, .diagnostics, .exportWorkshop, .workshopCatalog, .itemDescriptionCatalog, .liveLaunch, .liveObserve, .saveEditorInventory, .saveEditorOpen, .saveEditorTarget, .saveEditorQuery, .saveEditorDetail, .saveEditorStage, .saveEditorUnstage, .saveEditorReview, .saveEditorCancel, .saveEditorApply, .saveEditorClose, .packStatus, .packLaunch, .packSelectEquipment: return false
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
