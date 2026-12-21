"""Independent fixtures for the Swift full live observation and catalog payload.

Hand-transcribed from the versioned overlay contract (fields.py) and the
adapter's live payload shape; no legacy Dead Cells backend module is imported.
The portable lane drives decoded CastleDB tables; macOS also reads a PAK."""

MGT_PLATFORM = "both"

import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[3]
WORKER = ROOT / "Modules/deadcells/worker"
WORKSHOP = WORKER / "Workshop"
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]
from offline_contract import translations_mo  # noqa: E402
from offline_xctest import run_offline_xctest  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402

PROJECTION = r"""
import Foundation

func projectObservation(_ input: [String: Any], catalog: DeadCellsLiveCatalog) -> [String: Any] {
    let pid = Int32(input["pid"] as! Int)
    var presenter = DeadCellsLivePresenter()
    var steps = [[String: Any]]()
    for step in input["steps"] as! [[String: Any]] {
        if step["reset"] as? Bool == true {
            presenter.reset()
            steps.append(["reset": true])
            continue
        }
        let tokens = (step["receipt"] as! String)
            .split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
        let sequence = UInt64(step["sequence"] as! Int)
        guard var observation = DeadCellsLiveObservation(tokens: tokens, sequence: sequence) else {
            steps.append(["observation": NSNull(), "payload": NSNull()])
            continue
        }
        if let ids = step["blueprintDiscovery"] as? [String] { observation.blueprintDiscovery = ids }
        let payload = presenter.confirmed(observation, pid: pid, catalog: catalog)
        steps.append([
            "outcome": observation.outcome, "detail": observation.detail,
            "observation": observation.confirmedJSON(pid: pid).map { $0 as Any } ?? NSNull(),
            "payload": payload.map { $0 as Any } ?? NSNull(),
        ])
    }
    let fields: [[Any]] = DeadCellsLiveFields.fields.map { field in
        [field.id, field.category, field.kind.rawValue,
         field.minimum.map { $0.json } ?? NSNull(), field.maximum.map { $0.json } ?? NSNull()]
    }
    let areaKills: [Any] = [
        DeadCellsLiveFields.areaKills.id, DeadCellsLiveFields.areaKills.category,
        DeadCellsLiveFields.areaKills.kind.rawValue, DeadCellsLiveFields.areaKills.minimum!.json,
        DeadCellsLiveFields.areaKills.maximum!.json,
    ]
    return ["fields": fields, "areaKills": areaKills, "editable": DeadCellsLiveFields.editableFields.sorted(),
            "steps": steps]
}
"""


ARCHIVE_HARNESS = PROJECTION + r"""
func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

let input = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
do {
    let catalog: DeadCellsLiveCatalog
    if let raw = input["catalog"] as? [String: Any] {
        catalog = DeadCellsLiveCatalog(rows: raw["rows"] as! DeadCellsLiveCatalog.Rows,
                                       names: raw["names"] as! DeadCellsLiveCatalog.Languages)
    } else {
        #if os(macOS)
        catalog = try DeadCellsLiveCatalog.read(URL(fileURLWithPath: input["pak"] as! String))
        #else
        fatalError("The portable fixture takes decoded CastleDB tables.")
        #endif
    }
    emit(projectObservation(input, catalog: catalog))
} catch {
    emit(["error": String(describing: error)])
}
"""


NATIVE_CASES = PROJECTION + r"""
import XCTest

final class FixtureContracts: XCTestCase {
    private func report(_ name: String) throws -> ([String: Any], [String: Any]) {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_DIRECTORY"])
        let home = URL(fileURLWithPath: path, isDirectory: true)
        func read(_ suffix: String) throws -> [String: Any] {
            let bytes = try Data(contentsOf: home.appendingPathComponent(name + suffix + ".json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        }

        let input = try read("")
        let raw = try XCTUnwrap(input["catalog"] as? [String: Any])
        let rows = try XCTUnwrap(raw["rows"] as? DeadCellsLiveCatalog.Rows)
        let names = try XCTUnwrap(raw["names"] as? DeadCellsLiveCatalog.Languages)
        let actual = projectObservation(input, catalog: DeadCellsLiveCatalog(rows: rows, names: names))
        try encoded(actual).write(to: home.appendingPathComponent(name + ".result.json"))
        return (actual, try read(".expected"))
    }

    private func encoded(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    func testInMemoryObservationProjection() throws {
        let (actual, expected) = try report("tables")
        for key in ["fields", "areaKills", "editable"] {
            XCTAssertEqual(try encoded(XCTUnwrap(actual[key])), try encoded(XCTUnwrap(expected[key])), key)
        }
        let steps = try XCTUnwrap(actual["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.count, try XCTUnwrap(expected["stepCount"] as? Int))
        let rejected = ["observation": NSNull(), "payload": NSNull()]
        for (offset, step) in steps.enumerated().dropFirst(try XCTUnwrap(expected["firstRejected"] as? Int)) {
            XCTAssertEqual(try encoded(step), try encoded(rejected), "rejected input \(offset)")
        }
    }

    func testDeduplicatedAffixProjection() throws {
        let (actual, expected) = try report("dedup-affixes")
        let steps = try XCTUnwrap(actual["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.count, 1)
        let payload = try XCTUnwrap(steps.first?["payload"] as? [String: Any])
        let table = try XCTUnwrap(payload["compatibleAffixChoices"] as? [String: [String: Any]])
        let equipment = try XCTUnwrap(payload["equipment"] as? [[String: Any]])
        let expectedOrders = try XCTUnwrap(expected["orders"] as? [[String]])
        let expectedChoices = try XCTUnwrap(expected["choices"] as? [String: [String: Any]])
        XCTAssertEqual(Set(table.keys), Set(expectedOrders.flatMap { $0 }))
        XCTAssertEqual(try equipment.map { try XCTUnwrap($0["slot"] as? String) },
                       try XCTUnwrap(expected["slots"] as? [String]))
        XCTAssertEqual(equipment.count, expectedOrders.count)
        for (item, order) in zip(equipment, expectedOrders) {
            let keys = try XCTUnwrap(item["compatibleAffixes"] as? [String])
            XCTAssertEqual(try encoded(keys.map { try XCTUnwrap(table[$0]) }),
                           try encoded(order.map { try XCTUnwrap(expectedChoices[$0]) }))
        }
    }
}
"""


# Hand-transcribed overlay field contract: (id, category, kind, minimum, maximum).
FIELDS = [
    ("money", "resources", "integer", 0, 99999999),
    ("cells", "resources", "integer", 0, 99999),
    ("debt", "resources", "integer", 0, 99999999),
    ("life", "combat", "integer", 1, 99999999),
    ("maxLife", "combat", "integer", 1, 99999999),
    ("healings", "combat", "integer", 0, 99),
    ("tacticTier", "combat", "integer", 1, 75),
    ("brutalityTier", "combat", "integer", 1, 75),
    ("survivalTier", "combat", "integer", 1, 75),
    ("curseCounter", "world", "integer", 0, 99999),
    ("heroInfection", "world", "number", 0, 500),
    ("gameTimeS", "world", "number", 0, 604800),
    ("stopGameTime", "world", "boolean", None, None),
    ("lifeLock", "combat", "boolean", None, None),
    ("gameSpeed", "world", "number", 0.25, 3),
    ("noMalaise", "world", "boolean", None, None),
    ("unlimitedJumps", "world", "boolean", None, None),
    ("invincible", "combat", "boolean", None, None),
    ("noSkillCooldowns", "combat", "boolean", None, None),
    ("noKnockback", "combat", "boolean", None, None),
    ("unlimitedFlasks", "combat", "boolean", None, None),
    ("oneHitKills", "combat", "boolean", None, None),
    ("invisible", "combat", "boolean", None, None),
    ("rapidFire", "combat", "boolean", None, None),
    ("infiniteGold", "resources", "boolean", None, None),
    ("infiniteCells", "resources", "boolean", None, None),
    ("infiniteAmmo", "combat", "boolean", None, None),
    ("bossStemCells", "progression", "integer", 0, 5),
    ("forgeInvestedPlus", "progression", "integer", 0, 99999),
    ("forgeInvestedPlusPlus", "progression", "integer", 0, 99999),
    ("forgeInvestedS", "progression", "integer", 0, 99999),
    ("recyclingLevel", "progression", "integer", 0, 2),
    ("goldReservesLevel", "progression", "integer", 0, 5),
    ("runeProfileGeneration", "progression", "integer", 0, 2147483647),
    *[(f"{rune}.{key}", "progression", "boolean", None, None)
      for rune in ("LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey")
      for key in ("available", "owned", "active")],
    ("blueprintDropChance", "world", "integer", -1, 100),
    ("scrollFragments", "world", "integer", 0, 3),
    ("activeBossCells", "world", "integer", 0, 5),
    ("freeMovement", "world", "boolean", None, None),
    ("movementSpeed", "world", "number", 0.25, 3),
    ("damageMultiplier", "combat", "number", 0.25, 3),
    ("cellsMultiplier", "resources", "integer", 1, 20),
    ("equipmentDropChance", "world", "integer", -1, 100),
    ("extraFoodDropChance", "world", "integer", -1, 100),
    ("extraGemDropChance", "world", "integer", -1, 100),
    ("ignoreDoorConditions", "world", "boolean", None, None),
    ("extraJumps", "world", "integer", 0, 99),
    ("revealHidden", "world", "boolean", None, None),
    ("extraJumpsOverridden", "world", "boolean", None, None),
]

# Expected controls that appear editable; this projection does not carry command IDs.
EDITABLE = {
    "money", "cells", "debt", "life", "healings",
    "tacticTier", "brutalityTier", "survivalTier", "curseCounter",
    "heroInfection", "gameTimeS", "stopGameTime", "lifeLock", "gameSpeed",
    "unlimitedJumps", "invincible", "noSkillCooldowns", "noKnockback",
    "unlimitedFlasks", "oneHitKills", "invisible", "rapidFire",
    "infiniteGold", "infiniteCells", "infiniteAmmo",
    "blueprintDropChance", "scrollFragments", "freeMovement", "movementSpeed",
    "damageMultiplier", "cellsMultiplier", "equipmentDropChance",
    "extraFoodDropChance", "extraGemDropChance", "ignoreDoorConditions",
    "extraJumps", "revealHidden",
}

RUNES = ("LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey")

VALUES = {
    "money": "173", "cells": "42", "debt": "5", "life": "100", "maxLife": "120", "healings": "2",
    "tacticTier": "3", "brutalityTier": "4", "survivalTier": "5", "curseCounter": "1",
    "heroInfection": "12.5", "gameTimeS": "7.25", "stopGameTime": "true", "lifeLock": "false",
    "gameSpeed": "1.5", "noMalaise": "true", "unlimitedJumps": "false", "invincible": "true",
    "noSkillCooldowns": "false", "noKnockback": "true", "unlimitedFlasks": "false",
    "oneHitKills": "false", "invisible": "false", "rapidFire": "false", "infiniteGold": "true",
    "infiniteCells": "false", "infiniteAmmo": "false",
    "bossStemCells": "4", "forgeInvestedPlus": "88", "forgeInvestedPlusPlus": "26",
    "forgeInvestedS": "7", "recyclingLevel": "2", "goldReservesLevel": "3",
    "runeProfileGeneration": "41",
    "LadderKey.available": "true", "LadderKey.owned": "false", "LadderKey.active": "false",
    "TeleportKey.available": "false", "TeleportKey.owned": "true", "TeleportKey.active": "true",
    "BreakableGroundKey.available": "false", "BreakableGroundKey.owned": "true",
    "BreakableGroundKey.active": "false",
    "WallJumpKey.available": "true", "WallJumpKey.owned": "false", "WallJumpKey.active": "false",
    "blueprintDropChance": "-1", "scrollFragments": "3", "activeBossCells": "2",
    "freeMovement": "false", "movementSpeed": "1.25", "damageMultiplier": "1", "cellsMultiplier": "2",
    "equipmentDropChance": "10", "extraFoodDropChance": "-1", "extraGemDropChance": "0",
    "ignoreDoorConditions": "false", "extraJumps": "1", "revealHidden": "true",
    "extraJumpsOverridden": "false",
}

# item, level, outcome, detail, biome, scene, remaining, total, revealed, dlc,
# mutations, six equipment slots, shop, collector, wardrobe.
TRAILING = [
    "QuickSword", "3", "blocked", "-", "PrisonStart", "35", "23", "43", "true",
    "-,RiseOfTheGiant,Purple", "-,Poison,Retired",
    "2:QuickSword:2:-,QualityUp,Legendary,Fire:-,Inactive1:7,12:-,Fire,Freeze",
    "-",
    "5:BeginnerBow:3:-,Fire:-:-:-,Fire,Unknown",
    "-",
    "9:Amulet1:1:-:-:-:-",
    "-",
    "true",
    "7,QuickSword,20,3,false,true",
    "61,SkinBase,BaseFlame",
]

names = {
    "en": {
        "QuickSword": "Quick Sword", "BeginnerBow": "Beginner Bow",
        "PrisonStart": "Prison Start", "Giant": "Giant Exit", "Courtyard": "Courtyard",
        "Fire": "Fire", "Freeze": "Freeze", "Inactive1": "Inactive",
        "Poison": "Poison", "Retired": "Retired",
        "SkinBase": "Prisoner", "SkinDLC": "Bad Seed Outfit", "SkinPaid": "Giant Outfit",
        "GuillainThief": "Guillain Thief", "IceShield": "Ice Shield",
        "BaseFlame": "Base Flame", "FreeFlame": "Free Flame", "ForbiddenFlame": "Forbidden Flame",
        "PremiumFlame": "Premium Flame", "TeleportKey": "Teleporter",
    },
    "zh-CN": {
        "QuickSword": "快剑", "PrisonStart": "监狱起点", "Giant": "巨人出口", "Fire": "火焰",
        "GuillainThief": "吉兰盗贼", "IceShield": "冰盾",
    },
}


def item(id, group, **fields):
    return {"id": id, "group": group, "name": id, **fields}


rows = {
    "level": [
        {"id": "PrisonStart", "name": "PrisonStart",
         "nextLevels": [{"level": "Giant"}, {"level": "Locked"}, {"level": "Courtyard"},
                        {"level": "Giant"}, {"level": "Absent"}]},
        {"id": "Giant", "name": "Giant", "dlc": "RiseOfTheGiant"},
        {"id": "Courtyard", "name": "Courtyard"},
        {"id": "Locked", "name": "Locked", "dlc": "TheBadSeed"},
    ],
    "item": [
        item("QuickSword", 4, droppable=True),
        item("BeginnerBow", 5, droppable=True, tags=[{"tag": "Ranged"}]),
        item("Amulet1", 6, droppable=True),
        item("PaidWhip", 5, droppable=True, dlc="RiseOfTheGiant"),
        item("LockedAxe", 5, droppable=True, dlc="TheBadSeed"),
        item("TeleportKey", 8),
        item("Poison", 12, tier1="Tactical"),
        item("Retired", 12, tags=[{"tag": "Deprecated"}]),
        item("SkinBase", 13), item("SkinDLC", 13, dlc="TheBadSeed"),
        item("SkinPaid", 13, dlc="RiseOfTheGiant"),
        item("BaseFlame", 14), item("FreeFlame", 14), item("ForbiddenFlame", 14),
        item("PremiumFlame", 14, dlc="Purple"),
        item("IceShield", 4, droppable=True, cellCost=20),
        item("GuillainThief", 13, droppable=True, cellCost=1),
    ],
    "affix": [
        {"id": "Fire", "group": 2, "desc": "Fire"},
        {"id": "Freeze", "group": 3, "desc": "Freeze"},
        {"id": "Inactive1", "group": 0, "desc": "Inactive1"},
    ],
    "skin": [
        {"item": "SkinBase", "group": 1, "head": True, "onlyDefaultHead": False,
         "incompatibleHeads": [{"head": "ForbiddenFlame"}]},
        {"item": "SkinDLC", "group": 1, "head": True, "onlyDefaultHead": False, "incompatibleHeads": []},
        {"item": "SkinPaid", "group": 1, "head": False, "onlyDefaultHead": False, "incompatibleHeads": []},
        {"item": "GuillainThief", "group": 1, "head": True, "onlyDefaultHead": False,
         "incompatibleHeads": []},
    ],
    "customHead": [{"item": name} for name in ("BaseFlame", "FreeFlame", "ForbiddenFlame", "PremiumFlame")],
    "blueprintDrop": [{"id": "Rare", "chance": 0.004}],
    "mob": [{"active": True, "group": 0, "blueprints": [
        {"item": "IceShield", "rarity": "Rare", "minDifficulty": 0},
        {"item": "GuillainThief", "rarity": "Rare", "minDifficulty": 0},
    ]}],
}


def choice(identifier, category=None):
    """One catalog choice as adapter `_choice` renders it for this fixture."""
    table = {language: names[language][identifier] for language in ("en", "zh-CN")
             if identifier in names[language]}
    table.setdefault("en", identifier)
    return {"id": identifier, "title": table["en"], "names": table, "category": category}


def exit_choice(identifier):
    row = choice(identifier)
    return {key: row[key] for key in ("id", "title", "names")}


def wardrobe_choice(identifier):
    return {key: value for key, value in choice(identifier).items() if key != "category"}


def mutation_choice(identifier, category, can_add):
    return {**choice(identifier, category), "canAdd": can_add}


def expected_rows(omit=(), area_kills=None):
    rows = []
    for identifier, category, kind, minimum, maximum in FIELDS:
        if identifier == "runeProfileGeneration" or any(identifier.startswith(f"{rune}.") for rune in RUNES):
            continue
        if identifier in omit:
            continue
        token = VALUES[identifier]
        value = token == "true" if kind == "boolean" else float(token) if kind == "number" else int(token)
        rows.append({
            "id": identifier, "category": category, "titleKey": f"deadcells.field.{identifier}",
            "nativeName": None, "kind": kind, "minimum": minimum, "maximum": maximum,
            "value": value, "editable": identifier in EDITABLE,
        })
    if area_kills is not None:
        rows.append({
            "id": "areaKills", "category": "world", "titleKey": "deadcells.field.areaKills",
            "nativeName": None, "kind": "integer", "minimum": 0, "maximum": 2147483647,
            "value": area_kills, "editable": False,
        })
    return rows


def tokens(sequence=7, run=12, values=None, trailing=None):
    values = {**VALUES, **(values or {})}
    trailing = list(TRAILING if trailing is None else trailing)
    return [str(sequence), str(run), *(str(values[name]) for name, *_ in FIELDS), *trailing]


def wire(sequence=7, run=12, values=None, trailing=None):
    return "\x1f".join(tokens(sequence, run, values, trailing))


def trailing_with(index, token):
    values = list(TRAILING)
    values[index] = token
    return values


def expected_loadout():
    return [
        {"slot": "weapon1", "token": 2, "itemId": "QuickSword", "level": 2,
         "affixes": ["QualityUp", "Legendary", "Fire"], "inactiveAffixes": ["Inactive1"],
         "compatibleAffixes": ["Fire", "Freeze"]},
        {"slot": "skill1", "token": 5, "itemId": "BeginnerBow", "level": 3,
         "affixes": ["Fire"], "inactiveAffixes": [], "compatibleAffixes": ["Fire", "Unknown"]},
        {"slot": "amulet", "token": 9, "itemId": "Amulet1", "level": 1,
         "affixes": [], "inactiveAffixes": [], "compatibleAffixes": []},
    ]


def expected_observation(rows=None, **patch):
    value = {
        "phase": "ready", "pid": 1234, "runId": 12,
        "rows": expected_rows(area_kills=20) if rows is None else rows,
        "permanentRunes": {
            "profileGeneration": 41,
            "grants": [
                {"id": "LadderKey", "available": True, "owned": False, "active": False},
                {"id": "TeleportKey", "available": False, "owned": True, "active": True},
                {"id": "BreakableGroundKey", "available": False, "owned": True, "active": False},
                {"id": "WallJumpKey", "available": True, "owned": False, "active": False},
            ],
        },
        "loadout": expected_loadout(),
        "collectorSelection": {"menuID": 7, "id": "QuickSword", "cost": 20, "investedCells": 3,
                               "unlocked": False, "available": True},
        "wardrobeWitness": {"generation": 61, "outfitID": "SkinBase", "headID": "BaseFlame"},
        "ammunition": {"weapon1": {"current": 7, "capacity": 12, "token": 2}},
        "mutations": ["Poison", "Retired"],
        "ownedDlc": ["RiseOfTheGiant", "Purple"],
        "encounter": {"sceneId": 35, "levelId": "PrisonStart", "remainingEnemies": 23, "totalEnemies": 43,
                      "mapRevealed": True, "shopRerollAvailable": True},
        "spawnedItem": "QuickSword", "spawnedLevel": 3,
    }
    value.update(patch)
    return value


def expected_payload(wardrobe=True, head="BaseFlame"):
    payload = expected_observation()
    payload.update({
        "exitChoices": [exit_choice("Giant"), exit_choice("Courtyard")],
        "mutationChoices": [mutation_choice("Poison", "tactical", True)],
        "activeMutations": [mutation_choice("Poison", "tactical", True),
                            mutation_choice("Retired", "general", False)],
        "equipment": [
            {"slot": "weapon1", "token": 2, "itemId": "QuickSword", "level": 2,
             "title": "Quick Sword", "names": {"en": "Quick Sword", "zh-CN": "快剑"},
             "quality": 1, "legendary": True, "canMakeLegendary": False, "ranged": False,
             "affixes": [choice("Fire", "common")], "inactiveAffixes": [choice("Inactive1", "stats")],
             "compatibleAffixes": ["Fire", "Freeze"]},
            {"slot": "skill1", "token": 5, "itemId": "BeginnerBow", "level": 3,
             "title": "Beginner Bow", "names": {"en": "Beginner Bow"},
             "quality": 0, "legendary": False, "canMakeLegendary": True, "ranged": True,
             "affixes": [choice("Fire", "common")], "inactiveAffixes": [],
             "compatibleAffixes": ["Fire", "Unknown"]},
            {"slot": "amulet", "token": 9, "itemId": "Amulet1", "level": 1,
             "title": "Amulet1", "names": {"en": "Amulet1"},
             "quality": 0, "legendary": False, "canMakeLegendary": False, "ranged": False,
             "affixes": [], "inactiveAffixes": [], "compatibleAffixes": []},
        ],
        "compatibleAffixChoices": {"Fire": choice("Fire", "common"), "Freeze": choice("Freeze", "rare")},
        "permanentRunes": {
            "profileGeneration": 41,
            "grants": [
                {"id": "LadderKey", "available": True, "owned": False, "active": False, "choice": None},
                {"id": "TeleportKey", "available": False, "owned": True, "active": True,
                 "choice": choice("TeleportKey")},
                {"id": "BreakableGroundKey", "available": False, "owned": True, "active": False,
                 "choice": None},
                {"id": "WallJumpKey", "available": True, "owned": False, "active": False, "choice": None},
            ],
        },
        "blueprintDiscovery": {"choices": [choice("GuillainThief", "outfit"), choice("IceShield", "gear")]},
        "collectorSelection": {"menuID": 7, "id": "QuickSword", "cost": 20, "investedCells": 3,
                               "unlocked": False, "available": True, "choice": choice("QuickSword")},
        "spawnChoices": [choice("QuickSword", "weapon"), choice("BeginnerBow", "weapon"),
                         choice("Amulet1", "weapon"), choice("PaidWhip", "weapon"),
                         choice("IceShield", "weapon")],
    })
    if head != "BaseFlame":
        payload["wardrobeWitness"] = {"generation": 61, "outfitID": "SkinBase", "headID": head}
    if wardrobe:
        payload["outfitSelection"] = {
            "generation": 61, "currentID": "SkinBase", "current": choice("SkinBase"),
            "choices": [wardrobe_choice("SkinBase"), wardrobe_choice("SkinPaid"),
                        wardrobe_choice("GuillainThief")],
        }
        payload["headSelection"] = {
            "generation": 61, "currentID": head, "current": choice(head),
            "choices": [wardrobe_choice("BaseFlame"), wardrobe_choice("FreeFlame"),
                        wardrobe_choice("PremiumFlame")],
        }
    return payload


def affix_descriptor_fixture():
    ids = [f"Affix{ordinal}" for ordinal in range(60)]
    en = {key: "Fixture effect " * 9 + key for key in ids}
    zh = {key: "测试词条效果" * 10 + key for key in ids}
    choices = {key: {"id": key, "title": en[key], "category": "common",
                     "names": {"en": en[key], "zh-CN": zh[key]}} for key in ids}
    orders = [ids[start:start + 35][::direction]
              for start, direction in enumerate((1, -1, 1, -1, 1))]
    equipment = ["2:QuickSword:3:-:-:-:" + ",".join(order) for order in orders]
    trailing = [*TRAILING[:11], *equipment, "-", *TRAILING[17:]]
    fixture = {
        "pid": 1234,
        "catalog": {
            "rows": {**rows, "affix": [{"id": key, "group": 2, "desc": key} for key in ids]},
            "names": {"en": en, "zh-CN": zh},
        },
        "steps": [{"sequence": 7, "receipt": wire(trailing=trailing)}],
    }
    slots = ["weapon1", "weapon2", "skill1", "skill2", "amulet"]
    return fixture, {"orders": orders, "choices": choices, "slots": slots}


def check_affix_descriptor_deduplication(result, expected):
    orders, choices = expected["orders"], expected["choices"]
    step, = result["steps"]
    live = step["payload"]
    table = live["compatibleAffixChoices"]
    assert set(table) == {key for order in orders for key in order}, table
    assert [item["slot"] for item in live["equipment"]] == expected["slots"]
    assert len(live["equipment"]) == len(orders)
    for item, order in zip(live["equipment"], orders):
        assert [table[key] for key in item["compatibleAffixes"]] == [choices[key] for key in order]

    expanded = {**live, "equipment": [
        {**item, "compatibleAffixes": [table[key] for key in item["compatibleAffixes"]]}
        for item in live["equipment"]
    ]}
    del expanded["compatibleAffixChoices"]
    assert len(json.dumps(live, ensure_ascii=False).encode()) < len(json.dumps(expanded, ensure_ascii=False).encode()) // 2


def archive(rows, names, version=0):
    prefix = "<QII" if version else "<III"
    payload = bytearray()

    def entry(name, data):
        name = name.encode()
        record = bytes((len(name),)) + name + bytes((2 if version else 0,))
        record += struct.pack(prefix, len(payload), len(data), zlib.adler32(data))
        payload.extend(data)
        return record

    database = json.dumps({"sheets": [{"name": sheet, "lines": values} for sheet, values in rows.items()]}).encode()
    header = b"\0\1" + struct.pack("<I", 2) + entry("data.cdb", database)
    header += b"\x04lang\1" + struct.pack("<I", 2)
    header += entry("main.en.mo", translations_mo(names["en"], "<"))
    header += entry("main.zh.mo", translations_mo(names["zh-CN"], ">")) + b"DATA"
    directory = (bytes(64) if version else b"") + header
    return struct.pack("<3sBII", b"PAK", version, 12 + len(directory), len(payload)) + directory + payload


def run(binary, work, name, document):
    source = work / f"{name}.json"
    source.write_text(json.dumps(document))
    reply = subprocess.run([binary, source], check=True, capture_output=True, timeout=20)
    return json.loads(reply.stdout)


with tempfile.TemporaryDirectory(prefix="mgt-deadcells-live-observation-") as path:
    work = Path(path)
    main = work / "main.swift"
    main.write_text(ARCHIVE_HARNESS)
    binary = work / "observation"
    sources = [
        WORKER / "DeadCellsLiveFields.swift", WORKER / "DeadCellsLiveObservation.swift",
        WORKER / "DeadCellsLivePayload.swift", WORKER / "DeadCellsLiveReceipt.swift",
        WORKSHOP / "DeadCellsLiveCatalog.swift",
        ROOT / "Sources/Core/Runtime/BackendWire.swift", ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        ROOT / "Sources/Backend/WorkerAdapter.swift", ROOT / "Sources/Backend/State/BackendFiles.swift",
    ]
    def catalog_document(steps, **catalog):
        return {"pid": 1234, "catalog": {"rows": rows, "names": names} if not catalog else catalog,
                "steps": steps}

    discovery = ["GuillainThief", "Unknown", "IceShield"]
    main_receipt = wire()
    steps = [
        {"sequence": 7, "receipt": main_receipt, "blueprintDiscovery": discovery},
        {"sequence": 7, "receipt": main_receipt, "blueprintDiscovery": discovery},
        {"reset": True},
        {"sequence": 7, "receipt": main_receipt, "blueprintDiscovery": discovery},
        {"sequence": 8, "receipt": wire(
            sequence=8, trailing=[*TRAILING[:19], "61,SkinBase,FreeFlame"]), "blueprintDiscovery": discovery},
        # Malaise unavailable: the field row is omitted but the rest decodes.
        {"sequence": 9, "receipt": wire(sequence=9, values={"heroInfection": "-"}),
         "blueprintDiscovery": discovery},
        # No area counters: no derived areaKills row.
        {"sequence": 10, "receipt": wire(sequence=10, trailing=[
            *TRAILING[:6], "-", "-", *TRAILING[8:]]), "blueprintDiscovery": discovery},
        # No spawned item, collector selection or wardrobe witness.
        {"sequence": 11, "receipt": wire(sequence=11, trailing=[
            "-", "0", "blocked", "-", *TRAILING[4:18], "-", "-"])},
        # A confirmed snapshot followed by an unknown outcome cannot make a ready projection.
        {"sequence": 12, "receipt": wire(sequence=12), "blueprintDiscovery": discovery},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(2, "outcome_unknown"))},
        {"sequence": 14, "receipt": wire(
            sequence=14, trailing=["QuickSword", "3", "future_marker", "opaque_detail", *TRAILING[4:]])},
        # The older neutral marker is valid. Returning from unknown must emit wardrobe choices again.
        {"sequence": 15, "receipt": wire(sequence=15, trailing=trailing_with(2, "-")),
         "blueprintDiscovery": discovery},
        # The backward-compatible missing spawn level and six-component slot also decode.
        {"sequence": 16, "receipt": wire(sequence=16, trailing=[
            "-", "-", *TRAILING[2:15], "9:Amulet1:1:-:-:-", *TRAILING[16:]])},
        # A token may contain spaces; only the unit separator divides the 82 tokens.
        {"sequence": 17, "receipt": wire(sequence=17, trailing=[
            *TRAILING[:3], "shop, 1 2", *TRAILING[4:]])},
        # Invalid receipts: one bad token or shape each.
        {"sequence": 12, "receipt": "\x1f".join(tokens(sequence=12)[:-1])},
        {"sequence": 14, "receipt": wire(sequence=13)},
        {"sequence": 13, "receipt": wire(sequence=13, values={"stopGameTime": "yes"})},
        {"sequence": 13, "receipt": wire(sequence=13, values={"gameTimeS": "nan"})},
        {"sequence": 13, "receipt": wire(sequence=13, values={"heroInfection": "inf"})},
        {"sequence": 13, "receipt": wire(sequence=13, values={"money": "12x"})},
        {"sequence": 13, "receipt": wire(sequence=13, values={"TeleportKey.owned": "1"})},
        {"sequence": 13, "receipt": wire(sequence=13, values={"money": ""})},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=[*TRAILING[:11], "2:QuickSword:2:QualityUp",
                                                               *TRAILING[12:]])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=[*TRAILING[:11],
                                                               "2:QuickSword:2:Fire:-:7:Fire",
                                                               *TRAILING[12:]])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=[*TRAILING[:18], "7,QuickSword,20,3,false",
                                                               *TRAILING[19:]])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=[*TRAILING[:19], "0,SkinBase,BaseFlame"])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=[*TRAILING[:19], "2147483648,SkinBase,BaseFlame"])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=[*TRAILING[:19], "61,,BaseFlame"])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=[
            "QuickSword", "-", *TRAILING[2:]])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(
            11, "2:QuickSword:2:Fire:-:7,12:Freeze:extra"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(11, "2::2:Fire:-:-:-"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(11, "2:-:2:Fire:-:-:-"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(11, "2:QuickSword:2:Fire,,:-:-:-"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(18, "7,,20,3,false,true"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(18, "7,-,20,3,false,true"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(19, "61,SkinBase,-"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=trailing_with(10, "Poison,,Retired"))},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=["-", "junk", *TRAILING[2:]])},
        {"sequence": 13, "receipt": wire(sequence=13, trailing=["-", "3", *TRAILING[2:]])},
    ]
    cases = {
        "tables": (catalog_document(steps), {
            "fields": [list(row) for row in FIELDS], "areaKills": ["areaKills", "world", "integer", 0, 2147483647],
            "editable": sorted(EDITABLE), "stepCount": len(steps), "firstRejected": 14,
        }),
        "dedup-affixes": affix_descriptor_fixture(),
    }
    for name, (fixture, expected) in cases.items():
        (work / f"{name}.json").write_text(json.dumps(fixture))
        (work / f"{name}.expected.json").write_text(json.dumps(expected))
    tests = work / "ObservationProjectionTests.swift"
    tests.write_text(NATIVE_CASES)
    run_offline_xctest("deadcells_observation_projection",
                      methods=["testInMemoryObservationProjection", "testDeduplicatedAffixProjection"],
                      test_sources=[*sources, tests], inputs={"DIRECTORY": work})
    check_affix_descriptor_deduplication(json.loads((work / "dedup-affixes.result.json").read_bytes()),
                                        cases["dedup-affixes"][1])
    result = json.loads((work / "tables.result.json").read_bytes())
    assert "error" not in result, result
    assert result["fields"] == [list(field) for field in FIELDS]
    assert result["areaKills"] == ["areaKills", "world", "integer", 0, 2147483647]
    assert result["editable"] == sorted(EDITABLE)

    observed, repeated, reset, after_reset, changed, malaise, counters, empty = result["steps"][:8]
    assert reset == {"reset": True}
    assert observed["observation"] == expected_observation(blueprintDiscovery={"choiceIDs": discovery})
    assert observed["payload"] == expected_payload()
    # The same wardrobe owner does not repeat selections; a reset recomputes them.
    assert repeated["payload"] == expected_payload(wardrobe=False)
    assert after_reset["payload"] == expected_payload()
    assert changed["payload"] == expected_payload(head="FreeFlame")
    assert changed["observation"]["wardrobeWitness"] == {"generation": 61, "outfitID": "SkinBase",
                                                         "headID": "FreeFlame"}

    assert malaise["observation"]["rows"] == expected_rows(omit=("heroInfection",), area_kills=20)
    assert malaise["payload"]["rows"] == malaise["observation"]["rows"]
    assert [row["id"] for row in malaise["observation"]["rows"]].count("heroInfection") == 0
    assert counters["observation"]["encounter"]["remainingEnemies"] is None
    assert counters["observation"]["encounter"]["totalEnemies"] is None
    assert counters["observation"]["rows"] == expected_rows(area_kills=None)
    assert empty["observation"]["spawnedItem"] is None and empty["observation"]["spawnedLevel"] is None
    assert empty["observation"]["collectorSelection"] is None
    assert empty["observation"]["wardrobeWitness"] is None
    assert "blueprintDiscovery" not in empty["observation"]
    assert "blueprintDiscovery" not in empty["payload"]
    assert "outfitSelection" not in empty["payload"] and "headSelection" not in empty["payload"]
    assert "collectorSelection" in empty["payload"] and empty["payload"]["collectorSelection"] is None
    previous, unknown, future, resumed, older, spaced = result["steps"][8:14]
    assert previous["payload"] == expected_payload()
    assert unknown == {
        "outcome": "outcome_unknown", "detail": "-", "observation": None, "payload": None,
    }
    assert future == {
        "outcome": "future_marker", "detail": "opaque_detail", "observation": None, "payload": None,
    }
    assert resumed["outcome"] == "-"
    assert resumed["payload"] == expected_payload()
    assert older["observation"] == expected_observation(spawnedItem=None, spawnedLevel=None)
    assert older["payload"]["loadout"] == expected_loadout()
    assert spaced["outcome"] == "blocked"
    assert spaced["payload"] == {key: value for key, value in expected_payload(wardrobe=False).items()
                                 if key != "blueprintDiscovery"}
    for invalid in result["steps"][14:]:
        assert invalid == {"observation": None, "payload": None}, invalid

    if sys.platform == "darwin":
        # Keep the actual PAK decoding/verification in the original 20-second
        # executable invocation, separate from the native in-memory vectors.
        archive_sources = sources + [WORKSHOP / name for name in (
            "DeadCellsCatalogArchive.swift", "DeadCellsLocalization.swift", "DeadCellsPak.swift",
            "CastleDatabase.swift", "WorkshopRule.swift",
        )] + [WORKER / "DeadCellsJSON.swift"]
        build_offline_fixture("deadcells_observation_decoder", modules=[], flags=(),
                              harness_sources=[main, *archive_sources], output=binary)
        for version in (0, 1):
            file = work / f"catalog-v{version}.pak"
            file.write_bytes(archive(rows, names, version))
            native = run(binary, work, f"pak-v{version}", {"pid": 1234, "pak": str(file), "steps": [
                {"sequence": 7, "receipt": main_receipt, "blueprintDiscovery": discovery},
            ]})
            assert native["steps"][0]["observation"] == observed["observation"], version
            assert native["steps"][0]["payload"] == observed["payload"], version
        broken = archive(rows, names, 0)
        broken = broken[:-1] + bytes((broken[-1] ^ 1,))
        file = work / "broken.pak"
        file.write_bytes(broken)
        refused = run(binary, work, "broken", {"pid": 1234, "pak": str(file), "steps": []})
        assert refused == {"error": "Game asset lang/main.zh.mo failed its checksum."}, refused

print("Dead Cells live observation: full receipt and catalog payload vectors passed")
