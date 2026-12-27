import Foundation

/// The native Steam save uses two distinct physical files per character. A
/// valid archive carries that exact member name inside SlotName. Never guess
/// which rotation the game will choose, or transplant slot metadata.
private struct LiesOfPSaveMember: Equatable {
    let key: SaveKey
    let account, character, stem, copy: String

    init?(_ key: SaveKey) {
        func digits(_ text: String, limit: Int) -> Bool {
            !text.isEmpty && text.utf8.count <= limit && text.utf8.allSatisfy { (48...57).contains($0) }
        }
        let parts = key.relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard key.rootID == "local", parts.count == 2, digits(parts[0], limit: 24),
              parts[1].hasSuffix(".sav") else { return nil }
        let stem = String(parts[1].dropLast(4))
        let fields = stem.components(separatedBy: "_Character_")
        guard fields.count == 2, fields[0].hasPrefix("SaveData-"),
              digits(String(fields[0].dropFirst("SaveData-".count)), limit: 6),
              ["1", "2"].contains(fields[1]) else { return nil }
        self.key = key
        account = parts[0]
        character = fields[0]
        copy = fields[1]
        self.stem = stem
    }

    func matches(_ slot: String, characterName: String) -> Bool {
        characterName.utf8.elementsEqual(character.utf8) &&
            slot.split(separator: "/", omittingEmptySubsequences: false).count == 3 &&
            slot.hasSuffix("/" + account + "/" + stem)
    }
}

/// Stopped-only, bounded GVAS editing for the observed Steam 1.14.0 archive.
/// Edits are bounded to the exact supported archive and version-specific
/// scalar rules. Level is derived from changes to invested points; humanity
/// synchronizes its stored band. Items must already exist.
struct LiesOfPSaveCodec: SaveEditorCodec {
    private static let format: UInt32 = 16_974_080
    private static let characterClass = "/Script/ProjectP.LCharacterSaveGame"
    private static let rules = LiesOfPSaveRules.stock
    private static let statNames: [(String, String)] = [
        ("E_VITALITY", "vitality"), ("E_VIGOR", "vigor"),
        ("E_CAPACITY", "capacity"), ("E_MOTIVITY", "motivity"),
        ("E_TECHNIQUE", "technique"), ("E_ADVANCE", "advance"),
    ]

    struct Item {
        let id, code: String
        let occurrence: Int
        let secondaryCode: String?
        let weapon: Bool?
        let count: Int
        let handleReinforcement, bladeReinforcement: Int?
        let record: UnrealTaggedSave.Record
        let field: UnrealTaggedSave.Field?
        let handleField, bladeField: UnrealTaggedSave.Field?
        let hasNativeIDs: Bool
        let countBounds: ClosedRange<Int>?
    }

    struct Document {
        let archive: UnrealTaggedSave
        let character: UnrealTaggedSave.Record
        let classCode: String?
        let level, nextLevel, humanity, humanityLevel: Int?
        let stats: [String: Int]
        let statFields: [String: UnrealTaggedSave.Field]
        let items: [Item]
        var edited: [String: Int] = [:]
    }

    private let member: LiesOfPSaveMember?
    init() { member = nil }
    private init(member: LiesOfPSaveMember) { self.member = member }

    private static func problem(_ key: String, _ diagnostic: String) -> SaveFailure {
        SaveFailure("save_editor_invalid", "liesOfP.saveEditor." + key, diagnostic)
    }

    func selected(for source: SaveKey, snapshotID: String?) throws -> Self {
        guard let source = LiesOfPSaveMember(source) else {
            throw Self.problem("unsupported", "Select a supported physical character rotation member.")
        }
        return Self(member: source)
    }

    func acceptsTarget(_ key: SaveKey) -> Bool {
        // Only the exact physical member, including its account and copy
        // suffix, can be edited. Backup sources still name that member.
        guard let target = LiesOfPSaveMember(key) else { return false }
        return member == nil || member == target
    }

    /// The same bounded no-follow descriptor read serves inventory and an
    /// invalid-source diagnosis. Never read a rejected oversized file again.
    private static func boundedData(_ file: SaveFile) throws -> Data {
        let limit = 64 * 1024 * 1024
        let directory = try file.directory()
        let source = try directory.openFile(file.url.lastPathComponent)
        let size = try source.seekToEnd()
        guard size <= UInt64(limit) else {
            throw problem("unsupported", "Character save exceeds the supported archive size.")
        }
        try source.seek(toOffset: 0)
        var bytes = Data()
        bytes.reserveCapacity(Int(size))
        while let chunk = try source.read(upToCount: min(128 * 1024, limit - bytes.count + 1)), !chunk.isEmpty {
            guard chunk.count <= limit - bytes.count else {
                throw problem("unsupported", "Character save exceeds the supported archive size.")
            }
            bytes.append(chunk)
        }
        try directory.verify()
        return bytes
    }

    private func eligible(_ file: SaveFile) -> Bool {
        guard let selected = LiesOfPSaveMember(file.key) else { return false }
        do {
            _ = try Self(member: selected).decode(Self.boundedData(file))
            return true
        } catch { return false }
    }

    func sources(_ files: [SaveFile]) -> [SaveObject] {
        files.filter(eligible).map { file in
            var row = file.key.identity
            // The account and copy suffix remain visible. A filename alone is
            // ambiguous across accounts; no newest-file or active-slot guess.
            row["label"] = file.key.relativePath
            return row
        }
    }

    func targets(_ files: [SaveFile]) -> [SaveObject] {
        sources(files.filter { acceptsTarget($0.key) })
    }

    func defaultSource(_ files: [SaveFile]) -> SaveKey? { nil }
    // SaveEditorCodec.defaultTarget is false. Explicit source and target are
    // required even for an inventory with just one readable character file.

    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure? {
        guard let key else { return Self.problem("chooseMember", "Choose a physical character save.") }
        guard let file, let selected = LiesOfPSaveMember(key) else {
            return Self.problem("unsupported", "Unsupported character save member.")
        }
        do {
            _ = try Self(member: selected).decode(Self.boundedData(file))
            return nil
        } catch let failure as SaveFailure { return failure }
        catch { return Self.problem("unreadable", "Character save could not be read.") }
    }

    func inventoryAnnotations(sourceFiles: [SaveFile], readableKeys: Set<SaveKey>, liveFiles: [SaveFile],
                              snapshotID: String?, spec: SaveManagement) -> SaveObject {
        let issues = sourceFiles.compactMap { file -> SaveObject? in
            guard LiesOfPSaveMember(file.key) != nil, !readableKeys.contains(file.key) else { return nil }
            let failure = sourceSelectionFailure(file.key, file: file, in: spec)
                ?? Self.problem("unreadable", "Character save could not be read.")
            var issue: SaveObject = file.key.identity
            issue["code"] = failure.code
            issue["presentation"] = failure.presentation
            return issue
        }
        return ["sourceIssues": issues]
    }

    func decode(_ bytes: Data) throws -> Document {
        do {
            let archive = try UnrealTaggedSave(bytes)
            guard archive.classPath == Self.characterClass, archive.packageVersion == 0x20a,
                  archive.engineMinor == 27, archive.enginePatch == 2,
                  try archive.number(archive.root.require("Savedata_Version"), type: "UInt32Property", as: UInt32.self)
                    == Self.format else {
                throw Self.problem("unsupported", "Unsupported character-save class or format.")
            }
            let character = try archive.record(archive.root.require("CharacterSaveData"), named: "LCharacterSaveData")
            let name = try archive.text(character.require("CharacterName"), type: "StrProperty")
            let slot = try archive.text(archive.root.require("SlotName"), type: "StrProperty")
            guard let member, member.matches(slot, characterName: name) else {
                throw Self.problem("wrongMember", "Embedded character/slot identity does not match the selected member.")
            }
            func optionalInt(_ record: UnrealTaggedSave.Record, _ key: String) throws -> Int? {
                try record[key].map { try archive.integer($0) }
            }

            var stats = [String: Int](), statFields = [String: UnrealTaggedSave.Field]()
            if let list = character["FirstStatSimpleList"] {
                try archive.records(list, named: "LFirstStatSimpleData") { _, row in
                    let kind = try archive.text(row.require("StatType"), type: "EnumProperty")
                    guard row["StatType"]?.detail == "ELFirstStat" else { throw UnrealTaggedSave.Failure.malformed }
                    let field = try row.require("StatData")
                    let value = try archive.integer(field)
                    guard stats.updateValue(value, forKey: kind) == nil,
                          statFields.updateValue(field, forKey: kind) == nil else { throw UnrealTaggedSave.Failure.malformed }
                }
            }

            var items = [Item]()
            if let field = character["CharacterItem"] {
                let container = try archive.record(field, named: "LCharacterItemSaveData")
                if let list = container["PlayerItems"] {
                    try archive.records(list, named: "LItemSaveData") { index, record in
                        guard let codeField = record["FirstCodeName"] else { return }
                        let countField = record["Count"]
                        // Exact reflected FLItemSaveData constructor initializes
                        // Count=1, bIsWeapon=false, both grades=0. UE tags omit
                        // these defaults. Native IDs are never invented.
                        let count = try countField.map { try archive.integer($0) } ?? 1
                        let code = try archive.text(codeField, type: "NameProperty")
                        guard !code.isEmpty, code.utf8.count <= 1024 else { throw UnrealTaggedSave.Failure.malformed }
                        let uid = try record["UniqueId"].map {
                            try archive.number($0, type: "Int64Property", as: Int64.self)
                        }
                        let complex = try record["UniqueId_ComplexUnit"].map {
                            try archive.number($0, type: "Int64Property", as: Int64.self)
                        }
                        let weapon = try record["bIsWeapon"].map { try archive.flag($0) } ?? false
                        let second = try record["SecondCodeName"].map { try archive.text($0, type: "NameProperty") }
                        guard second.map({ !$0.isEmpty && $0.utf8.count <= 1024 }) ?? true else {
                            throw UnrealTaggedSave.Failure.malformed
                        }
                        // These fields exist for nonweapons too. Interpret them
                        // only for a complete typed weapon pair. Exact reflected
                        // FLItemSaveData offsets 0x38 and 0x3c are read into the
                        // handle and blade FLWeaponPart respectively by InitItem.
                        let isPair = weapon == true && second.map { $0.caseInsensitiveCompare("None") != .orderedSame } == true
                        let handle = isPair ? (try optionalInt(record, "ReinforceLevel") ?? 0) : nil
                        let blade = isPair ? (try optionalInt(record, "SecondReinforceLevel") ?? 0) : nil
                        // UniqueId is not always positive or unique in the observed archive.
                        // Include exact occurrence index and both native IDs in the opaque row ID.
                        let id = "item:\(index):\(uid.map(String.init) ?? "absent"):\(complex.map(String.init) ?? "absent")"
                        let hasIDs = uid != nil && complex != nil && uid != -1 && complex != -1
                        var countBounds: ClosedRange<Int>?
                        if hasIDs, weapon == false, (second == nil || second?.caseInsensitiveCompare("None") == .orderedSame),
                           LiesOfPSaveData.names(code: code, blade: nil) != nil,
                           let limit = Self.rules.stackMaxima[code],
                           limit > 1, (1...limit).contains(count) {
                            countBounds = 1...limit
                        }
                        items.append(.init(id: id, code: code, occurrence: index, secondaryCode: second,
                                           weapon: weapon, count: count,
                                           handleReinforcement: handle, bladeReinforcement: blade,
                                           record: record, field: countField, handleField: isPair ? record["ReinforceLevel"] : nil,
                                           bladeField: isPair ? record["SecondReinforceLevel"] : nil,
                                           hasNativeIDs: hasIDs, countBounds: countBounds))
                    }
                }
            }
            let classCode = try character["DefaultStatCodeName"].map { try archive.text($0, type: "NameProperty") }
            // Reflected C++ struct constructor has nonzero-construction semantics:
            // HumanityLevel +0x68 initializes 1, AcquisitionHumanity +0x6c initializes 0.
            // These two exact default-valued properties may be omitted by UE tags.
            return Document(archive: archive, character: character, classCode: classCode,
                            level: try optionalInt(character, "PlayerLevel"),
                            nextLevel: try optionalInt(character, "NextLevelUpRequireSoul"),
                            humanity: try optionalInt(character, "AcquisitionHumanity") ?? 0,
                            humanityLevel: try optionalInt(character, "HumanityLevel") ?? 1,
                            stats: stats, statFields: statFields, items: items)
        } catch UnrealTaggedSave.Failure.unsupported {
            throw Self.problem("unsupported", "Unsupported Unreal save/tag layout.")
        } catch UnrealTaggedSave.Failure.malformed {
            throw Self.problem("unreadable", "Malformed Unreal archive.")
        }
    }

    private struct Proposal {
        var level, nextLevel, humanity, humanityLevel: Int?
        var stats: [String: Int]
        var counts: [String: Int] = [:]
        var handles: [String: Int] = [:]
        var blades: [String: Int] = [:]
    }

    private func origin(_ document: Document) -> LiesOfPSaveRules.ClassProfile? {
        Self.rules.progressionBase(classCode: document.classCode, level: document.level,
                                   nextLevel: document.nextLevel, stats: document.stats)
    }

    private func statKey(_ id: String) -> String? {
        Self.statNames.first(where: { "stat:" + $0.0 == id }).map { "ELFirstStat::" + $0.0 }
    }

    private func weaponBounds(_ item: Item, handle: Bool) -> ClosedRange<Int>? {
        guard !handle, item.hasNativeIDs, item.weapon == true, item.count == 1,
              let second = item.secondaryCode, LiesOfPSaveData.names(code: item.code, blade: second) != nil,
              let handleValue = item.handleReinforcement,
              let bladeValue = item.bladeReinforcement else { return nil }
        return Self.rules.upgradeBounds(handle: item.code, blade: second,
                                        currentHandle: handleValue, currentBlade: bladeValue)
    }

    private func editingBounds(_ document: Document, _ id: String) -> (Int, ClosedRange<Int>)? {
        if let kind = statKey(id), let origin = origin(document), let amount = document.stats[kind],
           let range = Self.rules.investmentBounds(kind, origin: origin) { return (amount, range) }
        if id == "humanity", let amount = document.humanity,
           let range = Self.rules.humanityBounds(value: amount, level: document.humanityLevel) { return (amount, range) }
        for item in document.items {
            if id == item.id, let bounds = item.countBounds { return (item.count, bounds) }
            if id == item.id + ":reinforcement:handle", let amount = item.handleReinforcement,
               let bounds = weaponBounds(item, handle: true) { return (amount, bounds) }
            if id == item.id + ":reinforcement:blade", let amount = item.bladeReinforcement,
               let bounds = weaponBounds(item, handle: false) { return (amount, bounds) }
        }
        return nil
    }

    private func invalidEdit(_ id: String) -> SaveFailure {
        if statKey(id) != nil || id == "level" || id == "nextLevel" {
            return Self.problem("invalidProgression", "Invalid character investment or derived level.")
        }
        if id == "humanity" || id == "humanityLevel" {
            return Self.problem("invalidHumanity", "Invalid humanity or derived band.")
        }
        if id.hasSuffix(":reinforcement:handle") || id.hasSuffix(":reinforcement:blade") {
            return Self.problem("invalidUpgrade", "Unsupported weapon pair or reinforcement level.")
        }
        return Self.problem("invalidCount", "Only an existing admitted item quantity can be set.")
    }

    private func proposal(_ document: Document) throws -> Proposal {
        var result = Proposal(level: document.level, nextLevel: document.nextLevel,
                              humanity: document.humanity, humanityLevel: document.humanityLevel,
                              stats: document.stats)
        var changedStats = false
        for (id, amount) in document.edited {
            guard let (old, bounds) = editingBounds(document, id), bounds.contains(amount) else {
                throw invalidEdit(id)
            }
            if old == amount { continue }
            if let key = statKey(id) {
                result.stats[key] = amount
                changedStats = true
            } else if id == "humanity" {
                guard let band = Self.rules.humanityLevel(amount) else { throw invalidEdit(id) }
                result.humanity = amount
                result.humanityLevel = band
            } else if document.items.contains(where: { $0.id == id }) {
                result.counts[id] = amount
            } else if let item = document.items.first(where: { $0.id + ":reinforcement:handle" == id }) {
                result.handles[item.id] = amount
            } else if let item = document.items.first(where: { $0.id + ":reinforcement:blade" == id }) {
                result.blades[item.id] = amount
            } else { throw invalidEdit(id) }
        }
        if changedStats {
            // UIConfirmCharacterStat increments PlayerLevel by the total
            // applied investment delta; the origin check pins class base and
            // existing stored cost. Never choose an allocation just from level.
            guard let origin = origin(document), let previous = document.level else { throw invalidEdit("level") }
            let delta = LiesOfPSaveRules.firstStatKeys.reduce(0) { $0 + result.stats[$1]! - document.stats[$1]! }
            let level = previous + delta
            guard level == origin.baseLevel + LiesOfPSaveRules.firstStatKeys.reduce(0, { $0 + result.stats[$1]! }),
                  let cost = Self.rules.nextCost(level) else { throw invalidEdit("level") }
            result.level = level
            result.nextLevel = cost
        }
        return result
    }

    func encode(_ document: Document) throws -> Data {
        if document.edited.isEmpty { return document.archive.bytes }
        let expected = try proposal(document)
        var changes = UnrealTaggedSave.Changes(document.archive)
        func store(_ field: UnrealTaggedSave.Field?, _ amount: Int) throws {
            guard let field, let value = Int32(exactly: amount) else { throw UnrealTaggedSave.Failure.malformed }
            try changes.integer(field, value)
        }
        func storeHumanity(_ name: String, _ amount: Int) throws {
            if let field = document.character[name] { try store(field, amount) }
            else {
                // Only these two reflected, version-pinned IntProperties
                // have proven absent-tag defaults; no generic creation.
                guard let value = Int32(exactly: amount) else { throw UnrealTaggedSave.Failure.malformed }
                try changes.insertInteger(in: document.character, named: name, value: value)
            }
        }
        if let value = expected.level, value != document.level { try store(document.character["PlayerLevel"], value) }
        if let value = expected.nextLevel, value != document.nextLevel { try store(document.character["NextLevelUpRequireSoul"], value) }
        if let value = expected.humanity, value != document.humanity { try storeHumanity("AcquisitionHumanity", value) }
        if let value = expected.humanityLevel, value != document.humanityLevel { try storeHumanity("HumanityLevel", value) }
        for (key, value) in expected.stats where document.stats[key] != value { try store(document.statFields[key], value) }
        func storeItem(_ item: Item, field: UnrealTaggedSave.Field?, name: String, amount: Int) throws {
            if let field { try store(field, amount) }
            else {
                // Only these exact reflected fields can have omitted defaults.
                // No item/ID/weapon record creation, no inferred arbitrary tags.
                guard name == "Count" || name == "SecondReinforceLevel",
                      let value = Int32(exactly: amount) else { throw UnrealTaggedSave.Failure.malformed }
                try changes.insertInteger(in: item.record, named: name, value: value)
            }
        }
        for item in document.items {
            if let value = expected.counts[item.id] { try storeItem(item, field: item.field, name: "Count", amount: value) }
            if let value = expected.handles[item.id] { try store(item.handleField, value) }
            if let value = expected.blades[item.id] { try storeItem(item, field: item.bladeField, name: "SecondReinforceLevel", amount: value) }
        }
        let bytes = try changes.applying()
        try verifyRoundTrip(document, expected: expected, bytes: bytes)
        return bytes
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        var ids = ["progression", "inventory"]
        if document.items.contains(where: { $0.handleReinforcement != nil || $0.bladeReinforcement != nil }) {
            ids.append("weapons")
        }
        return ids.map {
            ["id": $0, "title": BackendFiles.localizedText("liesOfP.saveEditor." + $0, language)]
        }
    }

    /// Localized catalog entries are keyed by an exact, bounded native code
    /// (and, for assembled weapons, both parts). A missing translation in
    /// either locale invalidates the label. The fallback is intentionally
    /// human-readable and never returns a native code as a name or owner.
    private func itemNames(_ item: Item, language: String) -> (name: String, english: String) {
        func catalogComponent(_ code: String) -> Bool {
            !code.isEmpty && code.utf8.count <= 128 && code.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
            } && code.caseInsensitiveCompare("None") != .orderedSame
        }
        if catalogComponent(item.code) {
            let label: (en: String, chinese: String)?
            if item.weapon == true, let second = item.secondaryCode, catalogComponent(second) {
                label = LiesOfPSaveData.names(code: item.code, blade: second)
            } else if item.weapon == false {
                label = LiesOfPSaveData.names(code: item.code, blade: nil)
            } else { label = nil }
            if let label {
                return (language == "zh-CN" ? label.chinese : label.en, label.en)
            }
        }
        let ordinal = " #" + String(item.occurrence + 1)
        return (BackendFiles.localizedText("liesOfP.saveEditor.unknownItem", language) + ordinal,
                BackendFiles.localizedText("liesOfP.saveEditor.unknownItem", "en") + ordinal)
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        func text(_ key: String, _ locale: String? = nil) -> String {
            BackendFiles.localizedText("liesOfP.saveEditor." + key, locale ?? language)
        }
        func rangeObject(_ range: ClosedRange<Int>) -> SaveObject {
            ["min": range.lowerBound, "max": range.upperBound, "integer": true]
        }
        func reading(_ id: String, _ key: String, _ value: Int, warning: String,
                     bounds: ClosedRange<Int>? = nil) -> SaveObject {
            var result: SaveObject = ["id": id, "domain": "progression", "name": text(key), "englishName": text(key, "en"),
                "group": text("progression"), "groupId": "progression", "owner": text("progression"),
                "ownerId": "progression", "valueType": "integer", "value": value, "displayValue": String(value),
                "editable": bounds != nil, "operations": bounds == nil ? [String]() : ["set"],
                "choices": [SaveObject](), "warning": text(warning), "hasChildren": false]
            if let bounds { result["constraints"] = rangeObject(bounds) }
            return result
        }
        var result = [SaveObject]()
        let qualified = origin(document) != nil
        if let amount = document.level { result.append(reading("level", "level", amount,
            warning: qualified ? "levelFollowsInvestment" : "progressionReadOnly")) }
        if let amount = document.nextLevel { result.append(reading("nextLevel", "nextLevel", amount,
            warning: qualified ? "levelFollowsInvestment" : "progressionReadOnly")) }
        if let amount = document.humanity {
            let bounds = editingBounds(document, "humanity")?.1
            result.append(reading("humanity", "humanity", amount,
                                  warning: bounds == nil ? "progressionReadOnly" : "humanityWarning", bounds: bounds))
        }
        if let amount = document.humanityLevel { result.append(reading("humanityLevel", "humanityLevel", amount,
            warning: editingBounds(document, "humanity") == nil ? "progressionReadOnly" : "humanityWarning")) }
        for (kind, label) in Self.statNames {
            if let amount = document.stats["ELFirstStat::" + kind] {
                let id = "stat:" + kind
                let bounds = editingBounds(document, id)?.1
                result.append(reading(id, label, amount,
                                      warning: bounds == nil ? "progressionReadOnly" : "progressionWarning", bounds: bounds))
            }
        }
        for item in document.items {
            let name = itemNames(item, language: language)
            let bounds = item.countBounds
            var row: SaveObject = [
                "id": item.id, "domain": "inventory", "name": name.name, "englishName": name.english,
                "group": text("inventory"), "groupId": "inventory", "owner": name.name, "ownerId": item.id,
                "valueType": "integer", "value": item.count, "displayValue": String(item.count),
                "editable": bounds != nil, "operations": bounds == nil ? [String]() : ["set"], "choices": [SaveObject](),
                "warning": text(bounds == nil ? "itemReadOnly" : "countWarning"), "hasChildren": false
            ]
            if let bounds { row["constraints"] = rangeObject(bounds) }
            result.append(row)
            for (suffix, label, value, handle) in [("handle", "handleUpgrade", item.handleReinforcement, true),
                                                  ("blade", "weaponUpgrade", item.bladeReinforcement, false)] {
                guard let value else { continue }
                let id = item.id + ":reinforcement:" + suffix
                let bounds = weaponBounds(item, handle: handle)
                var row: SaveObject = ["id": id, "domain": "weapons",
                    "name": name.name + " · " + text(label), "englishName": name.english + " · " + text(label, "en"),
                    "group": text("weapons"), "groupId": "weapons", "owner": name.name, "ownerId": item.id,
                    "valueType": "integer", "value": value, "displayValue": String(value),
                    "editable": bounds != nil, "operations": bounds == nil ? [String]() : ["set"], "choices": [SaveObject](),
                    "warning": text(bounds == nil ? "upgradeReadOnly" : "upgradeWarning"), "hasChildren": false]
                if let bounds { row["constraints"] = rangeObject(bounds) }
                result.append(row)
            }
        }
        return result
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard operation == "set", let (old, bounds) = editingBounds(draft, entryID),
              let amount = BackendFiles.integer(value), bounds.contains(amount) else { throw invalidEdit(entryID) }
        draft.edited[entryID] = amount == old ? nil : amount
    }

    var batchPlanner: SaveBatchPlanner<Document>? {
        SaveBatchPlanner(snapshot: { $0 }) { baseline, inputs, _, language, _ in
            var draft = baseline
            var seen = Set<String>()
            for input in inputs {
                guard seen.insert(input.edit.id).inserted else { throw invalidEdit(input.edit.id) }
                try edit(&draft, entryID: input.edit.id, operation: input.edit.operation, value: input.edit.value)
            }
            let candidate = try proposal(draft)
            func effect(_ id: String, _ label: String, _ old: Int?, _ new: Int?) -> SaveEditEffect? {
                guard let old, let new, old != new else { return nil }
                return SaveEditEffect(id: id, name: BackendFiles.localizedText("liesOfP.saveEditor." + label, language),
                                      before: String(old), after: String(new))
            }
            var progressionEffects = [effect("level", "level", baseline.level, candidate.level),
                                      effect("nextLevel", "nextLevel", baseline.nextLevel, candidate.nextLevel)].compactMap { $0 }
            let results = inputs.map { input -> SaveEditResult in
                let id = input.edit.id
                guard let value = draft.edited[id] else { return SaveEditResult(edit: input.edit, after: nil, effects: []) }
                var effects = [SaveEditEffect]()
                if statKey(id) != nil {
                    effects = progressionEffects
                    progressionEffects.removeAll()
                } else if id == "humanity", let derived = effect("humanityLevel", "humanityLevel",
                    baseline.humanityLevel, candidate.humanityLevel) {
                    effects.append(derived)
                }
                return SaveEditResult(edit: input.edit, after: String(value), effects: effects)
            }
            return (draft, results)
        }
    }

    func validate(_ draft: Document) throws {
        let expected = try proposal(draft)
        if draft.edited.isEmpty { try verifyRoundTrip(draft, expected: expected, bytes: draft.archive.bytes) }
        else { _ = try encode(draft) }
    }

    private func verifyRoundTrip(_ draft: Document, expected: Proposal, bytes: Data) throws {
        let result = try decode(bytes)
        guard result.classCode == draft.classCode, result.level == expected.level, result.nextLevel == expected.nextLevel,
              result.humanity == expected.humanity, result.humanityLevel == expected.humanityLevel,
              result.stats == expected.stats, result.items.count == draft.items.count else {
            throw Self.problem("wrongMember", "An unrelated progression field changed during encoding.")
        }
        for (fresh, baseline) in zip(result.items, draft.items) {
            let handle = expected.handles[baseline.id] ?? baseline.handleReinforcement
            let blade = expected.blades[baseline.id] ?? baseline.bladeReinforcement
            let count = expected.counts[baseline.id] ?? baseline.count
            guard fresh.id == baseline.id, fresh.code == baseline.code,
                  fresh.secondaryCode == baseline.secondaryCode, fresh.weapon == baseline.weapon,
                  fresh.handleReinforcement == handle, fresh.bladeReinforcement == blade, fresh.count == count else {
                throw Self.problem("wrongMember", "An unrelated item field changed during encoding.")
            }
        }
    }

}

/// Core defaults an editor Apply to hot-capable; this pack never does. Keep
/// the forced flag through the shared transaction so it rechecks process
/// presence during installation, not just at command receipt.
enum LiesOfPSaveAdmission {
    static func parameters(_ command: String, _ params: SaveObject) throws -> SaveObject {
        var result = params
        if command == "save_editor_open", BackendFiles.integer(params["contract"]) != TrainerSaveEditorContract.version {
            throw WorkerFailure("save_editor_contract_unsupported", "host.saveEditor.unsupportedContract")
        }
        if command == "save_editor_apply" {
            if let raw = params["allowRunning"], saveBool(raw) == nil {
                throw WorkerFailure.invalid("Invalid allowRunning.")
            }
            result["allowRunning"] = false
        }
        return result
    }
}
