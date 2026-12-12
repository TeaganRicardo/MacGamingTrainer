import Foundation

/// Scalar statistics, persistent inventory balances and stored gift quantities.
/// A confirmed inventory edit may create Resources, never a missing GameState.
struct Hades2SaveCodec: SaveEditorCodec {
    var text: Hades2InstalledText?

    private struct Field {
        let name: String
        let english: String
        let chinese: String
        let integer: Bool
        var resource = false
        var id: String { (resource ? "resource:" : "playerStat:") + name }
        var path: [String] { resource ? ["GameState", "Resources", name] : ["GameState", name] }
    }

    private static let fields = [
        Field(name: "GameplayTime", english: "Gameplay Time (seconds)", chinese: "有效游戏时间（秒）", integer: false),
        Field(name: "TotalTime", english: "Total Run Time (seconds)", chinese: "累计运行时间（秒）", integer: false),
        Field(name: "TotalRequiredEnemyKills", english: "Required Enemy Kills", chinese: "关卡必要敌人击杀数", integer: true),
    ] + resourceIDs.map { Field(name: $0, english: $0, chinese: $0, integer: true, resource: true) }
    static let maxInteger = 9_007_199_254_740_991

    static func identity(_ path: String) -> (profile: String, variant: String)? {
        let name = (path as NSString).lastPathComponent
        guard let match = name.wholeMatch(of: #/(Profile[0-9]+)([._][A-Za-z0-9_-]+)?\.sav/#),
              match.2 != ".v" else { return nil }
        return (String(match.1), match.2 == nil ? "profile" : match.2 == "_Temp" ? "temp" : "variant")
    }

    // A damaged target can still receive a valid draft. Only sources must decode.
    private func inventory(_ files: [SaveFile], sources: Bool) -> [SaveObject] {
        files.compactMap { file in
            guard let id = Self.identity(file.key.relativePath) else { return nil }
            if sources, (try? decode(file.data())) == nil { return nil }
            var row = file.key.identity
            row["profile"] = id.profile
            row["variant"] = id.variant
            return row
        }
    }

    func sources(_ files: [SaveFile]) -> [SaveObject] { inventory(files, sources: true) }
    func targets(_ files: [SaveFile]) -> [SaveObject] { inventory(files, sources: false) }
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { Hades2SaveProvider.defaultSource(files) }

    // Only a transient candidate holds pending gifts. Normalization decodes
    // a fresh baseline, so a later Apply cannot apply the same deltas twice.
    struct Document {
        var file: Hades2SaveDocument
        var gifts = [Hades2SaveGift.Change]()
    }

    func decode(_ bytes: Data) throws -> Document { try Document(file: Hades2SaveDocument(bytes)) }

    func encode(_ document: Document) throws -> Data {
        var file = document.file
        // Python inserts missing totals in canonical intent order, independent of click order.
        let sorted = document.gifts.sorted { $0.field.id.utf8.lexicographicallyPrecedes($1.field.id.utf8) }
        for change in sorted {
            try file.setNumber(Double(change.amount), path: change.field.path)
        }
        for total in try Hades2SaveGift.totals(sorted) {
            try file.setNumber(Double(total.after), path: total.path, createParent: true)
        }
        return try file.encoded()
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        [["id": "playerStats"], ["id": "resources"]]
    }

    func stagedRows(_ document: Document, entryIDs: [String], generation: String,
                    language: String) throws -> [SaveObject] {
        var entries = try entryIDs.contains { !$0.hasPrefix("gift:") } ? rows(document, language: language) : []
        for id in entryIDs where id.hasPrefix("gift:") {
            // Unknown and ambiguous IDs have no semantic edit authority.
            if let gift = try? Hades2SaveGift(id, in: document.file) {
                entries.append(gift.row(text, language: language))
            }
        }
        return entries
    }

    func rows(_ document: Document, language: String) throws -> [SaveObject] {
        try rows(document.file, language: language)
    }

    func rows(_ document: Hades2SaveDocument, language: String) throws -> [SaveObject] {
        let english = text?.index(language: "en").displayNames ?? [:]
        let chinese = text?.index(language: "zh-CN").displayNames ?? [:]
        let balances = Result { try document.resourceBalances() }
        return try Self.fields.map { field in
            func title(_ index: [String: String], fallback: String) -> String {
                guard field.resource, let name = index[field.name], !name.isEmpty else { return fallback }
                return name
            }
            let en = title(english, fallback: field.english), zh = title(chinese, fallback: field.chinese)
            var constraints: SaveObject = ["min": 0, "integer": field.integer]
            if field.integer { constraints["max"] = Self.maxInteger }
            var row: SaveObject = [
                "id": field.id, "ownerId": "entry:" + field.id, "domain": field.resource ? "resources" : "playerStats",
                "rawId": field.name, "chineseName": zh,
                "path": field.path, "name": language == "zh-CN" ? zh : en,
                "englishName": en, "valueType": field.integer ? "integer" : "number",
                "constraints": constraints, "editable": false, "operations": [String](), "value": NSNull(),
            ]
            do {
                let observed = try field.resource ? balances.get()[field.name]?.get() : document.number(path: field.path)
                let number = observed ?? 0
                guard number.isFinite, field.resource || number >= 0, !field.integer || number.rounded() == number else {
                    throw Hades2SaveDocument.Lookup.unsupported
                }
                if field.resource { row["beforePresent"] = observed != nil }
                row["value"] = number
                row["displayValue"] = String(number)
                row["editable"] = true
                row["operations"] = ["set"]
            } catch Hades2SaveDocument.Lookup.ambiguous {
                row["ownerState"] = "ambiguous"
                row["blockReasonCode"] = "ambiguousOwner"
            } catch Hades2SaveDocument.Lookup.unsupported {
                row["ownerState"] = "unsupported"
                row["blockReasonCode"] = "unsupportedOwner"
            }
            return row
        }
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        if entryID.hasPrefix("gift:") {
            guard operation == "set", let field = try? Hades2SaveGift(entryID, in: draft.file),
                  let input = value as? NSNumber, saveBool(value) == nil,
                  let amount = Hades2SaveGift.count(input.doubleValue) else {
                throw SaveFailure.value("Expected an existing gift and an exact nonnegative Lua integer count.")
            }
            draft.gifts.append(.init(field: field, amount: amount))
            return
        }
        guard operation == "set", let field = Self.fields.first(where: { $0.id == entryID }),
              let input = value as? NSNumber, saveBool(value) == nil,
              input.doubleValue.isFinite, input.doubleValue >= 0,
              !field.integer || BackendFiles.integer(value).map({ $0 <= Self.maxInteger }) == true else {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.invalidMutation",
                              "Expected a finite nonnegative statistic or an exact Lua integer count.")
        }
        try draft.file.setNumber(input.doubleValue, path: field.path, createParent: field.resource)
    }
}
