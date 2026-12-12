import SwiftUI
import TrainerCore

struct DeadCellsToggleGroup: View {
    let model: DeadCellsModel
    let definitions: [TrainerCheatDefinition]
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        VStack(spacing: 1) {
            ForEach(definitions) { cheat in
                TrainerCheatToggleRow(
                    definition: cheat,
                    state: model.featurePresentation(cheat)
                        .trainerControlState(using: theme, localization: localization),
                    shortcutText: model.runShortcutText(cheat.id)
                ) {
                    model.toggle(cheat)
                }
            }
        }
        .trainerShortcutBadgeLane(definitions.map { model.runShortcutText($0.id) })
        .trainerGroupedRows()
    }
}
