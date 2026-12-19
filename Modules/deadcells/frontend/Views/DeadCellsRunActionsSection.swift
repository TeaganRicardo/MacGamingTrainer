import SwiftUI
import TrainerCore

/// In-run toggles, one-shot actions, and drop chance.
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
            VStack(spacing: 1) {
                ForEach(DeadCellsCheats.runSettings) { function in
                    DeadCellsDropChanceRow(model: model, function: function)
                }
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private struct ActionOwner: Hashable {
        let run: UInt64
        let scene: Int?
    }

    private var actionOwner: ActionOwner {
        ActionOwner(run: model.runGeneration, scene: model.live?.encounter?.sceneId)
    }

    @ViewBuilder
    private func liveActionRow(_ cheat: TrainerCheatDefinition) -> some View {
        let issue = model.runActionUnavailableReason(cheat.id)
        let title = cheat.label.resolve(using: localization)
        let help = issue.map { localization.string($0) } ?? cheat.help?.resolve(using: localization) ?? ""
        let tint = issue == nil ? theme.accent : theme.inactive
        let badge = TrainerShortcutBadgeSlot(text: model.runShortcutText(cheat.id))
        let isExit = cheat.id == DeadCellsCheats.teleportToExit.id
        let owner = actionOwner
        let button = TrainerSecondaryActionButton(
            title: localization.string(cheat.label.rawKey + ".action"),
            enabled: issue == nil, helpText: help, accessibilityLabel: title
        ) {
            guard owner == actionOwner else { return }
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
            .id(owner)
        }
    }

    private func exitPicker(owner: ActionOwner) -> some View {
        let exits = model.liveExits
        let selected = model.effectiveLiveExit
        let selection = selected?.id
        let selectedTitle = selected.flatMap { $0.names?[localization.language.rawValue] } ?? selected?.title
        return TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: selectedTitle ?? "—"),
            entries: exits.map { exit in
                .item(id: exit.id, label: TrainerPopupLabel(primary: exit.names?[localization.language.rawValue] ?? exit.title), enabled: true, selected: exit.id == selection)
            },
            accessibilityLabel: localization.string("deadcells.feature.teleportToExit.exit"),
            accessibilityIdentifier: "deadcells.teleportToExit.exit"
        ) { id in
            guard owner == actionOwner, model.liveExits.contains(where: { $0.id == id }) else { return }
            model.runSelection.selectedLiveExitID = id
        }
        .trainerPicker(.rowAction, state: exits.isEmpty ? .unavailable : .interactive)
    }
}


private struct DeadCellsDropChanceRow: View {
    let model: DeadCellsModel
    let function: TrainerCheatDefinition
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var draft: String?
    @State private var editing = false

    private var current: String {
        model.dropChance(function.id) < 0 ? "" : String(model.dropChance(function.id))
    }

    var body: some View {
        let reason = model.dropChanceUnavailableReason(function.id)
        let generation = model.editGeneration
        TrainerPercentageSettingRow(
            title: function.label.resolve(using: localization),
            icon: function.icon,
            input: Binding(get: { draft ?? current }, set: { draft = $0 }),
            hasOverride: model.dropChance(function.id) >= 0,
            enabled: reason == nil || (editing && model.canKeepLiveDraft),
            probabilityLabel: localization.string("deadcells.dropChance.probability"),
            nativeLabel: localization.string("deadcells.dropChance.stock"),
            resetLabel: localization.string("deadcells.dropChance.reset"),
            probabilityHelp: reason.map { localization.string($0) } ?? function.help?.resolve(using: localization) ?? "",
            onEditingChanged: { editing = $0 },
            onCommit: { commit($0, generation: generation) },
            onReset: {
                guard generation == model.editGeneration, model.dropChanceUnavailableReason(function.id) == nil else { return }
                draft = nil
                model.setDropChance(function.id, -1)
            }
        )
        .id(generation)
        .onChange(of: generation) { _, _ in
            editing = false
            draft = nil
        }
        .onChange(of: model.dropChance(function.id)) { _, _ in
            if !editing { draft = nil }
        }
    }

    private func commit(_ completion: TrainerTextField.Completion, generation: UInt64) -> String {
        guard completion.changed, generation == model.editGeneration,
              model.dropChanceUnavailableReason(function.id) == nil else { return current }
        let raw = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            model.setDropChance(function.id, -1)
        } else if let value = Int(raw), (0...100).contains(value) {
            model.setDropChance(function.id, value)
        } else {
            return completion.rejected(message: localization.string("deadcells.dropChance.invalid"), restoring: current)
        }
        return current
    }
}
