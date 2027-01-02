import Foundation

/// The Steam save editor is independent of live effects and only edits an
/// explicitly selected physical account/slot.
struct DemonicMahjongSaveCodec: SaveEditorCodec {
    let requiresVersionedOpen = true
    let permitsRunningEdits = false
    let pinsTargetContents = true

    private static let currencies = ["merit": "lowTokenCount", "essence": "premiumTokenCount"]
    private static let format = 9
    private static let currencyBounds = 0...Int(Int32.max)
    private let owner: SaveKey?
    private let inventoryCatalog: DemonicMahjongSavedInventory.Catalog?
    private let itemNames: DemonicMahjongInventory.NameTerms

    init(catalog: DemonicMahjongSavedInventory.Catalog? = nil, itemNames: DemonicMahjongInventory.NameTerms = [:]) {
        owner = nil
        inventoryCatalog = catalog
        self.itemNames = itemNames
    }
    private init(owner: SaveKey, catalog: DemonicMahjongSavedInventory.Catalog?, itemNames: DemonicMahjongInventory.NameTerms) {
        self.owner = owner
        inventoryCatalog = catalog
        self.itemNames = itemNames
    }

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
        return Self(owner: source, catalog: inventoryCatalog, itemNames: itemNames)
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
        catch { return SaveFailure.value("Unreadable profile slot.") }
    }

    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure? {
        guard let file, acceptsTarget(file.key) else { return SaveFailure.value("Choose a physical Steam slot.") }
        return sourceProblem(file)
    }

    enum RoleField: String, CaseIterable {
        case level, activeSkillLevel, passiveSkillLevel, relicPoolEnable, exclusiveRelicPoolEnable
        var bounds: ClosedRange<Int>? {
            switch self {
            case .level: 1...7
            case .activeSkillLevel, .passiveSkillLevel: 1...3
            default: nil
            }
        }
    }

    struct Role {
        let id: Int
        let fields: [RoleField: Int]
        var owner: String { "role:\(id)" }
        func entry(_ field: RoleField) -> String { owner + ":" + field.rawValue }
    }

    // Exact full-edition 0.2.75 payload price sequence, excluding the
    // special repeatable exchange and figurine-ban catalogs.
    private static let talentPrices: [Int: [Int]] = [
        10: [500, 1000], 100: [500], 110: [500, 1000, 1500], 121: [200], 122: [400, 400, 400, 400],
        130: [1500, 500, 1000, 1500], 150: [200, 500, 1000, 1500],
        160: [500, 1000], 200: [200, 400, 1000, 1500], 210: [200, 400, 1000, 1500],
        211: [200, 500, 1000, 1500], 212: [300, 1000], 220: [300, 1000, 1500],
        230: [300, 1000, 1500, 2000], 240: [500, 8000], 250: [200, 500, 1000, 1500],
        300: [800, 1500], 311: [1000, 1500], 320: [800, 1200],
    ]

    struct Talent {
        let id: Int
        let levelSlot: Int
        let costSlot: Int
        let prices: [Int]
        var owner: String { "talent:\(id)" }
        func cost(at level: Int) -> Int { prices.prefix(level).reduce(0, +) }
    }

    struct Document {
        var storage: LosslessJSONScalars
        let currencySlots: [String: Int]
        let roles: [Role]
        let talents: [Talent]
        let inventory: [DemonicMahjongSavedInventory.Entry]
    }

    func decode(_ bytes: Data) throws -> Document {
        let storage = try LosslessJSONScalars(bytes, requireUniqueFields: true)
        func integer(_ record: SaveObject, _ key: String) -> (Int, Int)? {
            guard let slot = record[key] as? Int, let value = BackendFiles.integer(storage[slot]) else { return nil }
            return (slot, value)
        }
        guard let root = storage.root as? SaveObject, integer(root, "Version")?.1 == Self.format,
              let account = root["AccountGameData"] as? SaveObject,
              let currency = account["currency"] as? SaveObject else {
            throw SaveFailure.value("Unsupported Demonic Mahjong save format.")
        }
        var slots = [String: Int]()
        for (id, key) in Self.currencies {
            guard let (slot, value) = integer(currency, key), Self.currencyBounds.contains(value) else {
                throw SaveFailure.value("Unsupported profile currency field.")
            }
            slots[id] = slot
        }
        // Current owned roles live in the account's achievements record.
        // The top-level CharacterData and collection arrays are not authority.
        // An absent/unrecognized role collection never blocks currency edits.
        func ownedRoles() -> [Role] {
            guard let achievements = account["achievements"] as? SaveObject,
                  let records = achievements["ownedRoleSet"] as? [SaveObject] else { return [] }
            var roles = [Role](), seen = Set<Int>()
            for record in records {
                guard let (_, id) = integer(record, "CharacterID"), id > 0, id <= Int(Int32.max),
                      seen.insert(id).inserted else { return [] }
                var fields = [RoleField: Int]()
                for field in RoleField.allCases {
                    if let bounds = field.bounds {
                        guard let (slot, value) = integer(record, field.rawValue), bounds.contains(value) else { return [] }
                        fields[field] = slot
                    } else {
                        guard let slot = record[field.rawValue] as? Int, saveBool(storage[slot]) != nil else { return [] }
                        fields[field] = slot
                    }
                }
                roles.append(Role(id: id, fields: fields))
            }
            return roles
        }
        func savedTalents() -> [Talent] {
            guard let records = root["TalentList"] as? [SaveObject] else { return [] }
            var result = [Talent](), seen = Set<Int>()
            for record in records {
                guard let (_, id) = integer(record, "type"), let prices = Self.talentPrices[id] else { continue }
                guard seen.insert(id).inserted else { return [] }
                guard let (levelSlot, level) = integer(record, "Level"), (0...prices.count).contains(level),
                      let (costSlot, cost) = integer(record, "tokenCost"), cost == prices.prefix(level).reduce(0, +),
                      let flag = record["needShowUnlock"] as? Int, saveBool(storage[flag]) != nil else { continue }
                result.append(Talent(id: id, levelSlot: levelSlot, costSlot: costSlot, prices: prices))
            }
            return result
        }
        return Document(storage: storage, currencySlots: slots, roles: ownedRoles(), talents: savedTalents(),
                        inventory: DemonicMahjongSavedInventory.entries(root: root, storage: storage, catalog: inventoryCatalog))
    }

    func encode(_ document: Document) throws -> Data { document.storage.encoded() }

    private struct Entry {
        let id: String
        let slot: Int
        let bounds: ClosedRange<Int>
        let role: Role?
        let field: RoleField?
        let talent: Talent?
        var inventory: DemonicMahjongSavedInventory.Entry? = nil
        var offset: Int { inventory?.offset ?? 0 }
    }

    private func entries(_ document: Document) -> [Entry] {
        let currencies = ["merit", "essence"].map {
            Entry(id: $0, slot: document.currencySlots[$0]!, bounds: Self.currencyBounds, role: nil, field: nil, talent: nil)
        }
        return currencies + document.roles.flatMap { role in
            RoleField.allCases.compactMap { field in
                guard let bounds = field.bounds else { return nil }
                return Entry(id: role.entry(field), slot: role.fields[field]!, bounds: bounds, role: role, field: field, talent: nil)
            }
        } + document.talents.map {
            Entry(id: $0.owner + ":level", slot: $0.levelSlot, bounds: 0...$0.prices.count,
                  role: nil, field: nil, talent: $0)
        } + document.inventory.map {
            Entry(id: $0.id, slot: $0.slot, bounds: $0.bounds,
                  role: nil, field: nil, talent: nil, inventory: $0)
        }
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        var domains = ["progression"]
        if !document.roles.isEmpty { domains.append("characters") }
        if !document.talents.isEmpty { domains.append("talents") }
        if !document.inventory.isEmpty { domains.append("runInventory") }
        return domains.map { ["id": $0, "title": label($0, language)] }
    }

    func rows(_ document: Document, language: String) -> [SaveObject] {
        entries(document).map { entry in
            let raw = BackendFiles.integer(document.storage[entry.slot])!
            let value = raw + entry.offset
            let domain = entry.inventory != nil ? "runInventory" : entry.talent != nil ? "talents" : entry.role == nil ? "progression" : "characters"
            func name(_ language: String) -> String {
                if let inventory = entry.inventory { return BackendFiles.localizedText(inventory.titleKey(), language) }
                if entry.talent != nil { return label("talentLevel", language) }
                if let field = entry.field { return label(field.rawValue, language) }
                return BackendFiles.localizedText("demonicMahjong.control." + entry.id, language)
            }
            let title = label(domain, language)
            let ownerName = entry.role.map { role in
                BackendFiles.localizedTextIfPresent("demonicMahjong.saveEditor.role." + String(role.id), language)
                    ?? label("characterID", language, [String(role.id)])
            } ?? entry.talent.map { label("talent." + String($0.id), language) }
                ?? entry.inventory.map { $0.ownerName(raw: raw, language: language, names: itemNames) } ?? title
            let warning = entry.inventory != nil ? "inventoryWarning" : entry.talent != nil ? "talentWarning" : entry.field == .level ? "levelWarning"
                : (entry.role == nil ? "currencyWarning" : "skillWarning")
            return [
                "id": entry.id, "name": name(language), "englishName": name("en"), "domain": domain,
                "group": title, "groupId": domain, "owner": ownerName,
                "ownerId": entry.role?.owner ?? entry.talent?.owner ?? entry.inventory?.owner ?? "profileCurrency", "valueType": "integer", "value": value,
                "displayValue": String(value), "editable": true, "operations": ["set"], "choices": [SaveObject](),
                "constraints": ["min": entry.bounds.lowerBound, "max": entry.bounds.upperBound, "integer": true],
                "warning": label(warning, language), "hasChildren": false,
            ]
        }
    }

    private func replace(_ document: inout Document, _ slot: Int, _ value: NSNumber) {
        if document.storage[slot] != value { document.storage.replace(slot, with: value) }
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        guard operation == "set", let entry = entries(draft).first(where: { $0.id == entryID }),
              let amount = BackendFiles.integer(value), entry.bounds.contains(amount) else {
            throw SaveFailure.value("Unsupported profile progression edit.")
        }
        if let role = entry.role, entry.field == .level {
            let old = BackendFiles.integer(draft.storage[entry.slot])!
            // CharacterLevelUp in this build applies only the milestone it
            // reaches. Apply every crossed milestone, in either direction,
            // rather than skipping intermediate unlocked pools/skills.
            let milestones: [(Int, RoleField, NSNumber, NSNumber)] = [
                (2, .relicPoolEnable, NSNumber(value: true), NSNumber(value: false)),
                (3, .activeSkillLevel, NSNumber(value: 2), NSNumber(value: 1)),
                (4, .passiveSkillLevel, NSNumber(value: 2), NSNumber(value: 1)),
                (5, .exclusiveRelicPoolEnable, NSNumber(value: true), NSNumber(value: false)),
                (6, .activeSkillLevel, NSNumber(value: 3), NSNumber(value: 2)),
                (7, .passiveSkillLevel, NSNumber(value: 3), NSNumber(value: 2)),
            ]
            for (level, field, higher, lower) in amount >= old ? milestones : Array(milestones.reversed()) {
                if old < level && level <= amount { replace(&draft, role.fields[field]!, higher) }
                else if amount < level && level <= old { replace(&draft, role.fields[field]!, lower) }
            }
        }
        if let talent = entry.talent {
            // Existing native SaveTalentData(type,level,price) changes the
            // level and cumulative tokenCost together, not the unlock-VFX flag.
            replace(&draft, talent.costSlot, NSNumber(value: talent.cost(at: amount)))
        }
        replace(&draft, entry.slot, NSNumber(value: amount - entry.offset))
    }

    var batchPlanner: SaveBatchPlanner<Document>? {
        SaveBatchPlanner(snapshot: { $0 }) { baseline, inputs, _, language, _ in
            let entries = Dictionary(uniqueKeysWithValues: self.entries(baseline).map { ($0.id, $0) })
            guard inputs.allSatisfy({ entries[$0.edit.id] != nil }) else { throw SaveFailure.value("Unknown profile entry.") }
            // Explicit skill edits override a level milestone in the same
            // batch, independent of the order in which the user staged them.
            let ordered = inputs.filter { entries[$0.edit.id]!.field == .level }
                + inputs.filter { entries[$0.edit.id]!.field != .level }
            var draft = baseline
            var changed = Set<String>()
            for input in ordered {
                let entry = entries[input.edit.id]!
                let old = draft.storage[entry.slot]
                try edit(&draft, entryID: input.edit.id, operation: input.edit.operation, value: input.edit.value)
                if old != draft.storage[entry.slot] { changed.insert(input.edit.id) }
            }
            let results = inputs.map { input -> SaveEditResult in
                let entry = entries[input.edit.id]!
                guard changed.contains(entry.id) else {
                    return .init(edit: input.edit, after: nil, effects: [])
                }
                var effects = [SaveEditEffect]()
                if let role = entry.role, entry.field == .level {
                    for field in RoleField.allCases where field != .level && !changed.contains(role.entry(field)) {
                        let slot = role.fields[field]!
                        let old = baseline.storage[slot]!, new = draft.storage[slot]!
                        if old != new {
                            let before = field.bounds == nil ? String(old.boolValue) : old.stringValue
                            let after = field.bounds == nil ? String(new.boolValue) : new.stringValue
                            effects.append(.init(id: role.entry(field), name: label(field.rawValue, language), before: before, after: after))
                        }
                    }
                }
                if let talent = entry.talent {
                    let before = baseline.storage[talent.costSlot]!.stringValue
                    let after = draft.storage[talent.costSlot]!.stringValue
                    if before != after {
                        effects.append(.init(id: talent.owner + ":tokenCost", name: label("talentCost", language), before: before, after: after))
                    }
                }
                let after = BackendFiles.integer(draft.storage[entry.slot])! + entry.offset
                return .init(edit: input.edit, after: String(after), effects: effects)
            }
            return (draft, results)
        }
    }

    private func label(_ name: String, _ language: String, _ arguments: [String] = []) -> String {
        BackendFiles.localizedText("demonicMahjong.saveEditor." + name, language, arguments)
    }
}

/// The Save Manager and editor use the same declared physical slot set.
struct DemonicMahjongSaveProvider: SaveProvider {
    func resolve(roots: [String: URL], declared: [SaveFile]) throws -> [SaveKey] {
        declared.map(\.key).filter(DemonicMahjongSaveCodec.isSlot)
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        let codec = DemonicMahjongSaveCodec()
        let saves = files.compactMap { file -> [String]? in
            guard let save = try? codec.decode(file.data()) else { return nil }
            let amounts = ["merit", "essence"].compactMap { id in
                save.currencySlots[id].flatMap { BackendFiles.integer(save.storage[$0]) }.map(saveAmount)
            }
            return amounts.count == 2 ? [file.url.deletingPathExtension().lastPathComponent] + amounts : nil
        }
        return saveDescription(createdAt: createdAt) { language in
            saves.map { BackendFiles.localizedText("demonicMahjong.saveEditor.backup", language, $0) }
        }
    }
}
