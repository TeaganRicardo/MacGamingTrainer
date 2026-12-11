import SwiftUI
import TrainerCore

struct DeadCellsEquipmentSection: View {
    @Bindable var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selectedSlot: String?

    var body: some View {
        let section = DeadCellsWorkbenchSection.equipment
        let planned = DeadCellsPlannedFunctions.self
        let item = equippedItem(in: selectedSlot)
        TrainerSection(title: text(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                equippedSlot
                equippedItemSummary(item)
                if let item {
                    DeadCellsGearLevelRow(model: model, item: item)
                        .id(EquippedTarget(run: model.liveEquipmentGeneration, slot: item.slot, token: item.token))
                } else {
                    DeadCellsPlannedActionRow(model: model, function: planned.gearLevel) {
                        levelField(id: "equipment.edit.level", reason: reason(planned.gearLevel))
                    }
                }
                if let item {
                    DeadCellsGearQualityRow(model: model, item: item)
                        .id(EquippedTarget(run: model.liveEquipmentGeneration, slot: item.slot, token: item.token))
                } else {
                    editChoice(planned.quality, labelKey: planned.quality.titleKey)
                }
                TrainerLabeledControlRow(
                    title: text(planned.makeLegendary.titleKey), icon: planned.makeLegendary.icon,
                    tint: theme.accent, emphasized: false,
                    helpText: text("deadcells.feature.makeLegendary.help")
                ) {
                    TrainerSecondaryActionButton(
                        title: text(planned.makeLegendary.titleKey + ".action"),
                        enabled: item.map(model.canMakeLiveEquipmentLegendary) == true,
                        helpText: text("deadcells.feature.makeLegendary.help"),
                        accessibilityLabel: text(planned.makeLegendary.titleKey)
                    ) {
                        if let item { model.makeLiveEquipmentLegendary(item) }
                    }
                }
                if let item {
                    DeadCellsEquipmentModifierRow(model: model, item: item)
                        .id(EquippedTarget(run: model.liveEquipmentGeneration, slot: item.slot, token: item.token))
                } else {
                    editChoice(planned.setModifier, labelKey: "deadcells.feature.modifier")
                }
                if let item, item.slot != "amulet" {
                    TrainerLabeledControlRow(
                        title: text(planned.reforge.titleKey), icon: planned.reforge.icon,
                        tint: theme.accent, emphasized: false,
                        helpText: text("deadcells.feature.reforge.help")
                    ) {
                        TrainerSecondaryActionButton(
                            title: text("deadcells.feature.reforge.action"),
                            enabled: model.canReforgeLiveEquipment(item),
                            helpText: text("deadcells.feature.reforge.help"),
                            accessibilityLabel: text(planned.reforge.titleKey)
                        ) {
                            model.reforgeLiveEquipment(item)
                        }
                    }
                } else {
                    DeadCellsPlannedActionRow(model: model, function: planned.reforge)
                }
            }
            .trainerGroupedRows()
            replacementPanel(item)
            VStack(spacing: 1) {
                DeadCellsWardrobeRow(model: model, kind: .outfit)
                    .id(model.wardrobeSelection(for: .outfit)?.menuID)
                DeadCellsWardrobeRow(model: model, kind: .head)
                    .id(model.wardrobeSelection(for: .head)?.menuID)
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private struct EquippedTarget: Hashable {
        let run: Int?
        let slot: String
        let token: Int
    }

    private static let nativeSlots = [
        "deadcells.feature.slot.primary": "weapon1",
        "deadcells.feature.slot.secondary": "weapon2",
        "deadcells.feature.slot.leftSkill": "skill1",
        "deadcells.feature.slot.rightSkill": "skill2",
        "deadcells.feature.slot.amulet": "amulet",
        "deadcells.feature.slot.backpack": "backpack",
    ]

    private func equippedItem(in slotKey: String?) -> DeadCellsLiveEquipment? {
        guard let slotKey, let slot = Self.nativeSlots[slotKey] else { return nil }
        return model.liveEquipment.first { $0.slot == slot }
    }

    private func itemName(_ item: DeadCellsLiveEquipment) -> String {
        item.names[localization.language.rawValue] ?? item.title
    }

    @ViewBuilder
    private func equippedItemSummary(_ item: DeadCellsLiveEquipment?) -> some View {
        if let item {
            TrainerLabeledControlRow(
                title: itemName(item), icon: TrainerSemanticIcon.Concept.item, tint: theme.accent, emphasized: true
            ) {
                EmptyView()
            }
        } else {
            let key = if selectedSlot == nil {
                "deadcells.feature.equipment.chooseSlot"
            } else if model.liveEquipmentGeneration != nil {
                "deadcells.feature.equipment.emptySlot"
            } else {
                "deadcells.feature.equipment.equippedUnavailable"
            }
            TrainerEmptyState(text: text(key))
        }
    }

    private var slotTitle: String {
        selectedSlot.map { text($0) } ?? text("deadcells.feature.equipment.chooseSlot")
    }

    private var equippedSlot: some View {
        let title = text("deadcells.feature.equipment.equippedSlot")
        return TrainerLabeledControlRow(
            title: title, icon: TrainerSemanticIcon.Section.inventory, tint: theme.accent, emphasized: true
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: slotTitle),
                entries: DeadCellsPlannedFunctions.slots.map { key in
                    let equipped = equippedItem(in: key).map { " · " + itemName($0) }
                    return .item(
                        id: key,
                        label: TrainerPopupLabel(primary: text(key), mutedSuffixes: equipped.map { [$0] } ?? []),
                        enabled: true,
                        selected: key == selectedSlot
                    )
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.equipment.equippedSlot"
            ) { selectedSlot = $0 }
            .trainerPicker(.rowValue)
        }
    }

    private func replacementPanel(_ item: DeadCellsLiveEquipment?) -> some View {
        let function = DeadCellsPlannedFunctions.acquireEquipment
        let target = item.map { EquippedTarget(run: model.liveEquipmentGeneration, slot: $0.slot, token: $0.token) }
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

    private func editChoice(_ function: DeadCellsPlannedFunction, labelKey: String) -> some View {
        DeadCellsPlannedActionRow(model: model, function: function) {
            DeadCellsPlannedPicker(labelKey: labelKey, identifier: "\(function.id).choice",
                                   role: .rowAction, reason: reason(function), emptyTitle: "—")
        }
    }

    private func levelField(id: String, reason: String) -> some View {
        TrainerNumberField(text: .constant(""), placeholder: "—",
                           accessibilityLabel: text(DeadCellsPlannedFunctions.gearLevel.titleKey),
                           accessibilityIdentifier: "deadcells.\(id)", width: theme.inlineFieldWidth,
                           enabled: false)
            .help(reason)
    }

    private func reason(_ function: DeadCellsPlannedFunction) -> String { localization.string(function.reason) }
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
                          enabled: availability == nil, selected: choice.id == (selected?.id ?? wardrobe?.currentID))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.\(function.id).choice"
            ) { id in
                if id == Self.loadID { model.loadWardrobe(kind) } else { selection = id }
            }
            .trainerPicker(.rowAction, state: availability == nil ? .interactive : .unavailable)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: canWear, helpText: help, accessibilityLabel: title
            ) {
                if let selected { model.wearWardrobeChoice(selected.id, kind: kind) }
            }
        }
    }

    private func name(_ choice: DeadCellsLiveChoice) -> String {
        choice.names?[localization.language.rawValue] ?? choice.title
    }
}

private struct DeadCellsGearQualityRow: View {
    let model: DeadCellsModel
    let item: DeadCellsLiveEquipment
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var draft: Int?

    var body: some View {
        let function = DeadCellsPlannedFunctions.quality
        let title = localization.string(function.titleKey)
        let editable = model.canEditLiveGearQuality(item)
        let selected = draft ?? item.quality
        TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: editable ? theme.accent : theme.inactive,
            emphasized: false, layout: .pickerAction
        ) {
            if editable {
                TrainerNestedPopupButton(
                    title: TrainerPopupLabel(primary: qualityTitle(selected)),
                    entries: (0...3).map { grade in
                        .item(id: String(grade), label: TrainerPopupLabel(primary: qualityTitle(grade)),
                              enabled: true, selected: grade == selected)
                    },
                    accessibilityLabel: title,
                    accessibilityIdentifier: "deadcells.equipment.edit.quality"
                ) { value in draft = Int(value) }
                .trainerPicker(.rowAction)
            } else {
                Text(item.legendary ? localization.string("deadcells.feature.quality.legendary")
                     : qualityTitle(item.quality))
            }
            TrainerShortcutBadgeSlot(text: nil)
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: editable && selected != item.quality,
                accessibilityLabel: title
            ) {
                model.setLiveGearQuality(selected, item: item)
                draft = nil
            }
            .accessibilityIdentifier("deadcells.quality.action")
        }
    }

    private func qualityTitle(_ quality: Int) -> String {
        switch quality {
        case 0: localization.string("deadcells.feature.quality.normal")
        case 1: "+"
        case 2: "++"
        case 3: "S"
        default: "—"
        }
    }
}

/// The existing Apply button writes only an explicit, changed draft.
private struct DeadCellsGearLevelRow: View {
    let model: DeadCellsModel
    let item: DeadCellsLiveEquipment
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var draft: String?

    var body: some View {
        let function = DeadCellsPlannedFunctions.gearLevel
        let editable = model.canEditLiveEquipment
        let canApply = editable && editedLevel != nil
        TrainerLabeledControlRow(
            title: localization.string(function.titleKey), icon: function.icon,
            tint: editable ? theme.accent : theme.inactive, emphasized: false, layout: .pickerAction
        ) {
            TrainerNumberField(
                text: Binding(
                    get: { draft ?? String(item.level) },
                    set: { draft = $0 == String(item.level) ? nil : $0 }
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
                enabled: canApply,
                accessibilityLabel: localization.string(function.titleKey)
            ) {
                guard model.canEditLiveEquipment, let level = editedLevel else { return }
                model.setLiveGearLevel(level, item: item)
                draft = nil
            }
            .accessibilityIdentifier("deadcells.gearLevel.action")
        }
    }

    private var editedLevel: Int? {
        guard let draft, let level = parseEquipmentLevel(draft), level != item.level else { return nil }
        return level
    }

    private func complete(_ completion: TrainerTextField.Completion) -> String {
        guard completion.changed else { return completion.text }
        guard let level = parseEquipmentLevel(completion.text) else {
            return completion.rejected(
                message: localization.string("deadcells.error.invalidValue"),
                restoring: String(item.level)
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

private struct DeadCellsEquipmentReplacementRows: View {
    let model: DeadCellsModel
    let item: DeadCellsLiveEquipment?
    let slotTitle: String
    let currentName: String?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?
    @State private var levelDraft: String?

    var body: some View {
        let planned = DeadCellsPlannedFunctions.self
        let available = item.map(model.liveReplacementChoices) ?? []
        let choices = matching(available)
        let chosen = choices.first { $0.id == selection }
        let level = parseEquipmentLevel(levelDraft ?? initialLevel)
        let issue = model.unavailableReason(.liveReplaceEquipment)
        let canReplace = chosen != nil && level != nil && issue == nil
        let reason = if item == nil || item?.slot == "amulet" {
            text("deadcells.feature.acquireEquipment.destinationUnavailable")
        } else if available.isEmpty {
            text("deadcells.feature.acquireEquipment.empty")
        } else {
            ""
        }
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            if available.isEmpty {
                TrainerEmptyState(text: reason)
            } else if choices.isEmpty {
                TrainerEmptyState(text: text("host.resource.noMatches"))
            }
            VStack(spacing: 1) {
                row("deadcells.feature.acquireEquipment.item", icon: planned.acquireEquipment.icon,
                    enabled: !choices.isEmpty, help: reason) {
                    itemPicker(choices, chosen: chosen)
                }
                row(planned.gearLevel.titleKey, icon: planned.gearLevel.icon, enabled: !available.isEmpty, help: reason) {
                    TrainerNumberField(
                        text: Binding(get: { levelDraft ?? initialLevel }, set: { levelDraft = $0 }),
                        placeholder: "—",
                        accessibilityLabel: text(planned.gearLevel.titleKey),
                        accessibilityIdentifier: "deadcells.acquireEquipment.level",
                        width: theme.inlineFieldWidth,
                        enabled: !available.isEmpty,
                        onCommit: validateLevel
                    )
                }
                row(planned.quality.titleKey, icon: planned.quality.icon, help: localization.string(planned.quality.reason)) {
                    plannedPicker(planned.quality.titleKey, id: "acquireEquipment.quality", function: planned.quality)
                }
                row("deadcells.feature.modifier", icon: planned.setModifier.icon,
                    help: localization.string(planned.setModifier.reason)) {
                    plannedPicker("deadcells.feature.modifier", id: "acquireEquipment.modifier", function: planned.setModifier)
                }
                row("deadcells.feature.equipment.replaceIn", icon: planned.acquireEquipment.icon,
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
                        enabled: canReplace,
                        accessibilityLabel: text(planned.acquireEquipment.titleKey),
                        role: .destructive
                    ) {
                        guard let item, let level, let chosen, matching(model.liveReplacementChoices(for: item))
                            .contains(where: { $0.id == chosen.id }) else { return }
                        model.replaceLiveEquipment(chosen.id, level: level, item: item)
                    }
                    .accessibilityIdentifier("deadcells.acquireEquipment.action")
                }
            }
            .trainerGroupedRows()
        }
        .onChange(of: choices.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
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
                .item(id: choice.id, label: TrainerPopupLabel(primary: name(choice)), enabled: true, selected: choice.id == selection)
            },
            accessibilityLabel: text("deadcells.feature.acquireEquipment.item"),
            accessibilityIdentifier: "deadcells.acquireEquipment.item"
        ) { selection = $0 }
        .trainerPicker(.rowValue, state: choices.isEmpty ? .unavailable : .interactive)
    }

    private func plannedPicker(_ key: String, id: String, function: DeadCellsPlannedFunction) -> some View {
        DeadCellsPlannedPicker(
            labelKey: key, identifier: id, role: .rowValue, reason: localization.string(function.reason), emptyTitle: "—"
        )
    }

    private func row<Control: View>(
        _ key: String, icon: String, enabled: Bool = false, help: String, @ViewBuilder controls: () -> Control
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
    let item: DeadCellsLiveEquipment
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?

    var body: some View {
        let function = DeadCellsPlannedFunctions.setModifier
        let compatible = model.compatibleLiveAffixes(for: item)
        let current = currentOptions
        let currentIDs = Set(current.map { $0.choice.id })
        let additions = ordered((compatible ?? []).filter { !currentIDs.contains($0.id) }.map {
            Option(choice: $0, action: "add")
        })
        let options = current + additions
        let selected = options.first { $0.id == selection && $0.editable }
        let canApply = selected != nil && model.canEditLiveEquipment
        return TrainerLabeledControlRow(
            title: localization.string(function.titleKey), icon: function.icon,
            tint: canApply ? theme.accent : theme.inactive, emphasized: false, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: selected.map(label) ?? TrainerPopupLabel(primary: text("selectModifier")),
                entries: entries(current: current, additions: additions, canLoad: compatible == nil),
                accessibilityLabel: localization.string("deadcells.feature.modifier"),
                accessibilityIdentifier: "deadcells.setModifier.choice"
            ) { id in
                if id == Self.loadID {
                    model.requestLiveAffixChoices(for: item)
                } else {
                    selection = id
                }
            }
            .trainerPicker(.rowAction, state: !options.isEmpty || (compatible == nil && model.canEditLiveEquipment)
                           ? .interactive : .unavailable)
            TrainerShortcutBadgeSlot(text: nil)
            TrainerSecondaryActionButton(
                title: selected.map { text($0.action == "add" ? "addModifier" : "removeModifier") }
                    ?? localization.string(function.titleKey + ".action"),
                enabled: canApply,
                accessibilityLabel: localization.string(function.titleKey),
                role: selected?.action == "remove" ? .destructive : nil
            ) {
                if let selected { model.performLiveAffix(selected.action, id: selected.choice.id, item: item) }
            }
            .accessibilityIdentifier("deadcells.setModifier.action")
        }
        .onChange(of: options.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }

    private var currentOptions: [Option] {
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

    private func entries(current: [Option], additions: [Option], canLoad: Bool) -> [TrainerPopupMenuEntry] {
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
                    enabled: model.canEditLiveEquipment,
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
