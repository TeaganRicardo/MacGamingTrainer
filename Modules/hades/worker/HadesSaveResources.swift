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
    func sameScalar(as other: Self) -> Bool {
        switch (self, other) {
        case (.none, .none): return true
        case (.boolean(let a), .boolean(let b)): return a == b
        case (.number(let a), .number(let b)): return a == b
        case (.string(let a), .string(let b)): return a == b
        default: return false
        }
    }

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

    /// Follow only the catalog path validated by the row lookup. Append to
    /// the hash part without normalizing duplicate or non-string siblings.
    mutating func setCatalogValue(_ replacement: Self, at path: ArraySlice<HadesCatalogKey>) throws {
        guard let key = path.first else { self = replacement; return }
        guard case .table(let arrayCount, var entries) = self else {
            throw SaveFailure.value("Catalog owner is not a table.")
        }
        let match = entries.firstIndex { key.matches($0.key) }
        if match == nil { entries.append((key.lua, .table(arrayCount: 0, entries: []))) }
        try entries[match ?? entries.count - 1].value.setCatalogValue(replacement, at: path.dropFirst())
        self = .table(arrayCount: arrayCount, entries: entries)
    }
}

/// Semantic catalog edits and generation-scoped physical values.
struct HadesSaveResources: SaveEditorCodec {
    let catalog: HadesCatalog
    private static let owner: [HadesCatalogKey] = ["GameState", "Resources"]

    // Selection ownership lasts only while Core builds the candidate. A
    // decoded save never carries writer state across requests or documents.
    struct Document {
        var file: HadesSaveDocument
        var selection: HadesSaveAspects.Selection?
        var explicit = false

        // A semantic action and a physical occurrence can address the same
        // slot. Keep both review intents, but write a shared value only once.
        enum Slot: Hashable { case balance(Data), mirror(Data), aspect([HadesCatalogKey]), header(String) }
        private var writes = [Slot: (physical: Bool, value: HadesLuaValue)]()

        init(file: HadesSaveDocument) { self.file = file }

        mutating func claim(_ key: Slot, physical: Bool, value: HadesLuaValue) throws -> Bool {
            if let previous = writes[key], previous.physical != physical {
                guard previous.value.sameScalar(as: value) else {
                    if case .header = key {
                        throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.headerConflict",
                                          "A staged header field conflicts with its native projection.")
                    }
                    throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.overlappingActions",
                                      "Two edits target the same stored value.")
                }
                return false
            }
            writes[key] = (physical, value)
            return true
        }
    }
    private static let maximum = 9_007_199_254_740_991

    func sources(_ files: [SaveFile]) -> [SaveObject] { HadesSaveProvider.editorFiles(files) }
    // HadesWorker resolves the active marker against the verified snapshot.
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { nil }
    func decode(_ bytes: Data) throws -> Document { try Document(file: .init(decoding: bytes)) }
    func encode(_ document: Document) throws -> Data {
        if document.explicit { try document.selection?.requireUnlock(in: document.file) }
        return try document.file.encoded()
    }
    static let ordinaryDomains = ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history"]

    func domains(_ document: Document, language: String) -> [SaveObject] {
        (Self.ordinaryDomains + ["advanced"]).map { ["id": $0] }
    }

    private static func metadata(_ name: String, _ language: String) -> SaveObject {
        let zh = language == "zh-CN"
        return ["owner": name, "group": zh ? "资源库存" : "Resource balances",
                "operations": ["set"], "hasChildren": false,
                "warning": zh ? "直接设置库存；累计获得、消耗和赠礼事件保持为独立记录。"
                              : "Sets the balance directly. Lifetime gains, spending and gift events are separate records."]
    }

    func rows(_ document: Document, language: String) throws -> [SaveObject] {
        try balances(document.file, language: language)
            + HadesSaveMirror.read(document.file).map { $0.row(language) }
            + HadesSaveAspects(file: document.file, catalog: catalog).rows(language)
    }

    func balances(_ document: HadesSaveDocument, language: String, staging: Bool = false) throws -> [SaveObject] {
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
            if staging {
                result["reviewUsesInput"] = true
                result["beforePresent"] = owner.child(slot, missing: .none)?.kind == "number"
            }
            result.merge(Self.metadata(name, language)) { _, field in field }
            return result
        }
    }

    func stagedRows(_ source: Document, entryIDs: [String], generation: String,
                    language: String) throws -> [SaveObject] {
        let document = source.file
        let browser = HadesLuaBrowser(codec: self, document: document, generation: generation, language: language)
        var result = [SaveObject]()
        if entryIDs.contains(where: { $0.hasPrefix("resource:") }) {
            result = try balances(document, language: language, staging: true)
        }
        if entryIDs.contains(where: { $0.hasPrefix("mirror:") }) {
            result += try HadesSaveMirror.read(document, ids: Set(entryIDs)).map { $0.row(language) }
        }
        if entryIDs.contains(where: HadesSaveAspects.owns) {
            result += try HadesSaveAspects(file: document, catalog: catalog).rows(language, ids: Set(entryIDs))
        }
        for id in entryIDs where HadesLuaBrowser.headerIDs.contains(id) {
            var row = try browser.detail(id, full: false)
            // Compare typed input before encoding, not the normalized on-disk integer.
            row["reviewUsesInput"] = true
            result.append(row)
        }
        for id in entryIDs where id.hasPrefix("p:") {
            var row = try browser.detail(id, full: false)
            row["value"] = row.removeValue(forKey: "typedValue")
            // Foundation compares strings canonically. A Lua string is a byte sequence.
            if let typed = row["value"] as? SaveObject, typed["luaType"] as? String == "string",
               typed["encoding"] == nil, let string = typed["value"] as? String {
                row["value"] = Data(string.utf8)
            }
            // A finite IEEE-754 input must reopen as raw JSON, not as an inline decimal.
            row["reviewUsesInput"] = true
            result.append(row)
        }
        return result
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        if HadesSaveAspects.owns(entryID) {
            return try HadesSaveAspects.edit(&draft, id: entryID, value: value)
        }
        if entryID.hasPrefix("mirror:") {
            return try HadesSaveMirror.edit(&draft, id: entryID, value: value)
        }
        if entryID == HadesLuaBrowser.summaryID {
            draft.file.header.notable = try HadesLuaBrowser.summaryLabels(value).labels
            return
        }
        if entryID.hasPrefix("h:") {
            return try draft.setHeader(entryID, value: .typedScalar(value), projected: false)
        }
        if entryID.hasPrefix("p:") {
            // Core admitted this exact ID against its own generation in stagedRows.
            // Its candidate is a fresh decode of that baseline, with no structural edits to existing paths.
            let generation = String(entryID.dropFirst(2).prefix { $0 != ":" })
            let browser = HadesLuaBrowser(codec: self, document: draft.file, generation: generation, language: "en")
            return try browser.replaceScalar(entryID, with: value, in: &draft)
        }
        let amount = try HadesLuaValue.typedNumber(value)
        guard (0...Double(Self.maximum)).contains(amount), amount.rounded() == amount else {
            throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidMutation",
                              "Resource balance requires an exactly representable nonnegative integer.")
        }
        let key = Data(entryID.dropFirst("resource:".count).utf8)
        let replacement = HadesLuaValue.number(bits: amount.bitPattern)
        guard try draft.claim(.balance(key), physical: false, value: replacement) else { return }
        let path = Self.owner + [.text(key)]
        // A missing balance reads as zero. Only a raw IEEE zero requests an
        // explicit slot when the displayed value has not changed.
        if amount.bitPattern == 0, (value as? SaveObject)?["encoding"] == nil,
           path.reduce(Optional(draft.file.values[0]), { $0?.child($1, missing: .none) })?.kind != "number" { return }
        try draft.file.values[0].setCatalogValue(replacement, at: path[...])
    }

    /// The Hades Host decodes Lua-typed drafts and plain domain IDs.
    static func hostReply(_ reply: SaveObject, language: String) -> SaveObject {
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
                let id = action["id"] as! String
                let fields: SaveObject
                if HadesSaveAspects.owns(id) || id.hasPrefix("p:") || id.hasPrefix("h:") { return row(action) }
                if id.hasPrefix("mirror:") { fields = HadesSaveMirror.metadata(language) }
                else { fields = metadata(action["name"] as! String, language) }
                return row(action).merging(fields) { original, _ in original }
            }
        }
        if let review = reply["review"] as? SaveObject { result["review"] = hostReply(review, language: language) }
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
