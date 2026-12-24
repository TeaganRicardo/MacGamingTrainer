import Foundation

struct ReferenceSaveCodec: SaveEditorCodec {
    struct Document {
        let bytes: Data
        let span: Range<Int>
        let original: Int
        var gold: Int
    }

    let defaultTarget = true

    func sources(_ files: [SaveFile]) -> [SaveObject] {
        files.filter { $0.key.relativePath == "Slot1.json" }.map {
            var row = $0.key.identity
            row["label"] = $0.key.relativePath
            return row
        }
    }

    func defaultSource(_ files: [SaveFile]) -> SaveKey? {
        files.first { $0.key.relativePath == "Slot1.json" }?.key
    }

    func decode(_ bytes: Data) throws -> Document {
        let failure = SaveFailure.editor("Invalid Reference save.")
        guard let parsed = try? BackendFiles.json(bytes), BackendFiles.integer(parsed["formatVersion"]) == 1,
              let amount = BackendFiles.integer(parsed["gold"]) else { throw failure }
        // Locate top-level scalar spans in the already parsed payload. Reserializing
        // the object would alter opaque escapes, decimals and whitespace.
        let input = [UInt8](bytes)
        var cursor = 0, keys = Set<String>()
        var span: Range<Int>?
        func whitespace() {
            while cursor < input.count, [9, 10, 13, 32].contains(input[cursor]) { cursor += 1 }
        }
        func string() throws {
            guard cursor < input.count, input[cursor] == 34 else { throw failure }
            cursor += 1
            while cursor < input.count {
                let token = input[cursor]
                cursor += 1
                if token == 34 { return }
                if token == 92 { cursor += 1 }
            }
            throw failure
        }
        whitespace()
        guard cursor < input.count, input[cursor] == 123 else { throw failure }
        cursor += 1
        while cursor < input.count {
            whitespace()
            let keyStart = cursor
            try string()
            let key = try JSONDecoder().decode(String.self, from: bytes.subdata(in: keyStart..<cursor))
            guard keys.insert(key).inserted else { throw failure }
            whitespace()
            guard cursor < input.count, input[cursor] == 58 else { throw failure }
            cursor += 1
            whitespace()
            let start = cursor
            var depth = 0
            while cursor < input.count {
                let token = input[cursor]
                if token == 34 { try string(); continue }
                if depth == 0, token == 44 || token == 125 { break }
                if token == 123 || token == 91 { depth += 1 }
                if token == 125 || token == 93 { depth -= 1 }
                cursor += 1
            }
            guard cursor < input.count else { throw failure }
            if key == "gold" {
                var end = cursor
                while end > start, [9, 10, 13, 32].contains(input[end - 1]) { end -= 1 }
                span = start..<end
            }
            if input[cursor] == 125 { break }
            cursor += 1
        }
        guard let span else { throw failure }
        return Document(bytes: bytes, span: span, original: amount, gold: amount)
    }

    func encode(_ document: Document) -> Data {
        if document.original == document.gold { return document.bytes }
        var result = document.bytes
        result.replaceSubrange(document.span, with: String(document.gold).utf8)
        return result
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        [["id": "inventory", "title": BackendFiles.localizedText("referenceFixture.worker.save.inventory", language), "icon": "bag"]]
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        let zh = language == "zh-CN"
        return [["id": "gold", "domain": "inventory", "name": BackendFiles.localizedText("referenceFixture.worker.save.gold", zh ? "zh-CN" : "en"), "englishName": BackendFiles.localizedText("referenceFixture.worker.save.gold", "en"),
                 "group": BackendFiles.localizedText("referenceFixture.worker.save.currency", zh ? "zh-CN" : "en"), "groupId": "currency", "owner": BackendFiles.localizedText("referenceFixture.worker.save.player", zh ? "zh-CN" : "en"),
                 "ownerId": "player", "valueType": "integer", "value": document.gold, "displayValue": String(document.gold),
                 "editable": true, "operations": ["set"], "choices": [SaveObject](), "constraints": NSNull(),
                 "warning": NSNull(), "hasChildren": false]]
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard entryID == "gold", operation == "set", let amount = BackendFiles.integer(value) else {
            throw SaveFailure.value("Gold must be an integer.")
        }
        draft.gold = amount
    }

    func validate(_ draft: Document) throws {
        if draft.gold < 0 {
            throw SaveFailure("invalid_request", "referenceFixture.saveEditor.negativeGold", "Gold must not be negative.")
        }
    }
}
