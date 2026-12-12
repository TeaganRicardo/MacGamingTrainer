import Foundation
import SwiftUI
import TrainerCore

/// Common Controls: the catalog's toggles in visible order, which is also the
/// order of their default hotkeys.
struct ReferenceFixtureCommonControlsSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel

    var body: some View {
        VStack(spacing: 1) {
            ForEach(ReferenceFixtureCheats.catalog.definitions(ofKind: .toggle)) { cheat in
                TrainerCheatToggleRow(
                    definition: cheat,
                    state: model.featurePresentation(cheat)
                        .trainerControlState(using: theme, localization: localization),
                    shortcutText: cheat.shortcutID
                        .flatMap(ReferenceFixtureShortcutAction.init(rawValue:))
                        .map(model.shortcutText)
                ) {
                    model.toggle(cheat)
                }
            }
        }
        .trainerGroupedRows()
        .trainerSectionTarget(ReferenceFixtureWorkbenchSection.common.id)
    }
}
