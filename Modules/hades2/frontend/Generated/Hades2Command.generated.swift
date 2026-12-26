// Generated from commands.json. Do not edit.
import Foundation
import TrainerCore

enum Hades2Command: String, TrainerCommandContract {
    case scan = "scan"
    case status = "status"
    case resourceStatus = "resource_status"
    case observeStatus = "observe_status"
    case catalog = "catalog"
    case reloadPreferences = "reload_preferences"
    case connect = "connect"
    case disconnect = "disconnect"
    case launch = "launch"
    case disableAll = "disable_all"
    case finishSession = "finish_session"
    case runtimeReset = "runtime_reset"
    case resetDesired = "reset_desired"
    case setDesired = "set_desired"
    case setVital = "set_vital"
    case setCounter = "set_counter"
    case lockVital = "lock_vital"
    case lockBiomeTime = "lock_biome_time"
    case setResource = "set_resource"
    case lockResource = "lock_resource"
    case setRerolls = "set_rerolls"
    case lockRerolls = "lock_rerolls"
    case setGatheringDesired = "set_gathering_desired"
    case setChaosGateDesired = "set_chaos_gate_desired"
    case generateGathering = "generate_gathering"
    case generateChaosGate = "generate_chaos_gate"
    case generateChamberFacility = "generate_chamber_facility"
    case matureGarden = "mature_garden"
    case setStat = "set_stat"
    case setElement = "set_element"
    case lockElement = "lock_element"
    case setBoonRarityDesired = "set_boon_rarity_desired"
    case applyWorldOccurrence = "apply_world_occurrence"
    case cancelWorldOccurrence = "cancel_world_occurrence"
    case applyWorldExit = "apply_world_exit"
    case cancelWorldExit = "cancel_world_exit"
    case spawnReward = "spawn_reward"
    case acquireChaosPair = "acquire_chaos_pair"
    case openSellTraits = "open_sell_traits"
    case setTraitLevel = "set_trait_level"
    case setTraitRarity = "set_trait_rarity"
    case setTraitRemainingUses = "set_trait_remaining_uses"
    case expireTrait = "expire_trait"
    case removeTrait = "remove_trait"
    case advanceTraitLifecycle = "advance_trait_lifecycle"
    case openSpecialChoice = "open_special_choice"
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
    case saveEditorPreviewRecovery = "save_editor_preview_recovery"
    case saveEditorConfirmRecovery = "save_editor_confirm_recovery"
    case listProfiles = "list_profiles"
    case manageNewerProfile = "manage_newer_profile"
    case saveProfile = "save_profile"
    case loadProfile = "load_profile"
    case deleteProfile = "delete_profile"
    case diagnostics = "diagnostics"
    case prepare = "prepare"
    case restore = "restore"

    var timeout: TimeInterval {
        switch self {
        case .scan: return 40.0
        case .status: return 30.0
        case .resourceStatus: return 30.0
        case .observeStatus: return 13.0
        case .catalog: return 10.0
        case .connect: return 90.0
        case .disconnect: return 12.0
        case .launch: return 50.0
        case .disableAll: return 65.0
        case .finishSession: return 90.0
        case .saveEditorInventory: return 30.0
        case .saveEditorOpen: return 35.0
        case .saveEditorQuery: return 30.0
        case .saveEditorDetail: return 30.0
        case .saveEditorApply: return 30.0
        case .saveEditorPreviewRecovery: return 35.0
        case .saveEditorConfirmRecovery: return 30.0
        case .loadProfile: return 55.0
        case .diagnostics: return 70.0
        case .prepare: return 560.0
        case .restore: return 240.0
        default: return 6.0
        }
    }

    var supportsOfflineIntent: Bool {
        switch self {
        case .resetDesired, .setDesired, .setGatheringDesired, .setChaosGateDesired, .setBoonRarityDesired, .loadProfile: return true
        default: return false
        }
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .reloadPreferences, .launch, .finishSession, .resetDesired, .setDesired, .setGatheringDesired, .setChaosGateDesired, .setBoonRarityDesired, .loadProfile: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .scan, .observeStatus, .reloadPreferences, .launch, .finishSession, .saveEditorInventory, .saveEditorOpen, .saveEditorTarget, .saveEditorQuery, .saveEditorDetail, .saveEditorStage, .saveEditorUnstage, .saveEditorReview, .saveEditorCancel, .saveEditorApply, .saveEditorClose, .saveEditorPreviewRecovery, .saveEditorConfirmRecovery, .listProfiles, .manageNewerProfile, .saveProfile, .deleteProfile, .diagnostics: return false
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
