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
                if let runes = model.livePermanentRunes {
                    DeadCellsRuneGrantRow(model: model, runes: runes)
                } else {
                    unavailableRuneRow
                }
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

    private var unavailableRuneRow: some View {
        let rune = DeadCellsWorkbench.unlockRune
        let title = localization.string(rune.titleKey)
        let reason = localization.string(model.liveValueUnavailableReason)
        return TrainerLabeledControlRow(title: title, icon: rune.icon, tint: theme.inactive,
                                        emphasized: false, helpText: reason, layout: .pickerAction) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: localization.string("deadcells.status.notLoaded")),
                entries: [], accessibilityLabel: title, accessibilityIdentifier: "deadcells.unlockRune.choice"
            ) { _ in }
            .trainerPicker(.rowAction, state: .unavailable)
            TrainerSecondaryActionButton(title: localization.string(rune.titleKey + ".action"),
                                         enabled: false, helpText: reason, accessibilityLabel: title) {}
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
                entries: [
                    .item(id: "$load", label: TrainerPopupLabel(primary: localization.string(function.titleKey + ".load")),
                          enabled: reason == nil, selected: false)
                ] + available.map { choice in
                    .item(id: choice.id, label: TrainerPopupLabel(primary: name(choice)),
                          enabled: reason == nil, selected: choice.id == selected?.id,
                          toolTip: model.officialItemDescription(choice.id, language: localization.language))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.\(function.id).choice"
            ) { id in
                guard owner == model.progressionOwner, model.blueprintDiscoveryUnavailable == nil else { return }
                if id == "$load" {
                    model.loadDiscoverableBlueprints(function)
                } else if categoryChoices?.contains(where: { $0.id == id }) == true {
                    selection = id
                }
            }
            .trainerPicker(.rowAction, state: reason == nil ? .interactive : .unavailable)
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
    let runes: DeadCellsLiveObservation.PermanentRunes
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?

    var body: some View {
        let owner = model.progressionOwner
        let function = DeadCellsWorkbench.unlockRune
        let title = localization.string(function.titleKey)
        let choices = runes.grants.filter { $0.choice != nil }
        let selected = choices.first { $0.id == selection } ?? choices.first { $0.available && !$0.owned } ?? choices.first
        let reason = selected.map { model.runeGrantUnavailable($0) } ?? model.liveValueUnavailableReason
        let help = reason.map { localization.string($0) } ?? ""
        TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: reason == nil ? theme.accent : theme.inactive,
            emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: selected?.choice.map(choiceTitle) ?? "—"),
                entries: choices.compactMap { rune in
                    guard let choice = rune.choice else { return nil }
                    return .item(id: rune.id, label: TrainerPopupLabel(primary: choiceTitle(choice)),
                                 enabled: true, selected: rune.id == selected?.id,
                                 toolTip: model.officialItemDescription(choice.id, language: localization.language))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.unlockRune.choice"
            ) { id in
                if owner == model.progressionOwner { selection = id }
            }
            .trainerPicker(.rowAction)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: reason == nil, helpText: help, accessibilityLabel: title
            ) {
                if owner == model.progressionOwner, let selected { model.grantLiveRune(selected) }
            }
        }
    }

    private func choiceTitle(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[localization.language.rawValue] ?? choice.title
    }
}
