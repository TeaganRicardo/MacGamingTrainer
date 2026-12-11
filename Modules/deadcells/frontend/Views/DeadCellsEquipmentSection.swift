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
                editChoice(planned.quality, labelKey: planned.quality.titleKey)
                DeadCellsPlannedActionRow(model: model, function: planned.makeLegendary)
                if let item {
                    DeadCellsEquipmentModifierRow(model: model, item: item)
                        .id(EquippedTarget(run: model.liveEquipmentGeneration, slot: item.slot, token: item.token))
                } else {
                    editChoice(planned.setModifier, labelKey: "deadcells.feature.modifier")
                }
                DeadCellsPlannedActionRow(model: model, function: planned.reforge)
            }
            .trainerGroupedRows()
            replacementPanel
            VStack(spacing: 1) {
                editChoice(planned.wearOutfit, labelKey: planned.wearOutfit.titleKey)
                editChoice(planned.wearHead, labelKey: planned.wearHead.titleKey)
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

    private var replacementPanel: some View {
        let planned = DeadCellsPlannedFunctions.self
        let function = planned.acquireEquipment
        let detail = reason(function)
        return TrainerAcquisitionPanel(
            title: text(function.titleKey), icon: function.icon, search: $model.equipmentSearch,
            searchPlaceholder: text("deadcells.feature.acquireEquipment.search"),
            clearLabel: localization.localized("host.search.clear")
        ) {
            EmptyView()
        } rows: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                TrainerEmptyState(text: text("deadcells.feature.acquireEquipment.empty"))
                    .help(detail)
                VStack(spacing: 1) {
                    replacementRow(planned.gearLevel.titleKey, icon: planned.gearLevel.icon, detail: detail) {
                        levelField(id: "acquireEquipment.level", reason: detail)
                    }
                    replacementRow(planned.quality.titleKey, icon: planned.quality.icon, detail: detail) {
                        DeadCellsPlannedPicker(labelKey: planned.quality.titleKey,
                            identifier: "acquireEquipment.quality", role: .rowValue, reason: detail, emptyTitle: "—")
                    }
                    replacementRow("deadcells.feature.modifier", icon: planned.setModifier.icon, detail: detail) {
                        DeadCellsPlannedPicker(labelKey: "deadcells.feature.modifier",
                            identifier: "acquireEquipment.modifier", role: .rowValue, reason: detail, emptyTitle: "—")
                    }
                    replacementRow("deadcells.feature.equipment.replaceIn", icon: function.icon, detail: detail) {
                        Text(slotTitle).foregroundStyle(.secondary)
                        TrainerSecondaryActionButton(
                            title: text("deadcells.feature.equipment.replace"), enabled: false,
                            helpText: detail, accessibilityLabel: text(function.titleKey)
                        ) {}
                    }
                }
                .trainerGroupedRows()
            }
        }
    }

    private func replacementRow<Control: View>(
        _ key: String, icon: String, detail: String, @ViewBuilder control: () -> Control
    ) -> some View {
        TrainerLabeledControlRow(title: text(key), icon: icon, tint: theme.inactive,
                                 emphasized: false, helpText: detail, controls: control)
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
        guard let draft, let level = parse(draft), level != item.level else { return nil }
        return level
    }

    private func complete(_ completion: TrainerTextField.Completion) -> String {
        guard completion.changed else { return completion.text }
        guard let level = parse(completion.text) else {
            return completion.rejected(
                message: localization.string("deadcells.error.invalidValue"),
                restoring: String(item.level)
            )
        }
        return String(level)
    }

    private func parse(_ text: String) -> Int? {
        guard let level = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1 ... 50).contains(level) else { return nil }
        return level
    }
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
