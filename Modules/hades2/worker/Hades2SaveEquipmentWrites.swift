import Foundation

extension Hades2SaveEquipment {
    /// Current membership and the purchase ledger are deliberately distinct.
    /// A downgrade removes tiers but never erases their first purchase.
    struct Purchases {
        var state: LuaValue
        var raw = Hades2SaveAdvanced.RawPaths()

        mutating func mark(_ key: String, _ value: Bool, pet: Bool = false) throws {
            let owner = pet ? "FamiliarUpgrades" : "WeaponsUnlocked"
            try raw.check(["GameState", owner, key])
            try raw.check(["GameState", "WorldUpgrades", key])
            var current = try state.equipmentTable(owner)
            var world = try state.equipmentTable("WorldUpgrades")
            var history = try state.equipmentTable("WorldUpgradesAdded")
            _ = try history.child(key) // Revocation resolves the ledger even when the key is not purchased.
            let free = !pet && (key == "WeaponStaffSwing" || weapons.contains { $0.aspects.first == key })
            let purchased = try world.membership(key) || (!free && current.membership(key))
            try current.assign(key, value ? .boolean(true) : nil)
            try world.assign(key, value ? .boolean(true) : nil)
            if value || purchased {
                try raw.check(["GameState", "WorldUpgradesAdded", key])
                try history.assign(key, .boolean(true))
            }
            try state.assign(owner, current)
            try state.assign("WorldUpgrades", world)
            try state.assign("WorldUpgradesAdded", history)
        }

        mutating func set(_ owner: String, _ key: String, _ value: LuaValue?) throws {
            try raw.check(["GameState", owner, key])
            var table = try state.equipmentTable(owner)
            try table.assign(key, value)
            try state.assign(owner, table)
        }

        mutating func setAspect(_ name: String, _ weapon: String, _ rank: Int) throws {
            for (i, key) in tiers(name, 5).enumerated() {
                // A free aspect needs no purchase. Higher ranks also require its unlock bit.
                if i == 0, aspects[weapon]!.first == name, rank > 0 {
                    if rank > 1 { try set("WeaponsUnlocked", key, .boolean(true)) }
                } else {
                    try mark(key, i < rank)
                }
            }
        }

        mutating func revoke(_ weapon: String) throws {
            try mark(weapon, false)
            for key in aspects[weapon]! { try setAspect(key, weapon, 0) }
            try set("LastWeaponUpgradeName", weapon, nil)
        }

        mutating func setUpgrade(_ upgrade: String, _ rank: Int) throws {
            for (i, key) in tiers(upgrade, 3).enumerated() { try mark(key, i < rank, pet: true) }
        }

        mutating func apply(_ edit: Edit) throws {
            let field = edit.field, value = edit.value
            let key = field.key, parent = field.parent
            switch field.kind {
            case .weapon:
                if value as! Bool { try mark(key, true) }
                else { try revoke(key) }
            case .aspect:
                let level = value as! Int
                try raw.check(["GameState", "WeaponsUnlocked", parent])
                if field.free, level == 0 { return try revoke(parent) }
                if level > 0, try !state.equipmentTable("WeaponsUnlocked").membership(parent) { try mark(parent, true) }
                try setAspect(key, parent, level)
                if level == 0 {
                    var selections = try state.equipmentTable("LastWeaponUpgradeName")
                    if try selections.child(parent)?.text == key { try selections.assign(parent, nil) }
                    try state.assign("LastWeaponUpgradeName", selections)
                }
            case .aspectSelection:
                let selected = value as! String
                try set("LastWeaponUpgradeName", key, selected.isEmpty ? nil : .string(Data(selected.utf8)))
                if !selected.isEmpty {
                    try raw.check(["GameState", "WeaponsUnlocked", key])
                    if try !state.equipmentTable("WeaponsUnlocked").membership(key) { try mark(key, true) }
                    let rank = try Markers(state.equipmentTable("WeaponsUnlocked")).aspectRank(selected, weapon: key)
                    try setAspect(selected, key, max(1, rank))
                }
            case .tool:
                let level = value as! Int
                try mark(key, level >= 1)
                try mark(key + "2", level == 2)
            case .toolSelection: throw invalid
            case .familiar:
                let owned = value as! Bool
                try set("FamiliarsUnlocked", key, owned ? .boolean(true) : nil)
                if !owned {
                    if try state.child("EquippedFamiliar")?.text == key { try state.assign("EquippedFamiliar", nil) }
                    if try state.child("FamiliarUpgrades")?.isNil == false {
                        for upgrade in upgrades[key]! { try setUpgrade(upgrade, 0) }
                    }
                }
            case .familiarUpgrade:
                let rank = value as! Int
                try setUpgrade(key, rank)
                if rank > 0 { try set("FamiliarsUnlocked", parent, .boolean(true)) }
            case .familiarSelected, .familiarSelection:
                try raw.check(["GameState", "EquippedFamiliar"])
                let selected: String
                if field.kind == .familiarSelected {
                    if value as! Bool { selected = key }
                    else if try state.child("EquippedFamiliar")?.text == key { selected = "" }
                    else { return }
                } else { selected = value as! String }
                if !selected.isEmpty { try set("FamiliarsUnlocked", selected, .boolean(true)) }
                try state.assign("EquippedFamiliar", selected.isEmpty ? nil : .string(Data(selected.utf8)))
            }
        }
    }
}
