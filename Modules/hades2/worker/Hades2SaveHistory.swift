import Foundation

/// Project recorded GameState counters by their physical owner. Nothing here
/// infers completed events from an aggregate or consults the current run.
/// These rows never enter the scalar edit catalog.
struct Hades2SaveHistory {
    typealias Label = (zh: String, en: String)
    private let en: [String: String]
    private let cn: [String: String]
    private let zh: Bool

    init(text: Hades2InstalledText?, zh: Bool) {
        self.zh = zh
        en = text?.index(language: "en").displayNames ?? [:]
        cn = text?.index(language: "zh-CN").displayNames ?? [:]
    }

    private func names(_ key: String) -> Label? {
        // Uncatalogued save IDs belong to the typed Advanced path.
        guard (zh ? cn : en)[key] != nil else { return nil }
        return (cn[key] ?? key, en[key] ?? key)
    }

    private func unavailable(_ owner: String, duplicate: Bool) -> SaveObject {
        let id = "history:unavailable:" + owner
        let english = "History source unavailable", name = zh ? "历史来源不可用" : english
        return ["id": id, "entityId": id, "entityName": name, "domain": "history", "rawId": owner,
                "name": name, "englishName": english, "path": ["GameState", owner],
                "value": NSNull(), "valueType": "string", "editable": false, "mutationKinds": [String](),
                "choices": [String](), "reasonCode": duplicate ? "ambiguousHistoryPath" : "unsupportedHistoryOwner",
                "reason": name]
    }

    private func field(_ entity: String, _ title: Label, _ key: String, _ label: Label,
                       at path: [Any], value: LuaValue?, kind: String = "integer",
                       duplicate: Bool = false, aliases: [String] = [], localizedKey: String? = nil) -> SaveObject {
        var row: SaveObject = [
            "id": entity + ":" + key, "entityId": entity, "entityName": zh ? title.zh : title.en,
            "domain": "history", "rawId": key, "path": path, "name": zh ? label.zh : label.en,
            "englishName": label.en, "value": NSNull(), "valueType": kind, "editable": false,
            "mutationKinds": [String](), "choices": [String](), "group": zh ? "历史与统计" : "History and statistics",
        ]
        // The other locale supplies aliases only when that locale also has
        // a semantic row for the native ID. Advanced-only names stay out of search.
        var terms = aliases
        if localizedKey.map({ (zh ? en : cn)[$0] != nil }) ?? true {
            terms += [zh ? title.en : title.zh, zh ? label.en : label.zh, zh ? "History and statistics" : "历史与统计"]
        }
        if key == "RunResult", case .number(let bits) = value {
            let number = Double(bitPattern: bits)
            terms.append(String(number))
            if let code = Int(exactly: number) {
                row["valueType"] = "enum"
                if let labels = Self.outcomes[code] { terms += [labels.zh, labels.en] }
                if !duplicate {
                    var choices = Self.outcomes.mapValues { zh ? $0.zh : $0.en }
                    var order = choices.keys.sorted()
                    if choices[code] == nil {
                        order.append(code)
                        choices[code] = (zh ? "未识别结果 · " : "Unidentified result · ") + String(number)
                    }
                    row["choices"] = order.map(String.init)
                    row["choiceNames"] = Dictionary(uniqueKeysWithValues: choices.map { (String($0.key), $0.value) })
                }
            }
        }
        switch duplicate ? nil : value {
        case .number(let bits):
            let number = Double(bitPattern: bits)
            if number.isFinite { row["value"] = number }
        case .boolean(let flag):
            row["value"] = flag
            row["valueType"] = "boolean"
        case .string(let data):
            if let string = String(data: data, encoding: .utf8) {
                row["value"] = string
                row["valueType"] = "string"
            }
        case nil where key == "FishingFails" && !duplicate:
            row["value"] = 0
        default: break
        }
        if row["value"] is NSNull {
            row["reasonCode"] = duplicate ? "ambiguousHistoryPath" : "unsupportedHistoryValue"
            row["reason"] = duplicate ? (zh ? "此 Lua 路径含重复键。" : "Duplicate Lua keys on this path.")
                                      : (zh ? "此来源不是支持的有限 Lua 标量。" : "Unsupported stored scalar.")
        } else {
            row["beforePresent"] = value != nil
            row["ownerState"] = value == nil ? "absent" : "observed"
        }
        row["_search"] = terms
        return row
    }

    /// A repeated physical key still produces just one visible row, with
    /// ambiguity attached to that row rather than to unrelated siblings.
    private func named(_ table: LuaValue) -> [(String, LuaValue, Bool)] {
        var positions = [Data: Int](), rows = [(String, LuaValue, Bool)]()
        for (key, value) in table.entries {
            guard case .string(let bytes) = key, let id = key.text else { continue }
            if let i = positions[bytes] { rows[i].2 = true }
            else {
                positions[bytes] = rows.count
                rows.append((id, value, false))
            }
        }
        return rows
    }

    /// The records scope includes objective counters as well as history. Its IDs and
    /// localization keys are generated from the same game catalog as the Python editor.
    private func objectives(_ state: LuaValue) throws -> [SaveObject] {
        var issue: String?
        var counters = [String: LuaValue]()
        var duplicates = Set<String>()
        do {
            if let owner = try state.child("ObjectivesCompleted") {
                switch owner {
                case .table(_, let entries):
                    for (key, value) in entries {
                        guard let id = key.text else { continue }
                        if counters.updateValue(value, forKey: id) != nil { duplicates.insert(id) }
                    }
                case .null: break
                default: issue = "unsupported"
                }
            }
        } catch Hades2SaveDocument.Lookup.ambiguous { issue = "ambiguous" }
        return Self.objectiveKeys.map { id, textID in
            func title(_ names: [String: String], _ chinese: Bool) -> String {
                let name = names[textID] ?? names[id] ?? id
                if id == "TimeChallengeValue", name.isEmpty || name == id {
                    return chinese ? "限时挑战倒计时" : "Timed challenge countdown"
                }
                return name
            }
            let english = "Objective completions · " + title(en, false)
            let chinese = "目标完成次数 · " + title(cn, true)
            var row: SaveObject = ["id": "objective:" + id, "domain": "progression", "rawId": id,
                "path": ["GameState", "ObjectivesCompleted", id],
                "name": zh ? chinese : english, "englishName": english, "chineseName": chinese,
                "value": 0, "valueType": "integer", "editable": false, "mutationKinds": [String](),
                "choices": [String](), "group": zh ? "目标统计" : "Objective counters",
                "_search": ["目标统计", "Objective counters"],
                "constraints": ["min": 0, "integer": true, "max": 9_007_199_254_740_991] as SaveObject]
            var invalid = issue
            if let value = counters[id] {
                if duplicates.contains(id) { invalid = "ambiguous" }
                else if case .number(let bits) = value,
                        let count = Int(exactly: Double(bitPattern: bits)), (0...9_007_199_254_740_991).contains(count) {
                    row["value"] = count
                } else { invalid = "unsupported" }
                if invalid != nil { row["value"] = NSNull() }
            }
            if let invalid {
                row["ownerState"] = invalid
                row["blockReasonCode"] = invalid + "Owner"
            }
            return row
        }
    }

    func rows(_ state: LuaValue) throws -> [SaveObject] {
        var result = [SaveObject]()
        func owner(_ key: String, build: (LuaValue) throws -> [SaveObject]) throws {
            do {
                guard let table = try state.child(key) else { return }
                if case .null = table { return }
                guard case .table = table else { throw Hades2SaveDocument.Lookup.unsupported }
                result += try build(table)
            } catch let error as Hades2SaveDocument.Lookup {
                result.append(unavailable(key, duplicate: error == .ambiguous))
            }
        }
        try owner("RunHistory", build: runRows)
        try owner("LifetimeTraitStats") { stats in
            var rows = [SaveObject]()
            for (key, value) in stats.entries {
                guard key.text != nil, case .table = value else { throw Hades2SaveDocument.Lookup.unsupported }
            }
            for (id, trait, duplicate) in named(stats) {
                guard let localized = names(id) else { continue }
                let title = ("累计 · " + localized.zh, "Lifetime · " + localized.en)
                for (key, label) in Self.lifetime {
                    let measure: LuaValue?
                    var ambiguous = duplicate
                    do {
                        guard let value = try trait.child(key), !value.isNil else { continue }
                        measure = value
                    } catch Hades2SaveDocument.Lookup.ambiguous {
                        ambiguous = true
                        measure = nil
                    }
                    rows.append(field("history:trait:" + id, title, key, label,
                        at: ["GameState", "LifetimeTraitStats", id, key], value: measure,
                        kind: key.hasPrefix("FastestTime") ? "number" : "integer", duplicate: ambiguous,
                        aliases: [id, zh ? localized.zh : localized.en], localizedKey: id))
                }
            }
            return rows
        }
        for (family, title, fields) in Self.gathering {
            for (key, label) in fields {
                do {
                    let value = try state.child(key)
                    if value?.isNil == false || key == "FishingFails" {
                        result.append(field("history:gathering:" + family, title, key, label,
                                            at: ["GameState", key], value: value))
                    }
                } catch Hades2SaveDocument.Lookup.ambiguous {
                    result.append(unavailable(key, duplicate: true))
                }
            }
        }
        for (key, title) in [("FishCaught", ("鱼类记录", "Fish caught")), ("ExorcisedNames", ("引魂对象记录", "Pacified shades"))] {
            try owner(key) { records in
                named(records).compactMap { id, value, repeated -> SaveObject? in
                    guard !value.isNil, let label = names(id) else { return nil }
                    return field("history:collection:" + key, title, id, label, at: ["GameState", key, id],
                                 value: value, duplicate: repeated, localizedKey: id)
                }
            }
        }
        result += try objectives(state)
        return result
    }

    private func runRows(_ history: LuaValue) throws -> [SaveObject] {
        var result = [SaveObject]()
        var runs = [(Int, LuaValue)](), seen = Set<Int>(), duplicates = Set<Int>()
        for (key, run) in history.entries {
            guard case .number(let bits) = key, let index = Int(exactly: Double(bitPattern: bits)), index > 0,
                  case .table = run else { throw Hades2SaveDocument.Lookup.unsupported }
            if seen.insert(index).inserted { runs.append((index, run)) }
            else { duplicates.insert(index) }
        }
        for (index, run) in runs {
            let owner = "history:run:\(index)"
            let title = ("第 \(index) 次挑战", "Run \(index)")
            let path: [Any] = ["GameState", "RunHistory", index]
            let duplicate = duplicates.contains(index)
            for (key, label, kind) in [
                ("RunResult", ("结果", "Result"), "number"),
                ("GameplayTime", ("挑战时间（秒）", "Run time (seconds)"), "number"),
                ("ShrinePointsCache", ("恐惧值", "Fear"), "integer"),
                ("EndingRoomName", ("终点", "Destination"), "string"),
                ("ActiveBounty", ("试炼", "Bounty"), "string"),
            ] {
                do {
                    guard let value = try run.child(key), !value.isNil else { continue }
                    var terms = [String]()
                    if kind == "string" {
                        guard let text = value.text else { continue }
                        terms = [text, (zh ? cn : en)[text]].compactMap { $0 }
                    }
                    result.append(field(owner, title, key, label, at: path + [key], value: value,
                                        kind: kind, duplicate: duplicate, aliases: terms))
                } catch Hades2SaveDocument.Lookup.ambiguous {
                    if kind != "string" {
                        result.append(field(owner, title, key, label, at: path + [key], value: nil, kind: kind, duplicate: true))
                    }
                }
            }
            do {
                guard let cache = try run.child("TraitCache") else { continue }
                for (id, count, repeated) in named(cache) {
                    guard !count.isNil, let label = names(id) else { continue }
                    result.append(field(owner, title, "trait:" + id, ("祝福 · " + label.zh, "Trait · " + label.en),
                        at: path + ["TraitCache", id], value: count, duplicate: duplicate || repeated,
                        aliases: [id, zh ? label.zh : label.en, label.en], localizedKey: id))
                }
            } catch Hades2SaveDocument.Lookup.ambiguous {
                // The cache has no unique owner; the rest of the run remains addressable.
                continue
            }
        }
        return result
    }
}

private extension LuaValue {
    var isNil: Bool {
        if case .null = self { return true }
        return false
    }
}
