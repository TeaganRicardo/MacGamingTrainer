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
        let observed = model.connected && model.live?.phase == .ready ? model.live?.mutations : nil
        let catalog = model.catalog?.mutations ?? []
        let choices = catalog.filter { mutation in
            mutation.canAdd && !(observed ?? []).contains(mutation.id) && matches(query, in: [
                mutation.id, name(mutation.id), mutation.detail["en"] ?? "", mutation.detail["zh-CN"] ?? "",
                model.catalog?.itemName(mutation.id, language: .en) ?? "",
                model.catalog?.itemName(mutation.id, language: .zhCN) ?? "",
            ])
        }
        let sections = grouped(choices, by: ["brutality", "tactic", "survival", "general"],
                               category: \.category, title: { text("deadcells.mutation.\($0)") },
                               name: { name($0.id) })
        let activeTitle = observed.map { localization.string("deadcells.mutation.active", arguments: [String($0.count)]) }
            ?? text("deadcells.mutation.equipped")
        TrainerAcquisitionPanel(title: text("deadcells.mutation.catalog"), icon: TrainerSemanticIcon.Section.effects,
                                search: $query, searchPlaceholder: text("deadcells.mutation.search"),
                                clearLabel: text("host.search.clear")) {
            EmptyView()
        } rows: {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                TrainerGroupedOptionPicker(
                    title: text("deadcells.mutation.item"), icon: TrainerSemanticIcon.Action.acquire,
                    pickerLabel: text("deadcells.mutation.catalog"), selection: $selection,
                    sections: sections, enabled: !choices.isEmpty, actionEnabled: model.canMutate && observed != nil,
                    inline: true,
                    emptyLabel: text(query.isEmpty ? "deadcells.mutation.select" : "host.resource.noMatches"),
                    actionTitle: text("deadcells.mutation.add"), shortcutText: nil, itemLabel: { name($0.id) }
                ) { model.editMutation(.add, id: $0, scope: scope) }
                .trainerSectionTarget("deadcells-control-addMutation")
                .help(localized(choices.first { $0.id == selection }?.detail, fallback: "", using: localization))
                VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                    TrainerIconLabel(title: activeTitle, icon: TrainerSemanticIcon.Section.effects,
                                     tint: observed == nil ? theme.inactive : theme.accent, emphasized: observed != nil)
                    mutationRoster(observed, catalog: catalog, scope: scope)
                }
                .trainerSectionTarget("deadcells-control-removeMutation")
            }
        }
        .onChange(of: sections.flatMap(\.items).map(\.id), initial: true) { _, ids in
            if !ids.contains(selection) { selection = ids.first ?? "" }
        }
    }

    @ViewBuilder
    private func mutationRoster(_ observed: [String]?, catalog: [DeadCellsMutationOption], scope: UUID) -> some View {
        if let observed, !observed.isEmpty {
            ForEach(observed, id: \.self) { id in
                observedRemovalRow(remove: text("deadcells.live.remove"), label: name(id), enabled: model.canMutate,
                                   accessibilityLabel: text("deadcells.mutation.remove") + " " + name(id)) {
                    model.editMutation(.remove, id: id, scope: scope)
                }
                .help(localized(catalog.first { $0.id == id }?.detail, fallback: "", using: localization))
            }
        } else {
            TrainerEmptyState(text: text(observed == nil ? "deadcells.live.noObservation" : "deadcells.mutation.none"))
        }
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
    @State private var requestedTarget: Target?

    private struct Target: Equatable {
        let scope: UUID
        let item: DeadCellsEquippedItem?
    }

    var body: some View {
        let observed = model.connected && model.live?.phase == .ready ? model.live?.loadout : nil
        let item = observed?.first { $0.slot == slot }
        let target = Target(scope: model.targetScope, item: item)
        let options = item.flatMap(model.compatibleAffixes)
        TrainerAcquisitionPanel(title: text("deadcells.affix.title"), icon: TrainerSemanticIcon.Action.edit,
                                search: $query, searchPlaceholder: text("deadcells.affix.search"),
                                clearLabel: text("host.search.clear")) {
            EmptyView()
        } rows: {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                TrainerLabeledControlRow(title: text("deadcells.affix.slot"), icon: TrainerSemanticIcon.Concept.item,
                                         tint: item == nil ? theme.inactive : theme.accent,
                                         emphasized: item != nil, layout: .pickerAction) {
                    Picker(text("deadcells.affix.slot"), selection: $slot) {
                        ForEach(DeadCellsEquipmentSlot.allCases) { candidate in
                            Text(slotLabel(candidate)).tag(candidate)
                        }
                    }
                    .labelsHidden()
                    .trainerPicker(.rowAction)
                    TrainerShortcutBadgeSlot(text: nil)
                    TrainerSecondaryActionButton(title: text("deadcells.affix.refresh"),
                                                 enabled: item != nil && model.canMutate
                                                     && model.catalog?.affixes != nil,
                                                 widthRole: .compactRow,
                                                 accessibilityLabel: text("deadcells.affix.check")) {
                        if model.targetScope == target.scope, let item { model.requestAffixChoices(for: item) }
                    }
                }
                catalogRow(target, options: options)
                currentRow(target, hasLoadout: observed != nil)
            }
        }
        .trainerSectionTarget("deadcells-control-affixes")
        .onChange(of: target, initial: true) { _, current in
            requestedTarget = nil
            loadChoices(current)
        }
        .onChange(of: model.canMutate) { loadChoices(target) }
        .onChange(of: model.catalog?.affixes != nil) { loadChoices(target) }
    }

    private func catalogRow(_ target: Target, options: [String]?) -> some View {
        let catalog = model.catalog?.affixes ?? []
        // Unknown compatibility permits catalog browsing, not applying it to this slot.
        let choices = catalog.filter { entry in
            entry.editable && (options?.contains(entry.id) ?? true) && matches(query, in: [entry.id] + Array(entry.names.values))
        }
        let sections = grouped(choices, by: ["stats", "common", "rare", "legendary"], category: \.category,
                               title: { text("deadcells.affix.\($0)") }, name: { name($0) })
        let title = text(options == nil ? "deadcells.affix.catalog" : "deadcells.affix.compatible")
        let empty = options?.isEmpty == true ? "deadcells.affix.noCompatible" :
            (query.isEmpty ? "deadcells.affix.select" : "host.resource.noMatches")
        return TrainerGroupedOptionPicker(
            title: title, icon: TrainerSemanticIcon.Action.acquire, pickerLabel: title, selection: $selection,
            sections: sections, enabled: !choices.isEmpty,
            actionEnabled: model.canMutate && options?.contains(selection) == true, inline: true,
            emptyLabel: text(empty), actionTitle: text("deadcells.affix.add"),
            shortcutText: nil, itemLabel: { name($0) }
        ) { id in
            guard model.targetScope == target.scope, let item = target.item,
                  model.compatibleAffixes(for: item)?.contains(id) == true else { return }
            model.editAffix(.add, id: id, on: item)
        }
        .onChange(of: sections.flatMap(\.items).map(\.id), initial: true) { _, ids in
            if !ids.contains(selection) { selection = ids.first ?? "" }
        }
    }

    private func currentRow(_ target: Target, hasLoadout: Bool) -> some View {
        let item = target.item
        let all = (item?.affixes ?? []) + (item?.inactiveAffixes ?? [])
        let catalog = model.catalog?.affixes ?? []
        let entries = all.reduce(into: [DeadCellsAffixOption]()) { entries, id in
            if !entries.contains(where: { $0.id == id }),
               let entry = catalog.first(where: { $0.id == id && ($0.editable || !$0.names.isEmpty) }) {
                entries.append(entry)
            }
        }
        let empty = !hasLoadout ? "deadcells.live.noObservation" :
            (item == nil ? "deadcells.affix.emptySlot" : "deadcells.affix.none")
        let title = text("deadcells.affix.current")
        return VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            TrainerIconLabel(title: title, icon: TrainerSemanticIcon.Concept.item,
                             tint: item == nil ? theme.inactive : theme.accent, emphasized: item != nil)
            if let item, !entries.isEmpty {
                ForEach(entries) { entry in
                    let count = all.filter { $0 == entry.id }.count
                    let label = count > 1 ? "\(name(entry)) ×\(count)" : name(entry)
                    let display = item.affixes.contains(entry.id) ? label : "\(label) · \(text("deadcells.affix.inactive"))"
                    observedRemovalRow(remove: text("deadcells.live.remove"), label: display,
                                       enabled: model.canMutate && entry.editable,
                                       accessibilityLabel: text("deadcells.affix.remove") + " " + name(entry)) {
                        if model.targetScope == target.scope { model.editAffix(.remove, id: entry.id, on: item) }
                    }
                }
            } else {
                TrainerEmptyState(text: text(empty))
            }
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }
    private func name(_ option: DeadCellsAffixOption) -> String { localized(option.names, fallback: option.id, using: localization) }

    private func slotLabel(_ slot: DeadCellsEquipmentSlot) -> String {
        guard model.connected, let item = model.equipment(in: slot) else { return text(slot.titleKey) }
        let name = model.catalog?.itemName(item.itemId, language: localization.language) ?? item.itemId
        return localization.string("deadcells.affix.item", arguments: [text(slot.titleKey), name, String(item.level)])
    }

    private func loadChoices(_ target: Target) {
        guard let item = target.item, requestedTarget != target, model.compatibleAffixes(for: item) == nil else { return }
        if model.requestAffixChoices(for: item) { requestedTarget = target }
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
        let encounter = model.connected && model.live?.phase == .ready ? model.live?.encounter : nil
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            world(encounter)
            enemies(encounter)
        }
        .onChange(of: encounter?.sceneId, resetEncounterChoice)
        .onChange(of: model.targetScope, resetEncounterChoice)
    }

    private func resetEncounterChoice() {
        exit = ""
        elite = false
    }

    private func world(_ encounter: DeadCellsEncounter?) -> some View {
        let scope = model.targetScope
        let routes = encounter == nil ? [] : model.currentEncounterRoutes
        let title = encounter.map { levelName($0.levelId) } ?? text("deadcells.encounter.currentBiome")
        return VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            TrainerLabeledControlRow(title: title, icon: TrainerSemanticIcon.Section.navigation,
                                     tint: encounter == nil ? theme.inactive : theme.accent, emphasized: encounter != nil) {
                if let encounter, encounter.totalEnemies > 0 {
                    Text(localization.string("deadcells.encounter.remaining", arguments: [
                        String(encounter.remainingEnemies), String(encounter.totalEnemies),
                    ])).monospacedDigit()
                }
                TrainerSecondaryActionButton(
                    title: text(encounter?.mapRevealed == true ? "deadcells.encounter.revealed" : "deadcells.encounter.reveal"),
                    enabled: model.canEditEncounter && encounter?.mapRevealed == false,
                    widthRole: .compactRow
                ) { if model.targetScope == scope, let encounter { model.revealMap(in: encounter) } }
            }
            .trainerSectionTarget("deadcells-control-reveal")

            let sections = grouped(routes, by: [true, false], category: \.passage,
                                   title: { text($0 ? "deadcells.encounter.passages" : "deadcells.encounter.biomes") },
                                   name: { levelName($0.id) })
            TrainerGroupedOptionPicker(
                title: text("deadcells.encounter.exits"), icon: TrainerSemanticIcon.Section.navigation,
                pickerLabel: text("deadcells.encounter.exits"), selection: $exit, sections: sections,
                enabled: !routes.isEmpty && model.travelDestination == nil, actionEnabled: model.canEditEncounter, inline: true,
                emptyLabel: text("deadcells.encounter.selectExit"), actionTitle: text("deadcells.encounter.travel"),
                shortcutText: nil, itemLabel: { levelName($0.id) }
            ) { id in
                if model.targetScope == scope, let encounter { model.takeExit(id, from: encounter) }
            }
            .trainerSectionTarget("deadcells-control-travel")
            .onChange(of: routes.map(\.id)) { _, ids in
                if !ids.contains(exit) { exit = "" }
            }
            if let destination = model.travelDestination {
                TrainerInlineNotice(color: theme.accent) {
                    Text(localization.string("deadcells.encounter.travelling", arguments: [levelName(destination)]))
                }
            }
        }
        .trainerPanel()
    }

    private func enemies(_ encounter: DeadCellsEncounter?) -> some View {
        let scope = model.targetScope
        let owned = model.connected ? model.live?.ownedDlc : nil
        let options = (model.catalog?.enemies ?? []).filter { entry in
            (entry.dlc.map { owned?.contains($0) ?? true } ?? true) && matches(query, in: [entry.id] + Array(entry.names.values))
        }
        let sections = grouped(options, by: ["melee", "ranged", "flying", "support"], category: \.category,
                               title: { text("deadcells.encounter.\($0)") }, name: { enemyName($0.id) })
        let chosen = options.first { $0.id == enemy }
        let canElite = chosen?.elite == true
        let ownedSelection = chosen.map { entry in entry.dlc.map { owned?.contains($0) == true } ?? true } ?? false
        let canEdit = model.canEditEncounter && model.encounterOffersCombat
        return TrainerAcquisitionPanel(title: text("deadcells.encounter.enemies"), icon: TrainerSemanticIcon.Concept.impact,
                                       search: $query, searchPlaceholder: text("deadcells.encounter.search"),
                                       clearLabel: text("host.search.clear")) {
            TrainerCheckboxControl(title: text("deadcells.encounter.elite"), isOn: elite, enabled: canElite) { elite = $0 }
        } rows: {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                TrainerGroupedOptionPicker(
                    title: text("deadcells.encounter.enemy"), icon: TrainerSemanticIcon.Concept.impact,
                    pickerLabel: text("deadcells.encounter.enemies"), selection: $enemy,
                    sections: sections, enabled: !options.isEmpty, actionEnabled: canEdit && ownedSelection, inline: true,
                    emptyLabel: text(query.isEmpty ? "deadcells.encounter.selectEnemy" : "host.resource.noMatches"),
                    actionTitle: text("deadcells.encounter.spawn"), shortcutText: nil, itemLabel: { enemyName($0.id) }
                ) { id in
                    if model.targetScope == scope, let encounter { model.spawnEnemy(id, elite: elite && canElite, in: encounter) }
                }
                .trainerSectionTarget("deadcells-control-spawn")
                TrainerLabeledControlRow(title: text("deadcells.encounter.regularEnemies"),
                                         icon: TrainerSemanticIcon.Concept.impact, tint: canEdit ? theme.accent : theme.inactive,
                                         emphasized: canEdit) {
                    TrainerSecondaryActionButton(title: text("deadcells.encounter.clearAction"), enabled: canEdit,
                                                 widthRole: .compactRow,
                                                 accessibilityLabel: text("deadcells.encounter.clear")) {
                        if model.targetScope == scope, let encounter { model.clearEncounterRoom(encounter) }
                    }
                }
                .trainerSectionTarget("deadcells-control-clear")
                if encounter != nil, let result = encounterReceipt {
                    TrainerInlineNotice(color: theme.accent) { Label(result, systemImage: TrainerSemanticIcon.Feedback.success) }
                }
            }
        }
        .onChange(of: sections.flatMap(\.items).map(\.id), initial: true) { _, ids in
            if !ids.contains(enemy) { enemy = ids.first ?? "" }
        }
        .onChange(of: canElite) { if !canElite { elite = false } }
    }

    private var encounterReceipt: String? {
        if let spawned = model.lastSpawnedEnemy {
            return localization.string(spawned.elite ? "deadcells.encounter.spawnedElite" : "deadcells.encounter.spawned",
                                       arguments: [enemyName(spawned.id)])
        }
        if let cleared = model.lastClearedEnemies {
            return localization.string(cleared == 0 ? "deadcells.encounter.noTargets" : "deadcells.encounter.cleared",
                                       arguments: [String(cleared)])
        }
        return nil
    }

    private func text(_ key: String) -> String { localization.string(key) }
    private func levelName(_ id: String) -> String {
        localized(model.catalog?.levels?.first { $0.id == id }?.names, fallback: id, using: localization)
    }
    private func enemyName(_ id: String) -> String {
        localized(model.catalog?.enemies?.first { $0.id == id }?.names, fallback: id, using: localization)
    }
}

// One observed entry per shared row: the loadout is readable without opening a menu.
@MainActor
private func observedRemovalRow(remove: String, label: String, enabled: Bool,
                                accessibilityLabel: String, action: @escaping () -> Void) -> some View {
    TrainerRow {
        HStack {
            Text(label)
            Spacer()
            TrainerSecondaryActionButton(title: remove, enabled: enabled, widthRole: .compactRow,
                                         accessibilityLabel: accessibilityLabel, action: action)
        }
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
