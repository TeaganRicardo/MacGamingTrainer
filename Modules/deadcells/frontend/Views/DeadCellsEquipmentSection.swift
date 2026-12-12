import SwiftUI
import TrainerCore

struct DeadCellsEquipmentSection: View {
    @Bindable var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let section = DeadCellsWorkbenchSection.equipment
        let item = model.selectedLiveEquipment
        let target = item.map { EquippedTarget(run: model.runGeneration, slot: $0.slot, token: $0.token) }
        TrainerSection(title: text(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                equippedSlot
                equippedItemSummary(item)
                DeadCellsGearLevelRow(model: model, item: item).id(target)
                DeadCellsGearQualityRow(model: model, item: item).id(target)
                equippedActionRow(DeadCellsCheats.makeLegendary, command: .liveMakeLegendary,
                                  item: item, action: model.makeLiveEquipmentLegendary)
                DeadCellsEquipmentModifierRow(model: model, item: item).id(target)
                equippedActionRow(DeadCellsCheats.reforge, command: .liveReforge,
                                  item: item, action: model.reforgeLiveEquipment)
            }
            .trainerGroupedRows()
            replacementPanel(item)
            VStack(spacing: 1) {
                DeadCellsWardrobeRow(model: model, kind: .outfit)
                    .id(model.wardrobeOwner(.outfit))
                DeadCellsWardrobeRow(model: model, kind: .head)
                    .id(model.wardrobeOwner(.head))
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private struct EquippedTarget: Hashable {
        let run: UInt64
        let slot: String
        let token: Int
    }

    private func itemName(_ item: DeadCellsLiveEquipment) -> String {
        item.names[localization.language.rawValue] ?? item.title
    }

    @ViewBuilder
    private func equippedItemSummary(_ item: DeadCellsLiveEquipment?) -> some View {
        if let item {
            TrainerLabeledControlRow(
                title: itemName(item), icon: .crystal, tint: theme.accent, emphasized: true
            ) {
                EmptyView()
            }
        } else {
            let reason = model.equipmentUnavailableReason(.liveGearLevel, item: nil)
            TrainerEmptyState(text: reason.map { localization.string($0) } ?? "")
        }
    }

    private var slotTitle: String {
        text(model.selectedEquipmentSlot?.titleKey ?? "deadcells.feature.equipment.chooseSlot")
    }

    private var equippedSlot: some View {
        let generation = model.runGeneration
        let title = text("deadcells.feature.equipment.equippedSlot")
        return TrainerLabeledControlRow(
            title: title, icon: DeadCellsWorkbench.acquireEquipment.icon, tint: theme.accent, emphasized: true
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: slotTitle),
                entries: DeadCellsEquipmentSlot.allCases.map { slot in
                    let equipped = model.equippedItem(in: slot)
                    return .item(
                        id: slot.rawValue,
                        label: TrainerPopupLabel(primary: text(slot.titleKey), mutedSuffixes: equipped.map { [" · " + itemName($0)] } ?? []),
                        enabled: true,
                        selected: slot == model.selectedEquipmentSlot,
                        toolTip: equipped.flatMap { model.officialItemDescription($0.itemId, language: localization.language) }
                    )
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.equipment.equippedSlot"
            ) { id in
                if generation == model.runGeneration { model.selectedEquipmentSlot = DeadCellsEquipmentSlot(rawValue: id) }
            }
            .id(generation)
            .trainerPicker(.rowValue)
        }
    }

    private func replacementPanel(_ item: DeadCellsLiveEquipment?) -> some View {
        let function = DeadCellsWorkbench.acquireEquipment
        let target = item.map { EquippedTarget(run: model.runGeneration, slot: $0.slot, token: $0.token) }
        return TrainerAcquisitionPanel(
            title: text(function.titleKey), icon: function.icon, search: $model.equipmentSearch,
            searchPlaceholder: text("deadcells.feature.acquireEquipment.search"),
            clearLabel: localization.localized("host.search.clear")
        ) {
            EmptyView()
        } rows: {
            DeadCellsEquipmentReplacementRows(model: model, item: item, slotTitle: slotTitle, currentName: item.map(itemName))
                .id(target)
        }
        .onChange(of: target) { _, _ in model.equipmentSearch = "" }
    }

    private func equippedActionRow(
        _ function: TrainerCheatDefinition, command: DeadCellsCommand, item: DeadCellsLiveEquipment?,
        action: @escaping (DeadCellsLiveEquipment) -> Void
    ) -> some View {
        let generation = model.runGeneration
        let reason = model.equipmentUnavailableReason(command, item: item)
        let title = function.label.resolve(using: localization)
        let help = reason.map { localization.string($0) } ?? function.help?.resolve(using: localization) ?? ""
        return TrainerCheatOneShotRow(definition: function, tint: reason == nil ? theme.accent : theme.inactive) {
            EmptyView()
        } actionButton: {
            TrainerSecondaryActionButton(title: text(function.label.rawKey + ".action"),
                                         enabled: reason == nil, helpText: help,
                                         accessibilityLabel: title) {
                if generation == model.runGeneration, let item { action(item) }
            }
            .accessibilityIdentifier("deadcells.\(function.id).action")
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }
}

private struct DeadCellsWardrobeRow: View {
    private static let loadID = "loadWardrobe"
    let model: DeadCellsModel
    let kind: DeadCellsWardrobeKind
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?

    var body: some View {
        let function = kind.function
        let title = localization.string(function.titleKey)
        let availability = model.wardrobeUnavailable(kind)
        let owner = model.wardrobeOwner(kind)
        let wardrobe = model.wardrobeSelection(for: kind)
        let choices = wardrobe?.choices ?? []
        let selected = choices.first { $0.id == selection }
        let canWear = availability == nil && wardrobe?.menuID != nil && selected != nil
            && selected?.id != wardrobe?.currentID
        let help = localization.string(availability?.key ?? function.titleKey + ".help")
        return TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: availability == nil ? theme.accent : theme.inactive,
            emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: (selected ?? wardrobe?.current).map(name) ?? "—"),
                entries: [
                    .item(id: Self.loadID, label: TrainerPopupLabel(primary: localization.string(function.titleKey + ".load")),
                          enabled: availability == nil, selected: false)
                ] + choices.map { choice in
                    .item(id: choice.id, label: TrainerPopupLabel(primary: name(choice)),
                          enabled: availability == nil, selected: choice.id == (selected?.id ?? wardrobe?.currentID),
                          toolTip: model.officialItemDescription(choice.id, language: localization.language))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.\(function.id).choice"
            ) { id in
                guard owner == model.wardrobeOwner(kind) else { return }
                if id == Self.loadID { model.loadWardrobe(kind) } else { selection = id }
            }
            .trainerPicker(.rowAction, state: availability == nil ? .interactive : .unavailable)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: canWear, helpText: help, accessibilityLabel: title
            ) {
                if owner == model.wardrobeOwner(kind), let selected { model.wearWardrobeChoice(selected.id, kind: kind) }
            }
        }
    }

    private func name(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[localization.language.rawValue] ?? choice.title
    }
}

private struct DeadCellsGearQualityRow: View {
    let model: DeadCellsModel
    let item: DeadCellsLiveEquipment?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var draft: Int?

    var body: some View {
        let generation = model.runGeneration
        let function = DeadCellsWorkbench.quality
        let title = localization.string(function.titleKey)
        let reason = model.equipmentUnavailableReason(.liveGearQuality, item: item)
        let help = reason.map { localization.string($0) } ?? ""
        let selected = draft ?? item?.quality
        TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: reason == nil ? theme.accent : theme.inactive,
            emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: item?.legendary == true
                    ? localization.string("deadcells.feature.quality.legendary") : selected.map { equipmentQualityTitle($0, localization: localization) } ?? "—"),
                entries: reason == nil ? (0...3).map { grade in
                    .item(id: String(grade), label: TrainerPopupLabel(primary: equipmentQualityTitle(grade, localization: localization)),
                          enabled: true, selected: grade == selected)
                } : [],
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.equipment.edit.quality"
            ) { value in draft = Int(value) }
            .trainerPicker(.rowAction, state: reason == nil ? .interactive : .unavailable)
            TrainerShortcutBadgeSlot(text: nil)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: reason == nil && selected != item?.quality, helpText: help,
                accessibilityLabel: title
            ) {
                if generation == model.runGeneration, let item, let selected { model.setLiveGearQuality(selected, item: item) }
                draft = nil
            }
            .accessibilityIdentifier("deadcells.quality.action")
        }
    }

}

/// The existing Apply button writes only an explicit, changed draft.
private struct DeadCellsGearLevelRow: View {
    let model: DeadCellsModel
    let item: DeadCellsLiveEquipment?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var draft: String?

    var body: some View {
        let generation = model.runGeneration
        let function = DeadCellsWorkbench.gearLevel
        let reason = model.equipmentUnavailableReason(.liveGearLevel, item: item)
        let help = reason.map { localization.string($0) } ?? ""
        let editable = reason == nil
        TrainerLabeledControlRow(
            title: localization.string(function.titleKey), icon: function.icon,
            tint: editable ? theme.accent : theme.inactive, emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNumberField(
                text: Binding(
                    get: { draft ?? observedLevel },
                    set: { draft = $0 == observedLevel ? nil : $0 }
                ),
                placeholder: "—",
                accessibilityLabel: localization.string(function.titleKey),
                accessibilityIdentifier: "deadcells.equipment.edit.level",
                width: theme.inlineFieldWidth,
                enabled: editable,
                onCommit: complete
            )
            TrainerShortcutBadgeSlot(text: nil)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: editable && editedLevel != nil,
                helpText: help, accessibilityLabel: localization.string(function.titleKey)
            ) {
                guard generation == model.runGeneration, let item, let level = editedLevel else { return }
                model.setLiveGearLevel(level, item: item)
                draft = nil
            }
            .accessibilityIdentifier("deadcells.gearLevel.action")
        }
    }

    private var observedLevel: String { item.map { String($0.level) } ?? "" }

    private var editedLevel: Int? {
        guard let item, let draft, let level = parseEquipmentLevel(draft), level != item.level else { return nil }
        return level
    }

    private func complete(_ completion: TrainerTextField.Completion) -> String {
        guard completion.changed else { return completion.text }
        guard let level = parseEquipmentLevel(completion.text) else {
            return completion.rejected(
                message: localization.string("deadcells.error.invalidValue"),
                restoring: observedLevel
            )
        }
        return String(level)
    }

}

private func parseEquipmentLevel(_ text: String) -> Int? {
    guard let level = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          (1 ... 50).contains(level) else { return nil }
    return level
}

@MainActor
private func equipmentQualityTitle(_ quality: Int, localization: TrainerLocalizationStore) -> String {
    switch quality {
    case 0: localization.string("deadcells.feature.quality.normal")
    case 1: "+"
    case 2: "++"
    case 3: "S"
    default: "—"
    }
}

private struct DeadCellsEquipmentReplacementRows: View {
    let model: DeadCellsModel
    let item: DeadCellsLiveEquipment?
    let slotTitle: String
    let currentName: String?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?
    @State private var levelDraft: String?
    @State private var quality = 0

    var body: some View {
        let generation = model.runGeneration
        let workbench = DeadCellsWorkbench.self
        let available = item.map(model.liveReplacementChoices) ?? []
        let choices = matching(available)
        let chosen = choices.first { $0.id == selection }
        let level = parseEquipmentLevel(levelDraft ?? initialLevel)
        let issue = model.equipmentUnavailableReason(.liveReplaceEquipment, item: item)
        let canReplace = chosen != nil && level != nil && issue == nil
        let reason = issue.map { localization.string($0) } ?? ""
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            if available.isEmpty {
                TrainerEmptyState(text: reason)
            } else if choices.isEmpty {
                TrainerEmptyState(text: text("host.resource.noMatches"))
            }
            VStack(spacing: 1) {
                row("deadcells.feature.acquireEquipment.item", icon: workbench.acquireEquipment.icon,
                    enabled: !choices.isEmpty, help: reason) {
                    itemPicker(choices, chosen: chosen)
                }
                row(workbench.gearLevel.titleKey, icon: workbench.gearLevel.icon, enabled: !available.isEmpty, help: reason) {
                    TrainerNumberField(
                        text: Binding(get: { levelDraft ?? initialLevel }, set: { levelDraft = $0 }),
                        placeholder: "—",
                        accessibilityLabel: text(workbench.gearLevel.titleKey),
                        accessibilityIdentifier: "deadcells.acquireEquipment.level",
                        width: theme.inlineFieldWidth,
                        enabled: !available.isEmpty,
                        onCommit: validateLevel
                    )
                }
                row("deadcells.feature.acquireEquipment.quality", icon: workbench.quality.icon,
                    enabled: chosen != nil && issue == nil, help: reason) {
                    qualityPicker(enabled: chosen != nil && issue == nil)
                }
                row("deadcells.feature.equipment.replaceIn", icon: workbench.acquireEquipment.icon,
                    enabled: canReplace, help: reason) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(slotTitle)
                        if let currentName, !currentName.isEmpty {
                            Text(currentName).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.trailing)
                    TrainerSecondaryActionButton(
                        title: text("deadcells.feature.equipment.replace"),
                        enabled: canReplace, helpText: reason,
                        accessibilityLabel: text(workbench.acquireEquipment.titleKey),
                        role: .destructive
                    ) {
                        guard generation == model.runGeneration, let item, let level, let chosen, matching(model.liveReplacementChoices(for: item))
                            .contains(where: { $0.id == chosen.id }) else { return }
                        model.replaceLiveEquipment(chosen.id, level: level, quality: quality, item: item)
                    }
                    .accessibilityIdentifier("deadcells.acquireEquipment.action")
                }
            }
            .trainerGroupedRows()
        }
        .onChange(of: choices.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
        .onChange(of: selection) { _, _ in quality = 0 }
    }

    private var initialLevel: String {
        guard let level = item?.level, (1 ... 50).contains(level) else { return "" }
        return String(level)
    }

    private func validateLevel(_ completion: TrainerTextField.Completion) -> String {
        guard completion.changed else { return completion.text }
        guard let level = parseEquipmentLevel(completion.text) else {
            return completion.rejected(message: text("deadcells.error.invalidValue"), restoring: initialLevel)
        }
        return String(level)
    }

    private func matching(_ available: [DeadCellsLiveChoice]) -> [DeadCellsLiveChoice] {
        let query = model.equipmentSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let locale = Locale(identifier: localization.language.rawValue)
        return available.filter { item in
            query.isEmpty || ([item.title] + (item.names.map { Array($0.values) } ?? []))
                .contains { $0.localizedStandardContains(query) }
        }
        .sorted { first, second in
            let order = name(first).compare(name(second), options: [.caseInsensitive, .numeric], locale: locale)
            return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }
    }

    private func itemPicker(_ choices: [DeadCellsLiveChoice], chosen: DeadCellsLiveChoice?) -> some View {
        TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: chosen.map(name) ?? text("deadcells.feature.acquireEquipment.chooseItem")),
            entries: choices.map { choice in
                .item(id: choice.id, label: TrainerPopupLabel(primary: name(choice)), enabled: true,
                      selected: choice.id == selection,
                      toolTip: model.officialItemDescription(choice.id, language: localization.language))
            },
            accessibilityLabel: text("deadcells.feature.acquireEquipment.item"),
            accessibilityIdentifier: "deadcells.acquireEquipment.item"
        ) { selection = $0 }
        .trainerPicker(.rowValue, state: choices.isEmpty ? .unavailable : .interactive)
    }

    private func qualityPicker(enabled: Bool) -> some View {
        let title = text("deadcells.feature.acquireEquipment.quality")
        return TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: equipmentQualityTitle(quality, localization: localization)),
            entries: (0...3).map { grade in
                .item(id: String(grade),
                      label: TrainerPopupLabel(primary: equipmentQualityTitle(grade, localization: localization)),
                      enabled: enabled, selected: grade == quality)
            },
            accessibilityLabel: title,
            accessibilityIdentifier: "deadcells.acquireEquipment.quality"
        ) { id in
            if let grade = Int(id) { quality = grade }
        }
        .trainerPicker(.rowValue, state: enabled ? .interactive : .unavailable)
    }

    private func row<Control: View>(
        _ key: String, icon: TrainerSemanticIcon, enabled: Bool = false, help: String, @ViewBuilder controls: () -> Control
    ) -> some View {
        TrainerLabeledControlRow(
            title: text(key), icon: icon, tint: enabled ? theme.accent : theme.inactive,
            emphasized: false, helpText: help, controls: controls
        )
    }

    private func name(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[localization.language.rawValue] ?? choice.title
    }

    private func text(_ key: String) -> String { localization.string(key) }
}

private struct DeadCellsEquipmentModifierRow: View {
    private struct Option {
        let choice: DeadCellsLiveChoice
        let action: String
        var inactive = false
        var count = 1

        var id: String { "\(action).\(choice.id)" }
        var editable: Bool { choice.category != "traits" }
    }

    private static let loadID = "loadCompatibility"
    private static let keyPrefix = "deadcells.feature.equipment."

    let model: DeadCellsModel
    let item: DeadCellsLiveEquipment?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?

    var body: some View {
        let generation = model.runGeneration
        let function = DeadCellsWorkbench.setModifier
        let reason = model.equipmentUnavailableReason(.liveAffix, item: item)
        let help = reason.map { localization.string($0) } ?? ""
        let compatible = item.flatMap(model.compatibleLiveAffixes(for:))
        let canLoad = item != nil && compatible == nil
        let current = currentOptions
        let currentIDs = Set(current.map { $0.choice.id })
        let additions = ordered((compatible ?? []).filter { !currentIDs.contains($0.id) }.map {
            Option(choice: $0, action: "add")
        })
        let options = current + additions
        let selected = options.first { $0.id == selection && $0.editable }
        let canApply = selected != nil && reason == nil
        return TrainerLabeledControlRow(
            title: localization.string(function.titleKey), icon: function.icon,
            tint: reason == nil ? theme.accent : theme.inactive, emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: selected.map(label) ?? TrainerPopupLabel(primary: item == nil ? "—" : text("selectModifier")),
                entries: entries(current: current, additions: additions, canLoad: canLoad, loadEnabled: reason == nil),
                accessibilityLabel: localization.string("deadcells.feature.modifier"),
                accessibilityIdentifier: "deadcells.setModifier.choice"
            ) { id in
                guard generation == model.runGeneration else { return }
                if id == Self.loadID {
                    if let item { model.requestLiveAffixChoices(for: item) }
                } else {
                    selection = id
                }
            }
            .trainerPicker(.rowAction, state: !options.isEmpty || (canLoad && reason == nil)
                           ? .interactive : .unavailable)
            TrainerShortcutBadgeSlot(text: nil)
            TrainerSecondaryActionButton(
                title: selected.map { text($0.action == "add" ? "addModifier" : "removeModifier") }
                    ?? localization.string(function.titleKey + ".action"),
                enabled: canApply, helpText: help,
                accessibilityLabel: localization.string(function.titleKey),
                role: selected?.action == "remove" ? .destructive : nil
            ) {
                if generation == model.runGeneration, let item, let selected { model.performLiveAffix(selected.action, id: selected.choice.id, item: item) }
            }
            .accessibilityIdentifier("deadcells.setModifier.action")
        }
        .onChange(of: options.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }

    private var currentOptions: [Option] {
        guard let item else { return [] }
        let current = item.affixes + item.inactiveAffixes
        let counts = Dictionary(grouping: current, by: \.id).mapValues(\.count)
        let activeIDs = Set(item.affixes.map(\.id))
        var usedIDs = Set<String>()
        return ordered(current.compactMap { choice in
            guard usedIDs.insert(choice.id).inserted else { return nil }
            return Option(
                choice: choice,
                action: "remove",
                inactive: !activeIDs.contains(choice.id),
                count: counts[choice.id] ?? 1
            )
        })
    }

    private func entries(current: [Option], additions: [Option], canLoad: Bool,
                         loadEnabled: Bool) -> [TrainerPopupMenuEntry] {
        var entries: [TrainerPopupMenuEntry] = []
        if !current.isEmpty {
            entries.append(.sectionHeader(text("currentModifiers")))
            entries += current.map(entry)
        }
        if canLoad || !additions.isEmpty {
            entries.append(.sectionHeader(text("compatibleModifiers")))
            if canLoad {
                entries.append(.item(
                    id: Self.loadID,
                    label: TrainerPopupLabel(primary: text("loadModifiers")),
                    enabled: loadEnabled,
                    selected: false
                ))
            } else {
                entries += additions.map(entry)
            }
        }
        return entries
    }

    private func entry(_ option: Option) -> TrainerPopupMenuEntry {
        .item(id: option.id, label: label(option), enabled: option.editable, selected: option.id == selection)
    }

    private func label(_ option: Option) -> TrainerPopupLabel {
        let count = option.count > 1 ? [" ×\(option.count)"] : []
        let inactive = option.inactive ? [" · " + text("inactiveModifier")] : []
        return TrainerPopupLabel(primary: name(option.choice), mutedSuffixes: count + inactive)
    }

    private func text(_ name: String) -> String { localization.string(Self.keyPrefix + name) }

    private func name(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[localization.language.rawValue] ?? choice.title
    }

    private func ordered(_ options: [Option]) -> [Option] {
        let locale = Locale(identifier: localization.language.rawValue)
        return options.sorted { first, second in
            let order = name(first.choice).compare(name(second.choice), options: [.caseInsensitive, .numeric], locale: locale)
            return order == .orderedSame ? first.id < second.id : order == .orderedAscending
        }
    }
}
