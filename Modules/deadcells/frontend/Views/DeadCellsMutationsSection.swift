import SwiftUI
import TrainerCore

struct DeadCellsMutationsSection: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DeadCellsWorkbenchSection.mutations
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DeadCellsMutationControls(model: model)
                .id(model.runGeneration)
                .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }
}

private struct DeadCellsMutationControls: View {
    private enum Group: String, CaseIterable {
        case brutality, tactics, survival, general

        var titleKey: String {
            self == .general ? "deadcells.feature.mutationGroup.general" : "deadcells.stat.\(rawValue)"
        }
    }

    let model: DeadCellsModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var selectedGroup: Group?

    var body: some View {
        let workbench = DeadCellsWorkbench.self
        let generation = model.runGeneration
        let current = ordered(model.liveMutations)
        let candidates = ordered(model.liveMutationChoices)
        let byGroup = Dictionary(grouping: candidates) { mutation in
            mutation.category.flatMap { Group(rawValue: $0.lowercased()) } ?? .general
        }
        let groups = Group.allCases.filter { byGroup[$0] != nil }
        let selected = candidates.first { $0.id == model.runSelection.selectedMutationToAdd }
        let group = selected.map { $0.category.flatMap { Group(rawValue: $0.lowercased()) } ?? .general }
            ?? selectedGroup.flatMap { groups.contains($0) ? $0 : nil } ?? groups.first
        let available = group.flatMap { byGroup[$0] } ?? []
        let removal = current.first { $0.id == model.runSelection.selectedMutationToRemove }
        let addition = available.first { $0.id == model.runSelection.selectedMutationToAdd }

        VStack(spacing: 1) {
            TrainerLabeledControlRow(
                title: text(workbench.removeMutation.titleKey),
                icon: workbench.removeMutation.icon,
                tint: model.mutationRemovalIssue == nil ? theme.accent : theme.inactive,
                emphasized: false,
                layout: .pickerAction
            ) {
                mutationPicker(
                    current,
                    selectedID: removal?.id,
                    labelKey: workbench.removeMutation.titleKey,
                    identifier: "deadcells.\(DeadCellsWorkbench.removeMutation.id).mutation"
                ) { id in
                    guard generation == model.runGeneration,
                          model.liveMutations.contains(where: { $0.id == id }) else { return }
                    model.runSelection.selectedMutationToRemove = id
                }
                TrainerShortcutBadgeSlot(text: nil)
                TrainerSecondaryActionButton(
                    title: text(workbench.removeMutation.titleKey + ".action"),
                    enabled: model.mutationRemovalIssue == nil,
                    helpText: model.mutationRemovalIssue.map { localization.string($0) } ?? "",
                    accessibilityLabel: text(workbench.removeMutation.titleKey),
                    role: .destructive
                ) {
                    if generation == model.runGeneration, let removal { model.performLiveMutation("remove", id: removal.id) }
                }
                .accessibilityIdentifier("deadcells.removeMutation.action")
            }
            TrainerCheatOneShotRow(
                definition: DeadCellsCheats.resetMutations,
                tint: model.mutationResetIssue == nil ? theme.accent : theme.inactive
            ) {
                EmptyView()
            } actionButton: {
                TrainerSecondaryActionButton(
                    title: localization.string("deadcells.feature.resetMutations.action"),
                    enabled: model.mutationResetIssue == nil,
                    helpText: model.mutationResetIssue.map { localization.string($0) } ?? localization.string("deadcells.feature.resetMutations.help"),
                    accessibilityLabel: localization.string(workbench.resetMutations.titleKey)
                ) {
                    if generation == model.runGeneration { model.resetLiveMutations() }
                }
            }
            TrainerDualPickerActionRow(
                title: text(workbench.acquireMutation.titleKey),
                icon: workbench.acquireMutation.icon,
                tint: model.mutationAdditionIssue == nil ? theme.accent : theme.inactive,
                emphasized: false
            ) {
                TrainerNestedPopupButton(
                    title: TrainerPopupLabel(primary: group.map { text($0.titleKey) } ?? "—"),
                    entries: groups.map { option in
                        .item(
                            id: option.rawValue,
                            label: TrainerPopupLabel(primary: text(option.titleKey)),
                            enabled: true,
                            selected: option == group
                        )
                    },
                    accessibilityLabel: text("deadcells.feature.acquireMutation.group"),
                    accessibilityIdentifier: "deadcells.acquireMutation.first"
                ) { id in
                    guard generation == model.runGeneration else { return }
                    selectedGroup = Group(rawValue: id)
                    model.runSelection.selectedMutationToAdd = nil
                }
                .trainerPicker(.layoutAllocated, state: groups.isEmpty ? .unavailable : .interactive)
            } secondPicker: {
                mutationPicker(
                    available,
                    selectedID: addition?.id,
                    labelKey: "deadcells.feature.acquireMutation.mutation",
                    identifier: "deadcells.\(DeadCellsWorkbench.acquireMutation.id).second",
                    role: .layoutAllocated
                ) { id in
                    guard generation == model.runGeneration,
                          model.liveMutationChoices.contains(where: { $0.id == id }) else { return }
                    model.runSelection.selectedMutationToAdd = id
                }
            } shortcut: {
                TrainerShortcutBadgeSlot(text: nil)
            } action: {
                TrainerSecondaryActionButton(
                    title: text(workbench.acquireMutation.titleKey + ".action"),
                    enabled: model.mutationAdditionIssue == nil,
                    helpText: model.mutationAdditionIssue.map { localization.string($0) } ?? "",
                    accessibilityLabel: text(workbench.acquireMutation.titleKey)
                ) {
                    if generation == model.runGeneration, let addition { model.performLiveMutation("add", id: addition.id) }
                }
                .accessibilityIdentifier("deadcells.acquireMutation.action")
            }
        }
    }

    private func mutationPicker(
        _ choices: [DeadCellsLiveChoice],
        selectedID: String?,
        labelKey: String,
        identifier: String,
        role: TrainerPickerWidthRole = .rowAction,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: choices.first { $0.id == selectedID }.map(name) ?? "—"),
            entries: choices.map { mutation in
                .item(
                    id: mutation.id,
                    label: TrainerPopupLabel(primary: name(mutation)),
                    enabled: true,
                    selected: mutation.id == selectedID,
                    toolTip: model.equipment.officialItemDescription(mutation.id, language: localization.language)
                )
            },
            accessibilityLabel: text(labelKey),
            accessibilityIdentifier: identifier,
            onSelect: onSelect
        )
        .trainerPicker(role, state: choices.isEmpty ? .unavailable : .interactive)
    }

    private var language: String { localization.language == .en ? "en" : "zh-CN" }
    private func text(_ key: String) -> String { localization.string(key) }

    private func name(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[language] ?? choice.title
    }

    private func ordered(_ choices: [DeadCellsLiveChoice]) -> [DeadCellsLiveChoice] {
        let locale = Locale(identifier: language)
        return choices.sorted { first, second in
            let result = name(first).compare(name(second), options: [.caseInsensitive, .numeric], locale: locale)
            return result == .orderedSame ? first.id < second.id : result == .orderedAscending
        }
    }
}
