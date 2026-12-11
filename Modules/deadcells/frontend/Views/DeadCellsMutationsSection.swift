import SwiftUI
import TrainerCore

struct DeadCellsMutationsSection: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DeadCellsWorkbenchSection.mutations
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DeadCellsMutationControls(model: model)
                .id(model.liveMutationGeneration)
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
    @State private var selectedAddID: String?
    @State private var selectedRemoveID: String?

    var body: some View {
        let planned = DeadCellsPlannedFunctions.self
        let current = ordered(model.liveMutations)
        let activeIDs = Set(current.map(\.id))
        let candidates = ordered(model.liveMutationChoices.filter { !activeIDs.contains($0.id) })
        let byGroup = Dictionary(grouping: candidates) { mutation in
            mutation.category.flatMap { Group(rawValue: $0.lowercased()) } ?? .general
        }
        let groups = Group.allCases.filter { byGroup[$0] != nil }
        let group = selectedGroup.flatMap { groups.contains($0) ? $0 : nil } ?? groups.first
        let available = group.flatMap { byGroup[$0] } ?? []
        let removal = current.first { $0.id == selectedRemoveID }
        let addition = available.first { $0.id == selectedAddID }

        VStack(spacing: 1) {
            TrainerLabeledControlRow(
                title: text(planned.removeMutation.titleKey),
                icon: planned.removeMutation.icon,
                tint: removal != nil && model.canEditLiveMutations ? theme.accent : theme.inactive,
                emphasized: false,
                layout: .pickerAction
            ) {
                mutationPicker(
                    current,
                    selectedID: removal?.id,
                    labelKey: planned.removeMutation.titleKey,
                    identifier: "deadcells.\(DeadCellsPlannedFunctions.removeMutation.id).mutation"
                ) { selectedRemoveID = $0 }
                TrainerShortcutBadgeSlot(text: nil)
                TrainerSecondaryActionButton(
                    title: text(planned.removeMutation.titleKey + ".action"),
                    enabled: removal != nil && model.canEditLiveMutations,
                    accessibilityLabel: text(planned.removeMutation.titleKey),
                    role: .destructive
                ) {
                    if let removal { model.performLiveMutation("remove", id: removal.id) }
                }
                .accessibilityIdentifier("deadcells.removeMutation.action")
            }
            TrainerLabeledControlRow(
                title: localization.string(planned.resetMutations.titleKey), icon: planned.resetMutations.icon,
                tint: model.canEditLiveMutations ? theme.accent : theme.inactive, emphasized: false,
                helpText: localization.string("deadcells.feature.resetMutations.help")
            ) {
                TrainerSecondaryActionButton(
                    title: localization.string("deadcells.feature.resetMutations.action"),
                    enabled: model.canEditLiveMutations,
                    helpText: localization.string("deadcells.feature.resetMutations.help"),
                    accessibilityLabel: localization.string(planned.resetMutations.titleKey)
                ) {
                    model.resetLiveMutations()
                }
            }
            TrainerDualPickerActionRow(
                title: text(planned.acquireMutation.titleKey),
                icon: planned.acquireMutation.icon,
                tint: addition != nil && model.canEditLiveMutations ? theme.accent : theme.inactive,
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
                    selectedGroup = Group(rawValue: id)
                    selectedAddID = nil
                }
                .trainerPicker(.layoutAllocated, state: groups.isEmpty ? .unavailable : .interactive)
            } secondPicker: {
                mutationPicker(
                    available,
                    selectedID: addition?.id,
                    labelKey: "deadcells.feature.acquireMutation.mutation",
                    identifier: "deadcells.\(DeadCellsPlannedFunctions.acquireMutation.id).second",
                    role: .layoutAllocated
                ) { selectedAddID = $0 }
            } shortcut: {
                TrainerShortcutBadgeSlot(text: nil)
            } action: {
                TrainerSecondaryActionButton(
                    title: text(planned.acquireMutation.titleKey + ".action"),
                    enabled: addition != nil && model.canEditLiveMutations,
                    accessibilityLabel: text(planned.acquireMutation.titleKey)
                ) {
                    if let addition { model.performLiveMutation("add", id: addition.id) }
                }
                .accessibilityIdentifier("deadcells.acquireMutation.action")
            }
        }
        .onChange(of: current.map(\.id)) { _, ids in
            if let selectedRemoveID, !ids.contains(selectedRemoveID) { self.selectedRemoveID = nil }
        }
        .onChange(of: available.map(\.id)) { _, ids in
            if let selectedAddID, !ids.contains(selectedAddID) { self.selectedAddID = nil }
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
                    selected: mutation.id == selectedID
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
