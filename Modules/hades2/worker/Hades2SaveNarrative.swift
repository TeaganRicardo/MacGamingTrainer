import Foundation

/// Saved records only. A playback bit or prior choice supplies neither the
/// speaker nor permission to replay a conversation.
struct Hades2SaveNarrative {
    let zh: Bool
    typealias Flag = (cn: String, en: String, groupCN: String, groupEN: String)

    // A direct playback edit changes one stored bit. A reset would also
    // remove current-run and choice history, so it has a different owner.
    struct Entry {
        let name: String
        let prefix: String
        let owner: String

        init?(_ id: String) {
            let bytes = id.utf8
            guard let index = bytes.firstIndex(of: UInt8(ascii: ":")) else { return nil }
            prefix = String(decoding: bytes[..<index], as: UTF8.self)
            switch prefix {
            case "flag": owner = "Flags"
            case "dialogue": owner = "TextLinesRecord"
            case "dialogueChoice": owner = "TextLinesChoiceRecord"
            case "speech": owner = "SpeechRecord"
            default: return nil
            }
            name = String(decoding: bytes[bytes.index(after: index)...], as: UTF8.self)
            guard !name.isEmpty else { return nil }
        }
    }

    func stagingRow(_ entry: Entry, state: LuaValue) throws -> SaveObject? {
        guard var row = try savedRow(entry, state: state) else { return nil }
        row["operations"] = row["mutationKinds"]
        row["displayValue"] = String(describing: row["value"]!)
        return row
    }

    private func savedRow(_ entry: Entry, state: LuaValue) throws -> SaveObject? {
        if entry.prefix == "speech" { return try speech(entry.name, state: state) }
        var value: LuaValue?
        var issue: LuaValue.Lookup?
        var ownerIssue = true
        do {
            switch try state.child(entry.owner) {
            case nil, .null: value = nil
            case let table?:
                ownerIssue = false
                value = try table.child(entry.name)
            }
        } catch let reason as LuaValue.Lookup { issue = reason }
        guard value?.isBinary != true else { return nil }
        return field(entry.name, entry.owner, entry.prefix, value, issue, ownerIssue: ownerIssue)
    }

    func absentPlayback(_ id: String, state: LuaValue) throws -> SaveObject? {
        guard let entry = Entry("dialogue:" + id) else { return nil }
        return try savedRow(entry, state: state)
    }

    func speech(_ cue: String, state: @autoclosure () throws -> LuaValue) throws -> SaveObject? {
        var row: SaveObject = [
            "id": "speech:" + cue, "rawId": cue, "domain": "speechHistory", "path": ["GameState", "SpeechRecord", cue],
            "value": NSNull(), "valueType": "integer", "choices": [], "group": BackendFiles.localizedText("hades2.worker.saveNarrative.speech.history", zh ? "zh-CN" : "en"),
            "name": (BackendFiles.localizedText("hades2.worker.saveNarrative.speech.history", zh ? "zh-CN" : "en")) + " · " + cue, "englishName": BackendFiles.localizedText("hades2.worker.saveNarrative.speech.history", "en") + " · " + cue,
            "editable": true, "mutationKinds": ["set"], "reasonCode": "editable",
        ]
        var lookup = "GameState"
        do {
            let owner = try state()
            lookup = "SpeechRecord"
            guard let table = try owner.child(lookup), case .table = table else { return nil }
            lookup = cue
            switch try table.child(cue) {
            case nil, .null: return nil
            case .boolean(let flag):
                row["valueType"] = "boolean"
                row["value"] = flag
                row["choices"] = [false, true]
                row["constraints"] = SaveObject()
            case .number(let bits) where Double(bitPattern: bits).isFinite
                && Double(bitPattern: bits).rounded() == Double(bitPattern: bits):
                let value = Double(bitPattern: bits)
                if value < 0 || value > Double(Hades2SaveCodec.maxInteger) {
                    block(&row, "Save Editor narrative counter is outside its integer range.", ambiguous: false)
                } else {
                    row["value"] = value
                    row["constraints"] = ["min": 0, "max": Hades2SaveCodec.maxInteger, "integer": true] as SaveObject
                }
            default:
                block(&row, "Save Editor value does not match its writable Lua type: integer", ambiguous: false)
            }
        } catch LuaValue.Lookup.ambiguous {
            block(&row, "Save Editor ambiguous Lua table key: " + quoted(lookup), ambiguous: true)
        }
        return row
    }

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
            return field(name, "Flags", "flag", values[bytes], issue, ownerIssue: block != nil)
        }
    }

    func dialogue(_ state: LuaValue) -> [SaveObject] {
        typealias Key = Hades2SaveAdvanced.Key
        let browser = Hades2SaveAdvanced(zh: zh)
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
                rows.append(field(id, owner, prefix, values[name], ambiguous ? .ambiguous : nil))
            }
            for index in raw {
                let entry = entries[index]
                let key = Key(entry.key)
                other.append(browser.physical([.text("GameState"), .text(owner)], index, key, entry.value, duplicates.contains(key)))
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
        if prefix == "flag" {
            let labels = Self.flagNames[Data(name.utf8)]
            let cn = labels?.cn ?? BackendFiles.localizedText("hades2.worker.saveNarrative.boolean.record", "zh-CN") + name, en = labels?.en ?? BackendFiles.localizedText("hades2.worker.saveNarrative.boolean.record", "en") + name
            let groupCN = labels?.groupCN ?? BackendFiles.localizedText("hades2.worker.saveNarrative.story.records", "zh-CN"), groupEN = labels?.groupEN ?? BackendFiles.localizedText("hades2.worker.saveNarrative.story.records", "en")
            row["name"] = zh ? cn : en
            row["englishName"] = en
            row["group"] = zh ? groupCN : groupEN
            row["_search"] = zh ? [en, groupEN] : [cn, groupCN]
            if labels == nil { row["rawTyped"] = true }
        } else {
            let cn = (prefix == "dialogue" ? BackendFiles.localizedText("hades2.worker.saveNarrative.playback.record", "zh-CN") : BackendFiles.localizedText("hades2.worker.saveNarrative.choice.record", "zh-CN")) + " · " + name
            let en = (prefix == "dialogue" ? BackendFiles.localizedText("hades2.worker.saveNarrative.playback.record", "en") : BackendFiles.localizedText("hades2.worker.saveNarrative.choice.record", "en")) + " · " + name
            row["name"] = zh ? cn : en
            row["englishName"] = en
            row["group"] = BackendFiles.localizedText("hades2.worker.saveDialogueReset.dialogue.history", zh ? "zh-CN" : "en")
            row["entityId"] = "scene:" + name
            row["entityName"] = name
            row["_search"] = zh ? [en, BackendFiles.localizedText("hades2.worker.saveDialogueReset.dialogue.history", "en")] : [cn, BackendFiles.localizedText("hades2.worker.saveDialogueReset.dialogue.history", "zh-CN")]
        }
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
        if let diagnostic {
            block(&row, diagnostic, ambiguous: ambiguous)
        } else {
            row["editable"] = true
            row["mutationKinds"] = ["set"]
            row["constraints"] = SaveObject()
        }
        return row
    }

    private func block(_ row: inout SaveObject, _ diagnostic: String, ambiguous: Bool) {
        let code = ambiguous ? "ambiguousOwner" : "unsupportedOwner"
        row["editable"] = false
        row["mutationKinds"] = [String]()
        row["blockReasonCode"] = code
        row["reasonCode"] = code
        row["blockReasonDiagnostic"] = diagnostic
        row["ownerState"] = ambiguous ? "ambiguous" : "unsupported"
        row["reason"] = ambiguous
            ? (BackendFiles.localizedText("hades2.worker.saveNarrative.the.target.path.has.duplicate.physical.records", zh ? "zh-CN" : "en"))
            : (BackendFiles.localizedText("hades2.worker.saveNarrative.the.saved.type.differs.from.this.field.type.edit.its.actual.type", zh ? "zh-CN" : "en"))
    }
}

private extension LuaValue {
    var isBinary: Bool {
        if case .string = self { return text == nil }
        return false
    }
}
