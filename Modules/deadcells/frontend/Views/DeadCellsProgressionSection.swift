import SwiftUI
import TrainerCore

/// Progression: permanent unlocks in the running game. The Save Editor plans
/// the same data as save fields. Levels are read from the game, so their cards
/// show "—"; the unlock lists come from the game's data, so those pickers are
/// empty. Every control is disabled with one reason.
struct DeadCellsProgressionSection: View {
    private enum Field: Hashable {
        case value(String)
    }

    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focusedField: Field?

    var body: some View {
        let section = DeadCellsWorkbenchSection.progression
        let planned = DeadCellsPlannedFunctions.self
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerMetricGrid {
                ForEach(planned.progressionValues) { function in
                    TrainerCounterMetricCard(
                        title: localization.string(function.titleKey),
                        icon: function.icon,
                        tint: theme.accent,
                        text: .constant(""),
                        focus: $focusedField,
                        focusValue: .value(function.id),
                        detail: nil,
                        editable: false,
                        observed: false
                    )
                    .environment(\.trainerUnavailableFieldHelp, localization.string(function.reason))
                }
            }
            VStack(spacing: 1) {
                ForEach([planned.unlockBlueprint, planned.unlockRune, planned.unlockOutfit]) { function in
                    DeadCellsPlannedActionRow(model: model, function: function) {
                        DeadCellsPlannedPicker(labelKey: function.titleKey, identifier: "\(function.id).choice",
                                               role: .rowAction, reason: localization.string(function.reason))
                    }
                }
                DeadCellsPlannedActionRow(model: model, function: planned.collectorProgress)
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }
}
