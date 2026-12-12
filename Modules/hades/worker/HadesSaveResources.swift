import Foundation

extension HadesLuaValue {
    /// Missing values use the field default. A non-table owner or duplicate key has
    /// no unique semantic owner and remains a physical Advanced edit.
    func child(_ key: Data, missing: Self) -> Self? {
        guard case .table(_, let entries) = self else { return nil }
        var value: Self?
        for (name, item) in entries {
            guard case .string(let raw) = name, raw == key else { continue }
            guard value == nil else { return nil }
            value = item
        }
        return value ?? missing
    }

    /// Follow only the catalog path validated by the row lookup. Append to
    /// the hash part without normalizing duplicate or non-string siblings.
    mutating func setCatalogValue(_ replacement: Self, at path: ArraySlice<Data>) throws {
        guard let key = path.first else { self = replacement; return }
        guard case .table(let arrayCount, var entries) = self else {
            throw SaveFailure.value("Catalog owner is not a table.")
        }
        let match = entries.firstIndex { entry in
            if case .string(let raw) = entry.key { return raw == key }
            return false
        }
        if match == nil { entries.append((.string(key), .table(arrayCount: 0, entries: []))) }
        try entries[match ?? entries.count - 1].value.setCatalogValue(replacement, at: path.dropFirst())
        self = .table(arrayCount: arrayCount, entries: entries)
    }
}

/// Semantic balances, paired Mirror unlocks and generation-scoped Hero numbers.
struct HadesSaveResources: SaveEditorCodec {
    let catalog: [HadesCatalog.Row]
    private static let owner = [Data("GameState".utf8), Data("Resources".utf8)]
    private static let maximum = 9_007_199_254_740_991

    func sources(_ files: [SaveFile]) -> [SaveObject] { HadesSaveProvider.editorFiles(files) }
    // HadesWorker resolves the active marker against the verified snapshot.
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { nil }
    func decode(_ bytes: Data) throws -> HadesSaveDocument { try .init(decoding: bytes) }
    func encode(_ document: HadesSaveDocument) throws -> Data { try document.encoded() }
    func domains(_ document: HadesSaveDocument, language: String) -> [SaveObject] {
        [["id": "resources"], ["id": "progression"]]
    }

    private static func metadata(_ name: String, _ language: String) -> SaveObject {
        let zh = language == "zh-CN"
        return ["owner": name, "group": zh ? "资源库存" : "Resource balances",
                "operations": ["set"], "hasChildren": false,
                "warning": zh ? "直接设置库存；累计获得、消耗和赠礼事件保持为独立记录。"
                              : "Sets the balance directly. Lifetime gains, spending and gift events are separate records."]
    }

    func rows(_ document: HadesSaveDocument, language: String) throws -> [SaveObject] {
        try balances(document, language: language) + HadesSaveMirror.read(document).map { $0.row(language, lookup: true) }
    }

    private func balances(_ document: HadesSaveDocument, language: String) throws -> [SaveObject] {
        var owner = document.values[0]
        for key in Self.owner {
            guard let child = owner.child(key, missing: .table(arrayCount: 0, entries: [])) else { return [] }
            owner = child
        }
        return try catalog.compactMap { item in
            guard let key = item["id"] as? String, let names = item["names"] as? [String: String],
                  let name = names[language], let english = names["en"] else { throw CocoaError(.fileReadCorruptFile) }
            guard case .number(let bits) = owner.child(Data(key.utf8), missing: .number(bits: 0)) else { return nil }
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

    func stagedRows(_ document: HadesSaveDocument, entryIDs: [String], generation: String,
                    language: String) throws -> [SaveObject] {
        let browser = HadesLuaBrowser(document: document, generation: generation, language: language)
        var result = try entryIDs.contains { $0.hasPrefix("resource:") } ? balances(document, language: language) : []
        if entryIDs.contains(where: { $0.hasPrefix("mirror:") }) {
            result += try HadesSaveMirror.read(document, ids: Set(entryIDs)).map { $0.row(language) }
        }
        for id in entryIDs where id.hasPrefix("p:") {
            var row = try browser.detail(id, full: false)
            row["value"] = row.removeValue(forKey: "typedValue")
            // A finite IEEE-754 input must reopen as raw JSON, not as an inline decimal.
            row["reviewUsesInput"] = true
            result.append(row)
        }
        return result
    }

    func edit(_ draft: inout HadesSaveDocument, entryID: String, operation: String, value: Any?) throws {
        if entryID.hasPrefix("mirror:") {
            return try HadesSaveMirror.edit(&draft, id: entryID, value: value)
        }
        if entryID.hasPrefix("p:") {
            // Core admitted this exact ID against its own generation in stagedRows.
            // Its candidate is a fresh decode of that baseline, with no structural edits to Hero.
            let generation = String(entryID.dropFirst(2).prefix { $0 != ":" })
            let browser = HadesLuaBrowser(document: draft, generation: generation, language: "en")
            draft = try browser.replacingHeroNumber(entryID, with: value)
            return
        }
        let amount = try HadesLuaValue.typedNumber(value)
        guard (0...Double(Self.maximum)).contains(amount), amount.rounded() == amount else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                              "Resource balance requires an exactly representable nonnegative integer.")
        }
        let key = Data(entryID.dropFirst("resource:".count).utf8)
        try draft.values[0].setCatalogValue(.number(bits: amount.bitPattern), at: (Self.owner + [key])[...])
    }

    /// The Hades Host decodes Lua-typed drafts and plain domain IDs.
    static func hostReply(_ reply: SaveObject, language: String) -> SaveObject {
        func row(_ input: SaveObject) -> SaveObject {
            var result = input
            result.removeValue(forKey: "domain")
            // Core matched both names before paging. Restore the requested display name.
            if language == "en", (input["id"] as? String)?.hasPrefix("mirror:") == true,
               let english = input["englishName"] { result["name"] = english }
            result["typedValue"] = result.removeValue(forKey: "value")
            return result
        }
        var result = reply
        if let domains = reply["domains"] as? [SaveObject] { result["domains"] = domains.compactMap { $0["id"] as? String } }
        if let rows = reply["rows"] as? [SaveObject] {
            result["rows"] = rows.map(row)
            result["parentId"] = NSNull()
            result["breadcrumbs"] = [SaveObject]()
        }
        if let detail = reply["row"] as? SaveObject { result["row"] = row(detail) }
        if let actions = reply["actions"] as? [SaveObject] {
            result["actions"] = actions.map { action in
                let id = action["id"] as! String
                let fields: SaveObject
                if id.hasPrefix("p:") { fields = HadesLuaBrowser.heroMetadata(language) }
                else if id.hasPrefix("mirror:") { fields = HadesSaveMirror.metadata(language) }
                else { fields = metadata(action["name"] as! String, language) }
                return row(action).merging(fields) { original, _ in original }
            }
        }
        if let review = reply["review"] as? SaveObject { result["review"] = hostReply(review, language: language) }
        return result
    }
}
