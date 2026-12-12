import Foundation
import SwiftUI
import TrainerCore

/// The module's standard cheats, declared once and drawn by Core's cheat
/// renderers. The backend declares the same entries in `cheats.py`.
enum ReferenceFixtureCheats {
    static let goldIcon: TrainerSemanticIcon = .coin

    static let sampleFeature = TrainerCheatDefinition(
        id: "sampleFeature",
        kind: .toggle,
        label: .key("referenceFixture.feature.sample"),
        icon: .controls,
        action: TrainerCheatActionSpec(command: ReferenceFixtureCommand.setEnabled.rawValue, valueParam: "value"),
        shortcutID: ReferenceFixtureShortcutAction.toggleFeature.rawValue
    )

    static let catalog = TrainerCheatCatalog(definitions: [sampleFeature])
}
