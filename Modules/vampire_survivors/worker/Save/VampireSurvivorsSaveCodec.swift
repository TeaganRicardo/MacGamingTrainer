import Foundation

/// Edits one stopped Steam save (`SaveData`, `SaveData2`, ...). Everything it
/// does not edit keeps its exact bytes, and the game's checksum is renewed.
struct VampireSurvivorsSaveCodec: SaveEditorCodec {
    let requiresVersionedOpen = true
    let permitsRunningEdits = false
    let pinsTargetContents = true

    private let owner: SaveKey?
    private let catalog: VampireSurvivorsCatalog?

    init(catalog: VampireSurvivorsCatalog? = nil) {
        self.owner = nil
        self.catalog = catalog
    }

    private init(owner: SaveKey, catalog: VampireSurvivorsCatalog?) {
        self.owner = owner
        self.catalog = catalog
    }

    static func isSlot(_ key: SaveKey) -> Bool {
        let parts = key.relativePath.split(separator: "/", omittingEmptySubsequences: false)
        func digits(_ value: Substring) -> Bool {
            !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
        }
        guard key.rootID == "steam", parts.count == 4, digits(parts[0]),
              parts[1] == "1794680", parts[2] == "remote" else { return false }
        let name = parts[3]
        if name == "SaveData" { return true }
        guard name.hasPrefix("SaveData") else { return false }
        let suffix = name.dropFirst("SaveData".count)
        return digits(suffix) && suffix.first != "0"
    }

    func selected(for source: SaveKey, snapshotID: String?) throws -> Self {
        guard Self.isSlot(source) else { throw SaveFailure.value("Select a physical Vampire Survivors save slot.") }
        return Self(owner: source, catalog: catalog)
    }

    func acceptsTarget(_ key: SaveKey) -> Bool {
        Self.isSlot(key) && (owner == nil || key == owner)
    }

    func sources(_ files: [SaveFile]) -> [SaveObject] {
        files.filter { acceptsTarget($0.key) && sourceProblem($0) == nil }.map { file in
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
        catch { return SaveFailure.value("Unreadable Vampire Survivors save file.") }
    }

    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure? {
        guard let file, acceptsTarget(file.key) else { return SaveFailure.value("Choose a physical Steam save file.") }
        return sourceProblem(file)
    }

    struct ScalarField {
        let id: String
        let key: String
        let domain: String
        let slot: Int
        let isFloat: Bool
        let isBool: Bool
        let bounds: ClosedRange<Double>?
        let warningKey: String
    }

    struct PowerUpEntry {
        let id: String
        let maxRank: Int
        var rank: Int
    }

    struct EggEntry {
        let characterID: String
        let totalSlot: Int
    }

    struct ReadOnlyCount {
        let id: String
        let count: Int
    }

    struct Document {
        let originalBytes: Data
        var storage: LosslessJSONScalars
        let scalars: [ScalarField]
        var powerUps: [PowerUpEntry]
        let originalBoughtPowerups: [String]
        var powerUpsModified: Bool
        let eggs: [EggEntry]
        let counts: [ReadOnlyCount]
        var modified: Bool
    }

    /// The game's checksum: SHA-256 of the file with the checksum itself empty.
    static func computeChecksum(for jsonBytes: Data) -> (digest: String, valueRange: Range<Int>)? {
        guard let range = findTopLevelStringValueRange(in: jsonBytes, key: "checksum") else { return nil }
        var stripped = Data()
        stripped.reserveCapacity(jsonBytes.count - (range.upperBound - range.lowerBound))
        stripped.append(jsonBytes[..<range.lowerBound])
        stripped.append(jsonBytes[range.upperBound...])
        return (saveHash(stripped), range)
    }

    func decode(_ bytes: Data) throws -> Document {
        let storage: LosslessJSONScalars
        do { storage = try LosslessJSONScalars(bytes, requireUniqueFields: true) }
        catch { throw SaveFailure.value("Unsupported or malformed Vampire Survivors save JSON.") }
        guard let root = storage.root as? SaveObject,
              let checksum = root["checksum"] as? String,
              let computed = Self.computeChecksum(for: bytes) else {
            throw SaveFailure.value("Missing Vampire Survivors save checksum.")
        }
        guard checksum.lowercased() == computed.digest else {
            throw SaveFailure.value("Save file checksum does not match its contents.")
        }
        guard root["Coins"] != nil, root["BoughtPowerups"] is [Any] else {
            throw SaveFailure.value("Not a recognized Vampire Survivors save profile.")
        }

        /// A number the editor can show exactly and write back. Anything else stays as it is.
        func numeric(_ record: SaveObject, _ key: String, whole: Bool = false) -> Int? {
            guard let slot = record[key] as? Int, let value = BackendFiles.number(storage[slot], in: Self.exactNumbers),
                  !whole || value == value.rounded() else { return nil }
            return slot
        }
        func boolean(_ record: SaveObject, _ key: String) -> Int? {
            guard let slot = record[key] as? Int, saveBool(storage[slot]) != nil else { return nil }
            return slot
        }

        var scalars = [ScalarField]()
        let currencySpecs: [(String, String, ClosedRange<Double>)] = [
            ("coins", "Coins", 0...999_999_999_999),
            ("lifetimeCoins", "LifetimeCoins", 0...999_999_999_999),
            ("totalCoins", "TotalCoins", 0...999_999_999_999),
            ("adventureStars", "AdventureStars", 0...999_999),
        ]
        for (id, key, bounds) in currencySpecs {
            if let slot = numeric(root, key) {
                scalars.append(.init(id: id, key: key, domain: "currencies", slot: slot,
                                     isFloat: true, isBool: false, bounds: bounds, warningKey: "warning.currency"))
            }
        }
        if let slot = numeric(root, "SelectedMaxWeapons", whole: true) {
            scalars.append(.init(id: "selectedMaxWeapons", key: "SelectedMaxWeapons", domain: "options",
                                 slot: slot, isFloat: false, isBool: false, bounds: 1...20, warningKey: "warning.option"))
        }
        if let slot = boolean(root, "AlwaysQuickTreasureAnim") {
            scalars.append(.init(id: "alwaysQuickTreasureAnim", key: "AlwaysQuickTreasureAnim", domain: "options",
                                 slot: slot, isFloat: false, isBool: true, bounds: nil, warningKey: "warning.option"))
        }
        if let slot = boolean(root, "CheatCodeUsed") {
            scalars.append(.init(id: "cheatCodeUsed", key: "CheatCodeUsed", domain: "options",
                                 slot: slot, isFloat: false, isBool: true, bounds: nil, warningKey: "warning.option"))
        }

        // One name per rank. A list with anything else in it is left alone.
        let bought = root["BoughtPowerups"] as? [String]
        let ranks = (bought ?? []).reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        let known = bought == nil ? [] : (catalog?.powerups.keys.sorted() ?? [])
        let extra = Set(ranks.keys).subtracting(known).sorted()
        let powerUps = (known + extra).map { id in
            PowerUpEntry(id: id, maxRank: max(catalog?.powerUpMaxRank(id) ?? 0, ranks[id] ?? 0), rank: ranks[id] ?? 0)
        }

        var eggs = [EggEntry]()
        if let eggDict = root["EggData"] as? SaveObject {
            for key in eggDict.keys.sorted() {
                if let entry = eggDict[key] as? SaveObject, let slot = numeric(entry, "total") {
                    eggs.append(EggEntry(characterID: key, totalSlot: slot))
                }
            }
        }

        let countSpecs: [(String, String)] = [
            ("unlockedCharactersCount", "UnlockedCharacters"),
            ("boughtCharactersCount", "BoughtCharacters"),
            ("unlockedStagesCount", "UnlockedStages"),
            ("unlockedHypersCount", "UnlockedHypers"),
            ("unlockedArcanasCount", "UnlockedArcanas"),
            ("unlockedWeaponsCount", "UnlockedWeapons"),
            ("collectedWeaponsCount", "CollectedWeapons"),
            ("collectedItemsCount", "CollectedItems"),
            ("secretsCount", "Secrets"),
        ]
        let counts = countSpecs.compactMap { id, key -> ReadOnlyCount? in
            guard let arr = root[key] as? [Any] else { return nil }
            return ReadOnlyCount(id: id, count: arr.count)
        }

        return Document(
            originalBytes: bytes,
            storage: storage,
            scalars: scalars,
            powerUps: powerUps,
            originalBoughtPowerups: bought ?? [],
            powerUpsModified: false,
            eggs: eggs,
            counts: counts,
            modified: false
        )
    }

    func encode(_ document: Document) throws -> Data {
        guard document.modified else { return document.originalBytes }
        var bytes = document.storage.encoded()
        if document.powerUpsModified {
            guard let arrRange = Self.findTopLevelArrayRange(in: bytes, key: "BoughtPowerups") else {
                throw SaveFailure.value("Unable to locate BoughtPowerups array in save.")
            }
            let updated = Self.rebuildBoughtPowerups(original: document.originalBoughtPowerups,
                                                     entries: document.powerUps)
            let encodedArray = try JSONSerialization.data(withJSONObject: updated, options: [])
            var next = Data()
            next.reserveCapacity(bytes.count - (arrRange.upperBound - arrRange.lowerBound) + encodedArray.count)
            next.append(bytes[..<arrRange.lowerBound])
            next.append(encodedArray)
            next.append(bytes[arrRange.upperBound...])
            bytes = next
        }
        guard let checksum = Self.computeChecksum(for: bytes) else {
            throw SaveFailure.value("Unable to update save checksum.")
        }
        var finalBytes = Data()
        finalBytes.reserveCapacity(bytes.count + 64)
        finalBytes.append(bytes[..<checksum.valueRange.lowerBound])
        finalBytes.append(contentsOf: checksum.digest.utf8)
        finalBytes.append(bytes[checksum.valueRange.upperBound...])
        return finalBytes
    }

    private static func rebuildBoughtPowerups(original: [String], entries: [PowerUpEntry]) -> [String] {
        let targets = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.rank) })
        var emitted = [String: Int]()
        var result = [String]()
        for item in original {
            let cap = targets[item] ?? Int.max
            let cur = emitted[item, default: 0]
            if cur < cap {
                result.append(item)
                emitted[item] = cur + 1
            }
        }
        for entry in entries {
            let cur = emitted[entry.id, default: 0]
            if cur < entry.rank {
                result.append(contentsOf: repeatElement(entry.id, count: entry.rank - cur))
            }
        }
        return result
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        var ids = ["currencies"]
        if !document.powerUps.isEmpty { ids.append("powerups") }
        if !document.eggs.isEmpty { ids.append("eggs") }
        if !document.counts.isEmpty { ids.append("progression") }
        if document.scalars.contains(where: { $0.domain == "options" }) { ids.append("options") }
        return ids.map { ["id": $0, "title": label($0, language)] }
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        var out = [SaveObject]()
        for field in document.scalars {
            let title = label(field.domain, language)
            let ownerName = label("owner.profile", language)
            if field.isBool {
                let current = saveBool(document.storage[field.slot]) ?? false
                out.append([
                    "id": field.id, "name": label(field.id, language), "englishName": label(field.id, "en"),
                    "domain": field.domain, "group": title, "groupId": field.domain,
                    "owner": ownerName, "ownerId": "profile",
                    "valueType": "boolean", "value": current, "displayValue": current ? "true" : "false",
                    "editable": true, "operations": ["set"], "choices": [SaveObject](),
                    "constraints": SaveObject(), "warning": label(field.warningKey, language), "hasChildren": false,
                ])
            } else {
                let value = BackendFiles.number(document.storage[field.slot])!
                let bounds = field.bounds!
                out.append([
                    "id": field.id, "name": label(field.id, language), "englishName": label(field.id, "en"),
                    "domain": field.domain, "group": title, "groupId": field.domain,
                    "owner": ownerName, "ownerId": "profile",
                    "valueType": field.isFloat ? "number" : "integer", "value": Self.boxed(value),
                    "displayValue": Self.text(value),
                    "editable": true, "operations": ["set"], "choices": [SaveObject](),
                    "constraints": ["min": bounds.lowerBound, "max": bounds.upperBound, "integer": !field.isFloat],
                    "warning": label(field.warningKey, language), "hasChildren": false,
                ])
            }
        }
        let puGroup = label("powerups", language)
        for pu in document.powerUps {
            let ownerEn = catalog?.powerUpName(pu.id, language: "en") ?? pu.id
            let ownerLoc = catalog?.powerUpName(pu.id, language: language) ?? pu.id
            out.append([
                "id": "powerup:\(pu.id)", "name": label("powerUpRank", language), "englishName": ownerEn,
                "domain": "powerups", "group": puGroup, "groupId": "powerups",
                "owner": ownerLoc, "ownerId": "powerup:\(pu.id)",
                "valueType": "integer", "value": pu.rank, "displayValue": "\(pu.rank)/\(pu.maxRank)",
                "editable": true, "operations": ["set"], "choices": [SaveObject](),
                "constraints": ["min": 0, "max": pu.maxRank, "integer": true],
                "warning": label("warning.powerup", language), "hasChildren": false,
            ])
        }
        let eggGroup = label("eggs", language)
        for egg in document.eggs {
            let total = BackendFiles.number(document.storage[egg.totalSlot])!
            let ownerEn = catalog?.characterName(egg.characterID, language: "en") ?? egg.characterID
            let ownerLoc = catalog?.characterName(egg.characterID, language: language) ?? egg.characterID
            out.append([
                "id": "egg:\(egg.characterID)", "name": label("eggTotal", language), "englishName": ownerEn,
                "domain": "eggs", "group": eggGroup, "groupId": "eggs",
                "owner": ownerLoc, "ownerId": "egg:\(egg.characterID)",
                "valueType": "number", "value": Self.boxed(total), "displayValue": Self.text(total),
                "editable": true, "operations": ["set"], "choices": [SaveObject](),
                "constraints": ["min": 0, "max": 999_999_999, "integer": false],
                "warning": label("warning.eggs", language), "hasChildren": false,
            ])
        }
        let progGroup = label("progression", language)
        for item in document.counts {
            out.append([
                "id": item.id, "name": label(item.id, language), "englishName": label(item.id, "en"),
                "domain": "progression", "group": progGroup, "groupId": "progression",
                "owner": label("owner.profile", language), "ownerId": "progression",
                "valueType": "integer", "value": item.count, "displayValue": String(item.count),
                "editable": false, "operations": [String](), "choices": [SaveObject](),
                "constraints": SaveObject(), "warning": label("warning.readonly", language), "hasChildren": false,
            ])
        }
        return out
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard operation == "set" else { throw SaveFailure.value("Unsupported edit operation.") }
        if let field = draft.scalars.first(where: { $0.id == entryID }) {
            if field.isBool {
                guard let flag = saveBool(value) else { throw SaveFailure.value("Expected a Boolean value.") }
                let next = NSNumber(value: flag)
                if draft.storage[field.slot] != next {
                    draft.storage.replace(field.slot, with: next)
                    draft.modified = true
                }
                return
            }
            guard let bounds = field.bounds, let amount = BackendFiles.number(value, in: bounds),
                  field.isFloat || amount == amount.rounded() else {
                throw SaveFailure.value("Value is outside allowed range.")
            }
            if BackendFiles.number(draft.storage[field.slot]) != amount {
                draft.storage.replace(field.slot, with: field.isFloat ? NSNumber(value: amount) : Self.boxed(amount))
                draft.modified = true
            }
            return
        }
        if entryID.hasPrefix("powerup:") {
            let key = String(entryID.dropFirst("powerup:".count))
            guard let idx = draft.powerUps.firstIndex(where: { $0.id == key }),
                  let rank = BackendFiles.integer(value), (0...draft.powerUps[idx].maxRank).contains(rank) else {
                throw SaveFailure.value("PowerUp rank is outside allowed range.")
            }
            if draft.powerUps[idx].rank != rank {
                draft.powerUps[idx].rank = rank
                draft.powerUpsModified = true
                draft.modified = true
            }
            return
        }
        if entryID.hasPrefix("egg:") {
            let charID = String(entryID.dropFirst("egg:".count))
            guard let egg = draft.eggs.first(where: { $0.characterID == charID }),
                  let amount = BackendFiles.number(value, in: 0...999_999_999) else {
                throw SaveFailure.value("Golden Egg count is outside allowed range.")
            }
            if BackendFiles.number(draft.storage[egg.totalSlot]) != amount {
                draft.storage.replace(egg.totalSlot, with: NSNumber(value: amount))
                draft.modified = true
            }
            return
        }
        throw SaveFailure.value("Unknown or read-only save entry.")
    }

    /// Above this, neighbouring whole numbers share one value.
    private static let exactNumbers: ClosedRange<Double> = 0...9_007_199_254_740_991

    /// A whole amount without the ".0" the game stores it with.
    private static func boxed(_ value: Double) -> NSNumber {
        Int64(exactly: value).map { NSNumber(value: $0) } ?? NSNumber(value: value)
    }

    private static func text(_ value: Double) -> String {
        Int64(exactly: value).map(String.init) ?? String(value)
    }

    private func label(_ name: String, _ language: String, _ arguments: [String] = []) -> String {
        BackendFiles.localizedText("vampireSurvivors.saveEditor." + name, language, arguments)
    }

    // MARK: - Strict Top-Level JSON Span Scanner

    private static func skipWhitespace(_ bytes: [UInt8], from index: Int) -> Int {
        var i = index
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { i += 1 } else { break }
        }
        return i
    }

    private static func scanString(_ bytes: [UInt8], from start: Int) -> (raw: String, innerRange: Range<Int>, next: Int)? {
        guard start < bytes.count, bytes[start] == 0x22 else { return nil }
        var i = start + 1
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x5C { i += 2; continue }
            if b == 0x22 {
                let raw = String(decoding: bytes[(start + 1)..<i], as: UTF8.self)
                return (raw, (start + 1)..<i, i + 1)
            }
            i += 1
        }
        return nil
    }

    private static func skipValue(_ bytes: [UInt8], from start: Int) -> Int? {
        let i = skipWhitespace(bytes, from: start)
        guard i < bytes.count else { return nil }
        switch bytes[i] {
        case 0x22:
            return scanString(bytes, from: i)?.next
        case 0x7B, 0x5B:
            var depth = 0
            var j = i
            while j < bytes.count {
                let b = bytes[j]
                if b == 0x22 {
                    guard let next = scanString(bytes, from: j)?.next else { return nil }
                    j = next
                    continue
                }
                if b == 0x7B || b == 0x5B { depth += 1 }
                else if b == 0x7D || b == 0x5D {
                    depth -= 1
                    if depth == 0 { return j + 1 }
                }
                j += 1
            }
            return nil
        default:
            var j = i
            while j < bytes.count {
                let b = bytes[j]
                if b == 0x2C || b == 0x7D || b == 0x5D || b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { break }
                j += 1
            }
            return j > i ? j : nil
        }
    }

    private static func findTopLevelValueSpan(in data: Data, key targetKey: String) -> (kind: UInt8, fullRange: Range<Int>, innerRange: Range<Int>)? {
        let bytes = Array(data)
        var i = skipWhitespace(bytes, from: 0)
        // Skip optional UTF-8 BOM
        if i + 3 <= bytes.count && bytes[i] == 0xEF && bytes[i + 1] == 0xBB && bytes[i + 2] == 0xBF {
            i = skipWhitespace(bytes, from: i + 3)
        }
        guard i < bytes.count, bytes[i] == 0x7B else { return nil }
        i = skipWhitespace(bytes, from: i + 1)
        while i < bytes.count && bytes[i] != 0x7D {
            guard let keyStr = scanString(bytes, from: i) else { return nil }
            i = skipWhitespace(bytes, from: keyStr.next)
            guard i < bytes.count, bytes[i] == 0x3A else { return nil }
            let valStart = skipWhitespace(bytes, from: i + 1)
            guard valStart < bytes.count, let valEnd = skipValue(bytes, from: valStart) else { return nil }
            if keyStr.raw == targetKey {
                if bytes[valStart] == 0x22, let parsed = scanString(bytes, from: valStart) {
                    return (0x22, valStart..<valEnd, parsed.innerRange)
                }
                return (bytes[valStart], valStart..<valEnd, valStart..<valEnd)
            }
            i = skipWhitespace(bytes, from: valEnd)
            if i < bytes.count && bytes[i] == 0x2C {
                i = skipWhitespace(bytes, from: i + 1)
            }
        }
        return nil
    }

    static func findTopLevelStringValueRange(in data: Data, key: String) -> Range<Int>? {
        guard let found = findTopLevelValueSpan(in: data, key: key), found.kind == 0x22 else { return nil }
        return found.innerRange
    }

    static func findTopLevelArrayRange(in data: Data, key: String) -> Range<Int>? {
        guard let found = findTopLevelValueSpan(in: data, key: key), found.kind == 0x5B else { return nil }
        return found.fullRange
    }
}

struct VampireSurvivorsSaveProvider: SaveProvider {
    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        declared.map(\.key).filter(VampireSurvivorsSaveCodec.isSlot)
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        let codec = VampireSurvivorsSaveCodec()
        let saves = files.compactMap { file -> [String]? in
            guard let save = try? codec.decode(file.data()), let slot = save.scalars.first(where: { $0.id == "coins" })?.slot,
                  let coins = BackendFiles.number(save.storage[slot], in: 0...999_999_999_999),
                  let characters = save.counts.first(where: { $0.id == "boughtCharactersCount" })?.count else { return nil }
            return [file.url.lastPathComponent, saveAmount(Int(coins)), saveAmount(characters)]
        }
        return saveDescription(createdAt: createdAt) { language in
            saves.map { BackendFiles.localizedText("vampireSurvivors.saveEditor.backup", language, $0) }
        }
    }
}
