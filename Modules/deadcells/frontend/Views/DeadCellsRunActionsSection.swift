import SwiftUI
import TrainerCore

/// In-run toggles and one-shot actions.
struct DeadCellsRunActionsSection: View {
    let model: DeadCellsModel
    @Environment(\.trainerTheme) private var theme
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
                liveActionRow(planned.liftCurse)
                liveActionRow(planned.clearMalaise)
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
                liveActionRow(planned.revealMap)
                DeadCellsPlannedActionRow(model: model, function: planned.refreshShop)
                liveActionRow(planned.teleportToExit, layout: .pickerAction) {
                    exitPicker
                }
            }
            .trainerShortcutBadgeLane(planned.runActions.map(shortcutText))
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private func shortcutText(_ function: DeadCellsPlannedFunction) -> String? {
        switch function.id {
        case DeadCellsPlannedFunctions.liftCurse.id, DeadCellsPlannedFunctions.clearMalaise.id,
             DeadCellsPlannedFunctions.revealMap.id, DeadCellsPlannedFunctions.teleportToExit.id:
            model.runShortcutText(function.id)
        default:
            DeadCellsShortcutStore.plannedShortcutText(function)
        }
    }

    private func liveActionRow(_ function: DeadCellsPlannedFunction) -> some View {
        liveActionRow(function, layout: .natural) { EmptyView() }
    }

    private func liveActionRow<Picker: View>(
        _ function: DeadCellsPlannedFunction,
        layout: TrainerLabeledControlLayout,
        @ViewBuilder picker: () -> Picker
    ) -> some View {
        let unavailable = model.runActionUnavailableReason(function.id).map { localization.string($0) }
        return TrainerLabeledControlRow(
            title: localization.string(function.titleKey),
            icon: function.icon,
            tint: unavailable == nil ? theme.accent : theme.inactive,
            emphasized: false,
            helpText: unavailable ?? "",
            layout: layout
        ) {
            picker()
            TrainerShortcutBadgeSlot(text: model.runShortcutText(function.id))
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: unavailable == nil,
                helpText: unavailable,
                accessibilityLabel: localization.string(function.titleKey)
            ) {
                model.performRunShortcut(function.id)
            }
            .accessibilityIdentifier("deadcells.\(function.id).action")
        }
    }

    private var exitPicker: some View {
        let exits = model.liveExits
        let selection = model.selectedLiveExitID
        return TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: exits.first { $0.id == selection }?.title ?? "—"),
            entries: exits.map { exit in
                .item(id: exit.id, label: TrainerPopupLabel(primary: exit.names?[localization.language.rawValue] ?? exit.title), enabled: true, selected: exit.id == selection)
            },
            accessibilityLabel: localization.string("deadcells.feature.teleportToExit.exit"),
            accessibilityIdentifier: "deadcells.teleportToExit.exit"
        ) { id in
            model.selectedLiveExitID = id
        }
        .trainerPicker(.rowAction, state: exits.isEmpty ? .unavailable : .interactive)
    }
}
