import Foundation

/// The supported-build declaration owns card costs and rules. The optional
/// installation contributes display names only; save records own the loadout.
enum Hades2SaveArcana {
    static let index = Dictionary(uniqueKeysWithValues: cards.enumerated().map { ($1.name, $0) })
    static let invalid = SaveFailure("invalid_request", "hades2.saveEditor.error.invalidMutation",
                                     "Invalid Arcana card, owner or value.")
    struct Conflict: Error {
        let edits: [Edit]

        func failure(_ labels: Labels) -> WorkerFailure {
            var names = [String]()
            for edit in edits.sorted(by: { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }) {
                let title = labels.title(edit.name, chinese: labels.zh)
                let field = fields.first { $0.0 == edit.field }!
                // The existing error argument is "entity name · full field name".
                let label = title + " · " + (labels.zh ? field.1 : field.0)
                let name = title + " · " + label
                if !names.contains(name) { names.append(name) }
            }
            var text = names.prefix(4).joined(separator: labels.zh ? "、" : ", ")
            if names.count > 4 { text += BackendFiles.localizedText("hades2.worker.saveArcana.suffix", labels.zh ? "zh-CN" : "en") }
            if text.unicodeScalars.count > 240 { text = String(text.unicodeScalars.prefix(237)) + "…" }
            return WorkerFailure("invalid_request", "hades2.saveEditor.error.arcanaChangesConflict",
                                 diagnostic: "Save Editor Arcana changes conflict.", arguments: [text])
        }
    }

    static let fields = [(BackendFiles.localizedText("hades2.worker.saveArcana.unlocked", "en"), BackendFiles.localizedText("hades2.worker.saveArcana.unlocked", "zh-CN")), (BackendFiles.localizedText("hades2.worker.saveArcana.level", "en"), BackendFiles.localizedText("hades2.worker.saveArcana.level", "zh-CN")), (BackendFiles.localizedText("hades2.worker.saveArcana.equipped", "en"), BackendFiles.localizedText("hades2.worker.saveArcana.equipped", "zh-CN"))]
    static let empty = LuaValue.table(array: 0, entries: [])

    static func table(_ owner: LuaValue, _ key: String) throws -> LuaValue {
        switch try owner.child(key) {
        case .none, .null: return empty
        case .table(let size, let entries): return .table(array: size, entries: entries)
        default: throw LuaValue.Lookup.unsupported
        }
    }

    static func truth(_ stored: LuaValue?) -> Bool {
        switch stored {
        case .none, .null, .boolean(false): return false
        default: return true
        }
    }

    static func integer(_ stored: LuaValue?, minimum: Double) -> Double {
        if case .number(let bits) = stored {
            let n = Double(bitPattern: bits)
            if n.isFinite, n >= minimum, n.rounded() == n { return n }
        }
        return minimum
    }

    static func value(_ raw: LuaValue?, _ field: String) -> Any {
        guard field == "Level" else { return truth(raw) }
        let level = integer(raw, minimum: 1)
        if let exact = Int(exactly: level) { return exact }
        return level
    }

    struct Labels {
        let en: [String: String]
        let cn: [String: String]
        let zh: Bool
        init(_ text: Hades2InstalledText?, _ language: String) {
            en = text?.index(language: "en").displayNames ?? [:]
            cn = text?.index(language: "zh-CN").displayNames ?? [:]
            zh = language == "zh-CN"
        }
        func title(_ name: String, chinese: Bool) -> String {
            chinese ? cn[name] ?? BackendFiles.localizedText("hades2.worker.saveArcana.arcana", "zh-CN") + name : en[name] ?? BackendFiles.localizedText("hades2.worker.saveArcana.arcana", "en") + name
        }
    }

    static func rows(_ state: LuaValue, labels: Labels, search: Bool, requested: [String]? = nil) -> [SaveObject] {
        var owner = empty, issue: LuaValue.Lookup?
        do { owner = try table(state, "MetaUpgradeState") }
        catch LuaValue.Lookup.ambiguous { issue = .ambiguous }
        catch { issue = .unsupported }
        for cache in caches {
            do { _ = try state.child(cache.key) } catch { issue = .ambiguous }
        }
        let requestedIDs = requested.map { Set($0.map { Data($0.utf8) }) }
        var names = Set(owner.entries.compactMap { $0.key.text.map { Data($0.utf8) } })
        if search { names.formUnion(cards.map { Data($0.name.utf8) }) }
        let zh = labels.zh
        var result = [SaveObject]()
        for key in names.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            let name = String(decoding: key, as: UTF8.self)
            let known = index[name] != nil
            var problem = known ? issue : nil, card = empty
            do { card = try table(owner, name) }
            catch LuaValue.Lookup.ambiguous { problem = .ambiguous }
            catch { problem = .unsupported }
            let en = labels.title(name, chinese: false), cn = labels.title(name, chinese: true)
            for (field, chinese) in fields {
                let id = "card:\(name):\(field)"
                if let requestedIDs, !requestedIDs.contains(Data(id.utf8)) { continue }
                var reason = problem
                var raw: LuaValue?, duplicate = false
                do { raw = try card.child(field) } catch { reason = .ambiguous; duplicate = true }
                var kind = field == "Level" ? "integer" : "boolean"
                var displayed: Any = NSNull()
                if !known {
                    // Only existing scalar fields have physical edit authority.
                    switch raw {
                    case .number(let bits):
                        let number = Double(bitPattern: bits)
                        guard number.isFinite else { continue }
                        kind = number.rounded() == number && abs(number) <= Double(Hades2SaveCodec.maxInteger)
                            ? "integer" : "number"
                        displayed = number
                    case .boolean(let flag): kind = "boolean"; displayed = flag
                    case .string:
                        guard let string = raw?.text else { continue }
                        kind = "string"; displayed = string
                    default: continue
                    }
                } else if !duplicate {
                    displayed = value(raw, field)
                    if field == "Level", case .table = raw { displayed = NSNull() }
                }
                let editable = reason == nil
                var row: SaveObject = [
                    "id": id, "domain": "progression", "rawId": name, "entityId": "arcana:" + name,
                    "path": ["GameState", "MetaUpgradeState", name, field],
                    "name": zh ? cn + " · " + chinese : en + " · " + field,
                    "englishName": en + " · " + field, "entityName": zh ? cn : en,
                    "value": displayed, "valueType": kind, "group": BackendFiles.localizedText("hades2.worker.saveArcana.arcana.2", zh ? "zh-CN" : "en"),
                    "editable": editable, "mutationKinds": editable ? ["set"] : [],
                    "choices": kind == "boolean" ? [false, true] : [],
                    "_search": [zh ? en + " · " + field : cn + " · " + chinese, BackendFiles.localizedText("hades2.worker.saveArcana.arcana.2", zh ? "en" : "zh-CN")],
                ]
                if let reason {
                    row["ownerState"] = reason == .ambiguous ? "ambiguous" : "unsupported"
                    row["blockReasonCode"] = reason == .ambiguous ? "ambiguousOwner" : "unsupportedOwner"
                }
                if !known {
                    row["rawTyped"] = true
                    row["warning"] = BackendFiles.localizedText("hades2.worker.saveArcana.this.edits.raw.data.by.its.actual.lua.type.and.path.its.purpose", zh ? "zh-CN" : "en")
                }
                if kind == "integer" {
                    row["constraints"] = ["min": known ? 1 : -Hades2SaveCodec.maxInteger,
                                          "max": known ? 3 : Hades2SaveCodec.maxInteger, "integer": true] as SaveObject
                }
                if requestedIDs != nil {
                    row["operations"] = row["mutationKinds"]
                    row["displayValue"] = String(describing: displayed)
                }
                result.append(row)
            }
        }
        return result
    }

    struct Edit {
        let id: String
        let name: String
        let field: String
        let value: LuaValue
        let unchanged: Bool

        init(_ row: SaveObject, _ input: Any?) throws {
            id = row["id"] as! String
            name = row["rawId"] as! String
            field = (row["path"] as! [String])[3]
            guard row["editable"] as? Bool == true else { throw invalid }
            if row["rawTyped"] != nil {
                guard let scalar = try Hades2SaveHistory.Edit(row: row, operation: "set", input: input).value else {
                    throw invalid
                }
                value = scalar
            } else if field == "Level" {
                guard let n = BackendFiles.integer(input), (1...3).contains(n) else { throw invalid }
                value = .number(bits: Double(n).bitPattern)
            } else {
                guard let flag = saveBool(input) else { throw invalid }
                value = .boolean(flag)
            }
            if let before = row["value"] as? String, let text = value.text {
                unchanged = before.utf8.elementsEqual(text.utf8)
            } else {
                unchanged = (row["value"] as? NSNumber)?.isEqual(input) == true
            }
        }

        func apply(to records: inout LuaValue) throws {
            var card = try table(records, name)
            if index[name] == nil {
                try card.assign(field, value)
            } else {
                if field == "Unlocked" && !truth(value) {
                    try card.assign("Unlocked", nil)
                    try card.assign("Equipped", nil)
                    try card.assign("Level", .number(bits: 1.0.bitPattern))
                } else {
                    try card.assign(field, truth(value) ? value : nil)
                    if field == "Level" ? integer(value, minimum: 1) > 1 : truth(value) {
                        try card.assign("Unlocked", .boolean(true))
                    }
                }
                if try card.child("Level")?.isNil != false { try card.assign("Level", .number(bits: 1.0.bitPattern)) }
            }
            try records.assign(name, card)
        }
    }

    /// Direct fields precede the other semantic families, derived caches follow
    /// them. Stage, Review and Apply use the same pure plan over the pinned save.
    struct Plan {
        var records: LuaValue
        var caches = [(String, LuaValue)]()

        init(_ state: LuaValue, edits: [Edit], raw: Hades2SaveAdvanced.RawPaths = .init()) throws {
            records = try table(state, "MetaUpgradeState")
            for edit in edits.sorted(by: { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }) {
                try edit.apply(to: &records)
            }
            let known = edits.filter { index[$0.name] != nil }
            if known.isEmpty { return }
            let before = try table(state, "MetaUpgradeState")
            let changed = try known.contains { edit in
                if edit.field != "Level" { return true }
                return try integer(edit.value, minimum: 1) > 1 && !truth(table(before, edit.name).child("Unlocked"))
            }
            if changed {
                try raw.check(["GameState", "MetaUpgradeCardLayout"])
                let arrangement = try layout(state)
                guard let equipped = try Loadout(records, layout: arrangement, edits: known).choose() else {
                    throw Conflict(edits: edits)
                }
                // Stable declaration order for newly synthesized cards, never
                // reorder an existing record or rely on Set iteration order.
                for card in cards where card.rule == nil && equipped.contains(card.name) {
                    var record = try table(records, card.name)
                    try record.assign("Unlocked", .boolean(true))
                    if try record.child("Level")?.isNil != false { try record.assign("Level", .number(bits: 1.0.bitPattern)) }
                    try records.assign(card.name, record)
                }
                for (key, record) in records.entries {
                    guard let name = key.text, index[name] != nil, case .table = record else { continue }
                    var update = record
                    try update.assign("Equipped", equipped.contains(name) ? .boolean(true) : nil)
                    if var bonuses = try record.child("AdjacencyBonuses"), case .table = bonuses {
                        try raw.check(["GameState", "MetaUpgradeState", name, "AdjacencyBonuses", "CustomMultiplier"])
                        try bonuses.assign("CustomMultiplier", nil)
                        try update.assign("AdjacencyBonuses", bonuses)
                    }
                    try records.assign(name, update)
                }
            }
            for edit in known {
                let current = try table(records, edit.name).child(edit.field)
                if edit.field == "Level" {
                    guard integer(current, minimum: 1) == integer(edit.value, minimum: 1) else { throw Conflict(edits: edits) }
                } else if truth(current) != truth(edit.value) { throw Conflict(edits: edits) }
            }
            var cost = 0, unlocked = 0, maximum = 0
            for card in cards {
                // Every known card contributes to the recomputed caches.
                for key in ["Unlocked", "Equipped", "Level"] {
                    try raw.check(["GameState", "MetaUpgradeState", card.name, key])
                }
                guard let value = try records.child(card.name), case .table = value else { continue }
                if try truth(value.child("Unlocked")) { unlocked += 1 }
                if try truth(value.child("Equipped")) { cost += card.cost }
                if try integer(value.child("Level"), minimum: 1) >= 3 { maximum += 1 }
            }
            try raw.check(["GameState", "MetaUpgradeLimitLevel"])
            let stored = try state.child("MetaUpgradeLimitLevel")
            var level = integer(stored, minimum: 0)
            func capacity() -> Double { 10 + min(level, 5) * 2 + max(0, min(level, 15) - 5) }
            while changed && capacity() < Double(cost) && level < 15 { level += 1 }
            if changed && capacity() < Double(cost) { throw Conflict(edits: edits) }
            if level != 0 || stored != nil { caches.append(("MetaUpgradeLimitLevel", .number(bits: level.bitPattern))) }
            caches += [("MaxMetaUpgradeCostCache", .number(bits: capacity().bitPattern)),
                       ("MetaUpgradeCostCache", .number(bits: Double(cost).bitPattern)),
                       ("MetaUpgradeUnlockedCountCache", .number(bits: Double(unlocked).bitPattern)),
                       ("MetaUpgradeMaxLevelCountCache", .number(bits: Double(maximum).bitPattern))]
        }

        private mutating func layout(_ state: LuaValue) throws -> LuaValue {
            switch try state.child("MetaUpgradeCardLayout") {
            case .table(let size, let entries): return .table(array: size, entries: entries)
            case .none, .null: break
            default: throw invalid
            }
            func line(_ elements: [LuaValue]) -> LuaValue {
                .table(array: elements.count, entries: elements.enumerated().map {
                    (.number(bits: Double($0.offset + 1).bitPattern), $0.element)
                })
            }
            let board = line(stride(from: 0, to: 25, by: 5).map { i in
                line(cards[i..<(i + 5)].map { .string(Data($0.name.utf8)) })
            })
            caches.append(("MetaUpgradeCardLayout", board))
            return board
        }
    }
}
