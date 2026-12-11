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
                    if [planned.infiniteFlasks.id, planned.unlimitedJumps.id, planned.noKnockback.id, planned.oneHitKills.id].contains(function.id) {
                        DeadCellsLiveToggleRow(model: model, function: function)
                    } else {
                        DeadCellsPlannedToggleRow(model: model, function: function)
                    }
                }
            }
            .trainerShortcutBadgeLane(planned.runToggles.map { function in
                [planned.infiniteFlasks.id, planned.unlimitedJumps.id, planned.noKnockback.id, planned.oneHitKills.id].contains(function.id)
                    ? model.runShortcutText(function.id)
                    : DeadCellsShortcutStore.plannedShortcutText(function)
            })
            .trainerGroupedRows()
            VStack(spacing: 1) {
                liveActionRow(planned.refillFlasks)
                liveActionRow(planned.liftCurse)
                liveActionRow(planned.clearMalaise)
                liveActionRow(planned.addScroll, layout: .pickerAction) {
                    scrollStatPicker
                }
                liveActionRow(planned.revealMap)
                liveActionRow(planned.refreshShop)
                liveActionRow(planned.teleportToExit, layout: .pickerAction) {
                    exitPicker
                }
                liveActionRow(planned.restockShop)
            }
            .trainerShortcutBadgeLane(planned.runActions.map(shortcutText))
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private func shortcutText(_ function: DeadCellsPlannedFunction) -> String? {
        switch function.id {
        case DeadCellsPlannedFunctions.refillFlasks.id, DeadCellsPlannedFunctions.addScroll.id,
             DeadCellsPlannedFunctions.liftCurse.id, DeadCellsPlannedFunctions.clearMalaise.id,
             DeadCellsPlannedFunctions.revealMap.id, DeadCellsPlannedFunctions.refreshShop.id,
             DeadCellsPlannedFunctions.teleportToExit.id, DeadCellsPlannedFunctions.restockShop.id:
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
        let shopActions = [DeadCellsPlannedFunctions.refreshShop.id, DeadCellsPlannedFunctions.restockShop.id]
        let help = unavailable ?? (shopActions.contains(function.id) ? localization.string(function.titleKey + ".help") : "")
        return TrainerLabeledControlRow(
            title: localization.string(function.titleKey),
            icon: function.icon,
            tint: unavailable == nil ? theme.accent : theme.inactive,
            emphasized: false,
            helpText: help,
            layout: layout
        ) {
            picker()
            TrainerShortcutBadgeSlot(text: model.runShortcutText(function.id))
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: unavailable == nil,
                helpText: help,
                accessibilityLabel: localization.string(function.titleKey)
            ) {
                model.performRunShortcut(function.id)
            }
            .accessibilityIdentifier("deadcells.\(function.id).action")
        }
    }

    private var scrollStatPicker: some View {
        let planned = DeadCellsPlannedFunctions.self
        let stats = [planned.brutality, planned.tactics, planned.survival]
        let selectedID = model.liveScrollStat
        let selectedTitle = stats.first { $0.id == selectedID }.map { localization.string($0.titleKey) }
        return TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: selectedTitle ?? "—"),
            entries: stats.map { stat in
                .item(
                    id: stat.id,
                    label: TrainerPopupLabel(primary: localization.string(stat.titleKey)),
                    enabled: true,
                    selected: stat.id == selectedID
                )
            },
            accessibilityLabel: localization.string(planned.addScroll.titleKey),
            accessibilityIdentifier: "deadcells.addScroll.stat"
        ) { id in
            model.liveScrollStat = id
        }
        .trainerPicker(.rowAction)
    }

    private var exitPicker: some View {
        let exits = model.liveExits
        let selection = model.selectedLiveExitID
        let selected = exits.first { $0.id == selection }
        let selectedTitle = selected.flatMap { $0.names?[localization.language.rawValue] } ?? selected?.title
        return TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: selectedTitle ?? "—"),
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
