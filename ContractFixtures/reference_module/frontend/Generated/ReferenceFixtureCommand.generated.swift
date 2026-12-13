// Generated from games.reference_fixture.command_contract. Do not edit.
import Foundation
import TrainerCore

enum ReferenceFixtureCommand: String, TrainerCommandContract {
    case status = "status"
    case connect = "connect"
    case disconnect = "disconnect"
    case setEnabled = "set_enabled"
    case setGold = "set_gold"
    case disableAll = "disable_all"
    case listProfiles = "list_profiles"
    case saveProfile = "save_profile"
    case loadProfile = "load_profile"
    case deleteProfile = "delete_profile"
    case diagnostics = "diagnostics"
    case fail = "fail"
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

    var timeout: TimeInterval {
        switch self {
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
        default: return 6.0
        }
    }

    var supportsOfflineIntent: Bool {
        switch self {
        case .setEnabled, .disableAll, .loadProfile: return true
        default: return false
        }
    }

    var requiresTargetOwnership: Bool {
        switch self {
        case .setEnabled, .disableAll, .loadProfile: return true
        default: return false
        }
    }

    private var baseRequiresTrustedTarget: Bool {
        switch self {
        case .status, .listProfiles, .saveProfile, .deleteProfile, .diagnostics, .fail, .saveEditorInventory, .saveEditorOpen, .saveEditorTarget, .saveEditorQuery, .saveEditorDetail, .saveEditorStage, .saveEditorUnstage, .saveEditorReview, .saveEditorCancel, .saveEditorApply, .saveEditorClose: return false
        default: return true
        }
    }

    func offlineIntent(connected: Bool) -> Bool {
        !connected && supportsOfflineIntent
    }

    func requiresTrustedTarget(connected: Bool) -> Bool {
        baseRequiresTrustedTarget && !offlineIntent(connected: connected)
    }

    enum SampleFeature {
        static let id = "sampleFeature"
        static let command = ReferenceFixtureCommand.setEnabled
        static let valueParam = "value"
        static let defaultValue = false
        static let labelKey = "referenceFixture.feature.sample"
        static let shortcutID = "toggleFeature"
        static func params(_ value: Bool) -> [String: Any] {
            [valueParam: value]
        }
    }

    enum Gold {
        static let id = "gold"
        static let command = ReferenceFixtureCommand.setGold
        static let valueParam = "value"
        static let defaultValue = 0
        static let labelKey = "referenceFixture.metric.gold"
        static let bounds = 0 ... 9999
        static func params(_ value: Int) -> [String: Any] {
            [valueParam: value]
        }
    }
}
