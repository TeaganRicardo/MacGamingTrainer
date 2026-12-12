import SwiftUI
import TrainerCore

/// In-run toggles and one-shot actions.
struct DeadCellsRunActionsSection: View {
    let model: DeadCellsModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DeadCellsWorkbenchSection.runActions
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DeadCellsToggleGroup(model: model, definitions: DeadCellsCheats.runToggles)
            VStack(spacing: 1) {
                ForEach(DeadCellsCheats.runActions) { cheat in
                    liveActionRow(cheat)
                }
            }
            .trainerShortcutBadgeLane(DeadCellsCheats.runActions.map { model.runShortcutText($0.id) })
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private struct ExitOwner: Hashable {
        let run: UInt64
        let scene: Int?
    }

    private var exitOwner: ExitOwner {
        ExitOwner(run: model.runGeneration, scene: model.live?.encounter?.sceneId)
    }

    @ViewBuilder
    private func liveActionRow(_ cheat: TrainerCheatDefinition) -> some View {
        let issue = model.runActionUnavailableReason(cheat.id)
        let title = cheat.label.resolve(using: localization)
        let help = issue.map { localization.string($0) } ?? cheat.help?.resolve(using: localization) ?? ""
        let tint = issue == nil ? theme.accent : theme.inactive
        let badge = TrainerShortcutBadgeSlot(text: model.runShortcutText(cheat.id))
        let isExit = cheat.id == DeadCellsCheats.teleportToExit.id
        let owner = exitOwner
        let button = TrainerSecondaryActionButton(
            title: localization.string(cheat.label.rawKey + ".action"),
            enabled: issue == nil, helpText: help, accessibilityLabel: title
        ) {
            guard !isExit || owner == exitOwner else { return }
            model.performRunShortcut(cheat.id)
        }
        .accessibilityIdentifier("deadcells.\(cheat.id).action")

        if isExit {
            TrainerLabeledControlRow(title: title, icon: cheat.icon, tint: tint, emphasized: false,
                                     helpText: help, layout: .pickerAction) {
                exitPicker(owner: owner)
                badge
                button
            }
            .id(owner)
        } else {
            TrainerCheatOneShotRow(definition: cheat, tint: tint) {
                badge
            } actionButton: {
                button
            }
        }
    }

    private func exitPicker(owner: ExitOwner) -> some View {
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
            guard owner == exitOwner, model.liveExits.contains(where: { $0.id == id }) else { return }
            model.selectedLiveExitID = id
        }
        .trainerPicker(.rowAction, state: exits.isEmpty ? .unavailable : .interactive)
    }
}
