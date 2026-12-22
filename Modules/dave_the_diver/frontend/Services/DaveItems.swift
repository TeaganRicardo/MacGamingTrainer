import Foundation
import TrainerCore

/// One editable item of the supported build. The list ships with the App and
/// is generated from the game's own tables, so it needs no connection.
struct DaveItem: Decodable, Identifiable, Equatable {
    struct Group: Decodable {
        let id: String
        let names: [String: String]
    }

    struct Catalog: Decodable {
        let groups: [Group]
        let items: [DaveItem]
    }

    static let shipped: Result<Catalog, Error> = Result {
        guard let data = TrainerModuleResources.data(
            moduleID: DaveTheDiverGameModule.descriptor.id, relativePath: "dave_the_diver.item_catalog.json"
        ) else { throw CocoaError(.fileReadNoSuchFile) }
        return try JSONDecoder().decode(Catalog.self, from: data)
    }
    static let counts = 0...9999

    let store: String
    let itemID: Int
    let group: String
    let names: [String: String]
    let descriptions: [String: String]

    // An ingredient and an inventory item can share a number.
    var id: String { "\(store)/\(itemID)" }

    private enum CodingKeys: String, CodingKey { case store, itemID = "id", group, names, descriptions }

    static func name(_ names: [String: String], _ language: TrainerPresentationLanguage) -> String {
        names[language.rawValue] ?? names["en"] ?? ""
    }

    func matches(_ query: String) -> Bool {
        let text = ([String(itemID)] + names.values).joined(separator: " ").lowercased()
        return query.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { text.contains($0) }
    }
}

extension DaveTheDiverModel {
    func itemCount(_ item: DaveItem) -> Int? {
        itemCounts[item.store].map { $0[String(item.itemID)] ?? 0 }
    }

    /// Items belong to the loaded save, so they stay editable between scenes.
    var storageReason: TrainerTextToken? {
        if let issue = unavailableReason(.setItemCount) { return issue }
        guard connected else { return connectionDetailText }
        return actions.contains("storage") ? nil : .init(key: "daveTheDiver.status.profile")
    }

    func itemReason(_ item: DaveItem) -> TrainerTextToken? {
        storageReason ?? (itemCounts[item.store] == nil ? .init(key: "daveTheDiver.status.storage") : nil)
    }

    func actionReason(_ action: TrainerCheatDefinition) -> TrainerTextToken? {
        guard let command = DaveTheDiverCommand(rawValue: action.action.command) else { return nil }
        if let issue = unavailableReason(command) { return issue }
        guard connected else { return connectionDetailText }
        let breeding = command == .breedFish
        if actions.contains(breeding ? "breeding" : "crops") { return nil }
        return .init(key: breeding ? "daveTheDiver.status.fishFarm" : "daveTheDiver.status.farm")
    }

    func finishRate(_ gain: DaveGain, input: TrainerTextField.Completion, localization: TrainerLocalizationStore) -> String {
        let field = DaveWorkbenchPercent.field(gain)
        let current = field.editable(rate(gain))
        guard input.changed else { return current }
        if let reason = featureReason(gain.rawValue) {
            return input.rejected(message: localization.string(reason), restoring: current)
        }
        do {
            setRate(gain, try field.parse(input.text))
            return field.editable(rate(gain))
        } catch {
            let issue = field.rejection(error as? TrainerPercentField.InputError ?? .invalid)
            return input.rejected(message: localization.string(issue), restoring: current)
        }
    }

    func finishItem(_ item: DaveItem, generation: UInt64, input: TrainerTextField.Completion,
                    localization: TrainerLocalizationStore) -> String {
        let current = itemCount(item).map(String.init) ?? ""
        guard generation == editGeneration, input.changed else { return current }
        if let reason = itemReason(item) {
            return input.rejected(message: localization.string(reason), restoring: current)
        }
        guard let count = Int(input.text.trimmingCharacters(in: .whitespacesAndNewlines)), DaveItem.counts.contains(count) else {
            let range = [DaveItem.counts.lowerBound, DaveItem.counts.upperBound].map(String.init)
            return input.rejected(message: localization.string(.init(key: "daveTheDiver.error.integer", arguments: range)),
                                  restoring: current)
        }
        // Keep the observed count on screen until the game reports the new one.
        setItem(item, count: count)
        return current
    }
}
