"""Synthetic Hades I inputs shared by the read-only and historical edit fixtures."""

import json
from pathlib import Path

from hades_save import Entries, RawNumber, build_save, root_state

DATA = Path(__file__).resolve().parents[2] / "data"


def balances_save():
    ids = [item["id"] for item in json.loads((DATA / "resource_catalog.json").read_bytes())["items"]]
    balances = Entries([("MetaPoints", 10), ("GiftPoints", 2), ("GiftPoints", 3), ("LockKeys", True),
                        ("LockKeys", 8), (b"\x80", 14), ("Unknown", 1), ("SuperGems", -2), ("SuperLockKeys", 0)])
    game = {"Resources": balances, "LifetimeResourcesGained": dict.fromkeys(ids, 7),
            "LifetimeResourcesSpent": dict.fromkeys(ids, 3)}
    return build_save(state={"GameState": game}, extra=(b"\xff", RawNumber("010000000000f87f")))


def runs_save():
    rewards = Entries([(0, True), (2, False), ("0", False), (-1, False), (True, False)])
    traits = Entries([(1, {"Name": "Name1", "Rarity": "Rare", "Unknown": None}), (1, {"Name": b"\xff"}),
                      ("1", "unrelated"), (True, False), (1.5, 9)])
    current = {"GameplayTime": 60, "Money": 12, "Hero": {"Traits": traits, "Health": 98,
               "Weapons": {"SwordWeapon": True}}, "TraitCache": {"AmmoBoltTrait": True, "Unknown": False},
               "TextLinesRecord": {"InspectHouse01": True}, "MetaUpgradeCache": {"AmmoMetaUpgrade": 3},
               "RoomCountCache": {"A_Boss01": 4}, "WeaponsCache": {"BowWeapon": 1}, "Future": 8}
    history = Entries([(1, current), (1, {"Cleared": False}), ("1", 8), (True, 7), (0, 6), (2.5, {"Money": 1})])
    game = {"RunHistory": history, "CompletedRunsCache": 2, "AccumulatedMetaPointsCache": 40,
            "SpentShrinePointsCache": 3, "RecordLastClearedShrineReward": {"SwordWeapon": {"A_Boss01": rewards}},
            "RoomCountCache": {"A_Boss01": 2, "A_Combat25": 1, "Unknown": 0},
            "WeaponRecordsClearTime": Entries([("SwordWeapon", 12), ("SwordWeapon", 17), (b"\xff", 0)]),
            "TimesCleared": 2, "TimesClearedWeapon": {"SwordWeapon": 2}, "WeaponRecordsShrinePoints": {"BowWeapon": 4},
            "ConsecutiveClears": 1, "ConsecutiveClearsRecord": 3, "TotalRequiredEnemyKills": 65,
            "RecordClearedShrineThreshold": {"GunWeapon": {"A_Boss01": 10}},
            "ClearedWithMetaUpgrades": {"AmmoMetaUpgrade": 2}, "EncountersOccurredCache": {"BaseDevotion": 3},
            "EncountersCompletedCache": {"BaseDevotion": 2}}
    return build_save(state={"GameState": game, "CurrentRun": current}, extra=(b"\xff", RawNumber("010000000000f87f")))


def narrative_save():
    scenes = Entries([("InspectHouse01", False), ("ZeusWithAthena01", True), ("InspectHouse01", True),
                      ("Inspect_KitchenIsland", False), ("Inspect_KitchenIsland", True), ("Unknown", None)])
    pages = Entries([("Amount", 8), (1, {"Unlocked": False}), ("1", False), (True, False), (2.5, False)])
    codex = {"ChthonicGods": {"NPC_Hades_01": pages, "NotAnEntry": {}}, "SelectedChapterName": "Items",
             "SelectedEntryNames": {"ChthonicGods": "PlayerUnit", "Unknown": 2}, "Unknown": None}
    game = {"Flags": Entries([("HardMode", True), ("HardMode", True), ("FistUnlocked", False)]),
            "QuestStatus": {"AchillesPatroclusReunion_A": True, "DefaultQuestItem": None},
            "Cosmetics": {"AsphodelReprieve": 2, "Cosmetic_UISkinBlood": True},
            "CosmeticsAdded": {"BossAddGems": True}, "Gift": {"NPC_Achilles_01": {"Value": 1}}}
    return build_save(state={"TextLinesRecord": scenes, "CodexStatus": codex, "GameState": game},
                     extra=(b"\xff", RawNumber("010000000000f87f")))


def relationships_save():
    npc = "NPC_Achilles_01"
    assist = "AchillesPatroclusAssistTrait"
    traits = Entries([(1, "é"), ("1", "string"), (True, "boolean"), (2.5, "fraction"),
                      (2, b"\xff"), (3, "Straße:é"), (4, b"\xef\xbb\xbfx")], array=1)
    gifts = Entries([(npc, Entries([("Value", 4), ("NewTraits", traits), ("Value", 5), ("Opaque", 999)])),
                     (npc, {"Value": 6}), ("DefaultGiftData", {"Value": 50}), ("NotAnNPC", {"Value": None})])
    state = {"Gift": gifts, "NPCInteractions": {npc: 12, "NPC_Dusa_01": None},
             "AssistUnlocks": {assist: False, npc: True}, "Other": RawNumber("010000000000f87f")}
    return build_save(state={"GameState": state}, extra=(b"\xfe", None, RawNumber("0000000000000080")))


def relationship_index_save():
    catalog = json.loads((DATA / "save_catalog.json").read_bytes())
    assist = "AchillesPatroclusAssistTrait"
    ids = catalog["nativeIds"]
    complete = {"NPCInteractions": dict.fromkeys(ids["characters"], 1),
                "AssistUnlocks": dict.fromkeys(ids["traits"], True),
                "Gift": {key: {"Value": 1, "NewTraits": [assist]} for key in ids["characters"]}}
    return build_save(state={"GameState": complete})


def duplicate_equipment_state():
    native = root_state()
    native["GameState"]["UnknownFutureField"] = Entries([
        ("Duplicate", 1), ("Duplicate", 2), (True, "bool"), (1, "numeric"), ("Last", 3),
    ])
    native["GameState"]["WeaponUnlocks"] = {"SwordWeapon": Entries([(2, 1), (2, 2), (3, "malformed")])}
    return native
