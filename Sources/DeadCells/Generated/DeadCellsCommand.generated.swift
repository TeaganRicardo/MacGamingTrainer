// Generated from games.deadcells.command_contract. Do not edit.
import Foundation

enum DeadCellsCommand: String {
    case status = "status"
    case liveLaunch = "live_launch"
    case liveState = "live_state"
    case liveSet = "live_set"
    case liveSpawn = "live_spawn"
    case saveEditorInventory = "save_editor_inventory"
    case saveEditorOpen = "save_editor_open"
    case saveEditorStage = "save_editor_stage"
    case saveEditorCancel = "save_editor_cancel"
    case saveEditorApply = "save_editor_apply"
    case saveEditorClose = "save_editor_close"
    case workshopCatalog = "workshop_catalog"
    case workshopExport = "workshop_export"

    var timeout: TimeInterval {
        switch self {
        case .liveLaunch: return 15.0
        case .saveEditorInventory: return 10.0
        case .saveEditorOpen: return 15.0
        case .saveEditorStage: return 10.0
        case .saveEditorApply: return 30.0
        case .workshopCatalog: return 15.0
        case .workshopExport: return 25.0
        default: return 6.0
        }
    }

    var supportsOfflineIntent: Bool {
        switch self {
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .status, .liveLaunch, .liveState, .liveSet, .liveSpawn, .saveEditorInventory, .saveEditorOpen, .saveEditorStage, .saveEditorCancel, .saveEditorApply, .saveEditorClose, .workshopCatalog, .workshopExport: return false
        }
    }

    func offlineIntent(connected: Bool) -> Bool {
        !connected && supportsOfflineIntent
    }

    func requiresTrustedTarget(connected: Bool) -> Bool {
        baseRequiresTrustedTarget && !offlineIntent(connected: connected)
    }
}
