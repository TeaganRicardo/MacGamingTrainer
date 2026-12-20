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
        self.itemID = itemID
        self.kind = kind
        self.group = group
        self.textID = textID
        self.count = count
        self.maxCount = maxCount
        self.isUse = dictionary["is_use"] as? Bool ?? true
    }

    var groupTitleKey: String {
        DaveItemGroup(rawValue: group)?.localizationKey ?? DaveItemGroup.uncategorized.localizationKey
    }
}

struct DaveTheDiverItemsSection: View {
    let model: DaveTheDiverModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var drafts: [String: String] = [:]

    var body: some View {
        let section = DaveTheDiverGameModule.items
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerDisclosureButton(
                isExpanded: Bindable(model).itemsExpanded,
                expandTitle: localization.string("daveTheDiver.section.expand"),
                collapseTitle: localization.string("daveTheDiver.section.collapse"))
                .accessibilityIdentifier("daveTheDiver.itemsDisclosure")
        } content: {
            TrainerDisclosure(isExpanded: model.itemsExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    controlsBar
                    itemListContent
                }
                .padding(.top, 8)
            }
        }
        .trainerSectionTarget(section.id)
        .onChange(of: model.liveItems) { _, updated in
            let validIDs = Set(updated.map(\.id))
            drafts = drafts.filter { validIDs.contains($0.key) }
            for item in updated {
                drafts.removeValue(forKey: item.id)
            }
        }
    }

    private var controlsBar: some View {
        HStack(spacing: 8) {
            Picker(localization.string("daveTheDiver.items.filterGroup"), selection: Bindable(model).selectedItemGroup) {
                Text(localization.string("daveTheDiver.items.group.all")).tag("")
                ForEach(DaveItemGroup.allCases) { group in
                    Text(localization.string(group.localizationKey)).tag(group.rawValue)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 220)

            TextField(localization.string("daveTheDiver.items.searchPlaceholder"), text: Bindable(model).itemSearchQuery)
                .textFieldStyle(.roundedBorder)

            Button(localization.string("daveTheDiver.items.refresh")) {
                model.loadItems()
            }
            .disabled(model.itemsUnavailableReason != nil || model.itemsLoading)
        }
    }

    @ViewBuilder
    private var itemListContent: some View {
        if let reason = model.itemsUnavailableReason {
            Text(localization.string(reason.key))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if model.itemsLoading && model.liveItems.isEmpty {
            ProgressView()
                .controlSize(.small)
        } else if model.filteredLiveItems.isEmpty {
            Text(localization.string("daveTheDiver.items.empty"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            LazyVStack(spacing: 4) {
                ForEach(model.filteredLiveItems) { item in
                    itemRow(item)
                }
            }
        }
    }

    private func itemRow(_ item: DaveLiveItem) -> some View {
        let binding = Binding<String>(
            get: { drafts[item.id] ?? String(item.count) },
            set: { drafts[item.id] = $0 }
        )
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.textID.isEmpty ? "#\(item.itemID)" : item.textID)
                    .font(.callout)
                    .lineLimit(1)
                Text("\(localization.string(item.groupTitleKey)) · #\(item.itemID)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("/ \(item.maxCount)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("", text: binding)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 72)
                .onSubmit { apply(item, raw: binding.wrappedValue) }
            Button(localization.string("daveTheDiver.items.apply")) {
                apply(item, raw: binding.wrappedValue)
            }
            .disabled(model.itemsUnavailableReason != nil)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }

    private func apply(_ item: DaveLiveItem, raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = Int(trimmed), (0...999999).contains(count) else { return }
        model.setItemCount(item, count: count)
    }
}
