import Foundation

/// A stored gift count, not a request to perform a gift or replay its dialogue.
struct Hades2SaveGift {
    private typealias Lookup = Hades2SaveDocument.Lookup
    let id: String
    let person: String
    let resource: String
    let before: Int
    private let storedTotal: Int?
    private let initialTotal: Int
    var path: [String] { ["GameState", "GiftRecord", person, resource] }

    static func count(_ value: Double) -> Int? {
        guard let amount = Int(exactly: value), (0...Hades2SaveCodec.maxInteger).contains(amount) else { return nil }
        return amount
    }

    private static func count(_ value: LuaValue?) throws -> Int {
        guard case .number(let bits) = value, let amount = count(Double(bitPattern: bits)) else {
            throw Lookup.unsupported
        }
        return amount
    }

    init(_ id: String, in file: Hades2SaveDocument) throws {
        let parts = id.components(separatedBy: ":")
        guard parts.count == 3, parts[0] == "gift", !parts[1].isEmpty, !parts[2].isEmpty else {
            throw Lookup.unsupported
        }
        self.id = id
        person = parts[1]
        resource = parts[2]
        let state = try file.gameState()
        guard let people = try state.child("GiftRecord") else { throw Lookup.unsupported }
        before = try Self.count(people.child(person)?.child(resource))
        switch try state.child("GiftResourceRecord")?.child(resource) {
        case nil, .null:
            storedTotal = nil
            initialTotal = try Self.reconstruct(people, resource)
        case let value:
            initialTotal = try Self.count(value)
            storedTotal = initialTotal
        }
    }

    /// A present total can legitimately differ from the sum of visible people.
    /// Only a missing counter depends on the complete set of contributors.
    private static func reconstruct(_ people: LuaValue, _ resource: String) throws -> Int {
        var multiplicity = [Data: Int]()
        for (key, _) in people.entries {
            if case .string(let person) = key { multiplicity[person, default: 0] += 1 }
        }
        var result = 0
        for (key, record) in people.entries {
            guard case .string(let person) = key, let value = try record.child(resource) else { continue }
            if case .null = value { continue }
            guard multiplicity[person] == 1 else { throw Lookup.ambiguous }
            result += try count(value)
            guard result <= Hades2SaveCodec.maxInteger else { throw Lookup.unsupported }
        }
        return result
    }

    func row(_ text: Hades2InstalledText?, language: String) -> SaveObject {
        let names = text?.index(language: language).displayNames ?? [:]
        let english = language == "en" ? names : text?.index(language: "en").displayNames ?? [:]
        let title = names[person] ?? person
        return [
            "id": id, "domain": "relationships", "rawId": person + " / " + resource,
            "entityId": "person:" + person, "entityName": title,
            "name": title + " · " + (names[resource] ?? resource),
            "englishName": (english[person] ?? person) + " · " + (english[resource] ?? resource),
            "valueType": "integer", "value": before, "displayValue": String(before),
            "operations": ["set"], "editable": true,
            "constraints": ["min": 0, "max": Hades2SaveCodec.maxInteger, "integer": true] as SaveObject,
        ]
    }

    struct Change {
        let field: Hades2SaveGift
        let amount: Int
    }

    struct Total {
        let owner: Hades2SaveGift
        let after: Int
        var path: [String] { ["GameState", "GiftResourceRecord", owner.resource] }

        func effect() -> SaveObject? {
            guard owner.storedTotal != after else { return nil }
            return [
                "id": "linked:giftTotal:" + owner.resource, "domain": "relationships", "rawId": owner.resource,
                "name": "Gift resource total · " + owner.resource, "path": path, "operation": "set",
                "before": owner.storedTotal as Any? ?? NSNull(), "after": after,
            ]
        }
    }

    /// Group before checking bounds: an individual delta can underflow or
    /// overflow on its own. Review attributes each total to the last contributor.
    static func totals(_ changes: [Change]) throws -> [Total] {
        var order = [Data]()
        var groups = [Data: (owner: Hades2SaveGift, sum: Int128)]()
        for change in changes {
            let gift = change.field
            let key = Data(gift.resource.utf8)
            if groups[key] == nil { order.append(key) }
            let prior = groups[key]?.sum ?? Int128(gift.initialTotal)
            groups[key] = (gift, prior + Int128(change.amount - gift.before))
        }
        return try order.map { key in
            let (owner, sum) = groups[key]!
            guard sum >= 0, sum <= Int128(Hades2SaveCodec.maxInteger) else {
                throw SaveFailure.value("Combined gift total is outside the exact Lua integer range.")
            }
            return Total(owner: owner, after: Int(sum))
        }
    }
}
