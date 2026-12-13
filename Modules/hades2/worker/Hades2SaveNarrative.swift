import Foundation

/// Saved records only. A playback bit or prior choice supplies neither the
/// speaker nor permission to replay a conversation.
struct Hades2SaveNarrative {
    let zh: Bool
    typealias Flag = (cn: String, en: String, groupCN: String, groupEN: String)

    func flags(_ state: LuaValue) throws -> [SaveObject] {
        var values = [Data: LuaValue](), duplicates = Set<Data>()
        var block: LuaValue.Lookup?
        do {
            switch try state.child("Flags") {
            case .table(_, let entries):
                for (key, value) in entries {
                    guard case .string(let bytes) = key, key.text != nil else { continue }
                    if values.updateValue(value, forKey: bytes) != nil { duplicates.insert(bytes) }
                }
            case nil, .null: break
            default: block = .unsupported
            }
        } catch LuaValue.Lookup.ambiguous { block = .ambiguous }
        let names = Set(Self.flagNames.keys).union(values.keys)
        return names.sorted { $0.lexicographicallyPrecedes($1) }.map { bytes in
            let name = String(decoding: bytes, as: UTF8.self)
            let issue = duplicates.contains(bytes) ? LuaValue.Lookup.ambiguous : block
            let labels = Self.flagNames[bytes]
            let cn = labels?.cn ?? "布尔记录 · " + name, en = labels?.en ?? "Boolean record · " + name
            let groupCN = labels?.groupCN ?? "剧情记录", groupEN = labels?.groupEN ?? "Story records"
            var row = field(name, "Flags", "flag", values[bytes], issue, ownerIssue: block != nil)
            row["name"] = zh ? cn : en
            row["englishName"] = en
            row["group"] = zh ? groupCN : groupEN
            row["_search"] = zh ? [en, groupEN] : [cn, groupCN]
            if labels == nil { row["rawTyped"] = true }
            return row
        }
    }

    func dialogue(_ state: LuaValue) -> [SaveObject] {
        var rows = [SaveObject](), other = [SaveObject]()
        for (owner, prefix) in [("TextLinesRecord", "dialogue"), ("TextLinesChoiceRecord", "dialogueChoice")] {
            // A duplicated container cannot supply a unique set of named scenes.
            guard let table = try? state.child(owner), case .table = table else { continue }
            let entries = table.entries
            var seen = Set<Key>(), duplicates = Set<Key>(), values = [Data: LuaValue]()
            var raw = [Int]()
            for (index, entry) in entries.enumerated() {
                let key = Key(entry.key)
                if !seen.insert(key).inserted { duplicates.insert(key) }
                if case .string(let bytes) = entry.key, !bytes.isEmpty, entry.key.text != nil,
                   !entry.value.isBinary {
                    values[bytes] = entry.value
                } else {
                    raw.append(index)
                }
            }
            for name in values.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                let id = String(decoding: name, as: UTF8.self)
                let ambiguous = duplicates.contains(.string(name))
                var row = field(id, owner, prefix, values[name], ambiguous ? .ambiguous : nil)
                let cn = (prefix == "dialogue" ? "已播放记录" : "选择记录") + " · " + id
                let en = (prefix == "dialogue" ? "Playback record" : "Choice record") + " · " + id
                row["name"] = zh ? cn : en
                row["englishName"] = en
                row["group"] = zh ? "对话历史" : "Dialogue history"
                row["entityId"] = "scene:" + id
                row["entityName"] = id
                row["_search"] = zh ? [en, "Dialogue history"] : [cn, "对话历史"]
                rows.append(row)
            }
            for index in raw {
                let entry = entries[index]
                other.append(physical(owner, index, entry, duplicates.contains(Key(entry.key))))
            }
        }
        return rows + other
    }

    // Match the diagnostic spelling of the saved key, not the UI label.
    private func quoted(_ key: String) -> String {
        let quote = key.contains("'") && !key.contains("\"") ? "\"" : "'"
        var text = quote
        for scalar in key.unicodeScalars {
            switch scalar {
            case "\n": text += "\\n"
            case "\r": text += "\\r"
            case "\t": text += "\\t"
            case "\\", quote.unicodeScalars.first!: text += "\\" + String(scalar)
            case " ": text += " "
            default:
                switch scalar.properties.generalCategory {
                case .control, .format, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                    let code = scalar.value
                    text += String(format: code < 256 ? "\\x%02x" : code <= 65535 ? "\\u%04x" : "\\U%08x", code)
                default: text.unicodeScalars.append(scalar)
                }
            }
        }
        return text + quote
    }

    private func field(_ name: String, _ owner: String, _ prefix: String, _ value: LuaValue?,
                       _ issue: LuaValue.Lookup?, ownerIssue: Bool = false) -> SaveObject {
        let choice = prefix == "dialogueChoice"
        let kind = choice ? "string" : "boolean"
        let ambiguous = issue == .ambiguous
        var row: SaveObject = [
            "id": prefix + ":" + name, "rawId": name, "domain": prefix == "flag" ? "flags" : "dialogue",
            "path": ["GameState", owner, name], "value": NSNull(), "valueType": kind,
            "choices": choice ? [] : [false, true], "reasonCode": "editable",
        ]
        if name.isEmpty && issue == nil {
            row["reasonCode"] = "readOnly"
            row["blockReasonCode"] = "readOnly"
            row["editable"] = false
            row["mutationKinds"] = [String]()
            return row
        }
        var diagnostic: String?
        if ambiguous {
            diagnostic = "Save Editor ambiguous Lua table key: " + quoted(ownerIssue ? owner : name)
        } else if issue == .unsupported {
            diagnostic = "Save Editor narrative path crosses a non-table owner."
        } else {
            switch value {
            case nil, .null: break
            case .boolean(let flag) where !choice: row["value"] = flag
            case .string where choice: row["value"] = value?.text
            default: diagnostic = "Save Editor value does not match its writable Lua type: " + kind
            }
        }
        row["editable"] = diagnostic == nil
        row["mutationKinds"] = diagnostic == nil ? ["set"] : []
        if let diagnostic {
            let code = ambiguous ? "ambiguousOwner" : "unsupportedOwner"
            row["blockReasonCode"] = code
            row["reasonCode"] = code
            row["blockReasonDiagnostic"] = diagnostic
            row["ownerState"] = ambiguous ? "ambiguous" : "unsupported"
            row["reason"] = ambiguous
                ? (zh ? "目标路径重复，无法确定唯一记录。" : "The target path has duplicate physical records.")
                : (zh ? "此路径的实际类型与字段类型不符；可在高级编辑中按实际类型修改。"
                      : "The saved type differs from this field type; edit its actual type in Advanced.")
        } else {
            row["constraints"] = SaveObject()
        }
        return row
    }

    // Search and pagination use the original semantic descriptors. Only the
    // returned rows are restricted to what the Swift worker can perform.
    static func present(_ row: inout SaveObject, zh: Bool) {
        guard row["editable"] as? Bool == true else { return }
        switch row["domain"] as? String {
        case "flags", "dialogue": break
        case "advanced":
            guard let path = row["path"] as? [Any], path.count == 3, path[0] as? String == "GameState",
                  ["TextLinesRecord", "TextLinesChoiceRecord"].contains(path[1] as? String ?? "") else { return }
        default: return
        }
        let reason = zh ? "原生存档编辑器暂时只支持查看这条记录。" : "Native Save Editor can currently only display this record."
        row["editable"] = false
        row["mutationKinds"] = [String]()
        row["readOnlyReason"] = reason
        if row["reasonCode"] != nil {
            row["reasonCode"] = "readOnly"
            if row["state"] != nil { row["reason"] = reason }
        }
    }
}

private extension LuaValue {
    var isBinary: Bool {
        if case .string = self { return text == nil }
        return false
    }
}
