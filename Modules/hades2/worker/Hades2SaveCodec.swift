import Foundation

/// Scalar statistics, persistent inventory balances, gift and history records, and offline grants.
/// A confirmed inventory edit may create Resources, never a missing GameState.
final class Hades2SaveCodec: SaveEditorCodec {
    let installation: Hades2Installation
    var text: Hades2InstalledText? { installation.text }

    private let reference: URL?
    init(installation: Hades2Installation, manifest: SaveObject) {
        self.installation = installation
        reference = Hades2SaveSources.reference(in: manifest)
    }

    // The serial worker clears this after every dispatch, including failures.
    // One transaction sees one source observation across all Core callbacks.
    private var capture: Result<Hades2SaveSources, Error>?
    func finishRequest() { capture = nil }
    func rewardSources() throws -> Hades2SaveSources {
        if let capture { return try capture.get() }
        let result = Result { try Hades2SaveSources(installation: installation, reference: reference) }
        capture = result
        return try result.get()
    }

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

    // Only a transient candidate holds pending writes. Normalization decodes
    // a fresh baseline, so a later Apply cannot apply the same deltas twice.
    struct Document {
        var file: Hades2SaveDocument
        var writes = [(id: String, path: [Any], value: LuaValue?, createParent: Bool)]()
        var gifts = [Hades2SaveGift.Change]()
        var claims = [Hades2SaveReward]()
    }

    func decode(_ bytes: Data) throws -> Document { try Document(file: Hades2SaveDocument(bytes)) }

    func encode(_ document: Document) throws -> Data {
        var file = document.file
        // Python applies all direct edits in canonical ID order, then linked gifts.
        // Click order must not change the insertion order of missing Lua keys.
        for write in document.writes.sorted(by: { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }) {
            try file.setScalar(write.value, path: write.path, createParent: write.createParent)
        }
        let sorted = document.gifts.sorted { $0.field.id.utf8.lexicographicallyPrecedes($1.field.id.utf8) }
        for change in sorted {
            try file.setNumber(Double(change.amount), path: change.field.path)
        }
        for total in try Hades2SaveGift.totals(sorted) {
            try file.setNumber(Double(total.after), path: total.path, createParent: true)
        }
        for claim in document.claims where document.writes.contains(where: { $0.id == "resource:" + claim.resource }) {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                              "Save Editor explicit reward and another action affect the same saved owner; revise or remove one intent.")
        }
        _ = try Hades2SaveReward.project(document.claims, in: &file)
        return try file.encoded()
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        [["id": "playerStats"], ["id": "resources"]]
    }

    func stagedRows(_ document: Document, entryIDs: [String], generation: String,
                    language: String) throws -> [SaveObject] {
        var entries = try entryIDs.contains { $0.hasPrefix("playerStat:") || $0.hasPrefix("resource:") }
            ? rows(document, language: language) : []
        let records = entryIDs.filter(Hades2SaveHistory.owns)
        if !records.isEmpty {
            let history = Hades2SaveHistory(text: text, zh: language == "zh-CN", requested: records)
            entries += try history.rows(document.file.gameState()).map { item in
                var row = item
                row["operations"] = row["editable"] as? Bool == true ? ["set"] : []
                row["displayValue"] = String(describing: row["value"]!)
                return row
            }
        }
        for id in entryIDs where id.hasPrefix("gift:") {
            // Unknown and ambiguous IDs have no semantic edit authority.
            if let gift = try? Hades2SaveGift(id, in: document.file) {
                entries.append(gift.row(text, language: language))
            }
        }
        for id in entryIDs where id.hasPrefix("questClaim:") {
            let claim = try Hades2SaveReward(id, file: document.file, source: rewardSources())
            entries.append(claim.row(text, language))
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
        if let stage = value as? Hades2SaveReward.Stage {
            let current = try Hades2SaveReward(entryID, file: draft.file, source: rewardSources())
            guard current.policy == stage.evidence else {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                                  "Save Editor staged reward source has changed; remove and stage the claim again.")
            }
            guard !current.before || stage.grant else {
                throw Hades2SaveSources.invalid("Direct quest status edits do not refund rewards.")
            }
            if stage.grant && !current.before { draft.claims.append(current) }
            return
        }
        if let record = value as? Hades2SaveHistory.Edit {
            draft.writes.append((entryID, record.path, record.value, record.objective))
            return
        }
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
        draft.writes.append((entryID, field.path, .number(bits: input.doubleValue.bitPattern), field.resource))
    }
}
