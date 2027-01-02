import CoreFoundation
import Foundation

/// The Dead Cells runtime overlay's versioned field layout
/// (tools/overlay_fields.py): observation order, kinds, bounds and the
/// fields presented as editable. The 82-token receipt positions and
/// the worker's live rows both depend on this exact order.
enum DeadCellsLiveFieldKind: String {
    case integer, number, boolean
}

enum DeadCellsLiveBound: Equatable {
    case integer(Int)
    case number(Double)

    var json: Any {
        switch self {
        case .integer(let value): return value
        case .number(let value): return value
        }
    }
}

struct DeadCellsLiveField: Equatable {
    let id: String
    let category: String
    let kind: DeadCellsLiveFieldKind
    let minimum: DeadCellsLiveBound?
    let maximum: DeadCellsLiveBound?

    var titleKey: String {
        switch id {
        case "lifeLock": "host.control.infiniteHealth"
        case "damageMultiplier", "gameSpeed", "movementSpeed", "infiniteAmmo":
            "host.control.\(id)"
        default: "deadcells.field.\(id)"
        }
    }

    static func integer(_ category: String, _ id: String, _ maximum: Int, _ minimum: Int = 0) -> Self {
        Self(id: id, category: category, kind: .integer, minimum: .integer(minimum), maximum: .integer(maximum))
    }

    static func number(_ category: String, _ id: String, _ minimum: Double, _ maximum: Double) -> Self {
        Self(id: id, category: category, kind: .number, minimum: .number(minimum), maximum: .number(maximum))
    }

    static func boolean(_ category: String, _ id: String) -> Self {
        Self(id: id, category: category, kind: .boolean, minimum: nil, maximum: nil)
    }
}

enum DeadCellsLiveFields {
    static let permanentRunes = ["LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey"]
    static let runeStatusKeys = ["available", "owned", "active"]
    static let equipmentSlots = ["weapon1", "weapon2", "skill1", "skill2", "amulet", "backpack"]

    static let progression: [DeadCellsLiveField] = [
        .integer("progression", "bossStemCells", 5),
        .integer("progression", "forgeInvestedPlus", 99_999),
        .integer("progression", "forgeInvestedPlusPlus", 99_999),
        .integer("progression", "forgeInvestedS", 99_999),
        .integer("progression", "recyclingLevel", 2),
        .integer("progression", "goldReservesLevel", 5),
    ]

    static let runeState: [DeadCellsLiveField] = [
        .integer("progression", "runeProfileGeneration", 2_147_483_647),
    ] + permanentRunes.flatMap { rune in
        runeStatusKeys.map { key in .boolean("progression", "\(rune).\(key)") }
    }

    /// FIELDS: the 60 receipt fields in wire order.
    static let fields: [DeadCellsLiveField] = [
        .integer("resources", "money", 99_999_999),
        .integer("resources", "cells", 99_999),
        .integer("resources", "debt", 99_999_999),
        .integer("combat", "life", 99_999_999, 1),
        .integer("combat", "maxLife", 99_999_999, 1),
        .integer("combat", "healings", 99),
        .integer("combat", "tacticTier", 75, 1),
        .integer("combat", "brutalityTier", 75, 1),
        .integer("combat", "survivalTier", 75, 1),
        .integer("world", "curseCounter", 99_999),
        .number("world", "heroInfection", 0, 500),
        .number("world", "gameTimeS", 0, 604_800),
        .boolean("world", "stopGameTime"),
        .boolean("combat", "lifeLock"),
        .number("world", "gameSpeed", 0.25, 3),
        .boolean("world", "noMalaise"),
        .boolean("world", "unlimitedJumps"),
        .boolean("combat", "invincible"),
        .boolean("combat", "noSkillCooldowns"),
        .boolean("combat", "noKnockback"),
        .boolean("combat", "unlimitedFlasks"),
        .boolean("combat", "oneHitKills"),
        .boolean("combat", "invisible"),
        .boolean("combat", "rapidFire"),
        .boolean("resources", "infiniteGold"),
        .boolean("resources", "infiniteCells"),
        .boolean("combat", "infiniteAmmo"),
    ] + progression + runeState + [
        .integer("world", "blueprintDropChance", 100, -1),
        .integer("world", "scrollFragments", 3),
        .integer("world", "activeBossCells", 5),
        .boolean("world", "freeMovement"),
        .number("world", "movementSpeed", 0.25, 3),
        .number("combat", "damageMultiplier", 0.25, 3),
        .integer("resources", "cellsMultiplier", 20, 1),
        .integer("world", "equipmentDropChance", 100, -1),
        .integer("world", "extraFoodDropChance", 100, -1),
        .integer("world", "extraGemDropChance", 100, -1),
        .boolean("world", "ignoreDoorConditions"),
        .integer("world", "extraJumps", 99),
        .boolean("world", "revealHidden"),
        .boolean("world", "extraJumpsOverridden"),
    ]

    /// The area's kills: its enemy total minus its remaining counter. Written by its own
    /// operation, which is bound to the scene.
    static let areaKills = DeadCellsLiveField.integer("world", "areaKills", 2_147_483_647)

    /// overlay_fields.py EDITABLE: the overlay operation each editable live field writes.
    static let editableOperations: [String: Int32] = [
        "money": 1, "cells": 2, "debt": 3, "life": 4, "maxLife": 5, "healings": 6,
        "tacticTier": 7, "brutalityTier": 8, "survivalTier": 9, "curseCounter": 10,
        "heroInfection": 11, "gameTimeS": 12, "stopGameTime": 13, "lifeLock": 14, "gameSpeed": 15,
        "unlimitedJumps": 121, "invincible": 125, "noSkillCooldowns": 127, "noKnockback": 128,
        "unlimitedFlasks": 126, "oneHitKills": 130, "invisible": 131, "rapidFire": 129,
        "infiniteGold": 136, "infiniteCells": 137, "infiniteAmmo": 134,
        "blueprintDropChance": 143, "scrollFragments": 48, "freeMovement": 144, "movementSpeed": 153,
        "damageMultiplier": 154, "cellsMultiplier": 155, "equipmentDropChance": 156,
        "extraFoodDropChance": 157, "extraGemDropChance": 158, "ignoreDoorConditions": 159,
        "extraJumps": 169, "revealHidden": 170,
        "bossStemCells": 28, "forgeInvestedPlus": 29, "forgeInvestedPlusPlus": 30, "forgeInvestedS": 31,
        "recyclingLevel": 32, "goldReservesLevel": 33, "activeBossCells": 49,
    ]
    static let editableFields = Set(editableOperations.keys)

    // Native ordinary metric edits acquire the value owner reported by the
    // preceding ready receipt, never merely the current numeric run ID.
    // The owner also covers the loaded profile, which holds the saved values.
    static let profileEdits = Set(["activeBossCells"] + progression.map(\.id))
    static let metricOwnerFields: Set<String> = Set(["life", "maxLife", "cells", "money", "healings", "gameTimeS", "extraJumps", "heroInfection"]
                                                  + DeadCellsMetricLocks.runFields).union(profileEdits)

    static func metricOwner(_ token: String) -> Int32? {
        let parts = token.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "O", let owner = Int32(parts[1]), owner > 0,
              String(owner) == parts[1] else { return nil }
        return owner
    }

    static let runeStateIDs = Set(runeState.map(\.id))

    static let replaceableSlots: Set<String> = ["weapon1", "weapon2", "skill1", "skill2", "backpack"]

    /// Boolean settings the overlay's APPLY_PREFERENCES mask carries, in bit order.
    static let preferenceFlags = [
        "stopGameTime", "lifeLock", "noMalaise", "unlimitedJumps", "invincible", "noSkillCooldowns",
        "noKnockback", "unlimitedFlasks", "oneHitKills", "invisible", "rapidFire", "infiniteGold",
        "infiniteCells", "infiniteAmmo", "freeMovement", "ignoreDoorConditions", "revealHidden",
    ]
    /// APPLY_PREFERENCES multiplier slots, in packed wire order.
    static let preferenceMultipliers = ["gameSpeed", "movementSpeed", "damageMultiplier"]
    static let lootChances = ["equipmentDropChance", "extraFoodDropChance", "extraGemDropChance"]
    static let dropChances = lootChances + ["blueprintDropChance"]

    /// Pinned ordinary gear and outfit blueprints the discovery action may reveal.
    static let discoverableGearBlueprints = [
        "Anathema", "BarrelLauncher", "CupidityDagger", "HeavyAxe", "IceShield", "Misericord",
        "MoneyShooter", "OilSword", "SpikedBoots", "Tombstone", "Whip",
    ]
    static let discoverableOutfitBlueprints = [
        "GuillainThief", "PrisonerCrossbowMan", "PrisonerKamikaze", "PrisonerSkeleton",
    ]
    static let discoverableBlueprints = discoverableGearBlueprints + discoverableOutfitBlueprints
}

extension DeadCellsLiveBound {
    var integer: Int? {
        if case .integer(let value) = self { return value }
        return nil
    }

    var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

/// The 82 base tokens retain their positions. The marked trailer is required
/// to confirm any lock. A legacy observation never implies a released lock.
enum DeadCellsMetricLocks {
    static let runFields = ["brutalityTier", "tacticTier", "survivalTier", "curseCounter", "scrollFragments"]
    static let factors = ["movementSpeed", "damageMultiplier", "cellsMultiplier"]
    static let fields = runFields + factors

    // 0 = off. Active targets store the field's wire value + 1, so an
    // explicit zero and a pinned 100% both remain distinguishable.
    static func decode(_ token: String) -> [String: Int]? {
        let parts = token.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == fields.count + 1, parts.first == "L" else { return nil }
        var values: [String: Int] = [:]
        for (index, key) in fields.enumerated() {
            let part = parts[index + 1]
            guard let encoded = Int(part), encoded >= 0, String(encoded) == part,
                  let field = DeadCellsLiveFields.fields.first(where: { $0.id == key }),
                  let minimum = wire(key, field.minimum?.json), let maximum = wire(key, field.maximum?.json),
                  encoded == 0 || (minimum...maximum).contains(encoded - 1) else { return nil }
            values[key] = encoded
        }
        return values
    }

    static func scale(_ field: String) -> Int {
        field == "movementSpeed" || field == "damageMultiplier" ? 100 : 1
    }

    static func wire(_ field: String, _ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        let scaled = (value.doubleValue * Double(scale(field))).rounded(.toNearestOrEven)
        return Int(exactly: scaled)
    }
}
