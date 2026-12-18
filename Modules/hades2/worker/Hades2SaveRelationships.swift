import Foundation

/// Relationship identity is the saved host, not a displayed character name.
/// For instance two Hecate encounters belong to the same person but write
/// independent counters. A conversation never implies a special interaction.
struct Hades2SaveRelationships {
    let en: [String: String]
    let cn: [String: String]
    let zh: Bool

    init(_ text: Hades2InstalledText?, language: String) {
        en = text?.index(language: "en").displayNames ?? [:]
        cn = text?.index(language: "zh-CN").displayNames ?? [:]
        zh = language == "zh-CN"
    }

    static func owns(_ id: String) -> Bool {
        id.hasPrefix("interaction:") || id.hasPrefix("specialInteraction:")
    }

    static func removesStored(_ value: LuaValue) -> Bool {
        switch value {
        case .boolean(false): true
        case .number(let bits): Double(bitPattern: bits) == 0
        default: false
        }
    }

    func counters(_ state: LuaValue, requested: [String]? = nil,
                  removed: [String: LuaValue] = [:], entities: Bool = false) throws -> [SaveObject] {
        let labels = Hades2SaveRelationshipLabels(en: en, cn: cn, zh: zh)
        var rows = [SaveObject]()
        for special in [false, true] {
            let prefix = Hades2SaveRelationshipLabels.prefix(special)
            let field = Hades2SaveRelationshipLabels.field(special)
            let direct = requested?.filter { $0.hasPrefix(prefix) }
            if direct?.isEmpty == true { continue }
            let table = Result { () throws -> LuaValue in
                guard let owner = try state.child(field), !owner.isNil else { return .table(array: 0, entries: []) }
                guard case .table = owner else { throw LuaValue.Lookup.unsupported }
                return owner
            }
            let known = special ? Set(Hades2SaveRelationshipLabels.special.keys)
                : Hades2SaveRelationshipLabels.conversations
            let names: [String]
            if let direct {
                names = direct.map { String($0.dropFirst(prefix.count)) }
            } else {
                var keys = Set(known.map { Data($0.utf8) })
                if !entities, case .success(let owner) = table {
                    for (key, _) in owner.entries {
                        if case .string(let bytes) = key { keys.insert(bytes) }
                    }
                }
                names = keys.sorted { $0.lexicographicallyPrecedes($1) }.compactMap { String(data: $0, encoding: .utf8) }
            }

            for key in names {
                let raw = !known.contains(key)
                let (id, projected) = labels.counter(key, special: special, entities: entities)
                var row = projected
                if raw { Hades2SaveHistory.markRawCounter(&row, zh: zh) }
                var issue: String?
                do {
                    if let stored = try table.get().child(key) ?? removed[id] {
                        switch stored {
                        case .number(let bits) where raw:
                            let value = Double(bitPattern: bits)
                            row["valueType"] = "number"
                            guard value.isFinite else { throw LuaValue.Lookup.unsupported }
                            row["value"] = value
                        case .number(let bits):
                            guard let count = Hades2SaveGift.count(Double(bitPattern: bits)) else {
                                throw LuaValue.Lookup.unsupported
                            }
                            row["value"] = count
                        case .boolean(let flag) where raw:
                            row["valueType"] = "boolean"
                            row["value"] = flag
                            row["choices"] = [false, true]
                        case .string where raw && stored.text != nil:
                            row["valueType"] = "string"
                            row["value"] = stored.text
                        default: throw LuaValue.Lookup.unsupported
                        }
                    } else if raw { continue }
                } catch let failure as LuaValue.Lookup {
                    issue = failure == .ambiguous ? "ambiguous" : "unsupported"
                    if case .success = table { row["value"] = NSNull() }
                }
                if row["valueType"] as? String == "integer" {
                    row["constraints"] = ["min": 0, "integer": true, "max": Hades2SaveCodec.maxInteger] as SaveObject
                }
                if let issue {
                    row["ownerState"] = issue
                    row["blockReasonCode"] = issue + "Owner"
                } else if raw { row["warning"] = row["reason"] }
                row["editable"] = issue == nil
                row["mutationKinds"] = issue == nil ? ["set"] : []
                rows.append(row)
            }
        }
        return rows
    }
}
