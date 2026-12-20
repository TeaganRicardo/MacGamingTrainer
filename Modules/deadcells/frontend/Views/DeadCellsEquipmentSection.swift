import SwiftUI
import TrainerCore

@MainActor
private func equipmentCategory(_ category: String?, localization: TrainerLocalizationStore) -> String? {
    switch category {
    case "weapon": localization.string("deadcells.feature.equipment.weapon")
    case "skill": localization.string("deadcells.feature.equipment.skill")
    default: nil
    }
}

struct DeadCellsEquipmentSection: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let section = DeadCellsWorkbenchSection.equipment
        let item = model.selectedLiveEquipment
        let target = item.map { EquippedTarget(run: model.runGeneration, slot: $0.slot, token: $0.token) }
        TrainerSection(title: text(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                equippedSlot
                DeadCellsGearLevelRow(model: model, item: item).id(target)
                DeadCellsGearQualityRow(model: model, item: item).id(target)
                equippedActionRow(DeadCellsCheats.makeLegendary, command: .liveMakeLegendary,
                                  item: item, action: model.makeLiveEquipmentLegendary).id(target)
                DeadCellsEquipmentModifierRow(model: model, item: item).id(target)
                equippedActionRow(DeadCellsCheats.reforge, command: .liveReforge,
                                  item: item, action: model.reforgeLiveEquipment).id(target)
            }
            .trainerGroupedRows()
            DeadCellsEquipmentSpawnPanel(model: model)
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

    private var equippedSlot: some View {
        let generation = model.runGeneration
        let equipped = model.liveEquipment
        let title = text("deadcells.feature.equipment.equippedSlot")
        let selected = model.selectedLiveEquipment
        func label(_ item: DeadCellsLiveEquipment) -> TrainerPopupLabel {
            let name = itemName(item)
            let matches = equipped.filter { itemName($0) == name }
            guard matches.count > 1 else { return TrainerPopupLabel(primary: name) }

            var suffixes: [String] = []
            let copies = matches.filter { $0.itemId == item.itemId }
            if copies.count < matches.count,
               let category = model.liveSpawnChoices.first(where: { $0.id == item.itemId })?.category,
               let title = equipmentCategory(category, localization: localization) {
                suffixes.append(" · " + title)
            }
            if copies.count > 1 {
                func grade(_ copy: DeadCellsLiveEquipment) -> String {
                    copy.legendary ? text("deadcells.feature.quality.legendary")
                        : equipmentQualityTitle(copy.quality, localization: localization)
                }
                let quality = grade(item)
                suffixes.append(" · \(text("deadcells.live.level")) \(item.level) \(quality)")
                // Live equipment arrives in stable slot order, even when several items share a token.
                let identical = copies.filter { $0.level == item.level && grade($0) == quality }
                if identical.count > 1, let index = identical.firstIndex(where: { $0.slot == item.slot }) {
                    suffixes.append(" · #\(index + 1)")
                }
            }
            return TrainerPopupLabel(primary: name, mutedSuffixes: suffixes)
        }
        return TrainerLabeledControlRow(
            title: title, icon: .armor, tint: theme.accent, emphasized: true
        ) {
            TrainerNestedPopupButton(
                title: selected.map(label) ?? TrainerPopupLabel(primary: text("deadcells.feature.equipment.chooseSlot")),
                entries: equipped.map { item in
                    .item(id: item.slot, label: label(item),
                          enabled: true, selected: item.slot == selected?.slot,
                          toolTip: model.equipment.officialItemDescription(item.itemId, language: localization.language))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.equipment.equippedSlot"
            ) { id in
                guard generation == model.runGeneration, let slot = DeadCellsEquipmentSlot(rawValue: id),
                      let current = model.equippedItem(in: slot),
                      current.token == equipped.first(where: { $0.slot == id })?.token else { return }
                model.equipment.selectedEquipmentSlot = slot
            }
            .id(generation)
            .trainerPicker(.rowValue, state: equipped.isEmpty ? .unavailable : .interactive)
        }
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
        let canWear = availability == nil && selected != nil
            && selected?.id != wardrobe?.currentID
        let help = localization.string(availability?.key ?? function.titleKey + ".help")
        return TrainerLabeledControlRow(
            title: title, icon: function.icon, tint: availability == nil ? theme.accent : theme.inactive,
            emphasized: false, helpText: help, layout: .pickerAction
        ) {
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: (selected ?? wardrobe?.current).map(name) ?? "—"),
                entries: choices.map { choice in
                    .item(id: choice.id, label: TrainerPopupLabel(primary: name(choice)),
                          enabled: availability == nil, selected: choice.id == (selected?.id ?? wardrobe?.currentID),
                          toolTip: model.equipment.officialItemDescription(choice.id, language: localization.language))
                },
                accessibilityLabel: title,
                accessibilityIdentifier: "deadcells.\(function.id).choice"
            ) { id in
                guard owner == model.wardrobeOwner(kind) else { return }
                selection = id
            }
            .trainerPicker(.rowAction, state: availability == nil && !choices.isEmpty ? .interactive : .unavailable)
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
                numeric: .count(basis: "equipped item level"),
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

private struct DeadCellsEquipmentSpawnPanel: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var selection: String?
    @State private var levelDraft = "1"
    @State private var quality = 0

    var body: some View {
        let generation = model.runGeneration
        let sceneID = model.live?.encounter?.sceneId
        let workbench = DeadCellsWorkbench.self
        let available = model.liveSpawnChoices
        let choices = matching(available)
        let chosen = choices.first { $0.id == selection }
        let level = parseEquipmentLevel(levelDraft)
        let issue = model.spawnEquipmentIssue
        let canSpawn = chosen != nil && level != nil && issue == nil
        let reason = issue.map { localization.string($0) } ?? ""
        let unavailableHelp = available.isEmpty && !reason.isEmpty ? reason : nil
        return TrainerAcquisitionPanel(
            title: text(workbench.acquireEquipment.titleKey),
            icon: workbench.acquireEquipment.icon,
            search: Bindable(model.equipment).equipmentSearch,
            searchPlaceholder: text("deadcells.feature.acquireEquipment.search"),
            clearLabel: localization.localized("host.search.clear")
        ) {
            HStack(spacing: TrainerTheme.inlineGroupSpacing) {
                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text(workbench.gearLevel.titleKey))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    TrainerNumberField(
                        numeric: .count(basis: "new item level"),
                        text: $levelDraft,
                        placeholder: "—",
                        accessibilityLabel: text(workbench.gearLevel.titleKey),
                        accessibilityIdentifier: "deadcells.acquireEquipment.level",
                        width: theme.inlineFieldWidth,
                        enabled: !available.isEmpty,
                        onCommit: validateLevel
                    )
                    .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
                    .environment(\.trainerDraftGeneration, generation)
                }

                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text(workbench.quality.titleKey))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    qualityPicker(enabled: !available.isEmpty, help: unavailableHelp)
                }
            }
        } rows: {
            HStack(spacing: theme.rowContentSpacing) {
                itemPicker(choices, chosen: chosen, available: available, reason: reason)
                TrainerSecondaryActionButton(
                    title: text(workbench.acquireEquipment.titleKey + ".action"),
                    enabled: canSpawn,
                    widthRole: .compactRow,
                    helpText: reason,
                    accessibilityLabel: text(workbench.acquireEquipment.titleKey)
                ) {
                    guard generation == model.runGeneration, let chosen, let level, let sceneID else { return }
                    model.spawnLiveEquipment(chosen.id, level: level, quality: quality, sceneID: sceneID)
                }
                .accessibilityIdentifier("deadcells.acquireEquipment.action")
            }
        }
        .onChange(of: choices.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
        .onChange(of: model.runGeneration) { _, _ in
            selection = nil
            levelDraft = "1"
            quality = 0
            model.equipment.equipmentSearch = ""
        }
    }

    private func validateLevel(_ completion: TrainerTextField.Completion) -> String {
        guard completion.changed else { return completion.text }
        guard let level = parseEquipmentLevel(completion.text) else {
            return completion.rejected(message: text("deadcells.error.invalidValue"), restoring: "1")
        }
        return String(level)
    }

    private func matching(_ available: [DeadCellsLiveChoice]) -> [DeadCellsLiveChoice] {
        let query = model.equipment.equipmentSearch.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private func itemPicker(
        _ choices: [DeadCellsLiveChoice],
        chosen: DeadCellsLiveChoice?,
        available: [DeadCellsLiveChoice],
        reason: String
    ) -> some View {
        let byName = Dictionary(grouping: model.liveSpawnChoices, by: name)
        func label(_ choice: DeadCellsLiveChoice) -> TrainerPopupLabel {
            let primary = name(choice)
            guard let matches = byName[primary], matches.count > 1,
                  let category = equipmentCategory(choice.category, localization: localization) else {
                return TrainerPopupLabel(primary: primary)
            }
            return TrainerPopupLabel(primary: primary, mutedSuffixes: [" · " + category])
        }
        let placeholder: String
        if available.isEmpty {
            placeholder = reason.isEmpty ? text("deadcells.feature.acquireEquipment.chooseItem") : reason
        } else if choices.isEmpty {
            placeholder = text("host.resource.noMatches")
        } else {
            placeholder = text("deadcells.feature.acquireEquipment.chooseItem")
        }
        return TrainerNestedPopupButton(
            title: chosen.map(label) ?? TrainerPopupLabel(primary: placeholder),
            entries: choices.map { choice in
                .item(id: choice.id, label: label(choice), enabled: true,
                      selected: choice.id == selection,
                      toolTip: model.equipment.officialItemDescription(choice.id, language: localization.language))
            },
            accessibilityLabel: text("deadcells.feature.acquireEquipment.item"),
            accessibilityIdentifier: "deadcells.acquireEquipment.item",
            toolTip: chosen == nil && !reason.isEmpty ? reason : nil
        ) { selection = $0 }
        .trainerPicker(.expanding, state: choices.isEmpty ? .unavailable : .interactive)
    }

    private func qualityPicker(enabled: Bool, help: String?) -> some View {
        let title = text(DeadCellsWorkbench.quality.titleKey)
        return TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: equipmentQualityTitle(quality, localization: localization)),
            entries: (0...3).map { grade in
                .item(id: String(grade),
                      label: TrainerPopupLabel(primary: equipmentQualityTitle(grade, localization: localization)),
                      enabled: enabled, selected: grade == quality)
            },
            accessibilityLabel: title,
            accessibilityIdentifier: "deadcells.acquireEquipment.quality",
            toolTip: help
        ) { id in
            if let grade = Int(id) { quality = grade }
        }
        .trainerPicker(.compactValue, state: enabled ? .interactive : .unavailable)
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
        let compatible = item.flatMap(model.compatibleLiveAffixes(for:)) ?? []
        let current = currentOptions
        let currentIDs = Set(current.map { $0.choice.id })
        let additions = ordered(compatible.filter { !currentIDs.contains($0.id) }.map {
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
                entries: entries(current: current, additions: additions),
                accessibilityLabel: localization.string("deadcells.feature.modifier"),
                accessibilityIdentifier: "deadcells.setModifier.choice"
            ) { id in
                guard generation == model.runGeneration, item == model.selectedLiveEquipment else { return }
                selection = id
            }
            .trainerPicker(.rowAction, state: !options.isEmpty ? .interactive : .unavailable)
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
        .onChange(of: item?.token) { _, _ in selection = nil }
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

    private func entries(current: [Option], additions: [Option]) -> [TrainerPopupMenuEntry] {
        var entries: [TrainerPopupMenuEntry] = []
        if !current.isEmpty {
            entries.append(.sectionHeader(text("currentModifiers")))
            entries += current.map(entry)
        }
        if !additions.isEmpty {
            entries.append(.sectionHeader(text("compatibleModifiers")))
            entries += additions.map(entry)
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
