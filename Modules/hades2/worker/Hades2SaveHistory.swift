import Foundation

/// Project recorded GameState counters by their physical owner. Nothing here
/// infers completed events from an aggregate or consults the current run.
/// The same projection resolves draft identities without depending on a display page.
struct Hades2SaveHistory {
    typealias Label = (zh: String, en: String)
    private let en: [String: String]
    private let cn: [String: String]
    private let zh: Bool
    private let requested: [String]?

    init(text: Hades2InstalledText?, zh: Bool, requested: [String]? = nil) {
        self.requested = requested
        self.zh = zh
        en = text?.index(language: "en").displayNames ?? [:]
        cn = text?.index(language: "zh-CN").displayNames ?? [:]
    }

    private func names(_ key: String) -> Label? {
        // Uncatalogued IDs stay out of browse pages. An exact stored ID still
        // resolves on Stage/Review even if that locale has no translated name.
        guard requested != nil || (zh ? cn : en)[key] != nil else { return nil }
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
        if entity.hasPrefix("history:run:"), key == "RunResult", case .number(let bits) = value {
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
            // History descriptors use the tagged wire value for stored -0;
            // setting ordinary zero there is a real physical change.
            if number.isFinite { row["value"] = Hades2SaveAdvanced.scalar(.number(bits: bits)).wire }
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
            let type = row["valueType"] as! String
            row["editable"] = true
            row["mutationKinds"] = [type == "enum" ? "setEnum" : "set"]
            if type == "integer" || type == "number" {
                row["constraints"] = ["min": 0, "integer": type == "integer"] as SaveObject
            }
            row["reasonCode"] = value == nil ? "editableAbsent" : "editable"
            row["reason"] = value == nil
                ? (zh ? "尚未记录；原生缺省值为 0，设置数值会创建此统计。"
                      : "Not recorded; its native default is zero. Setting a value creates this statistic.")
                : (zh ? "只修改此已存储统计，不重放挑战或生成其他历史事件。"
                      : "Edit this stored statistic only; no run or historical event is replayed.")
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

    private static let objectivePrefix = "objective:"
    private static let objectiveLabels = Dictionary(uniqueKeysWithValues: objectiveKeys.map { (Data($0.0.utf8), $0.1) })

    /// The records scope includes objective counters as well as history. Its IDs and
    /// localization keys are generated from the same game catalog as the Python editor.
    func objectives(_ state: LuaValue, includeStored: Bool = false, discovery: Bool = false) throws -> [SaveObject] {
        var issue: String?
        var missing = "absent"
        var counters = [Data: LuaValue]()
        var duplicates = Set<Data>()
        do {
            if let owner = try state.child("ObjectivesCompleted") {
                switch owner {
                case .table(_, let entries):
                    for (key, value) in entries {
                        guard case .string(let id) = key else { continue }
                        if counters.updateValue(value, forKey: id) != nil { duplicates.insert(id) }
                    }
                case .null: missing = "unknown"
                default: issue = "unsupported"
                }
            }
        } catch Hades2SaveDocument.Lookup.ambiguous { issue = "ambiguous" }
        let keys = requested?.compactMap { entry -> String? in
            // A leading combining mark can share a grapheme with the separator.
            let prefix = Self.objectivePrefix.utf8
            guard entry.utf8.starts(with: prefix) else { return nil }
            let key = Data(entry.utf8.dropFirst(prefix.count))
            guard Self.objectiveLabels[key] != nil || counters[key] != nil else { return nil }
            return String(decoding: key, as: UTF8.self)
        } ?? (includeStored
            ? Set(counters.keys).union(Self.objectiveLabels.keys).sorted { $0.lexicographicallyPrecedes($1) }
                .compactMap { String(data: $0, encoding: .utf8) }
            : Self.objectiveKeys.map(\.0))
        return keys.map { id in
            let bytes = Data(id.utf8)
            let textID = Self.objectiveLabels[bytes]
            func title(_ names: [String: String], _ chinese: Bool) -> String {
                let name = names[textID ?? "Objective_" + id] ?? names[id] ?? id
                if id == "TimeChallengeValue", name.isEmpty || name == id {
                    return chinese ? "限时挑战倒计时" : "Timed challenge countdown"
                }
                return name
            }
            let english = "Objective completions · " + title(en, false)
            let chinese = "目标完成次数 · " + title(cn, true)
            var row: SaveObject = ["id": Self.objectivePrefix + id, "domain": "progression", "rawId": id,
                "path": ["GameState", "ObjectivesCompleted", id],
                "name": zh ? chinese : english, "englishName": english, "chineseName": chinese,
                "value": 0, "valueType": "integer", "editable": false, "mutationKinds": [String](),
                "choices": [String](), "group": zh ? "目标统计" : "Objective counters",
                "_search": ["目标统计", "Objective counters"],
                "constraints": ["min": 0, "integer": true, "max": 9_007_199_254_740_991] as SaveObject]
            var invalid = issue
            if textID == nil { Self.markRawCounter(&row, zh: zh) }
            if let value = counters[bytes] {
                if duplicates.contains(bytes) { invalid = "ambiguous" }
                else if textID == nil {
                    // An uncatalogued stored scalar retains its own type and zero semantics.
                    switch value {
                    case .number(let bits):
                        row["valueType"] = "number"
                        let number = Double(bitPattern: bits)
                        if number.isFinite { row["value"] = number } else { invalid = "unsupported" }
                    case .boolean(let flag):
                        row["value"] = flag
                        row["valueType"] = "boolean"
                        row["choices"] = [false, true]
                    case .string where value.text != nil:
                        row["value"] = value.text
                        row["valueType"] = "string"
                    default: invalid = "unsupported"
                    }
                } else if case .number(let bits) = value,
                        let count = Int(exactly: Double(bitPattern: bits)), (0...9_007_199_254_740_991).contains(count) {
                    row["value"] = count
                } else { invalid = "unsupported" }
                if invalid != nil { row["value"] = NSNull() }
            }
            if row["valueType"] as? String != "integer" { row["constraints"] = nil }
            if discovery { row["state"] = invalid ?? (counters[bytes] == nil ? missing : "observed") }
            if let invalid {
                row["ownerState"] = invalid
                row["blockReasonCode"] = invalid + "Owner"
            } else {
                row["editable"] = true
                row["mutationKinds"] = ["set"]
                if textID == nil { row["warning"] = row["reason"] }
            }
            return row
        }
    }

    static func markRawCounter(_ row: inout SaveObject, zh: Bool) {
        row["rawTyped"] = true
        row["reason"] = zh
            ? "此已保存字段用途未编目；按实际类型修改，不重放互动事件。"
            : "This saved field is not catalogued; edit its actual type without replaying interaction events."
    }

    static func owns(_ id: String) -> Bool {
        id.hasPrefix("history:") || id.utf8.starts(with: objectivePrefix.utf8) || Hades2SaveRelationships.owns(id)
    }

    /// Only the module resolves the mixed string/number path, on the pinned source.
    /// Core stores this as a set; the Host still sees setEnum and its original choices.
    struct Edit {
        let path: [Any]
        let createParent: Bool
        let value: LuaValue?

        init(row: SaveObject, operation: String?, input: Any?) throws {
            let invalid = SaveFailure("invalid_request", "hades2.saveEditor.error.invalidMutation",
                                      "Expected a writable Hades II record and a matching typed value.")
            let domain = row["domain"] as! String
            let narrative = domain == "flags" || domain == "dialogue" || domain == "speechHistory"
            if narrative, let reason = row["blockReasonDiagnostic"] as? String {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation", reason)
            }
            guard let operation, row["mutationKinds"] as? [String] == [operation] else { throw invalid }
            path = row["path"] as! [Any]
            let counter = ["progression", "relationships"].contains(domain) && row["rawTyped"] == nil
            createParent = counter || narrative
            if counter {
                guard let count = BackendFiles.integer(input), (0...Hades2SaveCodec.maxInteger).contains(count) else {
                    throw invalid
                }
                // A zero native interaction or objective removes that key; a zero FishingFails explicitly stores it.
                value = count == 0 ? nil : .number(bits: Double(count).bitPattern)
                return
            }
            let kind = row["valueType"] as! String
            let wrongType = SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation",
                                        narrative ? "Save Editor value does not match its writable Lua type: " + kind
                                                  : "Value does not match the stored Lua type.")
            switch kind {
            case "boolean":
                guard let flag = saveBool(input) else { throw wrongType }
                value = .boolean(flag)
            case "string":
                guard let text = input as? String else { throw wrongType }
                value = .string(Data(text.utf8))
            case "enum":
                let choices = row["choices"] as! [String]
                let choice: String
                if let text = input as? String { choice = text }
                else if let code = input as? NSNumber, saveBool(input) == nil, let n = Int(exactly: code) {
                    choice = String(n)
                } else { throw wrongType }
                guard choices.contains(choice), let code = Int(choice), let exact = Double(exactly: code) else {
                    throw input is String ? wrongType : invalid
                }
                value = .number(bits: exact.bitPattern)
            case "number", "integer":
                guard let number = input as? NSNumber, saveBool(input) == nil, let x = Double(exactly: number),
                      x.isFinite, row["valueType"] as? String == "number" || x.rounded() == x else { throw wrongType }
                guard x >= 0 || row["rawTyped"] != nil else { throw invalid }
                if domain == "speechHistory", x > Double(Hades2SaveCodec.maxInteger) { throw invalid }
                value = .number(bits: x.bitPattern)
            default: throw invalid
            }
        }
    }

    func rows(_ state: LuaValue) throws -> [SaveObject] {
        var result = [SaveObject]()
        func wants(_ prefix: String) -> Bool { requested?.contains { $0.utf8.starts(with: prefix.utf8) } ?? true }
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
        let runPrefix = "history:run:"
        if wants(runPrefix) {
            let selection = requested.map { ids in
                var runs = Set<Int>(), traitOwners = Set<Int>()
                for id in ids where id.hasPrefix(runPrefix) {
                    let rest = id.dropFirst(runPrefix.count)
                    guard let index = rest.split(separator: ":", maxSplits: 1).first.flatMap({ Int($0) }) else { continue }
                    runs.insert(index)
                    if rest.utf8.starts(with: "\(index):trait:".utf8) {
                        traitOwners.insert(index)
                    }
                }
                return (runs: runs, traitOwners: traitOwners)
            }
            try owner("RunHistory") { try runRows($0, selection: selection) }
        }
        try owner("LifetimeTraitStats") { stats in
            guard wants("history:trait:") else { return [] }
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
        for (family, title, fields) in Self.gathering where wants("history:gathering:" + family + ":") {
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
            guard wants("history:collection:" + key + ":") else { continue }
            try owner(key) { records in
                named(records).compactMap { id, value, repeated -> SaveObject? in
                    guard !value.isNil, let label = names(id) else { return nil }
                    return field("history:collection:" + key, title, id, label, at: ["GameState", key, id],
                                 value: value, duplicate: repeated, localizedKey: id)
                }
            }
        }
        if wants(Self.objectivePrefix) { result += try objectives(state) }
        guard let requested else { return result }
        let ids = Set(requested.map { Data($0.utf8) })
        return result.filter { ids.contains(Data(($0["id"] as! String).utf8)) }
    }

    private func runRows(_ history: LuaValue, selection: (runs: Set<Int>, traitOwners: Set<Int>)?) throws -> [SaveObject] {
        var result = [SaveObject]()
        var runs = [(Int, LuaValue)](), seen = Set<Int>(), duplicates = Set<Int>()
        for (key, run) in history.entries {
            guard case .number(let bits) = key, let index = Int(exactly: Double(bitPattern: bits)), index > 0,
                  case .table = run else { throw Hades2SaveDocument.Lookup.unsupported }
            if let selection, !selection.runs.contains(index) { continue }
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
            if let selection, !selection.traitOwners.contains(index) { continue }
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

extension LuaValue {
    var isNil: Bool {
        if case .null = self { return true }
        return false
    }
}
