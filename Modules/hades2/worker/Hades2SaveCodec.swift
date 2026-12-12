import Foundation

/// Hades II's first semantic slice: all three GameState player statistics.
/// These scalar writes never restructure a parent or alter a native header.
struct Hades2SaveCodec: SaveEditorCodec {
    struct Stat {
        let name: String
        let english: String
        let chinese: String
        let integer: Bool
        var id: String { "playerStat:" + name }
        var path: [String] { ["GameState", name] }
    }

    static let stats = [
        Stat(name: "GameplayTime", english: "Gameplay Time (seconds)", chinese: "有效游戏时间（秒）", integer: false),
        Stat(name: "TotalTime", english: "Total Run Time (seconds)", chinese: "累计运行时间（秒）", integer: false),
        Stat(name: "TotalRequiredEnemyKills", english: "Required Enemy Kills", chinese: "关卡必要敌人击杀数", integer: true),
    ]
    private static let maxInteger = 9_007_199_254_740_991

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
    func decode(_ bytes: Data) throws -> Hades2SaveDocument { try Hades2SaveDocument(bytes) }
    func encode(_ document: Hades2SaveDocument) throws -> Data { try document.encoded() }

    func domains(_ document: Hades2SaveDocument, language: String) -> [SaveObject] {
        [["id": "playerStats"]]
    }

    func rows(_ document: Hades2SaveDocument, language: String) throws -> [SaveObject] {
        try Self.stats.map { field in
            var constraints: SaveObject = ["min": 0, "integer": field.integer]
            if field.integer { constraints["max"] = Self.maxInteger }
            var row: SaveObject = [
                "id": field.id, "ownerId": "entry:" + field.id, "domain": "playerStats", "rawId": field.name,
                "path": field.path, "name": language == "zh-CN" ? field.chinese : field.english,
                "englishName": field.english, "valueType": field.integer ? "integer" : "number",
                "constraints": constraints, "editable": false, "operations": [String](), "value": NSNull(),
            ]
            do {
                let number = try document.number(path: field.path) ?? 0
                guard number.isFinite, number >= 0, !field.integer || number.rounded() == number else {
                    throw Hades2SaveDocument.Lookup.unsupported
                }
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

    func edit(_ draft: inout Hades2SaveDocument, entryID: String, operation: String, value: Any?) throws {
        guard operation == "set", let field = Self.stats.first(where: { $0.id == entryID }),
              let input = value as? NSNumber, saveBool(value) == nil,
              input.doubleValue.isFinite, input.doubleValue >= 0,
              !field.integer || BackendFiles.integer(value).map({ $0 <= Self.maxInteger }) == true else {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.invalidMutation",
                              "Expected a finite nonnegative statistic or an exact Lua integer count.")
        }
        try draft.setNumber(input.doubleValue, path: field.path)
    }
}
