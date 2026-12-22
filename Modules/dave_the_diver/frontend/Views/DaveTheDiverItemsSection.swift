import SwiftUI
import TrainerCore

enum DaveItemGroup: String, CaseIterable, Identifiable {
    case farmCrops = "farm_crops"
    case farmFeed = "farm_feed"
    case seasoningsBase = "seasonings_and_spices_base"
    case seasoningsDLC = "seasonings_and_spices_dlc"
    case plantsBase = "plants_and_vegetables_base"
    case plantsDLC = "plants_and_vegetables_dlc"
    case herbsDLC = "herbs_and_consumables_dlc"
    case seaweedsAndCorals = "seaweeds_and_corals"
    case potionsAndBait = "potions_and_bait"
    case farmSupplies = "farm_seeds_tools_and_supplies"
    case divingLoot = "diving_loot_and_materials"
    case fishAndMeatBase = "fish_and_meat_base"
    case fishAndMeatDLC = "fish_and_meat_dlc"
    case fishSpecialBase = "fish_special_base"
    case fishSpecialDLC = "fish_special_dlc"
    case jungleMeat = "jungle_meat"
    case jungleCritters = "jungle_insects_and_critters"
    case gearAndCharms = "charms_memory_and_misc_gear"
    case furniture = "furniture_and_decor"
    case mimaDumplings = "mima_dumplings"
    case systemOnly = "system_only"
    case uncategorized = "uncategorized_item"

    var id: String { rawValue }
    var localizationKey: String { "daveTheDiver.items.group.\(rawValue)" }
}

struct DaveLiveItem: Identifiable, Equatable {
    let itemID: Int
    let kind: String
    let group: String
    let textID: String
    let nameEN: String
    let nameZH: String
    let count: Int
    let maxCount: Int
    let isUse: Bool

    var id: String { "\(kind):\(itemID)" }

    init?(dictionary: [String: Any]) {
        guard let itemID = dictionary["item_id"] as? Int, itemID > 0,
              let kind = dictionary["kind"] as? String, kind == "ingredient" || kind == "item",
              let group = dictionary["group"] as? String,
              let textID = dictionary["text_id"] as? String,
              let count = dictionary["count"] as? Int,
              let maxCount = dictionary["max_count"] as? Int else {
            return nil
        }
        let nameEN = dictionary["name_en"] as? String ?? ""
        let nameZH = dictionary["name_zh"] as? String ?? ""
        let isUse = dictionary["is_use"] as? Bool ?? true
        if kind == "ingredient" && !isUse { return nil }
        if nameEN.isEmpty && nameZH.isEmpty && textID.isEmpty { return nil }
        self.itemID = itemID
        self.kind = kind
        self.group = group
        self.textID = textID
        self.nameEN = nameEN
        self.nameZH = nameZH
        self.count = count
        self.maxCount = maxCount
        self.isUse = isUse
    }

    func displayName(for language: TrainerPresentationLanguage) -> String {
        let preferred = language == .en ? nameEN : nameZH
        if !preferred.isEmpty { return preferred }
        let fallback = language == .en ? nameZH : nameEN
        if !fallback.isEmpty { return fallback }
        return textID.isEmpty ? "#\(itemID)" : textID
    }

    var groupTitleKey: String {
        DaveItemGroup(rawValue: group)?.localizationKey ?? DaveItemGroup.uncategorized.localizationKey
    }
}

struct DaveTheDiverItemsSection: View {
    private enum EditField: Hashable {
        case item
    }

    private struct ItemSnapshot: Equatable {
        let id: String?
        let count: Int?
        let filteredIDs: [String]
    }

    let model: DaveTheDiverModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>()
    @State private var selectedItemID = ""

    var body: some View {
        let section = DaveTheDiverGameModule.items
        let editorEnabled = model.itemsUnavailableReason == nil && selectedItem != nil
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerSecondaryActionButton(
                title: localization.string("daveTheDiver.items.refresh"),
                enabled: model.itemsUnavailableReason == nil && !model.itemsLoading
            ) {
                model.loadItems()
            }
            .accessibilityIdentifier("daveTheDiver.items.refresh")
        } content: {
            TrainerResourceEditor(
                title: localization.string(section.titleKey),
                icon: section.icon,
                search: Bindable(model).itemSearchQuery,
                selection: $selectedItemID,
                amount: $drafts.binding(.item),
                sections: itemSections,
                enabled: editorEnabled,
                preserveDisabledDraft: model.itemsLoading,
                lock: nil,
                searchPlaceholder: "host.resource.searchPlaceholder",
                emptyLabel: "host.resource.noMatches",
                itemLabel: { popupLabel($0).plainText },
                popupItemLabel: popupLabel,
                itemDescription: itemDescription,
                onEditingChanged: TrainerTextField.editingTracker($focusedField, equals: .item),
                onCommit: commit
            )
            .environment(\.trainerActionPause, model.hostActionPause)
            .environment(\.trainerDraftGeneration, model.editGeneration)
            .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
            .trainerPanel()
        }
        .trainerSectionTarget(section.id)
        .onChange(of: itemSnapshot, initial: true) { previous, current in
            applyItemChanges(from: previous, to: current)
        }
        .onChange(of: model.itemsUnavailableReason == nil, initial: true) { _, canLoad in
            if canLoad && model.liveItems.isEmpty && !model.itemsLoading {
                model.loadItems()
            }
        }
        .onChange(of: model.editGeneration) { _, _ in
            focusedField = nil
            var restored = TrainerObservedDrafts<EditField>()
            if model.connected {
                restored[.item] = selectedItem.map { String($0.count) } ?? ""
            }
            if drafts != restored { drafts = restored }
        }
    }

    private var filtered: [DaveLiveItem] {
        model.filteredLiveItems
    }

    private var selectedItem: DaveLiveItem? {
        guard model.connected, filtered.contains(where: { $0.id == selectedItemID }) else { return nil }
        return model.liveItems.first { $0.id == selectedItemID }
    }

    private var itemSections: [TrainerPickerSection<DaveLiveItem>] {
        guard model.connected else { return [] }
        var grouped: [DaveItemGroup: [DaveLiveItem]] = [:]
        for item in filtered {
            let group = DaveItemGroup(rawValue: item.group) ?? .uncategorized
            grouped[group, default: []].append(item)
        }
        return DaveItemGroup.allCases.enumerated().compactMap { index, group in
            guard let items = grouped[group], !items.isEmpty else { return nil }
            return TrainerPickerSection(
                id: index,
                title: localization.string(group.localizationKey),
                items: items
            )
        }
    }

    private var itemSnapshot: ItemSnapshot {
        ItemSnapshot(id: selectedItem?.id, count: selectedItem?.count, filteredIDs: filtered.map(\.id))
    }

    private var unavailableHelp: String? {
        if let reason = model.itemsUnavailableReason {
            return localization.string(reason.key)
        }
        if let reason = model.unavailableReason(.setItemCount) {
            return localization.string(reason.key)
        }
        return nil
    }

    private func applyItemChanges(from previous: ItemSnapshot, to current: ItemSnapshot) {
        if previous.id != current.id {
            drafts[.item] = current.count.map(String.init) ?? ""
        } else if previous.count != current.count {
            drafts.observe(.item, value: current.count.map(String.init) ?? "", focused: focusedField)
        }
        if !current.filteredIDs.contains(selectedItemID) {
            selectedItemID = current.filteredIDs.first ?? ""
        }
    }

    private func popupLabel(_ item: DaveLiveItem) -> TrainerPopupLabel {
        TrainerPopupLabel(primary: item.displayName(for: localization.language), mutedSuffixes: [" · \(item.count)"])
    }

    private func itemDescription(_ item: DaveLiveItem) -> String? {
        "\(localization.string(item.groupTitleKey)) · #\(item.itemID) / \(item.maxCount)"
    }

    private func commit(_ completion: TrainerTextField.Completion) -> String {
        let generation = model.editGeneration
        guard let item = selectedItem else { return "" }
        let fallback = String(item.count)
        let trimmed = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard completion.changed, generation == model.editGeneration,
              model.itemsUnavailableReason == nil, model.unavailableReason(.setItemCount) == nil,
              let count = Int(trimmed), (0...999999).contains(count) else {
            return fallback
        }
        if count != item.count {
            model.setItemCount(item, count: count)
        }
        return String(count)
    }
}
