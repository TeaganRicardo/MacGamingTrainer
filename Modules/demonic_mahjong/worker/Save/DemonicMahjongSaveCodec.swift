import Foundation

/// The Steam save editor is independent of the live effect path. Select an
/// exact account/slot file, never the newest archive or another account's slot.
struct DemonicMahjongSaveCodec: SaveEditorCodec {
    let requiresVersionedOpen = true
    let permitsRunningEdits = false
    let pinsTargetContents = true

    private struct Currency {
        let id: String
        let field: String
    }

    private static let currencies = [
        Currency(id: "merit", field: "lowTokenCount"),
        Currency(id: "essence", field: "premiumTokenCount"),
    ]
    private static let format = 9
    private static let bounds = 0...Int(Int32.max)
    private let owner: SaveKey?

    init() { owner = nil }
    private init(owner: SaveKey) { self.owner = owner }

    static func isSlot(_ key: SaveKey) -> Bool {
        let parts = key.relativePath.split(separator: "/", omittingEmptySubsequences: false)
        func digits(_ value: Substring) -> Bool {
            !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
        }
        return key.rootID == "steam" && parts.count == 4 && digits(parts[0])
            && parts[1] == "3444020" && parts[2] == "remote"
            && parts[3].hasPrefix("Slot") && parts[3].hasSuffix(".json")
            && digits(parts[3].dropFirst(4).dropLast(5))
    }

    func selected(for source: SaveKey, snapshotID: String?) throws -> Self {
        guard Self.isSlot(source) else { throw SaveFailure.value("Select a physical Steam slot file.") }
        return Self(owner: source)
    }

    func acceptsTarget(_ key: SaveKey) -> Bool {
        Self.isSlot(key) && (owner == nil || key == owner)
    }

    func sources(_ files: [SaveFile]) -> [SaveObject] {
        files.filter { file in
            guard acceptsTarget(file.key) else { return false }
            return sourceProblem(file) == nil
        }.map { file in
            var row = file.key.identity
            row["label"] = file.key.relativePath
            return row
        }
    }

    func defaultSource(_ files: [SaveFile]) -> SaveKey? { nil }

    private func sourceProblem(_ file: SaveFile) -> SaveFailure? {
        do {
            _ = try decode(file.data())
            return nil
        } catch let failure as SaveFailure { return failure }
        catch { return SaveFailure.value("Unreadable profile slot.") }
    }

    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure? {
        guard let file, acceptsTarget(file.key) else { return SaveFailure.value("Choose a physical Steam slot.") }
        return sourceProblem(file)
    }

    struct Document {
        struct Token {
            let value: Int
            let range: Range<Int>
        }
        let bytes: Data
        let values: [String: Token]
        var edits: [String: Int] = [:]
    }

    func decode(_ bytes: Data) throws -> Document {
        let (index, offsets) = try TrainerJSON.indexEncodedNumbers(bytes, uniqueKeys: true)
        func member(_ node: Int, _ name: String) -> Int? {
            guard case .object(let children) = index.nodes[node] else { return nil }
            return children[name]
        }
        func token(_ node: Int, _ name: String) -> Document.Token? {
            guard let child = member(node, name), case .number(let ordinal) = index.nodes[child] else { return nil }
            let range = offsets[ordinal]
            guard let value = Int(String(decoding: bytes[range], as: UTF8.self)) else { return nil }
            return .init(value: value, range: range)
        }
        guard token(0, "Version")?.value == Self.format,
              let account = member(0, "AccountGameData"), let currency = member(account, "currency") else {
            throw SaveFailure.value("Unsupported Demonic Mahjong save format.")
        }
        var readings = [String: Document.Token]()
        for field in Self.currencies {
            guard let reading = token(currency, field.field), Self.bounds.contains(reading.value) else {
                throw SaveFailure.value("Unsupported profile currency field.")
            }
            readings[field.id] = reading
        }
        return Document(bytes: bytes, values: readings)
    }

    func encode(_ document: Document) throws -> Data {
        // Keep every other byte, including unrelated large score tokens,
        // strings, escaped text, account data, achievements and array order.
        var result = document.bytes
        let edits = document.edits.map { (document.values[$0.key]!.range, Data(String($0.value).utf8)) }
        for (range, replacement) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        [["id": "progression", "title": label("progression", language)]]
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        Self.currencies.map { field in
            let id = field.id
            let value = document.edits[id] ?? document.values[id]!.value
            let title = label("progression", language)
            return [
                "id": id, "name": currencyLabel(id, language), "englishName": currencyLabel(id, "en"),
                "domain": "progression", "group": title, "groupId": "progression",
                "owner": title, "ownerId": "profileCurrency", "valueType": "integer", "value": value,
                "displayValue": String(value), "editable": true, "operations": ["set"],
                "choices": [SaveObject](), "constraints": ["min": Self.bounds.lowerBound, "max": Self.bounds.upperBound, "integer": true],
                "warning": label("currencyWarning", language), "hasChildren": false,
            ]
        }
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard operation == "set", let original = draft.values[entryID],
              let amount = BackendFiles.integer(value), Self.bounds.contains(amount) else {
            throw SaveFailure.value("Unsupported profile currency edit.")
        }
        draft.edits[entryID] = amount == original.value ? nil : amount
    }

    private func currencyLabel(_ id: String, _ language: String) -> String {
        BackendFiles.localizedText("demonicMahjong.control." + id, language)
    }

    private func label(_ name: String, _ language: String) -> String {
        BackendFiles.localizedText("demonicMahjong.saveEditor." + name, language)
    }
}

/// The Save Manager and the editor use the same declared physical slot set.
struct DemonicMahjongSaveProvider: SaveProvider {
    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        declared.map(\.key).filter(DemonicMahjongSaveCodec.isSlot)
    }
}
