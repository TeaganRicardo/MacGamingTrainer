import SwiftUI
import TrainerCore

struct DeadCellsMutationPanel: View {
    @ObservedObject var model: DeadCellsTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var query = ""
    @State private var selection = ""

    var body: some View {
        let scope = model.targetScope
        let active = model.live?.mutations ?? []
        let catalog = model.catalog?.mutations ?? []
        let choices = catalog.filter { mutation in
            mutation.canAdd && !active.contains(mutation.id) && matches(query, in: [
                mutation.id, name(mutation.id), mutation.detail["en"] ?? "", mutation.detail["zh-CN"] ?? "",
                model.catalog?.itemName(mutation.id, language: .en) ?? "",
                model.catalog?.itemName(mutation.id, language: .zhCN) ?? "",
            ])
        }
        TrainerAcquisitionPanel(title: text("deadcells.mutation.catalog"), icon: TrainerSemanticIcon.Section.effects,
                                search: $query, searchPlaceholder: text("deadcells.mutation.search"),
                                clearLabel: text("host.search.clear")) {
            EmptyView()
        } rows: {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                TrainerGroupedOptionPicker(
                    title: nil, icon: nil, pickerLabel: text("deadcells.mutation.catalog"), selection: $selection,
                    sections: grouped(choices, by: ["brutality", "tactic", "survival", "general"],
                                      category: \.category, title: { text("deadcells.mutation.\($0)") },
                                      name: { name($0.id) }),
                    enabled: !choices.isEmpty, actionEnabled: model.canMutate,
                    emptyLabel: text("deadcells.mutation.select"), actionTitle: text("deadcells.mutation.add"),
                    shortcutText: nil, itemLabel: { name($0.id) }
                ) { model.editMutation(.add, id: $0, scope: scope) }
                if let selected = choices.first(where: { $0.id == selection }), !selected.detail.isEmpty {
                    Text(localized(selected.detail, fallback: "", using: localization))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                Text(localization.string("deadcells.mutation.active", arguments: [String(active.count)]))
                    .font(.subheadline.weight(.semibold))
                if active.isEmpty {
                    Text(text(model.live?.phase == .ready ? "deadcells.mutation.none" : "deadcells.live.runRequired"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(active, id: \.self) { id in
                    TrainerRow {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name(id))
                            if let option = catalog.first(where: { $0.id == id }), !option.detail.isEmpty {
                                Text(localized(option.detail, fallback: "", using: localization))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        TrainerSecondaryActionButton(
                            title: text("deadcells.live.remove"), enabled: model.canMutate,
                            widthRole: .compactRow, accessibilityLabel: text("deadcells.mutation.remove") + " " + name(id)
                        ) { model.editMutation(.remove, id: id, scope: scope) }
                    }
                }
            }
        }
        .onChange(of: choices.map(\.id)) { _, ids in
            if !ids.contains(selection) { selection = "" }
        }
        .onChange(of: scope) { selection = "" }
    }

    private func text(_ key: String) -> String { localization.string(key) }
    private func name(_ id: String) -> String { model.catalog?.itemName(id, language: localization.language) ?? id }
}

struct DeadCellsAffixPanel: View {
    @ObservedObject var model: DeadCellsTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var slot: DeadCellsEquipmentSlot = .weapon1
    @State private var query = ""
    @State private var selection = ""
    @State private var requestedItem: DeadCellsEquippedItem?

    var body: some View {
        let item = model.equipment(in: slot)
        TrainerAcquisitionPanel(title: text("deadcells.affix.title"), icon: TrainerSemanticIcon.Action.edit,
                                search: $query, searchPlaceholder: text("deadcells.affix.search"),
                                clearLabel: text("host.search.clear")) {
            EmptyView()
        } rows: {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                TrainerLabeledControlRow(title: text("deadcells.affix.slot"), icon: TrainerSemanticIcon.Concept.item,
                                         tint: theme.accent, emphasized: item != nil) {
                    Picker(text("deadcells.affix.slot"), selection: $slot) {
                        ForEach(DeadCellsEquipmentSlot.allCases) { candidate in
                            Text(slotLabel(candidate)).tag(candidate)
                        }
                    }
                    .labelsHidden()
                    .trainerPicker(.expanding, state: model.live?.phase == .ready ? .interactive : .unavailable)
                }
                if let item {
                    editor(item)
                } else {
                    Text(text(model.live?.phase == .ready ? "deadcells.affix.emptySlot" : "deadcells.live.runRequired"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: item, initial: true) { _, current in
            selection = ""
            requestedItem = nil
            loadChoices(current)
        }
        .onChange(of: model.canMutate) {
            if model.canMutate { loadChoices(item) }
        }
    }

    @ViewBuilder
    private func editor(_ item: DeadCellsEquippedItem) -> some View {
        let options = model.compatibleAffixes(for: item)
        let catalog = model.catalog?.affixes ?? []
        let choices = catalog.filter { entry in
            options?.contains(entry.id) == true && matches(query, in: [entry.id] + Array(entry.names.values))
        }
        if let options, options.isEmpty {
            Text(text("deadcells.affix.noCompatible")).font(.caption).foregroundStyle(.secondary)
        } else if options != nil {
            TrainerGroupedOptionPicker(
                title: nil, icon: nil, pickerLabel: text("deadcells.affix.compatible"), selection: $selection,
                sections: grouped(choices, by: ["stats", "common", "rare", "legendary"], category: \.category,
                                  title: { text("deadcells.affix.\($0)") }, name: { name($0) }),
                enabled: !choices.isEmpty, actionEnabled: model.canMutate,
                emptyLabel: text("deadcells.affix.select"), actionTitle: text("deadcells.affix.add"),
                shortcutText: nil, itemLabel: { name($0) }
            ) { model.editAffix(.add, id: $0, on: item) }
            .onChange(of: choices.map(\.id)) { _, ids in
                if !ids.contains(selection) { selection = "" }
            }
        } else {
            TrainerSecondaryActionButton(title: text("deadcells.affix.check"), enabled: model.canMutate) {
                model.requestAffixChoices(for: item)
            }
        }
        Divider()
        Text(text("deadcells.affix.current")).font(.subheadline.weight(.semibold))
        let observed = (item.affixes + item.inactiveAffixes).reduce(into: [String]()) { ids, id in
            if !ids.contains(id) { ids.append(id) }
        }
        let entries = observed.compactMap { id in
            catalog.first { $0.id == id && ($0.editable || !$0.names.isEmpty) }
        }
        if entries.isEmpty {
            Text(text("deadcells.affix.none")).font(.caption).foregroundStyle(.secondary)
        }
        ForEach(entries) { entry in
            let count = (item.affixes + item.inactiveAffixes).filter { $0 == entry.id }.count
            TrainerRow {
                VStack(alignment: .leading, spacing: 4) {
                    Text(count > 1 ? "\(name(entry)) ×\(count)" : name(entry))
                    if !item.affixes.contains(entry.id) {
                        Text(text("deadcells.affix.inactive")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if entry.editable {
                    TrainerSecondaryActionButton(
                        title: text("deadcells.live.remove"), enabled: model.canMutate, widthRole: .compactRow,
                        accessibilityLabel: text("deadcells.affix.remove") + " " + name(entry)
                    ) { model.editAffix(.remove, id: entry.id, on: item) }
                }
            }
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }
    private func name(_ option: DeadCellsAffixOption) -> String { localized(option.names, fallback: option.id, using: localization) }

    private func slotLabel(_ slot: DeadCellsEquipmentSlot) -> String {
        guard let item = model.equipment(in: slot) else { return text(slot.titleKey) }
        let name = model.catalog?.itemName(item.itemId, language: localization.language) ?? item.itemId
        return localization.string("deadcells.affix.item", arguments: [text(slot.titleKey), name, String(item.level)])
    }

    private func loadChoices(_ item: DeadCellsEquippedItem?) {
        guard let item, requestedItem != item, model.compatibleAffixes(for: item) == nil else { return }
        if model.requestAffixChoices(for: item) { requestedItem = item }
    }
}

struct DeadCellsEncounterPanel: View {
    @ObservedObject var model: DeadCellsTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var query = ""
    @State private var enemy = ""
    @State private var exit = ""
    @State private var elite = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            if let encounter = model.live?.encounter {
                world(encounter)
                if level(encounter.levelId)?.hasCombat == true { enemies(encounter) }
            } else if let destination = model.travelDestination {
                Text(localization.string("deadcells.encounter.travelling", arguments: [levelName(destination)]))
                    .trainerPanel()
            } else {
                Text(text("deadcells.live.runRequired")).foregroundStyle(.secondary).trainerPanel()
            }
        }
        .onChange(of: model.live?.encounter?.sceneId) {
            exit = ""
            enemy = ""
            elite = false
        }
    }

    private func world(_ encounter: DeadCellsEncounter) -> some View {
        let routes = (level(encounter.levelId)?.exits ?? []).compactMap { level($0) }.filter { owns($0.dlc) }
        return VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            TrainerLabeledControlRow(title: levelName(encounter.levelId), icon: TrainerSemanticIcon.Section.navigation,
                                     tint: theme.accent, emphasized: true) {
                if encounter.totalEnemies > 0 {
                    Text(localization.string("deadcells.encounter.remaining", arguments: [
                        String(encounter.remainingEnemies), String(encounter.totalEnemies),
                    ]))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                TrainerSecondaryActionButton(
                    title: text(encounter.mapRevealed ? "deadcells.encounter.revealed" : "deadcells.encounter.reveal"),
                    enabled: model.canEditEncounter && !encounter.mapRevealed
                ) { model.revealMap(in: encounter) }
            }
            if let destination = model.travelDestination {
                Text(localization.string("deadcells.encounter.travelling", arguments: [levelName(destination)]))
                    .font(.caption).foregroundStyle(.secondary)
            } else if !routes.isEmpty {
                TrainerGroupedOptionPicker(
                    title: text("deadcells.encounter.exits"), icon: TrainerSemanticIcon.Section.navigation,
                    pickerLabel: text("deadcells.encounter.exits"), selection: $exit,
                    sections: grouped(routes, by: [true, false], category: \.passage,
                                      title: { text($0 ? "deadcells.encounter.passages" : "deadcells.encounter.biomes") },
                                      name: { levelName($0.id) }),
                    enabled: true, actionEnabled: model.canEditEncounter, inline: true,
                    emptyLabel: text("deadcells.encounter.selectExit"), actionTitle: text("deadcells.encounter.travel"),
                    shortcutText: nil, itemLabel: { levelName($0.id) }
                ) { model.takeExit($0, from: encounter) }
            }
        }
        .trainerPanel()
    }

    private func enemies(_ encounter: DeadCellsEncounter) -> some View {
        let options = (model.catalog?.enemies ?? []).filter { entry in
            owns(entry.dlc) && matches(query, in: [entry.id] + Array(entry.names.values))
        }
        let canElite = options.first { $0.id == enemy }?.elite == true
        return TrainerAcquisitionPanel(title: text("deadcells.encounter.enemies"), icon: TrainerSemanticIcon.Concept.impact,
                                       search: $query, searchPlaceholder: text("deadcells.encounter.search"),
                                       clearLabel: text("host.search.clear")) {
            TrainerCheckboxControl(title: text("deadcells.encounter.elite"), isOn: elite, enabled: canElite) { elite = $0 }
        } rows: {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                TrainerGroupedOptionPicker(
                    title: nil, icon: nil, pickerLabel: text("deadcells.encounter.enemies"), selection: $enemy,
                    sections: grouped(options, by: ["melee", "ranged", "flying", "support"], category: \.category,
                                      title: { text("deadcells.encounter.\($0)") }, name: { enemyName($0.id) }),
                    enabled: !options.isEmpty, actionEnabled: model.canEditEncounter,
                    emptyLabel: text("deadcells.encounter.selectEnemy"), actionTitle: text("deadcells.encounter.spawn"),
                    shortcutText: nil, itemLabel: { enemyName($0.id) }
                ) { model.spawnEnemy($0, elite: elite && canElite, in: encounter) }
                TrainerLabeledControlRow(title: text("deadcells.encounter.currentRoom"),
                                         icon: TrainerSemanticIcon.Concept.impact, tint: theme.accent,
                                         emphasized: model.canEditEncounter) {
                    TrainerSecondaryActionButton(
                        title: text("deadcells.encounter.clear"), enabled: model.canEditEncounter
                    ) { model.clearEncounterRoom(encounter) }
                }
                if let spawned = model.lastSpawnedEnemy {
                    let key = spawned.elite ? "deadcells.encounter.spawnedElite" : "deadcells.encounter.spawned"
                    Label(localization.string(key, arguments: [enemyName(spawned.id)]),
                          systemImage: TrainerSemanticIcon.Feedback.success)
                        .font(.caption).foregroundStyle(.secondary)
                } else if let cleared = model.lastClearedEnemies {
                    Text(localization.string(
                        cleared == 0 ? "deadcells.encounter.noTargets" : "deadcells.encounter.cleared",
                        arguments: [String(cleared)]
                    ))
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: options.map(\.id)) { _, ids in
            if !ids.contains(enemy) { enemy = "" }
        }
        .onChange(of: canElite) {
            if !canElite { elite = false }
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }
    private func level(_ id: String) -> DeadCellsLevelOption? { model.catalog?.levels?.first { $0.id == id } }
    private func levelName(_ id: String) -> String { localized(level(id)?.names, fallback: id, using: localization) }
    private func enemyName(_ id: String) -> String {
        localized(model.catalog?.enemies?.first { $0.id == id }?.names, fallback: id, using: localization)
    }
    private func owns(_ dlc: String?) -> Bool {
        guard let dlc else { return true }
        return model.live?.ownedDlc?.contains(dlc) == true
    }
}

@MainActor
private func localized(_ names: [String: String]?, fallback: String, using localization: TrainerLocalizationStore) -> String {
    names?[localization.language.rawValue] ?? names?["en"] ?? fallback
}

private func matches(_ query: String, in candidates: [String]) -> Bool {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty || candidates.contains { $0.localizedStandardContains(query) }
}

private func grouped<Item: Identifiable, Category: Equatable>(
    _ items: [Item], by categories: [Category], category: (Item) -> Category,
    title: (Category) -> String, name: (Item) -> String
) -> [TrainerPickerSection<Item>] {
    categories.enumerated().compactMap { index, key in
        let choices = items.filter { category($0) == key }.sorted {
            name($0).localizedStandardCompare(name($1)) == .orderedAscending
        }
        guard !choices.isEmpty else { return nil }
        return .init(id: index, title: title(key), items: choices)
    }
}
