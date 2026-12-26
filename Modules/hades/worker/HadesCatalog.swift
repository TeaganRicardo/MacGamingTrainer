import Foundation

/// Preserve all game-owned fields, including explicit nulls and the order of the Generate menu.
struct HadesCatalog {
    typealias Row = [String: Any]
    private let entries: [Row]
    private let traitsByID: [String: Row]
    let resources: [Row]
    let gainResourceChoices: [Row]
    let chamberObjects: [Row]
    let packRewards: [String: [Row]]
    let rewardIDs: Set<Data>
    let resourceNames: [Data: [String: String]]
    private let common: Row
    private let descriptions: [String: Row]
    private static let kinds = ["all", "boon", "hammer", "chaos", "curse", "temporary", "special", "keepsake", "companion"]

    init(directory: URL, declaredPack: Bool = false) throws {
        func load<T>(_ name: String) throws -> T {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            guard let value = try JSONSerialization.jsonObject(with: data) as? T else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        }
        let catalog: Row = try load("catalog.json")
        let world: Row = try load("world_catalog.json")
        guard let entries = catalog["entries"] as? [Row],
              let rewards = world["rewards"] as? [String: Row],
              let order = world["rewardOrder"] as? [String],
              order.count == rewards.count, Set(order) == Set(rewards.keys),
              let traitNames = catalog["traitNames"], let traitDescriptions = catalog["traitDescriptions"] as? [String: Row],
              let terms = world["terms"] as? [String: [String: String]], let descriptions = world["descriptions"] as? [String: [String: String]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if declaredPack {
            packRewards = try order.reduce(into: [String: [Row]]()) { groups, id in
                let reward = rewards[id]!
                guard let group = reward["group"] as? String, let names = reward["names"] as? [String: String] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                var item: Row = ["id": id, "names": names]
                if let help = descriptions[id] { item["help"] = help }
                groups[group, default: []].append(item)
            }
            chamberObjects = try ["trove", "well", "purge"].map { id in
                guard let names = terms[id] else { throw CocoaError(.fileReadCorruptFile) }
                var choice: Row = ["id": id, "names": names]
                if let help = descriptions[id] { choice["help"] = help }
                return choice
            }
        } else {
            packRewards = [:]
            chamberObjects = []
        }
        self.entries = entries
        rewardIDs = Set(rewards.keys.map { Data($0.utf8) })
        var indexed = [String: Row]()
        var lookup = traitDescriptions
        for entry in entries {
            guard let id = entry["id"] as? String else { throw CocoaError(.fileReadCorruptFile) }
            indexed[id] = entry
            if let pair = entry["descriptions"] as? Row {
                lookup[id] = pair
            }
        }
        traitsByID = indexed
        self.descriptions = lookup
        let resourceCatalog: Row = try load("resource_catalog.json")
        guard let items = resourceCatalog["items"] as? [Row] else { throw CocoaError(.fileReadCorruptFile) }
        // Preserve the old Host's reply shape while both frontends coexist.
        resources = items.map { item in
            let id = item["id"] as! String
            return ["id": id, "textId": String(id.dropLast()), "names": item["names"]!, "descriptions": item["descriptions"]!]
        }
        var names = [Data: [String: String]]()
        for item in resources {
            guard let key = item["id"] as? String, let labels = item["names"] as? [String: String] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            names[Data(key.utf8)] = labels
        }
        var money: Row = ["id": "Money", "title": ["key": "hades.money"]]
        if let help = descriptions["Money"] { money["help"] = help }
        gainResourceChoices = [money] + resources.map { resource in
            var choice: Row = ["id": resource["id"]!, "names": resource["names"]!]
            choice["help"] = resource["descriptions"]
            return choice
        }
        resourceNames = names
        common = ["traitNames": traitNames, "traitDescriptions": traitDescriptions,
                  "worldRewards": order.map { rewards[$0]! }, "worldTerms": terms, "worldDescriptions": descriptions]
    }

    func traitEntry(_ id: String) -> Row? {
        traitsByID[id]
    }

    func traitDescription(_ id: String) -> Row {
        descriptions[id] ?? [:]
    }

    static func folded(_ value: String) -> String {
        value.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    func reply(_ params: Row) throws -> Row {
        guard let language = (params["language"] ?? "zh-CN") as? String, ["zh-CN", "en"].contains(language),
              let kind = (params["kind"] ?? "all") as? String, Self.kinds.contains(kind),
              let query = (params["query"] ?? "") as? String else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        func localized(_ row: Row) throws -> Row {
            var result = row
            for (source, target) in [("names", "name"), ("descriptions", "description"), ("sourceNames", "sourceName")] {
                if source == "sourceNames" && row[source] == nil { continue }
                guard let text = (row[source] as? [String: String])?[language] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                result[target] = text
            }
            return result
        }
        let terms = Self.folded(query).split(whereSeparator: \.isWhitespace)
        let matches = try entries.filter { entry in
            guard kind == "all" || entry["kind"] as? String == kind else { return false }
            if terms.isEmpty { return true }
            guard let id = entry["id"] as? String else { throw CocoaError(.fileReadCorruptFile) }
            var fields = [id]
            for key in ["names", "descriptions", "sourceNames"] {
                guard let pair = entry[key] as? [String: String] else { throw CocoaError(.fileReadCorruptFile) }
                fields += pair.values
            }
            let text = Self.folded(fields.joined(separator: " "))
            return terms.allSatisfy { text.contains($0) }
        }
        var result = common
        result["catalog"] = try matches.map(localized)
        result["resourceCatalog"] = try resources.map(localized)
        return result
    }
}
