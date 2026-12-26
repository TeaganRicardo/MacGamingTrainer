import Foundation

/// Only semantic catalog paths use these two key kinds. Boolean and
/// string keys that look like a rank index must remain separate entries.
enum HadesCatalogKey: ExpressibleByStringLiteral, Hashable {
    case text(Data), index(Int)
    init(stringLiteral value: String) { self = .text(Data(value.utf8)) }

    var lua: HadesLuaValue {
        switch self {
        case .text(let data): return .string(data)
        case .index(let index): return .number(bits: Double(index).bitPattern)
        }
    }

    func matches(_ value: HadesLuaValue) -> Bool {
        switch (self, value) {
        case (.text(let key), .string(let raw)): return raw == key
        case (.index(let key), .number(let bits)): return Double(bitPattern: bits) == Double(key)
        default: return false
        }
    }
}

extension HadesLuaValue {
    /// Missing values use the field default. A non-table owner or duplicate key has
    /// no unique semantic owner and remains a physical Advanced edit.
    func child(_ key: HadesCatalogKey, missing: Self) -> Self? {
        guard case .table(_, let entries) = self else { return nil }
        var value: Self?
        for (name, item) in entries {
            guard key.matches(name) else { continue }
            guard value == nil else { return nil }
            value = item
        }
        return value ?? missing
    }
}

/// Semantic catalog edits and generation-scoped physical values.
struct HadesSaveResources: SaveEditorCodec {
    let catalog: HadesCatalog
    private static let owner: [HadesCatalogKey] = ["GameState", "Resources"]

    typealias Document = HadesSaveDocument
    // Only for a pack: `hostReply` still renames Core's fields for the Hades frontend.
    var answersContract = false
    private static let maximum = 9_007_199_254_740_991

    func failure(_ refusal: SaveEditorRefusal) -> SaveFailure {
        let suffix = switch refusal {
        case .unknownDetail: "invalidQuery"
        case .unsupportedEdit: "invalidMutation"
        case .emptyDraft: "noChanges"
        }
        return SaveFailure("save_editor_invalid", "hades.saveEditor.error." + suffix, refusal.failure.description)
    }

    func sources(_ files: [SaveFile]) -> [SaveObject] { HadesSaveProvider.editorFiles(files) }
    // HadesWorker resolves the active marker against the verified snapshot.
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { nil }
    func decode(_ bytes: Data) throws -> Document { try Document(decoding: bytes) }
    func encode(_ document: Document) throws -> Data { try document.encoded() }

    static let ordinaryDomains = ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history"]

    func domains(_ document: Document, language: String) -> [SaveObject] {
        (Self.ordinaryDomains + ["advanced"]).map { ["id": $0] }
    }

    private static func metadata(_ name: String, _ language: String) -> SaveObject {
        let zh = language == "zh-CN"
        return ["owner": name, "group": BackendFiles.localizedText("hades.worker.saveRelationships.resource.balances", zh ? "zh-CN" : "en"),
                "operations": ["set"], "hasChildren": false,
                "warning": BackendFiles.localizedText("hades.worker.saveResources.sets.the.balance.directly.lifetime.gains.spending.and.gift.event", zh ? "zh-CN" : "en")]
    }

    func rows(_ document: Document, language: String) throws -> [SaveObject] {
        let names = try HadesSaveCatalog.shared.get()
        var result = try balances(document, language: language)
            + HadesSaveRecords.read(document).map { $0.row(language) }
            + HadesSaveMirror.read(document).map { $0.row(language) }
            + HadesSaveAspects(file: document, catalog: catalog).rows(language)
        result += try HadesSaveReward.rows(document).map { $0.row(names, resources: catalog, language: language) }
        result += HadesSaveProgress.fields(document, catalog: names, includeMissing: true).map { $0.row(names, language) }
        return result
    }

    func balances(_ document: HadesSaveDocument, language: String) throws -> [SaveObject] {
        var owner = document.values[0]
        for key in Self.owner {
            guard let child = owner.child(key, missing: .table(arrayCount: 0, entries: [])) else { return [] }
            owner = child
        }
        return try catalog.resources.compactMap { item in
            guard let key = item["id"] as? String, let names = catalog.resourceNames[Data(key.utf8)],
                  let name = names[language], let english = names["en"] else { throw CocoaError(.fileReadCorruptFile) }
            let slot = HadesCatalogKey.text(Data(key.utf8))
            guard case .number(let bits) = owner.child(slot, missing: .number(bits: 0)) else { return nil }
            let amount = Double(bitPattern: bits)
            guard amount.isFinite, amount >= 0, amount.rounded() == amount else { return nil }
            let id = "resource:" + key
            let value = HadesLuaValue.number(bits: bits)
            var result: SaveObject = ["id": id, "domain": "resources", "name": name, "englishName": english,
                                      "ownerId": id, "groupId": id, "valueType": "number", "displayValue": value.display,
                                      "value": value.typed, "editable": true,
                                      "constraints": ["min": 0, "max": Self.maximum, "integer": true] as SaveObject]
            result.merge(Self.metadata(name, language)) { _, field in field }
            return result
        }
    }

    func stagedRows(_ document: Document, entryIDs: [String], generation: String,
                    language: String) throws -> [SaveObject] {
        let browser = HadesLuaBrowser(codec: self, document: document, generation: generation, language: language)
        var result = [SaveObject]()
        if entryIDs.contains(where: { $0.hasPrefix("resource:") }) {
            result = try balances(document, language: language)
        }
        if entryIDs.contains(where: { $0.hasPrefix("mirror:") }) {
            result += try HadesSaveMirror.read(document, ids: Set(entryIDs)).map { $0.row(language) }
        }
        if entryIDs.contains(where: { $0.hasPrefix(HadesSaveRecords.prefix) }) {
            result += try HadesSaveRecords.read(document, ids: Set(entryIDs)).map { $0.row(language) }
        }
        if entryIDs.contains(where: HadesSaveAspects.owns) {
            result += try HadesSaveAspects(file: document, catalog: catalog).rows(language, ids: Set(entryIDs))
        }
        if entryIDs.contains(where: { $0.hasPrefix(HadesSaveReward.prefix) }) {
            let names = try HadesSaveCatalog.shared.get()
            result += try HadesSaveReward.rows(document, ids: Set(entryIDs)).map {
                $0.row(names, resources: catalog, language: language)
            }
        }
        if entryIDs.contains(where: HadesSaveProgress.owns) {
            let catalog = try HadesSaveCatalog.shared.get()
            result += HadesSaveProgress.fields(document, catalog: catalog, includeMissing: true, ids: Set(entryIDs)).map {
                $0.row(catalog, language)
            }
        }
        for id in entryIDs where HadesLuaBrowser.headerIDs.contains(id) || id.hasPrefix("p:") {
            result.append(try browser.detail(id, full: false))
        }
        return result
    }

    // Fixed headers are single-field assignments. All occurrence ownership,
    // linked changes and cache projection are resolved in the batch planner.
    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard operation == "set" else { throw SaveFailure.value("Expected a header assignment.") }
        try draft.setHeader(entryID, value: .tree(value))
    }

    /// The Hades Host decodes Lua-typed drafts and plain domain IDs.
    static func hostReply(_ reply: SaveObject) -> SaveObject {
        func row(_ input: SaveObject) -> SaveObject {
            var result = input
            result.removeValue(forKey: "domain")
            result["typedValue"] = result.removeValue(forKey: "value")
            return result
        }
        var result = reply
        if let domains = reply["domains"] as? [SaveObject] { result["domains"] = domains.compactMap { $0["id"] as? String } }
        if let rows = reply["rows"] as? [SaveObject] {
            // Domain inventory belongs to Open/Target, not a Hades query page.
            result.removeValue(forKey: "domain")
            result.removeValue(forKey: "domains")
            result["rows"] = rows.map(row)
            result["parentId"] = NSNull()
            result["breadcrumbs"] = [SaveObject]()
        }
        if let detail = reply["row"] as? SaveObject { result["row"] = row(detail) }
        if let actions = reply["actions"] as? [SaveObject] {
            result["actions"] = actions.map { action in
                var output = row(action)
                if action["operation"] as? String == "append", let pair = action["value"] as? SaveObject {
                    output["typedKey"] = pair["key"]
                    output["typedValue"] = pair["value"]
                }
                return output
            }
        }
        if let review = reply["review"] as? SaveObject { result["review"] = hostReply(review) }
        return result
    }
}

extension HadesLuaBrowser {
    static let resourceRoots = ["Resources", "LifetimeResourcesGained", "LifetimeResourcesSpent"]

    func resourceRecord(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        guard (2...3).contains(keys.count), case .string(let state) = keys[0], state.elementsEqual("GameState".utf8),
              case .string(let root) = keys[1], Self.resourceRoots.contains(where: { root.elementsEqual($0.utf8) })
        else { return nil }
        if keys.count == 3 {
            guard case .string(let raw) = keys[2], codec.catalog.resourceNames[raw] != nil else { return nil }
        }
        return try storedRow(item, path: path, keys: keys, full: full, catalog: HadesSaveCatalog.shared.get(), entity: nil)
    }
}
