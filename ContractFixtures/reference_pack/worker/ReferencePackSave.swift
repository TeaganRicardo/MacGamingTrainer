import Foundation

/// One number in a text file, one `name=value` per line. Everything else is written back as it was.
struct ReferencePackSave: SaveEditorCodec {
    struct Document {
        var lines: [String]
        let index: Int
        var gold: Int
    }

    private static let field = "gold="

    let defaultTarget = true

    func sources(_ files: [SaveFile]) -> [SaveObject] {
        files.map { file in
            var row = file.key.identity
            row["label"] = file.key.relativePath
            return row
        }
    }

    func defaultSource(_ files: [SaveFile]) -> SaveKey? { files.first?.key }

    func decode(_ bytes: Data) throws -> Document {
        let lines = String(data: bytes, encoding: .utf8)?.components(separatedBy: "\n") ?? []
        guard let index = lines.firstIndex(where: { $0.hasPrefix(Self.field) }),
              let gold = Int(lines[index].dropFirst(Self.field.count)) else { throw SaveFailure.editor("No gold in this save.") }
        return Document(lines: lines, index: index, gold: gold)
    }

    func encode(_ document: Document) -> Data {
        var lines = document.lines
        lines[document.index] = Self.field + String(document.gold)
        return Data(lines.joined(separator: "\n").utf8)
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        [["id": "purse", "title": BackendFiles.localizedText("referencePack.save.purse", language)]]
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        let text = { BackendFiles.localizedText($0, $1) }
        return [["id": "gold", "domain": "purse", "name": text("referencePack.gold", language), "englishName": text("referencePack.gold", "en"),
                 "group": text("referencePack.save.purse", language), "groupId": "purse",
                 "owner": text("referencePack.save.player", language), "ownerId": "player",
                 "valueType": "integer", "value": document.gold, "displayValue": String(document.gold),
                 "editable": true, "operations": ["set"], "choices": [SaveObject](), "constraints": NSNull(),
                 "warning": NSNull(), "hasChildren": false]]
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard entryID == "gold", operation == "set", let gold = BackendFiles.integer(value), gold >= 0 else {
            throw SaveFailure.value("Gold must be a whole number from 0.")
        }
        draft.gold = gold
    }
}
