import Foundation
import SwiftUI
import TrainerCore

enum ReferenceFixtureShortcutAction: String, CaseIterable {
    case toggleFeature
    case disableAll

    var labelKey: String {
        "referenceFixture.shortcut.\(rawValue)"
    }

    var icon: TrainerSemanticIcon {
        switch self {
        case .toggleFeature: ReferenceFixtureCheats.sampleFeature.icon
        case .disableAll: TrainerSemanticIcon.Tool.disableAll
        }
    }

    var isEditable: Bool {
        self != .disableAll
    }
}

/// Sections run Values, Common Controls, any game-specific sections, then
/// Game Management. Section IDs follow `<id>-workbench-<section>`.
enum ReferenceFixtureWorkbenchSection: String, CaseIterable {
    case values
    case common
    case management

    var id: String { "\(ReferenceFixtureGameModule.descriptor.id)-workbench-\(rawValue)" }
    var titleKey: String { "referenceFixture.section.\(rawValue)" }

    var item: TrainerWorkbenchSectionItem {
        switch self {
        case .values:
            TrainerWorkbenchSectionItem(id: id, titleKey: titleKey, icon: TrainerSemanticIcon.Section.metrics)
        case .common:
            TrainerWorkbenchSectionItem(id: id, titleKey: titleKey, icon: TrainerSemanticIcon.Section.general)
        case .management:
            TrainerWorkbenchSectionItem(
                id: id,
                titleKey: titleKey,
                icon: TrainerSemanticIcon.Section.settings,
                separatedFromPrevious: true
            )
        }
    }
}

enum ReferenceFixtureRequest {
    case status
    case connect
    case disconnect
    case setEnabled(Bool)
    case setGold(Int)
    case percent(ReferencePercent, Double)
    case disableAll
    case listProfiles
    case saveProfile(name: String, shortcuts: [String: Any])
    case loadProfile(name: String)
    case deleteProfile(name: String)
    case diagnostics
    case fail

    var command: ReferenceFixtureCommand {
        switch self {
        case .status: .status
        case .connect: .connect
        case .disconnect: .disconnect
        case .setEnabled: ReferenceFixtureCommand.SampleFeature.command
        case .setGold: ReferenceFixtureCommand.Gold.command
        case let .percent(field, _): field.command
        case .disableAll: .disableAll
        case .listProfiles: .listProfiles
        case .saveProfile: .saveProfile
        case .loadProfile: .loadProfile
        case .deleteProfile: .deleteProfile
        case .diagnostics: .diagnostics
        case .fail: .fail
        }
    }

    var params: [String: Any] {
        switch self {
        case let .percent(.scale, value): return ReferenceFixtureCommand.SampleScale.params(value)
        case let .percent(.chance, value): return ReferenceFixtureCommand.SampleChance.params(value)
        case .setGold(let value):
            return ReferenceFixtureCommand.Gold.params(value)
        case .setEnabled(let value):
            return ReferenceFixtureCommand.SampleFeature.params(value)
        case .saveProfile(let name, let shortcuts):
            return ["name": name, "shortcuts": shortcuts]
        case .loadProfile(let name), .deleteProfile(let name):
            return ["name": name]
        case .status, .connect, .disconnect, .disableAll, .listProfiles, .diagnostics, .fail:
            return [:]
        }
    }
}

enum ReferencePercent: CaseIterable {
    case scale, chance

    var field: TrainerPercentField {
        switch self {
        case .scale: ReferenceFixtureCommand.SampleScale.percentField
        case .chance: ReferenceFixtureCommand.SampleChance.percentField
        }
    }
    var definition: TrainerCheatDefinition {
        switch self {
        case .scale: ReferenceFixtureCheats.sampleScale
        case .chance: ReferenceFixtureCheats.sampleChance
        }
    }
    var command: ReferenceFixtureCommand {
        switch self {
        case .scale: ReferenceFixtureCommand.SampleScale.command
        case .chance: ReferenceFixtureCommand.SampleChance.command
        }
    }
}
