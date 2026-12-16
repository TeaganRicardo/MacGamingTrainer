import Foundation

/// The Dead Cells runtime overlay's versioned field layout
/// (backend/runtime/fields.py): observation order, kinds, bounds and the
/// operations that make a field editable. The 82-token receipt positions and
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

    var titleKey: String { "deadcells.field.\(id)" }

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

    /// Read-only area kill count derived from the receipt's enemy counters.
    static let areaKills = DeadCellsLiveField.integer("world", "areaKills", 2_147_483_647)

    /// EDITABLE: the fields a live_set or the worker may write, and the
    /// overlay operation each one carries (fields.py `_EFFECT_OPERATIONS`).
    static let editableOperations: [String: Int] = [
        "money": 1, "cells": 2, "debt": 3, "life": 4, "healings": 6,
        "tacticTier": 7, "brutalityTier": 8, "survivalTier": 9, "curseCounter": 10,
        "heroInfection": 11, "gameTimeS": 12, "stopGameTime": 13, "lifeLock": 14, "gameSpeed": 15,
        "unlimitedJumps": 121, "invincible": 125, "noSkillCooldowns": 127, "noKnockback": 128,
        "unlimitedFlasks": 126, "oneHitKills": 130, "invisible": 131, "rapidFire": 129,
        "infiniteGold": 136, "infiniteCells": 137, "infiniteAmmo": 134,
        "blueprintDropChance": 143, "scrollFragments": 48, "freeMovement": 144, "movementSpeed": 153,
        "damageMultiplier": 154, "cellsMultiplier": 155, "equipmentDropChance": 156,
        "extraFoodDropChance": 157, "extraGemDropChance": 158, "ignoreDoorConditions": 159,
        "extraJumps": 169, "revealHidden": 170,
    ]

    static let runeStateIDs = Set(runeState.map(\.id))
}
