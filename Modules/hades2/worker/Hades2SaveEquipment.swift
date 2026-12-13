import Foundation

/// A field is a semantic purchase or selector, never a writable pointer to its
/// display path. The save may omit a free aspect or carry a sparse tier set.
enum Hades2SaveEquipment {
    enum Kind: String {
        case weapon, aspect, aspectSelection, tool, toolSelection
        case familiar, familiarSelected, familiarUpgrade, familiarSelection
    }

    struct Field {
        let kind: Kind
        let key: String
        let parent: String
        var id: String { kind == .familiarSelection ? kind.rawValue : kind.rawValue + ":" + key }
        var entity: String? {
            switch kind {
            case .weapon, .aspect, .aspectSelection: "weapon:" + parent
            case .tool, .toolSelection: "tool:" + parent
            case .familiar, .familiarSelected, .familiarUpgrade: "familiar:" + parent
            case .familiarSelection: nil
            }
        }
        var path: [String] {
            switch kind {
            case .weapon, .aspect, .tool, .toolSelection: ["GameState", "WeaponsUnlocked", key]
            case .aspectSelection: ["GameState", "LastWeaponUpgradeName", key]
            case .familiar: ["GameState", "FamiliarsUnlocked", key]
            case .familiarUpgrade: ["GameState", "FamiliarUpgrades", key]
            case .familiarSelection, .familiarSelected: ["GameState", "EquippedFamiliar"]
            }
        }
        var limit: Int? {
            switch kind {
            case .aspect: 5
            case .tool: 2
            case .familiarUpgrade: 3
            default: nil
            }
        }
        var selector: Bool { kind == .aspectSelection || kind == .familiarSelection }
        var free: Bool { kind == .aspect && aspects[parent]!.first == key }
        init(_ kind: Kind, _ key: String, _ parent: String? = nil) {
            self.kind = kind
            self.key = key
            self.parent = parent ?? key
        }
    }

    static let aspects = Dictionary(uniqueKeysWithValues: weapons.map { ($0.name, $0.aspects) })
    static let upgrades = Dictionary(uniqueKeysWithValues: familiars.map { ($0.name, $0.upgrades) })
    static let fields: [Field] = {
        var result = [Field]()
        for (weapon, names) in weapons {
            result.append(Field(.weapon, weapon))
            result += names.map { Field(.aspect, $0, weapon) }
            result.append(Field(.aspectSelection, weapon))
        }
        for tool in tools { result += [Field(.tool, tool), Field(.toolSelection, tool)] }
        result += familiars.map { Field(.familiar, $0.name) }
        for pet in familiars {
            result.append(Field(.familiarSelected, pet.name))
            result += pet.upgrades.map { Field(.familiarUpgrade, $0, pet.name) }
        }
        result.append(Field(.familiarSelection, "EquippedFamiliar"))
        return result
    }()
    static let byID = Dictionary(uniqueKeysWithValues: fields.map { (Data($0.id.utf8), $0) })
    static func owns(_ id: String) -> Bool { byID[Data(id.utf8)] != nil }
    static let invalid = SaveFailure("invalid_request", "hades2.saveEditor.error.invalidMutation",
                                     "Invalid equipment entry, owner or value.")

    static func tiers(_ base: String, _ count: Int) -> [String] {
        [base] + (2...count).map { base + String($0) }
    }

    static func same(_ lhs: Any, _ rhs: Any) -> Bool {
        if let text = lhs as? String, let other = rhs as? String { return text.utf8.elementsEqual(other.utf8) }
        return saveBool(lhs) == saveBool(rhs) && (lhs as! NSObject).isEqual(rhs)
    }

    struct Edit {
        let field: Field
        let value: Any
        var id: String { field.id }

        init(_ row: SaveObject, _ operation: String?, _ input: Any?) throws {
            guard let field = byID[Data((row["id"] as! String).utf8)],
                  row["editable"] as? Bool == true, operation == (field.selector ? "setEnum" : "set") else {
                throw invalid
            }
            self.field = field
            if field.selector {
                guard let text = input as? String,
                      (row["choices"] as! [String]).contains(where: { $0.utf8.elementsEqual(text.utf8) }) else { throw invalid }
                value = text
            } else if let limit = field.limit {
                guard let rank = BackendFiles.integer(input), (0...limit).contains(rank) else { throw invalid }
                value = rank
            } else {
                guard let flag = saveBool(input) else { throw invalid }
                value = flag
            }
        }
    }
}

extension LuaValue {
    func equipmentTable(_ name: String) throws -> LuaValue {
        guard let value = try child(name), !value.isNil else { return .table(array: 0, entries: []) }
        guard case .table = value else { throw Lookup.unsupported }
        return value
    }

    /// Lua treats both zero and empty strings as true.
    var isPurchased: Bool {
        switch self {
        case .null, .boolean(false): false
        default: true
        }
    }

    func membership(_ key: String) throws -> Bool { try child(key)?.isPurchased == true }

    func selectedEquipment(_ key: String) throws -> Any {
        switch try child(key) {
        case nil, .null: return ""
        case .string(let bytes): return String(decoding: bytes, as: UTF8.self)
        case .table: return NSNull()
        case .boolean(let value): return value
        case .number(let bits):
            let number = Double(bitPattern: bits)
            guard number.isFinite else { throw Lookup.unsupported }
            return number
        }
    }
}

extension Hades2SaveEquipment {
    /// A single pass per owner instead of scanning the purchase history
    /// for each tier of each field. Keep presence separate from truth.
    struct Markers {
        private var flags = [Data: Bool]()
        private var duplicates = Set<Data>()

        init(_ owner: LuaValue) {
            for (key, value) in owner.entries {
                guard case .string(let bytes) = key else { continue }
                if flags.updateValue(value.isPurchased, forKey: bytes) != nil { duplicates.insert(bytes) }
            }
        }

        func flag(_ key: String) throws -> Bool? {
            let bytes = Data(key.utf8)
            guard !duplicates.contains(bytes) else { throw LuaValue.Lookup.ambiguous }
            return flags[bytes]
        }

        func membership(_ key: String) throws -> Bool { try flag(key) == true }

        func aspectRank(_ aspect: String, weapon: String) throws -> Int {
            let owned = try membership(weapon)
            let base = try Hades2SaveEquipment.aspects[weapon]!.first == aspect ? owned : membership(aspect)
            // The game counts purchased tier keys by presence, even explicit false.
            let count = try (2...5).filter { try flag(aspect + String($0)) != nil }.count
            return base || count > 0 ? 1 + count : 0
        }
    }
}
