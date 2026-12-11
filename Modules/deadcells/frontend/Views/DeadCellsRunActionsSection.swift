import SwiftUI
import TrainerCore

/// In-run toggles and one-shot actions.
struct DeadCellsRunActionsSection: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DeadCellsWorkbenchSection.runActions
        let planned = DeadCellsPlannedFunctions.self
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                ForEach(planned.runToggles) { function in
                    DeadCellsPlannedToggleRow(model: model, function: function)
                }
            }
            .trainerShortcutBadgeLane(planned.runToggles.map(DeadCellsShortcutStore.plannedShortcutText))
            .trainerGroupedRows()
            VStack(spacing: 1) {
                DeadCellsPlannedActionRow(model: model, function: planned.refillFlasks)
                DeadCellsPlannedActionRow(model: model, function: planned.liftCurse)
                DeadCellsPlannedActionRow(model: model, function: planned.clearMalaise)
                // Choose a stat, then add one Scroll of Power to it.
                DeadCellsPlannedActionRow(model: model, function: planned.addScroll) {
                    DeadCellsPlannedPicker(
                        labelKey: planned.addScroll.titleKey,
                        optionKeys: planned.scrollStats,
                        identifier: "addScroll.stat",
                        role: .rowAction,
                        reason: localization.string(planned.addScroll.reason)
                    )
                }
                DeadCellsPlannedActionRow(model: model, function: planned.revealMap)
                DeadCellsPlannedActionRow(model: model, function: planned.refreshShop)
                DeadCellsPlannedActionRow(model: model, function: planned.teleportToExit) {
                    DeadCellsPlannedPicker(
                        labelKey: "deadcells.feature.teleportToExit.exit",
                        identifier: "teleportToExit.exit",
                        role: .rowAction,
                        reason: localization.string(planned.teleportToExit.reason),
                        emptyTitle: "—"
                    )
                }
            }
            .trainerShortcutBadgeLane(planned.runActions.map(DeadCellsShortcutStore.plannedShortcutText))
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }
}
