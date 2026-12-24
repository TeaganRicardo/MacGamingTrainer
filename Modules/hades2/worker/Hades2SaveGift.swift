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
    private var totalPath: [String] { ["GameState", "GiftResourceRecord", resource] }

    func checkOwners(_ raw: Hades2SaveAdvanced.RawPaths) throws {
        try raw.check(path)
        try raw.check(totalPath)
    }

    static func count(_ value: Double) -> Int? {
        guard let amount = Int(exactly: value), (0...Hades2SaveCodec.maxInteger).contains(amount) else { return nil }
        return amount
    }

    private struct Problem: Error {
        let message: String
        let ambiguous: Bool
        init(_ message: String, ambiguous: Bool = false) {
            self.message = message
            self.ambiguous = ambiguous
        }
    }

    private static func lookup(_ table: LuaValue, _ key: String) throws -> LuaValue? {
        do { return try table.child(key) }
        catch Lookup.ambiguous {
            throw Problem("Save Editor ambiguous Lua table key: '\(key)'", ambiguous: true)
        }
        catch Lookup.unsupported { throw Problem("Save Editor Lua path crosses a non-table value.") }
    }

    private static let range = Problem("Save Editor transaction counter is outside the exact non-negative Lua integer range.")

    private static func count(_ value: LuaValue?) throws -> Int {
        guard case .number(let bits) = value, Double(bitPattern: bits).isFinite,
              Double(bitPattern: bits).rounded() == Double(bitPattern: bits) else {
            throw Problem("Save Editor value does not match its writable Lua type: integer")
        }
        guard let amount = count(Double(bitPattern: bits)) else { throw range }
        return amount
    }

    init(_ id: String, in file: Hades2SaveDocument) throws {
        let parts = id.components(separatedBy: ":")
        guard parts.count == 3, parts[0] == "gift", !parts[1].isEmpty, !parts[2].isEmpty else {
            throw Problem("Save Editor gift identity is invalid; use its typed Advanced path.")
        }
        self.id = id
        person = parts[1]
        resource = parts[2]
        let state = try file.gameState()
        guard let people = try Self.lookup(state, "GiftRecord"),
              let record = try Self.lookup(people, person) else { throw Lookup.unsupported }
        before = try Self.count(Self.lookup(record, resource))
        let totals = try Self.lookup(state, "GiftResourceRecord")
        switch try totals.flatMap({ try Self.lookup($0, parts[2]) }) {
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
            guard case .string(let person) = key else { continue }
            guard case .table = record else {
                throw Problem("Save Editor gift aggregate cannot be reconstructed from a malformed person owner.")
            }
            guard let value = try lookup(record, resource) else { continue }
            if case .null = value { continue }
            guard multiplicity[person] == 1 else {
                throw Problem("Save Editor gift aggregate contains duplicate contributing people.", ambiguous: true)
            }
            result += try count(value)
            guard result <= Hades2SaveCodec.maxInteger else { throw range }
        }
        return result
    }

    func row(_ text: Hades2InstalledText?, language: String) -> SaveObject {
        let names = text?.index(language: language).displayNames ?? [:]
        let english = language == "en" ? names : text?.index(language: "en").displayNames ?? [:]
        let title = names[person] ?? person
        return [
            "id": id, "domain": "relationships", "rawId": person + " / " + resource,
            "entityId": "person:" + person, "entityName": title, "path": path,
            "name": title + " · " + (names[resource] ?? resource),
            "englishName": (english[person] ?? person) + " · " + (english[resource] ?? resource),
            "valueType": "integer", "value": before, "displayValue": String(before),
            "operations": ["set"], "editable": true,
            "constraints": ["min": 0, "max": Hades2SaveCodec.maxInteger, "integer": true] as SaveObject,
        ]
    }

    /// Enumerate physical pairs, not every combination of a person and a
    /// resource. Duplicate keys keep one readable row and no write authority.
    static func browse(_ file: Hades2SaveDocument, _ labels: Hades2SaveRelationships) throws -> [SaveObject] {
        let state = try file.gameState()
        guard let people = try? state.child("GiftRecord") else { return [] }
        var entries = [Data: Set<Data>]()
        for (key, record) in people.entries {
            guard case .string(let person) = key else { continue }
            for (resource, _) in record.entries {
                if case .string(let bytes) = resource { entries[person, default: []].insert(bytes) }
            }
        }
        var result = [SaveObject]()
        for personKey in entries.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let person = String(data: personKey, encoding: .utf8) else { continue }
            for resourceKey in entries[personKey]!.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                guard let resource = String(data: resourceKey, encoding: .utf8) else { continue }
                let id = "gift:" + person + ":" + resource
                let zh = labels.zh
                let english = (labels.en[person] ?? person) + " · " + (labels.en[resource] ?? resource)
                let chinese = (labels.cn[person] ?? person) + " · " + (labels.cn[resource] ?? resource)
                var row: SaveObject = [
                    "id": id, "domain": "relationships", "rawId": person + " / " + resource,
                    "path": ["GameState", "GiftRecord", person, resource],
                    "name": zh ? chinese : english, "englishName": english, "chineseName": chinese,
                    "entityId": "person:" + person, "entityName": (zh ? labels.cn : labels.en)[person] ?? person,
                    "valueType": "integer", "choices": [String](), "group": BackendFiles.localizedText("hades2.worker.saveGift.gift.quantities", zh ? "zh-CN" : "en"),
                    "_search": [BackendFiles.localizedText("hades2.worker.saveGift.gift.quantities", "en"), BackendFiles.localizedText("hades2.worker.saveGift.gift.quantities", "zh-CN")],
                ]
                do {
                    let gift = try Self(id, in: file)
                    row["value"] = gift.before
                    row["editable"] = true
                    row["mutationKinds"] = ["set"]
                    row["constraints"] = ["min": 0, "max": Hades2SaveCodec.maxInteger, "integer": true] as SaveObject
                    row["reason"] = BackendFiles.localizedText("hades2.worker.saveGift.edit.the.stored.quantity.and.resource.total.preserve.gift.order", zh ? "zh-CN" : "en")
                    row["warning"] = row["reason"]
                } catch let problem as Problem {
                    row["value"] = NSNull()
                    row["editable"] = false
                    row["mutationKinds"] = [String]()
                    row["ownerState"] = problem.ambiguous ? "ambiguous" : "unsupported"
                    row["blockReasonCode"] = problem.ambiguous ? "ambiguousOwner" : "unsupportedOwner"
                    row["reason"] = BackendFiles.localizedText("hades2.worker.saveGift.the.quantity.or.its.required.aggregate.has.an.ambiguous.path.or", zh ? "zh-CN" : "en")
                    row["blockReasonDiagnostic"] = problem.message
                }
                result.append(row)
            }
        }
        return result
    }

    struct Change {
        let field: Hades2SaveGift
        let amount: Int
    }

    struct Total {
        let owner: Hades2SaveGift
        let after: Int
        var path: [String] { owner.totalPath }

        func checkContributors(_ raw: Hades2SaveAdvanced.RawPaths) throws {
            // A missing total is reconstructed from every person's count.
            guard owner.storedTotal == nil else { return }
            for keys in raw.paths where keys.starts(with: [.text("GameState"), .text("GiftRecord")]) {
                if keys.count <= 3 || keys[3] == .text(owner.resource) { throw Hades2SaveAdvanced.PayloadEdit.conflict }
            }
        }

        func effect() -> SaveObject? {
            guard owner.storedTotal != after else { return nil }
            return [
                "id": "linked:giftTotal:" + owner.resource, "domain": "relationships", "rawId": owner.resource,
                "name": BackendFiles.localizedText("hades2.worker.saveEditor.gift.resource.total", "en") + owner.resource, "path": path, "operation": "set",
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
