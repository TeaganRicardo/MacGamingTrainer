import SwiftUI
import TrainerCore

/// Observed permanent progress for the native profile currently in use.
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
        let workbench = DeadCellsWorkbench.self
        let owner = model.progressionOwner
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerMetricGrid {
                ForEach(workbench.progressionValues) { function in
                    if function.id == workbench.forgeLevel.id {
                        metric("deadcells.metric.forgeInvestedPlus", field: "forgeInvestedPlus", icon: function.icon)
                        metric("deadcells.metric.forgeInvestedPlusPlus", field: "forgeInvestedPlusPlus", icon: function.icon)
                        metric("deadcells.metric.forgeInvestedS", field: "forgeInvestedS", icon: function.icon)
                    } else {
                        metric(function.titleKey, field: function.id, icon: function.icon)
                    }
                }
            }
            VStack(spacing: 1) {
                DeadCellsBlueprintDiscoveryRow(model: model, owner: owner, function: workbench.unlockBlueprint, category: "gear")
                DeadCellsRuneGrantRow(model: model, runes: model.livePermanentRunes)
                DeadCellsBlueprintDiscoveryRow(model: model, owner: owner, function: workbench.unlockOutfit, category: "outfit")
                collectorRow
            }
            .id(owner)
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private var collectorRow: some View {
        let owner = model.progressionOwner
        let collector = model.liveCollectorSelection
        let function = DeadCellsWorkbench.collectorProgress
        let title = localization.string(function.titleKey)
        let reason = model.collectorUnavailable
        let help = localization.string(reason?.key ?? "deadcells.feature.collectorProgress.help")
        return TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: reason == nil ? theme.accent : theme.inactive,
            emphasized: false, helpText: help
        ) {
            if let selection = model.liveCollectorSelection, let choice = selection.choice {
                let name = choice.names?[localization.language.rawValue] ?? choice.title
                let progress = selection.unlocked
                    ? localization.string("deadcells.feature.collectorProgress.unlocked")
                    : "\(selection.investedCells)/\(selection.cost)"
                Text("\(name) · \(progress)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: reason == nil, helpText: help, accessibilityLabel: title
            ) {
                if owner == model.progressionOwner, collector == model.liveCollectorSelection {
                    model.completeCollectorBlueprint()
                }
            }
        }
    }

    private func metric(_ titleKey: String, field: String, icon: TrainerSemanticIcon) -> some View {
        let observed = model.liveValue(field).flatMap(Int.init(exactly:))
        return TrainerCounterMetricCard(
            title: localization.string(titleKey), icon: icon, tint: theme.accent,
            text: .constant(observed.map(String.init) ?? ""),
            focus: $focusedField, focusValue: .value(field), detail: nil,
            editable: false, observed: observed != nil
        )
        .environment(\.trainerUnavailableFieldHelp,
                     observed == nil ? localization.string(model.liveValueUnavailableReason) : "")
    }
}


private struct DeadCellsBlueprintDiscoveryRow: View {
    let model: DeadCellsModel
    // Bind callbacks to the identity that mounted this row, even if SwiftUI
    // updates its observed model before retiring the old popup coordinator.
    let owner: DeadCellsModel.ProgressionOwner
    let function: DeadCellsDestination
    let category: String
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?

    var body: some View {
        let title = localization.string(function.titleKey)
        let reason = model.blueprintDiscoveryUnavailable
        let choices = categoryChoices
        let available = choices ?? []
        let selected = selectedChoice(in: available)
        let help = localization.string(reason?.key ?? function.titleKey + (choices?.isEmpty == true ? ".empty" : ".help"))
        TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: reason == nil ? theme.accent : theme.inactive,
            emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: selected.map(name) ?? "—"),
                entries: available.map { choice in
                    .item(id: choice.id, label: TrainerPopupLabel(primary: name(choice)),
                          enabled: reason == nil, selected: choice.id == selected?.id,
                          toolTip: model.equipment.officialItemDescription(choice.id, language: localization.language))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.\(function.id).choice"
            ) { id in
                guard owner == model.progressionOwner, model.blueprintDiscoveryUnavailable == nil,
                      categoryChoices?.contains(where: { $0.id == id }) == true else { return }
                selection = id
            }
            .trainerPicker(.rowAction, state: reason == nil && !available.isEmpty ? .interactive : .unavailable)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: reason == nil && selected != nil, helpText: help, accessibilityLabel: title
            ) {
                guard owner == model.progressionOwner, let selected,
                      selected == selectedChoice(in: categoryChoices ?? []) else { return }
                model.discoverBlueprint(selected, as: function)
            }
            .accessibilityIdentifier("deadcells.\(function.id).action")
        }
        .onChange(of: available.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }

    private var categoryChoices: [DeadCellsLiveChoice]? {
        model.liveDiscoveryChoices?.filter { $0.category == category }
    }

    private func selectedChoice(in choices: [DeadCellsLiveChoice]) -> DeadCellsLiveChoice? {
        choices.first { $0.id == selection } ?? choices.first
    }

    private func name(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[localization.language.rawValue] ?? choice.title
    }
}

private struct DeadCellsRuneGrantRow: View {
    let model: DeadCellsModel
    let runes: DeadCellsLiveObservation.PermanentRunes?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?

    var body: some View {
        let owner = model.progressionOwner
        let function = DeadCellsWorkbench.unlockRune
        let title = localization.string(function.titleKey)
        let choices = runes?.grants.filter { $0.choice != nil } ?? []
        let selected = choices.first { $0.id == selection }
            ?? choices.first { $0.available && !$0.owned }
            ?? choices.first
        let reason = runes == nil
            ? model.liveValueUnavailableReason
            : (selected.map { model.runeGrantUnavailable($0) } ?? model.liveValueUnavailableReason)
        let canGrant = reason == nil && selected != nil
        let help = reason.map { localization.string($0) }
            ?? (selected == nil ? localization.string("deadcells.status.notAvailableInRun") : "")
        TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: canGrant ? theme.accent : theme.inactive,
            emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: selected.map(runeLabel) ?? TrainerPopupLabel(primary: "—"),
                entries: choices.compactMap { rune in
                    guard let choice = rune.choice else { return nil }
                    return .item(id: rune.id, label: runeLabel(rune),
                                 enabled: !rune.owned && rune.available, selected: rune.id == selected?.id,
                                 toolTip: model.equipment.officialItemDescription(choice.id, language: localization.language))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.unlockRune.choice",
                toolTip: selected == nil ? (help.isEmpty ? nil : help) : nil
            ) { id in
                if owner == model.progressionOwner { selection = id }
            }
            .trainerPicker(.rowAction, state: !choices.isEmpty ? .interactive : .unavailable)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: canGrant, helpText: help, accessibilityLabel: title
            ) {
                if owner == model.progressionOwner, let selected { model.grantLiveRune(selected) }
            }
        }
    }

    private func runeLabel(_ rune: DeadCellsLiveObservation.PermanentRunes.Grant) -> TrainerPopupLabel {
        let primary = rune.choice.map(choiceTitle) ?? "—"
        var suffixes: [String] = []
        if rune.owned {
            suffixes.append(" · " + localization.string("deadcells.feature.unlockRune.owned"))
        } else if !rune.available {
            suffixes.append(" · " + localization.string("deadcells.feature.unlockRune.unavailable"))
        }
        return TrainerPopupLabel(primary: primary, mutedSuffixes: suffixes)
    }

    private func choiceTitle(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[localization.language.rawValue] ?? choice.title
    }
}
