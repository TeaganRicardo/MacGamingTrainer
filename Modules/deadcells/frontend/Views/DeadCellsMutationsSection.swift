import SwiftUI
import TrainerCore

/// Mutations: acquire one by group, remove one the player has, or reset them
/// all. The mutation lists come from the game's data, which the module does
/// not read yet, so those pickers are empty and every row is disabled.
struct DeadCellsMutationsSection: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DeadCellsWorkbenchSection.mutations
        let planned = DeadCellsPlannedFunctions.self
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                DeadCellsPlannedActionRow(model: model, function: planned.removeMutation) {
                    DeadCellsPlannedPicker(
                        labelKey: planned.removeMutation.titleKey,
                        identifier: "removeMutation.mutation",
                        role: .rowAction,
                        reason: localization.string(planned.removeMutation.reason)
                    )
                }
                DeadCellsPlannedActionRow(model: model, function: planned.resetMutations)
                DeadCellsPlannedDualPickerRow(
                    model: model,
                    function: planned.acquireMutation,
                    first: ("deadcells.feature.acquireMutation.group", planned.mutationGroups),
                    second: ("deadcells.feature.acquireMutation.mutation", [])
                )
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }
}
