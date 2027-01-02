"""Independent fixture for the Swift live command controller over Direct.

The harness runs the production controller against a scripted Direct route;
this test owns a hand-written overlay model (packet header, editable
operations, 82-token receipt) and asserts every request packet, readback,
error code and payload. No legacy Dead Cells backend module is imported."""

import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
WORKER = ROOT / "Modules/deadcells/worker"
CATALOG = WORKER / "Catalog"
sys.path[:0] = [str(ROOT / "tests"), str(Path(__file__).with_name("fixtures"))]
from swift_build import build_probe  # noqa: E402


FIELDS = [
    ("money", "integer"), ("cells", "integer"), ("debt", "integer"), ("life", "integer"),
    ("maxLife", "integer"), ("healings", "integer"), ("tacticTier", "integer"),
    ("brutalityTier", "integer"), ("survivalTier", "integer"), ("curseCounter", "integer"),
    ("heroInfection", "number"), ("gameTimeS", "number"), ("stopGameTime", "boolean"),
    ("lifeLock", "boolean"), ("gameSpeed", "number"), ("noMalaise", "boolean"),
    ("unlimitedJumps", "boolean"), ("invincible", "boolean"), ("noSkillCooldowns", "boolean"),
    ("noKnockback", "boolean"), ("unlimitedFlasks", "boolean"), ("oneHitKills", "boolean"),
    ("invisible", "boolean"), ("rapidFire", "boolean"), ("infiniteGold", "boolean"),
    ("infiniteCells", "boolean"), ("infiniteAmmo", "boolean"), ("bossStemCells", "integer"),
    ("forgeInvestedPlus", "integer"), ("forgeInvestedPlusPlus", "integer"), ("forgeInvestedS", "integer"),
    ("recyclingLevel", "integer"), ("goldReservesLevel", "integer"), ("runeProfileGeneration", "integer"),
    *[(f"{rune}.{key}", "boolean")
      for rune in ("LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey")
      for key in ("available", "owned", "active")],
    ("blueprintDropChance", "integer"), ("scrollFragments", "integer"), ("activeBossCells", "integer"),
    ("freeMovement", "boolean"), ("movementSpeed", "number"), ("damageMultiplier", "number"),
    ("cellsMultiplier", "integer"), ("equipmentDropChance", "integer"), ("extraFoodDropChance", "integer"),
    ("extraGemDropChance", "integer"), ("ignoreDoorConditions", "boolean"), ("extraJumps", "integer"),
    ("revealHidden", "boolean"), ("extraJumpsOverridden", "boolean"),
]

EDITABLE = {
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
}
BY_OPERATION = {operation: field for field, operation in EDITABLE.items()}
KINDS = dict(FIELDS)
RUNES = ("LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey")
SLOTS = ("weapon1", "weapon2", "skill1", "skill2", "amulet", "backpack")
DISCOVERABLE = (
    "Anathema", "BarrelLauncher", "CupidityDagger", "HeavyAxe", "IceShield", "Misericord",
    "MoneyShooter", "OilSword", "SpikedBoots", "Tombstone", "Whip",
    "GuillainThief", "PrisonerCrossbowMan", "PrisonerKamikaze", "PrisonerSkeleton",
)
PREFERENCE_FLAGS = (
    "stopGameTime", "lifeLock", "noMalaise", "unlimitedJumps", "invincible", "noSkillCooldowns",
    "noKnockback", "unlimitedFlasks", "oneHitKills", "invisible", "rapidFire", "infiniteGold",
    "infiniteCells", "infiniteAmmo", "freeMovement", "ignoreDoorConditions", "revealHidden",
)

names = {
    "en": {
        "QuickSword": "Quick Sword", "BeginnerBow": "Beginner Bow", "PrisonStart": "Prison Start",
        "Giant": "Giant Exit", "Fire": "Fire", "Freeze": "Freeze", "Inactive1": "Inactive",
        "Poison": "Poison", "Retired": "Retired", "SkinBase": "Prisoner", "SkinDLC": "Bad Seed Outfit",
        "SkinPaid": "Giant Outfit", "GuillainThief": "Guillain Thief", "IceShield": "Ice Shield",
        "BaseFlame": "Base Flame", "FreeFlame": "Free Flame", "ForbiddenFlame": "Forbidden Flame",
        "PremiumFlame": "Premium Flame", "TeleportKey": "Teleporter", "Trait1": "Trait",
    },
    "zh-CN": {"QuickSword": "快剑", "PrisonStart": "监狱起点", "Giant": "巨人出口", "Fire": "火焰"},
}


def item(id, group, **fields):
    return {"id": id, "group": group, "name": id, **fields}


rows = {
    "level": [
        {"id": "PrisonStart", "name": "PrisonStart",
         "nextLevels": [{"level": "Giant"}, {"level": "Locked"}, {"level": "Giant"}]},
        {"id": "Giant", "name": "Giant", "dlc": "RiseOfTheGiant"},
        {"id": "Locked", "name": "Locked", "dlc": "TheBadSeed"},
    ],
    "item": [
        item("QuickSword", 4, droppable=True),
        item("BeginnerBow", 5, droppable=True, tags=[{"tag": "Ranged"}]),
        item("Amulet1", 6, droppable=True),
        item("PaidWhip", 5, droppable=True, dlc="RiseOfTheGiant"),
        item("LockedAxe", 5, droppable=True, dlc="TheBadSeed"),
        item("LadderKey", 9), item("TeleportKey", 9),
        item("BreakableGroundKey", 9), item("WallJumpKey", 9),
        item("Poison", 12, tier1="Tactical"),
        item("Frenzy", 12),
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
        {"id": "Trait1", "group": 1, "desc": "Trait1"},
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


class Overlay:
    """A hand-written model of the in-process overlay's packet handling."""

    counters = ("brutalityTier", "tacticTier", "survivalTier", "curseCounter", "scrollFragments")
    factors = ("movementSpeed", "damageMultiplier", "cellsMultiplier")
    profile_edits = ("bossStemCells", "forgeInvestedPlus", "forgeInvestedPlusPlus", "forgeInvestedS",
                     "recyclingLevel", "goldReservesLevel", "activeBossCells")
    scoped = frozenset(("life", "maxLife", "cells", "money", "healings", "gameTimeS", "extraJumps", "heroInfection")
                       + counters + profile_edits)

    def __init__(self):
        self.run_id = 12
        self.metric_owner = 71
        self.locks = dict.fromkeys(self.counters + self.factors, 0)
        self.profile_generation = 41
        self.scene = 35
        self.level = "PrisonStart"
        self.fields = {
            "money": 606, "cells": 42, "debt": 5, "life": 100, "maxLife": 120, "healings": 2,
            "tacticTier": 3, "brutalityTier": 4, "survivalTier": 5, "curseCounter": 1,
            "heroInfection": 12.5, "gameTimeS": 7.25, "stopGameTime": False, "lifeLock": False,
            "gameSpeed": 1.0, "noMalaise": False, "unlimitedJumps": False, "invincible": False,
            "noSkillCooldowns": False, "noKnockback": False, "unlimitedFlasks": False,
            "oneHitKills": False, "invisible": False, "rapidFire": False, "infiniteGold": False,
            "infiniteCells": False, "infiniteAmmo": False, "bossStemCells": 4,
            "forgeInvestedPlus": 88, "forgeInvestedPlusPlus": 26, "forgeInvestedS": 7,
            "recyclingLevel": 2, "goldReservesLevel": 3, "blueprintDropChance": -1,
            "scrollFragments": 3, "activeBossCells": 2, "freeMovement": False,
            "movementSpeed": 1.0, "damageMultiplier": 1.0, "cellsMultiplier": 1,
            "equipmentDropChance": -1, "extraFoodDropChance": -1, "extraGemDropChance": -1,
            "ignoreDoorConditions": False, "extraJumps": 0, "revealHidden": False,
            "extraJumpsOverridden": False,
        }
        self.loadout = [
            {"slot": "weapon1", "token": 2, "itemId": "QuickSword", "level": 2,
             "affixes": ["QualityUp", "Fire"], "inactiveAffixes": ["Inactive1"],
             "compatibleAffixes": ["Fire", "Freeze"], "ammo": [7, 12]},
            None,
            {"slot": "skill1", "token": 5, "itemId": "BeginnerBow", "level": 3,
             "affixes": ["Fire"], "inactiveAffixes": [], "compatibleAffixes": ["Fire", "Unknown"],
             "ammo": None},
            None,
            {"slot": "amulet", "token": 9, "itemId": "Amulet1", "level": 1,
             "affixes": [], "inactiveAffixes": [], "compatibleAffixes": [], "ammo": None},
            None,
        ]
        self.mutations = ["Poison"]
        self.runes = {
            "LadderKey": {"available": True, "owned": False, "active": False},
            "TeleportKey": {"available": False, "owned": True, "active": True},
            "BreakableGroundKey": {"available": False, "owned": True, "active": False},
            "WallJumpKey": {"available": True, "owned": False, "active": False},
        }
        self.wardrobe = [61, "SkinBase", "BaseFlame"]
        self.collector = [7, "QuickSword", 20, 3, False, True]
        self.discovery = ["IceShield", "GuillainThief"]
        self.remaining, self.total = 23, 43
        self.map_revealed = False
        self.shop_available = True
        self.shop_uses = 2
        self.money_price = 3
        self.no_infection = False
        self.skip_effect = set()
        self.force_outcome = {}
        self.detail_override = {}
        self.post = {}
        self.no_game = False
        self.waiting_for_profile = False
        self.refusal = None

    def handle(self, call):
        if call["call"] == "launch":
            return {}
        if call["call"] == "runs":
            return {"running": not self.no_game}
        if call["call"] == "observe":
            if self.no_game:
                return {"phase": "stopped"}
            if self.refusal:
                return {"failure": self.refusal}
            if self.waiting_for_profile:
                return {"phase": "waiting"}
            self.spawned = ["-", "0"]
            self.outcome, self.detail = "blocked", self.listing()
            return {"receipt": self.receipt(call["sequence"])}
        return self.execute(call)

    def listing(self):
        return "-" + "".join("," + name for name in self.discovery)

    def receipt(self, sequence):
        values = dict(self.fields)
        values["runeProfileGeneration"] = self.profile_generation
        for rune, status in self.runes.items():
            for key in ("available", "owned", "active"):
                values[f"{rune}.{key}"] = status[key]
        tokens = [str(sequence), str(self.run_id)]
        for name, kind in FIELDS:
            if name == "heroInfection" and self.no_infection:
                tokens.append("-")
                continue
            value = values[name]
            if kind == "boolean":
                tokens.append("true" if value else "false")
            elif kind == "number":
                tokens.append(str(float(value)))
            else:
                tokens.append(str(int(value)))
        equipment = []
        for item in self.loadout:
            if item is None:
                equipment.append("-")
                continue
            def identifiers(values):
                return "-" + "".join("," + value for value in values) if values else "-"
            ammo = "%d,%d" % tuple(item["ammo"]) if item["ammo"] else "-"
            equipment.append(":".join((
                str(item["token"]), item["itemId"], str(item["level"]),
                identifiers(item["affixes"]), identifiers(item["inactiveAffixes"]), ammo,
                identifiers(item["compatibleAffixes"]),
            )))
        mutations = "-" + "".join("," + name for name in self.mutations) if self.mutations else "-"
        if self.collector is None:
            collector = "-"
        else:
            menu, identifier, cost, invested, unlocked, available = self.collector
            collector = "%d,%s,%d,%d,%s,%s" % (
                menu, identifier, cost, invested, "true" if unlocked else "false",
                "true" if available else "false")
        wardrobe = "-" if self.wardrobe is None else "%d,%s,%s" % tuple(self.wardrobe)
        trailing = [
            self.spawned[0], self.spawned[1], self.outcome, self.detail, self.level, str(self.scene),
            str(self.remaining), str(self.total), "true" if self.map_revealed else "false",
            "-,RiseOfTheGiant,Purple", mutations, *equipment,
            "true" if self.shop_available else "false", collector, wardrobe,
        ]
        return "\x1f".join(tokens + trailing + ["L," + ",".join(map(str, self.locks.values())),
                                                   f"O,{self.metric_owner}"])

    def execute(self, call):
        sequence = call["sequence"]
        operation, value = call["operation"], call["value"]
        run, target = call["run"], call["target"]
        payload = bytes.fromhex(call["payload"])
        self.spawned = ["-", "0"]
        self.outcome, self.detail = "blocked", "-"
        lowered = operation != 0 and run != self.run_id
        if lowered:
            operation = 0
        if operation == 0:
            self.outcome, self.detail = "blocked", self.listing()
        elif (BY_OPERATION.get(operation) in self.scoped and target != self.metric_owner
              or operation == 173 and BY_OPERATION.get(target) in self.counters
              and payload != struct.pack("<i", self.metric_owner)):
            self.outcome = "stale_metric_owner"
        elif operation in self.force_outcome:
            self.outcome = self.force_outcome[operation]
        else:
            self.apply(operation, value, payload, target)
        if operation in self.detail_override:
            self.detail = self.detail_override[operation]
        if operation in self.post:
            self.post[operation](self)
        return {"receipt": self.receipt(sequence)}

    def apply(self, operation, value, payload, target):
        if operation == 173:
            name = BY_OPERATION[target]
            if name in self.counters and value and value != self.fields[name] + 1:
                return
            if name in self.factors:
                self.fields[name] = (value - 1) / 100 if value else 1
                if name == "cellsMultiplier":
                    self.fields[name] = value - 1 if value else 1
            self.locks[name] = value
            self.outcome = "ok"
            return
        self.apply_stock(operation, value, payload, target)
        if operation == 101:
            self.locks = dict.fromkeys(self.locks, 0)
        if operation == 142:
            loot, = struct.unpack("<i", payload)
            for index, name in enumerate(self.factors):
                wire = round(self.fields[name] * (1 if name == "cellsMultiplier" else 100))
                armed = self.fields[name] != 1 or loot & (1 << (21 + index))
                self.locks[name] = wire + 1 if armed else 0
        name = BY_OPERATION.get(operation)
        if name in self.counters and self.locks[name]:
            self.locks[name] = value + 1
        if name in self.factors:
            self.locks[name] = value + 1 if self.fields[name] != 1 else 0


    def apply_stock(self, operation, value, payload, target):
        if operation == 1:
            self.outcome = "blocked"
            if operation not in self.skip_effect:
                self.fields["money"] = value
        elif operation in BY_OPERATION and BY_OPERATION[operation] not in ("noMalaise",):
            name = BY_OPERATION[operation]
            self.outcome = "blocked"
            if operation not in self.skip_effect:
                kind = KINDS[name]
                self.fields[name] = value / 100 if kind == "number" else bool(value) if kind == "boolean" else value
        elif operation == 122:
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.fields["noMalaise"] = bool(value)
        elif operation == 101:
            self.outcome = "blocked"
            if operation not in self.skip_effect:
                for name in PREFERENCE_FLAGS:
                    self.fields[name] = False
                for name in ("gameSpeed", "movementSpeed", "damageMultiplier"):
                    self.fields[name] = 1.0
                for name in ("equipmentDropChance", "extraFoodDropChance", "extraGemDropChance",
                             "blueprintDropChance"):
                    self.fields[name] = -1
                self.fields["cellsMultiplier"] = 1
                self.fields["extraJumps"] = 0
        elif operation == 142:
            self.outcome = "ok"
            if operation not in self.skip_effect:
                loot, = struct.unpack_from("<i", payload)
                chance = (value >> 17) & 0x7f
                self.fields["blueprintDropChance"] = chance - 1
                self.fields["cellsMultiplier"] = (value >> 24) + 1
                for slot, name in enumerate(("equipmentDropChance", "extraFoodDropChance",
                                             "extraGemDropChance")):
                    self.fields[name] = ((loot >> (7 * slot)) & 0x7f) - 1
                for slot, name in enumerate(("gameSpeed", "movementSpeed", "damageMultiplier")):
                    self.fields[name] = ((target >> (9 * slot)) & 0x1ff) / 100
                for bit, name in enumerate(PREFERENCE_FLAGS):
                    self.fields[name] = bool(value & (1 << bit))
        elif operation == 100:
            if target != self.scene:
                self.outcome = "stale_scene"
                return
            quality, = struct.unpack_from("<i", payload)
            identifier = payload[4:].decode()
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.spawned = [identifier, str(value)]
                self.detail = str(quality)
        elif operation == 123:
            index, = (value,)
            level, = struct.unpack_from("<i", payload)
            item = self.loadout[index]
            if item is None or item["token"] != target:
                self.outcome = "stale_item"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                item["level"] = level
        elif operation == 139:
            index, = (value,)
            quality, = struct.unpack_from("<i", payload)
            item = self.loadout[index]
            if item is None or item["token"] != target:
                self.outcome = "stale_item"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                item["affixes"] = [affix for affix in item["affixes"] if affix != "QualityUp"]
                item["affixes"] += ["QualityUp"] * quality
        elif operation == 132:
            item = self.loadout[value]
            if item is None or item["token"] != target:
                self.outcome = "stale_item"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                item["affixes"] = ["Freeze"] + [affix for affix in item["affixes"] if affix != "Fire"]
        elif operation == 146:
            item = self.loadout[value]
            if item is None or item["token"] != target:
                self.outcome = "stale_item"
                return
            if value == 4:
                self.outcome = "blocked"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                item["affixes"] = ["Legendary", "Colorless"]
        elif operation in (104, 105):
            item = self.loadout[value]
            identifier = payload.decode()
            if item is None or item["token"] != target:
                self.outcome = "stale_item"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                if operation == 104:
                    item["affixes"].append(identifier)
                else:
                    for key in ("affixes", "inactiveAffixes"):
                        if identifier in item[key]:
                            item[key].remove(identifier)
        elif operation == 102:
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.mutations.append(payload.decode())
        elif operation == 103:
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.mutations.remove(payload.decode())
        elif operation == 133:
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.mutations.clear()
        elif operation == 111:
            self.outcome = "ok"
        elif operation == 112:
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.fields["healings"] = 3
        elif operation == 113:
            if target != self.scene:
                self.outcome = "stale_scene"
                return
            if not self.shop_available or self.shop_uses <= 0:
                self.outcome = "shop_unavailable"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                before = self.shop_uses
                self.shop_uses -= 1
                self.fields["money"] -= self.money_price
                self.detail = f"{before},{self.shop_uses}"
        elif operation == 140:
            if target != self.scene:
                self.outcome = "stale_scene"
                return
            self.outcome = "ok"
            self.detail = "2"
        elif operation == 106:
            if target != self.scene:
                self.outcome = "stale_scene"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.map_revealed = True
        elif operation == 160:
            if target != self.scene:
                self.outcome = "stale_scene"
                return
            self.outcome, self.detail = "ok", "2"
        elif operation == 174:
            if target != self.scene:
                self.outcome = "stale_scene"
                return
            if not 0 <= value <= self.total:
                self.outcome = "blocked"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.remaining = self.total - value
        elif operation == 108:
            if target != self.scene:
                self.outcome = "stale_scene"
                return
            identifier = payload.decode()
            if identifier != "Giant":
                self.outcome = "exit_unavailable"
                return
            self.outcome, self.detail = "ok", identifier
        elif operation == 135:
            if target != self.profile_generation:
                self.outcome = "stale_profile"
                return
            rune = RUNES[value]
            if not self.runes[rune]["available"]:
                self.outcome = "blocked"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.runes[rune] = {"available": False, "owned": True, "active": True}
        elif operation in (141, 145):
            head = operation == 145
            identifier = payload.decode()
            if self.wardrobe is None or target != self.wardrobe[0]:
                self.outcome = "head_unavailable" if head else "outfit_unavailable"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                if head:
                    self.wardrobe[2] = identifier
                else:
                    self.wardrobe[1] = identifier
                self.wardrobe[0] += 1
        elif operation == 147:
            if value != self.profile_generation:
                self.outcome = "stale_profile"
                return
            if self.collector is None or target != self.collector[0] or payload.decode() != self.collector[1]:
                self.outcome = "stale_scene"
                return
            if not self.collector[5]:
                self.outcome = "blocked"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.collector[3] = 0
                self.collector[4] = True
                self.detail = payload.decode()
        elif operation == 152:
            if target != self.profile_generation:
                self.outcome = "stale_profile"
                return
            if value == -1:
                self.outcome, self.detail = "ok", self.listing()
                return
            identifier = DISCOVERABLE[value]
            if identifier not in self.discovery:
                self.outcome = "blocked"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                self.discovery.remove(identifier)
                self.detail = identifier
        elif operation in (171, 172):
            index = 0 if operation == 171 else 1
            item = self.loadout[index]
            if item is None or item["token"] != target or item["ammo"] is None:
                self.outcome = "stale_item"
                return
            if not 0 <= value <= item["ammo"][1]:
                self.outcome = "invalid_value"
                return
            self.outcome = "ok"
            if operation not in self.skip_effect:
                item["ammo"][0] = value
        else:
            raise AssertionError(f"unhandled operation {operation}")


class Harness:
    def __init__(self, binary, work, overlay=None, catalog_rows=None):
        catalog = work / "catalog.json"
        catalog.write_text(json.dumps({"rows": rows if catalog_rows is None else catalog_rows, "names": names}))
        self.overlay = overlay or Overlay()
        self.process = subprocess.Popen([binary, str(catalog)], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, text=True, bufsize=1)

    def send(self, command, **params):
        self.process.stdin.write(json.dumps({"command": command, "params": params}) + "\n")
        self.process.stdin.flush()
        calls = []
        while True:
            line = self.process.stdout.readline()
            assert line, "harness exited"
            message = json.loads(line)
            if "call" in message:
                calls.append(message)
                self.process.stdin.write(json.dumps(self.overlay.handle(message)) + "\n")
                self.process.stdin.flush()
            else:
                message["calls"] = calls
                return message

    def ok(self, command, **params):
        reply = self.send(command, **params)
        assert reply["ok"], reply
        return reply

    def fail(self, command, code, **params):
        reply = self.send(command, **params)
        assert not reply["ok"] and reply["error"]["code"] == code, reply
        return reply

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=10)


def values(live):
    return {row["id"]: row["value"] for row in live["rows"]}


def check_progress_and_area_kills(binary, work):
    harness = Harness(binary, work)
    overlay = harness.overlay

    def observe():
        reply = harness.ok("live_state")
        call, = reply["calls"]
        assert call["call"] == "observe", reply
        return reply["result"]["live"]

    def refuse(field, value):
        reply = harness.fail("live_set", "invalid_value", field=field, value=value)
        assert reply["error"]["presentation"] == "deadcells.error.invalidValue", reply
        assert reply["calls"] == [], reply

    def kills(value):
        live = observe()
        assert live["encounter"]["levelId"] == overlay.level
        counts = [row for row in live["rows"] if row["id"] == "areaKills"]
        if value is None:
            assert counts == [], counts
        else:
            row, = counts
            assert row["value"] == value and row["editable"] is True, row

    try:
        overlay.waiting_for_profile = True
        assert observe() == {"phase": "waiting", "pid": 1234, "rows": []}
        overlay.waiting_for_profile = False
        expected = {"bossStemCells": 4, "forgeInvestedPlus": 88, "forgeInvestedPlusPlus": 26,
                    "forgeInvestedS": 7, "recyclingLevel": 2, "goldReservesLevel": 3}
        for reserves in (3, 0):
            overlay.fields["goldReservesLevel"] = reserves
            expected["goldReservesLevel"] = reserves
            progress = [row for row in observe()["rows"] if row["category"] == "progression"]
            assert [row["id"] for row in progress] == list(expected), progress
            assert {row["id"]: row["value"] for row in progress} == expected, progress
            assert all(row["editable"] is True for row in progress), progress

        # Saved progress, the difficulty and maximum health reach their own operation under the exact owner.
        for field, value, limit in (("bossStemCells", 5, 5), ("forgeInvestedPlus", 300, 99_999),
                                    ("forgeInvestedPlusPlus", 0, 99_999), ("forgeInvestedS", 99_999, 99_999),
                                    ("recyclingLevel", 1, 2), ("goldReservesLevel", 5, 5), ("activeBossCells", 4, 5),
                                    ("maxLife", 4_000, 99_999_999)):
            written = harness.ok("live_set", field=field, value=value, runId=12, metricOwner=71)
            call = packet(written, EDITABLE[field], value)
            assert call["recoverable"] and call["proofContext"], call
            assert values(written["result"]["live"])[field] == value
            refuse(field, limit + 1)
            refuse(field, -1)
            stale = harness.fail("live_set", "stale_run", field=field, value=value, runId=12, metricOwner=70)
            assert not stale["calls"], stale
        refuse("maxLife", 0)
        # The forge never counts more cells than the tier costs.
        overlay.post[29] = lambda state: state.fields.update(forgeInvestedPlus=150)
        capped = harness.fail("live_set", "value_adjusted", field="forgeInvestedPlus", value=500)
        assert capped["error"]["arguments"] == ["500", "150"], capped
        overlay.post.clear()
        # A difficulty that the game mode decides stays as it is.
        overlay.skip_effect.add(49)
        harness.fail("live_set", "action_unavailable", field="activeBossCells", value=1)
        overlay.skip_effect.clear()

        # A resumed run starts mid-biome; an inner room does not reset its counter.
        kills(20)
        refuse("areaKills", 99)
        overlay.scene += 1
        kills(20)
        overlay.remaining -= 1
        kills(21)
        # The write names the area on show, never the one before.
        scene = overlay.scene
        area = dict(action="kills", runId=12, sceneId=scene)
        raised = harness.ok("live_encounter", value=43, **area)
        call = packet(raised, 174, 43, target=scene)
        assert call["recoverable"] and values(raised["result"]["live"])["areaKills"] == 43
        # More enemies die after the count was raised: the counter drops below zero.
        overlay.remaining -= 2
        kills(45)
        packet(harness.ok("live_encounter", value=0, **area), 174, 0, target=scene)
        for value in (44, -1, 1.5, True):
            assert not harness.fail("live_encounter", "invalid_value", value=value, **area)["calls"]
        assert not harness.fail("live_encounter", "invalid_value", **area)["calls"]
        harness.fail("live_encounter", "stale_scene", action="kills", runId=12, sceneId=scene - 1, value=3)
        overlay.force_outcome[174] = "stale_scene"
        harness.fail("live_encounter", "stale_scene", value=3, **area)
        overlay.force_outcome.clear()
        overlay.skip_effect.add(174)
        harness.fail("live_encounter", "outcome_unknown", value=3, **area)
        overlay.skip_effect.clear()
        kills(0)
        overlay.level = "Promenade"
        overlay.scene += 1
        overlay.remaining = overlay.total = 50
        kills(0)
        overlay.remaining = overlay.total = "-"
        kills(None)
    finally:
        harness.close()


def perform(reply):
    calls = [call for call in reply["calls"] if call["call"] == "perform"]
    assert len(calls) == 1, reply["calls"]
    return calls[0]


def packet(reply, operation, value=0, run=12, target=None, payload=""):
    call = perform(reply)
    if target is None:
        target = 71 if BY_OPERATION.get(operation) in Overlay.scoped else 0
    if operation == 173 and BY_OPERATION.get(target) in Overlay.counters and not payload:
        payload = struct.pack("<i", 71).hex()
    assert (call["operation"], call["value"], call["run"], call["target"], call["payload"]) == (
        operation, value, run, target, payload), call
    return call


def check_lost_command_proofs(binary, work):
    """Receipts that show how a lost worker's command ended, and near misses that do not."""
    harness = Harness(binary, work)
    overlay = harness.overlay
    # The Host may send only one-packet commands to recovery; preferences are reapplied instead.
    harness.ok("live_state")
    scalar_proof = perform(harness.ok("live_set", field="money", value=9))["proofContext"]
    assert scalar_proof
    issued = {}
    for command, params, recoverable in (
        ("live_set", dict(field="money", value=9), True),
        ("live_set", dict(field="gameSpeed", value=2), False),
        ("live_set", dict(field="noMalaise", value=True), False),
        ("live_disable", dict(), True),
        ("live_disable", dict(resetDesired=True), False),
        ("live_grant_rune", dict(runId=12, profileGeneration=41, runeId="LadderKey"), True),
    ):
        call = perform(harness.ok(command, **params))
        assert call["recoverable"] is recoverable, (command, params)
        if recoverable:
            assert call["proofContext"], (command, params)
            issued[command] = call["proofContext"]

    def proven(method, outcome, detail="-", sequence=3, proof_context=None, **changes):
        overlay = Overlay()
        overlay.spawned, overlay.outcome, overlay.detail = ["-", "0"], outcome, detail
        for name, value in changes.items():
            setattr(overlay, name, value)
        record = harness.send("prove", method=method, receipt=overlay.receipt(sequence),
                              proofContext=proof_context)["proven"]
        if record is not None:
            assert record == dict(method=method, requestId="lost", ackSequence=3, runId=12, outcome=outcome), record
        return record is not None

    # The exact issued proof must match both the native owner and value.
    values_at_target = dict(Overlay().fields, money=9)
    assert proven("live_set", "blocked", fields=values_at_target, proof_context=scalar_proof)
    assert not proven("live_set", "blocked", fields=dict(values_at_target, money=10), proof_context=scalar_proof)
    assert not proven("live_set", "blocked", fields=values_at_target, metric_owner=72, proof_context=scalar_proof)
    assert proven("live_set", "stale_metric_owner", metric_owner=72, proof_context=scalar_proof)
    # The previous fixed gate is independent proof: exact scalar alone cannot
    # settle a lost edit that was supposed to move an already armed target.
    harness.ok("live_set", lockField="curseCounter", value=True, runId=12)
    locked_proof = perform(harness.ok("live_set", field="curseCounter", value=4))["proofContext"]
    locked_values = dict(Overlay().fields, curseCounter=4)
    locked_targets = dict(Overlay().locks, curseCounter=5)
    assert proven("live_set", "blocked", fields=locked_values, locks=locked_targets, proof_context=locked_proof)
    assert not proven("live_set", "blocked", fields=locked_values, locks=dict(locked_targets, curseCounter=0),
                      proof_context=locked_proof)
    harness.ok("live_disable", resetDesired=True)

    rune = {"LadderKey": {"available": False, "owned": True, "active": True}}
    # The live conversion records the exact witness before its packet, not
    # the receipt after the command. Keep all other slots' bindings intact.
    original = Overlay().loadout
    legendary = original.copy()
    legendary[0] = dict(original[0], affixes=["Legendary", "Colorless"])
    conversion = perform(harness.ok("live_make_legendary", runId=12, slot="weapon1", token=2))
    proof = conversion["proofContext"]
    assert conversion["recoverable"] and proof
    locked = Overlay().runes
    locked["TeleportKey"] = dict(locked["TeleportKey"], active=False)
    # No old context can prove a success for an unidentified target.
    for method, outcome, detail in (
        ("live_set", "blocked", "-"), ("live_set", "-", "-"), ("live_set", "ok", "-"),
        ("live_disable", "blocked", "-"), ("live_refill_flasks", "ok", "-"),
        ("live_refresh_shop", "ok", "2,1"), ("live_restock_shop", "ok", "2"),
        ("live_blueprint_discovery", "ok", "IceShield"), ("live_spawn_equipment", "ok", "1"),
        ("live_mutation", "ok", "-"), ("live_grant_rune", "ok", "-"),
        ("live_outfit", "ok", "-"), ("live_complete_collector", "ok", "QuickSword"),
    ):
        assert not proven(method, outcome, detail), method
    for method, refusal in (("live_set", "stale_item"), ("live_refill_flasks", "blocked"),
                            ("live_refill_flasks", "stale_scene"), ("live_refresh_shop", "shop_unavailable")):
        assert proven(method, refusal), method

    # Actual emitted contexts, opposite/requested outcomes, and stale runs.
    def capture(method, **params):
        call = perform(harness.ok(method, **params))
        assert call["recoverable"] and call["proofContext"], (method, params)
        return call["proofContext"]

    run, scene, profile = 12, 35, 41
    disable = issued["live_disable"]
    assert proven("live_disable", "blocked", proof_context=disable)
    assert not proven("live_disable", "blocked", fields=dict(Overlay().fields, invincible=True), proof_context=disable)
    assert not proven("live_disable", "blocked", locks=dict(Overlay().locks, curseCounter=3), proof_context=disable)

    refill = capture("live_refill_flasks", runId=run)
    assert proven("live_refill_flasks", "ok", proof_context=refill)
    assert not proven("live_refill_flasks", "ok", run_id=13, proof_context=refill)
    assert not proven("live_refill_flasks", "-", proof_context=refill)
    assert not proven("live_restock_shop", "ok", "2", proof_context=refill)

    refresh = capture("live_refresh_shop", runId=run, sceneId=scene)
    assert proven("live_refresh_shop", "ok", "2,1", proof_context=refresh)
    assert not proven("live_refresh_shop", "ok", "2,x", proof_context=refresh)
    restock = capture("live_restock_shop", runId=run, sceneId=scene)
    assert proven("live_restock_shop", "ok", "2", proof_context=restock)
    assert not proven("live_restock_shop", "ok", "4", proof_context=restock)

    mutation = capture("live_mutation", action="add", runId=run, id="Frenzy")
    assert proven("live_mutation", "ok", mutations=["Poison", "Frenzy"], proof_context=mutation)
    assert not proven("live_mutation", "ok", mutations=["Poison"], proof_context=mutation)

    reveal = capture("live_encounter", action="reveal", runId=run, sceneId=scene)
    assert proven("live_encounter", "ok", map_revealed=True, proof_context=reveal)
    assert not proven("live_encounter", "ok", map_revealed=False, proof_context=reveal)
    area_kills = capture("live_encounter", action="kills", runId=run, sceneId=scene, value=30)
    assert proven("live_encounter", "ok", remaining=13, proof_context=area_kills)
    assert not proven("live_encounter", "ok", remaining=14, proof_context=area_kills)
    teleporters = capture("live_encounter", action="teleporters", runId=run, sceneId=scene)
    assert proven("live_encounter", "ok", "2", proof_context=teleporters)
    assert not proven("live_encounter", "ok", "-", proof_context=teleporters)

    ammo = capture("live_set", field="ammo", value=5, runId=run, slot="weapon1", token=2)
    magazine = Overlay().loadout
    magazine[0] = dict(magazine[0], ammo=[5, 12])
    assert proven("live_set", "ok", loadout=magazine, proof_context=ammo)
    assert not proven("live_set", "ok", proof_context=ammo)
    magazine[0] = dict(magazine[0], token=99)
    assert not proven("live_set", "ok", loadout=magazine, proof_context=ammo)

    material = capture("live_set", field="heroInfection", value=25.5)
    assert proven("live_set", "blocked", fields=dict(Overlay().fields, heroInfection=25.5), proof_context=material)
    assert not proven("live_set", "blocked", fields=dict(Overlay().fields, heroInfection=25), proof_context=material)
    assert not proven("live_set", "blocked", fields=dict(Overlay().fields, heroInfection=25.5),
                      metric_owner=72, proof_context=material)

    spawn = capture("live_spawn_equipment", runId=run, sceneId=scene, id="QuickSword", level=3, quality=1)
    assert proven("live_spawn_equipment", "ok", "1", spawned=["QuickSword", "3"], proof_context=spawn)
    assert not proven("live_spawn_equipment", "ok", "1", spawned=["BeginnerBow", "3"], proof_context=spawn)
    assert not proven("live_spawn_equipment", "ok", "1", spawned=["QuickSword", "4"], proof_context=spawn)
    assert not proven("live_spawn_equipment", "ok", "2", spawned=["QuickSword", "3"], proof_context=spawn)

    blueprint = capture("live_blueprint_discovery", runId=run, profileGeneration=profile, action="options")
    assert proven("live_blueprint_discovery", "ok", "-", proof_context=blueprint)
    assert proven("live_blueprint_discovery", "ok", "-,IceShield,GuillainThief", proof_context=blueprint)
    assert not proven("live_blueprint_discovery", "ok", "-,IceShield,QuickSword", proof_context=blueprint)
    discovered = capture("live_blueprint_discovery", runId=run, profileGeneration=profile, action="discover", id="IceShield")
    assert proven("live_blueprint_discovery", "ok", "IceShield", proof_context=discovered)
    assert not proven("live_blueprint_discovery", "ok", "GuillainThief", proof_context=discovered)
    assert not proven("live_blueprint_discovery", "ok", "IceShield", profile_generation=42, proof_context=discovered)

    outfit = capture("live_outfit", runId=run, generation=61, id="GuillainThief")
    assert proven("live_outfit", "ok", wardrobe=[62, "GuillainThief", "BaseFlame"], proof_context=outfit)
    assert not proven("live_outfit", "ok", proof_context=outfit)
    head = capture("live_head", runId=run, generation=62, id="FreeFlame")
    assert proven("live_head", "ok", wardrobe=[63, "GuillainThief", "FreeFlame"], proof_context=head)
    assert not proven("live_head", "ok", wardrobe=[63, "GuillainThief", "BaseFlame"], proof_context=head)

    affix = capture("live_affix", action="add", runId=run, slot="weapon1", token=2, id="Freeze")
    added = Overlay().loadout
    added[0] = dict(added[0], affixes=added[0]["affixes"] + ["Freeze"])
    assert proven("live_affix", "ok", loadout=added, proof_context=affix)
    assert not proven("live_affix", "ok", proof_context=affix)

    # Same exact predicate and issued run on live and retained paths.
    assert proven("live_make_legendary", "ok", loadout=legendary, proof_context=proof)
    assert not proven("live_make_legendary", "ok", loadout=legendary)  # legacy keyed row
    assert not proven("live_make_legendary", "ok", loadout=legendary, proof_context="bm90LWpzb24=")
    # A keyed legacy receipt can still settle a definite, non-executing
    # refusal without reconstructing any successful conversion's readback.
    for refusal in ("blocked", "stale_item"):
        assert proven("live_make_legendary", refusal)
        assert proven("live_make_legendary", refusal, proof_context=proof)
        assert not proven("live_make_legendary", refusal, run_id=13, proof_context=proof)
    assert not proven("live_make_legendary", "outcome_unknown", proof_context=proof)
    assert not proven("live_make_legendary", "outcome_unknown")
    assert not proven("live_make_legendary", "ok", loadout=legendary, run_id=13, proof_context=proof)
    other_legendary = original.copy()
    other_legendary[2] = dict(original[2], affixes=["Legendary", "Colorless"])
    assert not proven("live_make_legendary", "ok", loadout=other_legendary, proof_context=proof)
    for changed in ({"token": 20}, {"itemId": "BeginnerBow"}, {"level": 3},
                    {"affixes": ["Legendary", "Colorless", "QualityUp"]}):
        wrong = legendary.copy()
        wrong[0] = dict(legendary[0], **changed)
        assert not proven("live_make_legendary", "ok", loadout=wrong, proof_context=proof), changed
    wrong = legendary.copy()
    wrong[2] = dict(legendary[2], token=21)
    assert not proven("live_make_legendary", "ok", loadout=wrong, proof_context=proof)
    wrong = legendary.copy()
    wrong[2] = None
    assert not proven("live_make_legendary", "ok", loadout=wrong, proof_context=proof)
    rune_proof = issued["live_grant_rune"]
    assert proven("live_grant_rune", "ok", runes=locked | rune, proof_context=rune_proof)
    assert not proven("live_grant_rune", "ok", proof_context=rune_proof)  # existing TeleportKey isn't requested LadderKey
    assert not proven("live_grant_rune", "ok", runes=locked | rune, profile_generation=42, proof_context=rune_proof)
    collector_proof = capture("live_complete_collector", runId=run, profileGeneration=profile, menuID=7, id="QuickSword")
    paid = [7, "QuickSword", 20, 0, True, True]
    assert proven("live_complete_collector", "ok", "QuickSword", collector=paid, proof_context=collector_proof)
    wrong = [7, "Whip", 20, 0, True, True]
    assert not proven("live_complete_collector", "ok", "Whip", collector=wrong, proof_context=collector_proof)
    assert not proven("live_complete_collector", "ok", "QuickSword", collector=[8, *paid[1:]], proof_context=collector_proof)
    assert not proven("live_complete_collector", "ok", "QuickSword", profile_generation=42, collector=paid, proof_context=collector_proof)
    # Re-applying already saved settings has its own exact readback, including
    # the lock state; a nominal success for a partial plan is not settlement.
    harness.ok("set_desired", feature="invincible", value=True)
    harness.ok("set_desired", feature="damageMultiplier", value=1.5)
    preferences = capture("live_apply_preferences", pid=1234, runId=run)
    applied_fields, applied_locks = dict(overlay.fields), dict(overlay.locks)
    assert proven("live_apply_preferences", "ok", fields=applied_fields, locks=applied_locks, proof_context=preferences)
    assert not proven("live_apply_preferences", "ok", fields=dict(applied_fields, invincible=False),
                      locks=applied_locks, proof_context=preferences)
    assert not proven("live_apply_preferences", "ok", fields=applied_fields,
                      locks=dict(applied_locks, damageMultiplier=0), proof_context=preferences)
    # Known incomplete cleanup is a real readback, not terminal transport
    # uncertainty. It uses the same selected-effect proof as retained recovery.
    overlay.skip_effect.add(101)
    incomplete = harness.fail("live_disable", "effects_unconfirmed")
    assert not incomplete["completedUnconfirmed"] and values(incomplete["state"]["live"])["invincible"]
    assert harness.ok("live_state")["result"]["connected"]
    overlay.skip_effect.clear()
    harness.ok("live_disable", resetDesired=True)
    whole = Overlay()
    whole.spawned, whole.outcome, whole.detail = ["-", "0"], "ok", "-"
    text = whole.receipt(3)
    for broken in ("", "ok", "\x1f".join(text.split("\x1f")[:-3]), text + "\x1f-", text.replace("PrisonStart", "", 1)):
        assert harness.send("prove", method="live_refill_flasks", receipt=broken)["proven"] is None, broken[:40]
    harness.close()
    print("deadcells_lost_command_proofs_ok")


def check_workbench_percent_writes(binary, work):
    """Check actual controller output against an independent synthetic peer."""
    harness = Harness(binary, work)
    overlay = harness.overlay
    vectors = (
        ("gameSpeed", 15, ((0.25, 25), (3, 300), (1.25, 125)), (0, 0.24, 3.01)),
        ("movementSpeed", 153, ((0.25, 25), (3, 300), (1.25, 125)), (0.24, 3.01)),
        ("damageMultiplier", 154, ((0.25, 25), (3, 300), (1.25, 125)), (0.24, 3.01)),
        ("cellsMultiplier", 155, ((20, 20), (1, 1), (2, 2)), (0, 1.5, 21)),
    )
    chances = {"blueprintDropChance": 0, "equipmentDropChance": -1,
               "extraFoodDropChance": 0, "extraGemDropChance": 100}

    def expect_values(actual, expected):
        for key, wanted in expected.items():
            assert type(actual[key]) is type(wanted) and actual[key] == wanted, (key, actual[key], wanted)

    def expect_preference_state(expected, *, pending):
        reply = harness.ok("live_state")
        assert [call["call"] for call in reply["calls"]] == ["observe"], reply
        live = reply["result"]["live"]
        assert (live.get("preferencesPending") is True) == pending, live
        expect_values(values(live), expected)

    def stage(expected):
        for field, value in expected.items():
            reply = harness.ok("set_desired", feature=field, value=value)
            assert reply["calls"] == [] and "live" not in reply["result"], reply
            expect_values(reply["result"]["desired"], {field: value})

    try:
        # Detached and waiting both refuse a write without going to the peer.
        for field, _, choices, _ in vectors:
            refusal = harness.fail("live_set", "runtime_not_ready", field=field, value=choices[-1][0])
            assert refusal["calls"] == [], refusal
        overlay.waiting_for_profile = True
        waiting = harness.ok("live_state")
        assert waiting["result"]["live"]["phase"] == "waiting", waiting
        refused = harness.fail("live_apply_preferences", "runtime_not_ready", pid=1234, runId=12)
        assert refused["calls"] == [], refused
        overlay.waiting_for_profile = False
        harness.ok("live_state")

        for field, operation, choices, invalid in vectors:
            for value in invalid:
                refused = harness.fail("live_set", "invalid_value", field=field, value=value)
                assert refused["calls"] == [], refused
            for value, encoded in choices:
                reply = harness.ok("live_set", field=field, value=value)
                call = packet(reply, operation, encoded)
                assert call["method"] == "live_set" and type(call["value"]) is int, call
                expect_values(values(reply["result"]["live"]), {field: value})
                expect_values(reply["result"]["desired"], {field: value})

        # Start from a distinctly different readback, not a batch that merely
        # echoes scalar writes. A passive read can't change the observed state.
        native = {"gameSpeed": 1, "movementSpeed": 1, "damageMultiplier": 1, "cellsMultiplier": 1,
                  **dict.fromkeys(chances, -1)}
        first = {"gameSpeed": 0.25, "movementSpeed": 1.25, "damageMultiplier": 1.25, "cellsMultiplier": 2, **chances}
        harness.ok("live_disable", resetDesired=True)
        expect_preference_state(native, pending=False)
        stage(first)
        expect_preference_state(native, pending=True)
        for owner in ({"pid": 999, "runId": 12}, {"pid": 1234, "runId": 13}):
            refused = harness.fail("live_apply_preferences", "stale_run", **owner)
            assert refused["calls"] == [], refused
        applied = harness.ok("live_apply_preferences", pid=1234, runId=12)
        # The count contributes one (unlike the single edit's two); zero
        # chances and native chances must not share the same encoding.
        call = packet(applied, 142, (1 << 24) | (1 << 17),
                      target=25 | (125 << 9) | (125 << 18),
                      payload=struct.pack("<i", (1 << 7) | (101 << 14)).hex())
        assert call["method"] == "live_apply_preferences" and type(call["value"]) is int, call
        expect_values(values(applied["result"]["live"]), first)
        expect_preference_state(first, pending=False)

        # Distinct movement/damage values catch an accidental lane swap.
        # If only damage fails to read back, a partial batch must not succeed.
        stage({"movementSpeed": 1.75, "damageMultiplier": 2.25, "cellsMultiplier": 3})
        expect_preference_state(first, pending=True)
        overlay.post[142] = lambda state: state.fields.update(damageMultiplier=1.25)
        unknown = harness.fail("live_apply_preferences", "outcome_unknown", pid=1234, runId=12)
        packet(unknown, 142, (2 << 24) | (1 << 17), target=25 | (175 << 9) | (225 << 18),
               payload=struct.pack("<i", (1 << 7) | (101 << 14)).hex())
        assert unknown["error"]["presentation"] == "host.backend.error.targetOutcomeUnknown", unknown
        # Retire the old authorization, then allow a fresh pure read.
        refused = harness.fail("live_set", "runtime_not_ready", field="damageMultiplier", value=1.5)
        assert not refused["calls"]
        assert [c["call"] for c in harness.ok("live_state")["calls"]] == ["observe"]
        assert unknown["state"]["live"]["phase"] == "unavailable"
        overlay.post.clear()
        packet(harness.ok("live_set", field="money", value=615), 1, 615)
    finally:
        harness.close()
    print("deadcells_workbench_percent_command_paths_ok")


def check_malaise_metric_owner(binary, work):
    harness = Harness(binary, work)
    overlay = harness.overlay
    try:
        offline = harness.ok("pack_status")["result"]["workbench"]["controls"]
        assert "preEntry" not in offline["malaise"] and "binding" not in offline["malaise"]
        ready = harness.ok("pack_connect")["result"]["workbench"]["controls"]
        old = ready["malaise"]["binding"]
        assert old["metricOwner"] == 71 and ready["clearMalaise"]["binding"] == old
        assert "preEntry" not in ready["malaise"]
        # The same run may publish another Hero/metric owner.
        overlay.metric_owner = 72
        refused = harness.fail("pack_action", "stale_run", control="malaise", value=90, **old)
        assert perform(refused)["target"] == 71 and overlay.fields["heroInfection"] == 12.5
        current = harness.ok("pack_status")["result"]["workbench"]["controls"]
        new_owner = current["clearMalaise"]["binding"]
        assert new_owner["metricOwner"] == 72
        missing = dict(new_owner)
        del missing["metricOwner"]
        assert not harness.fail("pack_action", "stale_run", control="clearMalaise", **missing)["calls"]
        cleared = harness.ok("pack_action", control="clearMalaise", **new_owner)
        assert perform(cleared)["target"] == 72 and overlay.fields["heroInfection"] == 0
    finally:
        harness.close()
    print("deadcells_malaise_exact_owner_ok")


def check_metric_locks(binary, work):
    owner = {"pid": 1234, "runId": 12}
    metric_owner = {**owner, "metricOwner": 71}
    overlay = Overlay()
    h = Harness(binary, work, overlay)

    def action(control, value):
        return h.ok("pack_action", control=control, value=value,
                    **(owner if control.removesuffix("Lock") in overlay.factors else metric_owner))

    def controls(reply):
        return reply["result"]["workbench"]["controls"]

    try:
        assert not h.fail("pack_set_desired", "invalid_value", control="curseLock", value=True)["calls"]
        for key, factor in zip(overlay.factors, (1.25, 1.5, 2)):
            offline = controls(h.ok("pack_set_desired", control=key, value=factor))
            assert offline[key + "Lock"]["value"] and not offline[key + "Lock"]["active"]
        released = controls(h.ok("pack_set_desired", control="movementSpeedLock", value=False))
        assert released["movementSpeed"]["value"] == 1.25 and not released["movementSpeedLock"]["value"]
        connected = controls(h.ok("pack_connect"))
        assert not connected["movementSpeedLock"]["active"] and overlay.fields["movementSpeed"] == 1
        assert connected["damageMultiplierLock"]["active"] and connected["cellsMultiplierLock"]["active"]
        assert not h.fail("pack_action", "stale_run", control="curseLock", value=True, pid=1234, runId=13)["calls"]
        assert not h.fail("pack_action", "invalid_value", control="curseLock", value=1, **metric_owner)["calls"]
        for key, field, new in zip(("brutality", "tactics", "survival", "curse", "scrollFragments"),
                                   overlay.counters, (12, 13, 14, 0, 0), strict=True):
            lock = key + "Lock"
            before = overlay.fields[field]
            armed = action(lock, True)
            packet(armed, 173, before + 1, target=EDITABLE[field])
            assert controls(armed)[lock]["active"]
            changed = action(key, new)
            assert overlay.locks[field] == new + 1 and controls(changed)[lock]["active"]
            off = action(lock, False)
            packet(off, 173, 0, target=EDITABLE[field])
            assert not controls(off)[lock]["active"] and overlay.fields[field] == new
        for key, factor, wire in zip(overlay.factors, (1.25, 1.5, 2), (125, 150, 2), strict=True):
            lock = key + "Lock"
            off = controls(action(lock, False))
            assert off[key]["value"] == factor and overlay.fields[key] == 1 and not off[lock]["value"]
            on = action(lock, True)
            packet(on, 173, wire + 1, target=EDITABLE[key])
            assert controls(on)[lock]["active"] and overlay.fields[key] == factor
            assert not controls(action(key, 1))[lock]["value"]
            assert controls(action(lock, True))[lock]["active"]  # explicit neutral
        # A replacement inventory with the same run/value must not acquire
        # the old rendered lock. The original request proves a refusal.
        overlay.metric_owner = 72
        stale = h.fail("pack_action", "stale_metric_owner", control="curseLock", value=True, **metric_owner)
        assert not overlay.locks["curseCounter"]
        assert stale["state"]["workbench"]["controls"]["curse"]["binding"]["metricOwner"] == 72
        metric_owner["metricOwner"] = 72
        assert controls(action("curseLock", True))["curseLock"]["active"]
        h.ok("pack_disconnect")
        assert all(value == 0 for value in overlay.locks.values())
        reattached = controls(h.ok("pack_connect"))
        assert all(reattached[name + "Lock"]["active"] for name in overlay.factors)
        assert not reattached["curseLock"]["value"]
        action("curseLock", True)
        cleared = controls(h.ok("pack_disable_all"))
        assert all(value == 0 for value in overlay.locks.values())
        assert not any(cleared[name + "Lock"]["value"] for name in (*overlay.factors, "curse"))
        # A matched numeric value with no corresponding gate is not confirmation.
        overlay.post[173] = lambda state: state.locks.update(curseCounter=0)
        unknown = h.fail("pack_action", "outcome_unknown", control="curseLock", value=True, **metric_owner)
        packet(unknown, 173, 1, target=10, payload=struct.pack("<i", 72).hex())
        assert not any(call["call"] == "perform" for call in h.ok("pack_status")["calls"])
    finally:
        h.close()
    print("deadcells_metric_lock_owners_release_reconnect_and_exact_readback_ok")


def check_pack_workbench(binary, work):
    """The production pack sends the same receipt-validated commands, without its SwiftUI model."""
    declaration = json.loads((ROOT / "Modules/deadcells/workbench.json").read_text())
    controls = {}
    for section in declaration["sections"]:
        for group in section["groups"]:
            items = group.get("metrics", []) + group.get("rows", [])
            if "row" in group:
                items.append(group["row"])
            if group["kind"] == "editor":
                items += group["editor"]["inputs"] + group["editor"]["actions"]
            for item in items:
                controls[item["id"]] = item
                for extra in ("lock", "maximumEdit"):
                    if extra in item:
                        controls[item[extra]["id"]] = item[extra]
                controls.update({entry["id"]: entry for entry in item.get("inputs", [])})
    h = Harness(binary, work)
    overlay = h.overlay

    def report(reply):
        state = reply["result"]["workbench"]
        assert set(state["controls"]) == set(controls), (set(controls) - set(state["controls"]), set(state["controls"]) - set(controls))
        for entry in state["controls"].values():
            choices = [item["id"] for item in entry.get("choices", [])]
            assert len(choices) == len(set(choices)), choices
        return state

    def action(state, controlID, command="pack_action", **params):
        binding = state["controls"][controlID]["binding"]
        return h.ok(command, control=controlID, **binding, **params)

    try:
        offline = h.ok("pack_status")
        state = report(offline)
        assert not offline["calls"] and not state["connected"]
        assert "value" not in state["controls"]["health"]
        assert "value" not in state["controls"]["gold"]
        assert "selectionOwner" not in state["controls"]["equippedSlot"]
        assert state["controls"]["spawnLevel"]["selected"] == 1 and state["controls"]["spawnLevel"]["issue"]
        assert state["controls"]["spawnQuality"]["selected"] == "0" and state["controls"]["spawnQuality"]["issue"]
        assert state["controls"]["infiniteHealth"]["value"] is False
        state = report(h.ok("pack_set_desired", control="infiniteHealth", value=True))
        assert state["controls"]["infiniteHealth"]["value"] is True and state["controls"]["infiniteHealth"]["active"] is False
        state = report(h.ok("pack_set_desired", control="gameSpeed", value=1.5))
        assert state["settings"]["gameSpeed"] == 1.5
        assert state["controls"]["gameSpeed"]["readback"]["kind"] == "setting"
        fresh = Harness(binary, work)
        try:
            restored = fresh.ok("pack_restore", **state["settings"])
            assert restored["result"]["workbench"]["settings"] == state["settings"]
            assert restored["target"] == {"kind": "independent"} and not restored["calls"]
        finally:
            fresh.close()
        assert not h.fail("pack_action", "not_connected", control="gold", pid=1234, runId=12, value=1)["calls"]
        overlay.waiting_for_profile = True
        wait = h.ok("pack_connect")
        pending = report(wait)
        assert pending["waiting"] and not pending["connected"]
        assert [call["call"] for call in wait["calls"]] == ["observe"]
        overlay.waiting_for_profile = False
        connected = h.ok("pack_connect")
        state = report(connected)
        assert [call["call"] for call in connected["calls"]] == ["observe", "perform"] and connected["calls"][1]["operation"] == 142
        assert state["connected"] and not state.get("waiting", False)
        assert state["controls"]["infiniteHealth"]["active"] is True
        assert state["controls"]["gameSpeed"]["value"] == 1.5
        assert state["controls"]["gameSpeed"]["readback"]["kind"] == "coefficient"
        # A Worker that already has a live owner cannot be seeded again.
        late_restore = h.fail("pack_restore", "invalid_value", **state["settings"])
        assert not late_restore["calls"]
        assert late_restore["desired"] == state["settings"]
        assert state["controls"]["health"]["value"] == 100 and state["controls"]["maxHealth"]["value"] == 120
        assert state["controls"]["ammo"]["value"] == 7 and state["controls"]["ammo"]["capacity"] == 12
        assert "value" not in state["controls"]["ammoSecondary"]
        assert state["controls"]["equippedSlot"]["selected"] == "weapon1"
        assert "binding" not in state["controls"]["equippedSlot"] and "value" not in state["controls"]["equippedSlot"]
        assert state["controls"]["equippedSlot"]["selectionOwner"] == state["controls"]["gearLevel"]["binding"]
        assert state["controls"]["spawnChoice"]["choices"]
        assert "issue" not in state["controls"]["spawnLevel"] and "issue" not in state["controls"]["spawnQuality"]
        # Two identical equipped copies have separate native slots and labels;
        # a menu captured for the old inventory cannot acquire the new one.
        old_slot_owner = state["controls"]["gearLevel"]["binding"]
        overlay.loadout[1] = {**overlay.loadout[0], "slot": "weapon2", "token": 8, "ammo": None}
        twins = report(h.ok("pack_status"))
        options = {choice["id"]: choice for choice in twins["controls"]["equippedSlot"]["choices"]}
        assert options["weapon1"]["names"] == options["weapon2"]["names"]
        assert options["weapon1"]["detail"][-1]["arguments"] == ["1"] and options["weapon2"]["detail"][-1]["arguments"] == ["2"]
        assert not h.fail("pack_action", "stale_run", control="gearLevel", slot="weapon2", level=4, **old_slot_owner)["calls"]
        assert twins["controls"]["gearLevel"]["binding"]["slots"]["weapon2"] == 8
        assert twins["controls"]["equippedSlot"]["selectionOwner"]["slots"]["weapon2"] == 8
        overlay.loadout[1]["itemId"] = "FrostBow"
        overlay.fields.update(infiniteAmmo=True, gameTimeS=734.283333333358)
        bow = report(h.ok("pack_status"))["controls"]
        assert bow["infiniteAmmo"]["active"] and bow["levelTime"]["value"] == 734.28
        overlay.fields.update(infiniteAmmo=False, gameTimeS=7.25)
        overlay.loadout[1] = None
        state = report(h.ok("pack_status"))
        assert not h.fail("pack_action", "invalid_value", control="setModifier", slot="weapon1", id="add:Fire", **state["controls"]["setModifier"]["binding"])["calls"]
        assert state["controls"]["unlockRuneChoice"]["choices"][1]["enabled"] is False
        assert state["controls"]["wearOutfitChoice"]["value"] == "SkinBase"
        assert state["controls"]["collectorProgress"]["subject"]["id"] == "QuickSword"
        assert not h.fail("pack_set_desired", "invalid_value", control="infiniteHealth", value=False)["calls"]
        # Before a write, a different binding is refused without a native packet.
        for bad in ({"pid": 2, "runId": 12}, {"pid": 1234, "runId": 13}, {"pid": 1234}):
            reply = h.fail("pack_action", "stale_run", control="gold", value=7, **bad)
            assert not reply["calls"]
        # Every saved value, the difficulty, the kills and the maximum write through their card.
        before, remaining = dict(overlay.fields), overlay.remaining
        assert state["controls"]["activeBossCells"]["ceiling"] == 4 and state["controls"]["bossStemCells"]["minimum"] == 2
        assert state["controls"]["areaKills"]["ceiling"] == 43
        for control, operation, value, target in (
            ("maxHealth", 5, 400, 71), ("activeBossCells", 49, 1, 71), ("bossStemCells", 28, 3, 71),
            ("forgeLevel", 29, 90, 71), ("forgeInvestedPlusPlus", 30, 40, 71), ("forgeInvestedS", 31, 0, 71),
            ("recyclingLevel", 32, 0, 71), ("goldReservesLevel", 33, 5, 71), ("areaKills", 174, 40, 35),
        ):
            written = action(state, control, value=value)
            packet(written, operation, value, target=target)
            assert report(written)["controls"][control]["value"] == value, control
        overlay.scene += 1
        assert not h.fail("pack_action", "stale_run", control="areaKills", value=1,
                          **{**state["controls"]["areaKills"]["binding"], "sceneId": 36})["calls"]
        assert report(h.ok("pack_status"))["controls"]["areaKills"]["binding"]["sceneId"] == 36
        assert not h.fail("pack_action", "stale_run", control="areaKills", value=1,
                          **state["controls"]["areaKills"]["binding"])["calls"]
        overlay.scene -= 1
        overlay.fields, overlay.remaining = before, remaining
        state = report(h.ok("pack_status"))
        written = action(state, "gold", value=87)
        packet(written, 1, 87)
        state = report(written)
        assert state["controls"]["gold"]["value"] == 87 and state["shortcutFeedback"] == "completed"
        written = action(state, "ammo", value=5)
        packet(written, 171, 5, target=2)
        state = report(written)
        assert state["controls"]["ammo"]["value"] == 5
        action_reply = action(state, "rapidFire", value=True)
        packet(action_reply, 129, 1)
        state = report(action_reply)
        assert state["controls"]["rapidFire"]["value"] and state["controls"]["rapidFire"]["dormant"] and not state["controls"]["rapidFire"]["active"]
        assert state["shortcutFeedback"] == "deferred"
        read = h.ok("pack_status")
        assert [call["call"] for call in read["calls"]] == ["observe"] and read["calls"][0]["attaching"] is False
        state = report(read)
        assert state["controls"]["wearOutfitChoice"]["value"] == "SkinBase"
        # All editor operations use one exact loadout witness. A choice is
        # local to Core; only a genuine mutation names the chosen slot.
        previous_item = state["controls"]["gearLevel"]["binding"]
        assert previous_item["slots"] == {"weapon1": 2, "skill1": 5, "amulet": 9}
        assert state["controls"]["gearLevelInput"]["variants"]["skill1"]["value"] == 3
        for op in ("quality", "makeLegendary", "setModifier", "reforge"):
            assert state["controls"][op]["binding"] == previous_item
        assert not h.fail("pack_action", "invalid_value", control="gearLevel", level=4, **previous_item)["calls"]
        assert not h.fail("pack_action", "invalid_value", control="gearLevel", slot="skill1", token=2, level=4, **previous_item)["calls"]
        assert not h.fail("pack_action", "invalid_value", control="gearLevel", slot="weapon2", level=4, **previous_item)["calls"]
        # A replacement in the same slot retires the old rendered binding.
        overlay.loadout[2]["token"] = 15
        state = report(h.ok("pack_status"))
        assert not h.fail("pack_action", "stale_run", control="gearLevel", slot="skill1", level=4, **previous_item)["calls"]
        selected_owner = state["controls"]["equippedSlot"]["selectionOwner"]
        assert selected_owner != previous_item
        level = action(state, "gearLevel", slot="skill1", level=4)
        packet(level, 123, 2, target=15, payload=struct.pack("<i", 4).hex())
        state = report(level)
        assert state["controls"]["gearLevelInput"]["variants"]["skill1"]["value"] == 4
        assert state["controls"]["equippedSlot"]["selectionOwner"] == selected_owner
        assert state["controls"]["equippedSlot"]["selectionOwner"]["slots"]["skill1"] == 15
        assert state["controls"]["gearLevelInput"]["variants"]["weapon1"]["value"] == 2
        assert state["controls"]["quality"]["subjectActions"]["amulet"]["issue"]["key"] == "deadcells.feature.equipment.amuletQualityUnavailable"
        assert "amulet" not in state["controls"]["quality"]["allowedSubjects"]
        assert not h.fail("pack_action", "not_connected", control="quality", slot="amulet", quality="2", **state["controls"]["quality"]["binding"])["calls"]
        assert not h.fail("pack_action", "invalid_value", control="setModifier", slot="skill1", id="add:Freeze", **state["controls"]["setModifier"]["binding"])["calls"]
        quality = action(state, "quality", slot="weapon1", quality="2")
        packet(quality, 139, 0, target=2, payload=struct.pack("<i", 2).hex())
        state = report(quality)
        assert state["controls"]["gearQualityInput"]["variants"]["weapon1"]["value"] == "2"
        assert state["controls"]["equippedSlot"]["selectionOwner"] == selected_owner
        modifier = action(state, "setModifier", slot="weapon1", id="add:Freeze")
        packet(modifier, 104, 0, target=2, payload=b"Freeze".hex())
        state = report(modifier)
        reforge = action(state, "reforge", slot="weapon1")
        packet(reforge, 132, 0, target=2)
        state = report(reforge)
        legendary = action(state, "makeLegendary", slot="weapon1")
        packet(legendary, 146, 0, target=2)
        state = report(legendary)
        assert "weapon1" not in state["controls"]["makeLegendary"]["allowedSubjects"]
        # Choices remain bilingual and scoped to scene/profile.
        assert state["controls"]["exitChoice"]["choices"][0]["names"]["zh-CN"] == "巨人出口"
        assert state["controls"]["mutationChoice"]["choices"][0]["id"] == "Frenzy"
        state = report(action(state, "acquireMutation", group="general", id="Frenzy"))
        assert {choice["id"] for choice in state["controls"]["removeMutationChoice"]["choices"]} == {"Poison", "Frenzy"}
        state = report(action(state, "removeMutation", id="Poison"))
        assert [choice["id"] for choice in state["controls"]["removeMutationChoice"]["choices"]] == ["Frenzy"]
        state = report(action(state, "unlockBlueprint", id="IceShield"))
        assert not state["controls"]["unlockBlueprintChoice"]["choices"]
        state = report(action(state, "wearOutfit", id="GuillainThief"))
        assert state["controls"]["wearOutfitChoice"]["value"] == "GuillainThief"
        state = report(action(state, "collectorProgress"))
        assert state["controls"]["collectorProgress"]["issue"]["key"] == "deadcells.feature.collectorProgress.unlocked"
        # Missing readback is not a neutral default, and no missing field is editable.
        overlay.no_infection = True
        state = report(h.ok("pack_status"))
        assert "value" not in state["controls"]["malaise"] and state["controls"]["malaise"]["issue"]
        # A native run change during a command returns the new owner, never the old edited value.
        previous = state["controls"]["gold"]["binding"]
        overlay.run_id = 13
        stale = h.fail("pack_action", "stale_run", control="gold", value=90, **previous)
        assert stale["state"]["workbench"]["controls"]["gold"]["binding"]["runId"] == 13
        assert stale["state"]["workbench"]["controls"]["gold"]["value"] == 87
        assert not h.fail("pack_action", "stale_run", control="gold", value=90, **previous)["calls"]
        # Explicit disconnect releases effects, preserves settings, and offline refresh is no native request.
        disconnected = h.ok("pack_disconnect")
        packet(disconnected, 101, run=13)
        state = report(disconnected)
        assert not state["connected"] and state["settings"]["infiniteHealth"]
        assert not state["controls"]["infiniteHealth"]["active"]
        assert not h.ok("pack_status")["calls"]
        state = report(h.ok("pack_connect"))
        assert state["controls"]["infiniteHealth"]["active"]
        disabled = h.ok("pack_disable_all")
        packet(disabled, 101, run=13)
        state = report(disabled)
        assert state["shortcutFeedback"] == "disabled"
        assert not state["controls"]["infiniteHealth"]["active"] and not state["settings"]["infiniteHealth"]
        assert not h.ok("pack_quit")["calls"]
    finally:
        h.close()
    print("deadcells_pack_workbench_parity_ok")


def check_pack_mutation_group_retention(binary, work):
    """The old mutation picker retains its group, never an acquired item."""
    fixture = work / "mutation-retention"
    fixture.mkdir()
    catalog = {**rows, "item": rows["item"] + [
        item("Vengeance", 12, tier1="Brutality"),
        item("Support", 12, tier1="Tactic"),
        item("Recovery", 12),
    ]}
    h = Harness(binary, fixture, catalog_rows=catalog)

    def report(reply):
        return reply["result"]["workbench"]["controls"]

    def ids(control):
        return [choice["id"] for choice in control["choices"]]

    try:
        state = report(h.ok("pack_connect"))
        owner = state["acquireMutation"]["binding"]
        assert ids(state["mutationGroup"]) == ["brutality", "tactics", "general"]
        assert state["mutationGroup"]["selected"] == "brutality"
        assert "selected" not in state["mutationChoice"]
        assert {choice["id"]: choice["group"] for choice in state["mutationChoice"]["choices"]} == {
            "Vengeance": "brutality", "Support": "tactics", "Frenzy": "general", "Recovery": "general",
        }
        # The user selected a nondefault group. Acknowledging Frenzy leaves
        # Recovery in that group, with exactly the same run owner. There is no
        # arbitrary Worker-supplied mutation to select or submit next.
        added = h.ok("pack_action", control="acquireMutation", group="general", id="Frenzy", **owner)
        packet(added, 102, payload=b"Frenzy".hex())
        state = report(added)
        assert state["acquireMutation"]["binding"] == owner and "general" in ids(state["mutationGroup"])
        assert "Frenzy" not in ids(state["mutationChoice"]) and "Recovery" in ids(state["mutationChoice"])
        assert "selected" not in state["mutationChoice"]
        assert not h.fail("pack_action", "action_unavailable", control="acquireMutation", group="general", id="Frenzy", **owner)["calls"]
        assert not h.fail("pack_action", "invalid_value", control="acquireMutation", group="tactics", id="Recovery", **owner)["calls"]
        # With the final candidate gone, the old group is no longer valid.
        # Core can use the explicit group default, but never select a mutation
        # merely because it became the first option in a different group.
        added = h.ok("pack_action", control="acquireMutation", group="general", id="Recovery", **owner)
        packet(added, 102, payload=b"Recovery".hex())
        state = report(added)
        assert state["acquireMutation"]["binding"] == owner
        assert ids(state["mutationGroup"]) == ["brutality", "tactics"]
        assert state["mutationGroup"]["selected"] == "brutality"
        assert "selected" not in state["mutationChoice"]
        # A retained draft is never allowed to cross a new native run.
        h.overlay.mutations = []
        h.overlay.run_id = 13
        next_state = report(h.ok("pack_status"))
        assert next_state["acquireMutation"]["binding"]["runId"] == 13
        assert not h.fail("pack_action", "stale_run", control="acquireMutation", group="tactics", id="Support", **owner)["calls"]
        current = next_state["acquireMutation"]["binding"]
        assert not h.fail("pack_action", "invalid_value", control="acquireMutation", group="general", id="Support", **current)["calls"]
        added = h.ok("pack_action", control="acquireMutation", group="tactics", id="Support", **current)
        packet(added, 102, run=13, payload=b"Support".hex())
    finally:
        h.close()
    print("deadcells_pack_mutation_group_retention_receipts_ok")


def check_pack_preference_reset(binary, work):
    """Clearing a future plan must leave an already active run untouched."""
    for waiting in (False, True):
        fixture = work / ("reset-waiting" if waiting else "reset-offline")
        fixture.mkdir()
        h = Harness(binary, fixture)
        try:
            h.ok("pack_set_desired", control="infiniteHealth", value=True)
            if waiting:
                h.overlay.waiting_for_profile = True
                assert h.ok("pack_connect")["result"]["workbench"]["waiting"]
            cleared = h.ok("pack_reset_desired")
            assert cleared["target"] == {"kind": "independent"} and not cleared["calls"]
            assert not cleared["result"]["workbench"]["settings"]["infiniteHealth"]
            h.overlay.waiting_for_profile = False
            h.overlay.fields["lifeLock"] = True
            for command in (["pack_status", "pack_connect"] if waiting else ["pack_connect", "pack_status"]):
                observed = h.ok(command)
                state = observed["result"]["workbench"]
                assert [call["call"] for call in observed["calls"]] == ["observe"], observed["calls"]
                assert state["connected"] and not state.get("waiting", False), command
                assert state["controls"]["infiniteHealth"]["active"] and h.overlay.fields["lifeLock"]
        finally:
            h.close()
    print("deadcells_reset_cancels_pending_preferences_ok")


def check_pack_preference_refusal(binary, work):
    """A definitely refused preference apply still confirms the run it just read."""
    fixture = work / "preference-refusal"
    fixture.mkdir()
    h = Harness(binary, fixture)
    try:
        h.ok("pack_set_desired", control="infiniteHealth", value=True)
        h.overlay.waiting_for_profile = True
        waiting = h.ok("pack_connect")
        assert waiting["result"]["workbench"]["waiting"] and not waiting["result"]["workbench"]["connected"]
        h.overlay.waiting_for_profile = False
        h.overlay.force_outcome[142] = "blocked"
        rejected = h.fail("pack_connect", "blocked")
        assert [call["call"] for call in rejected["calls"]] == ["observe", "perform"]
        assert rejected["calls"][1]["operation"] == 142 and h.overlay.fields["lifeLock"] is False
        page = rejected["state"]["workbench"]
        assert rejected["stateTarget"] == {"kind": "process", "pid": 1234}
        assert page["connected"] and page["waiting"] and page["controls"]["gold"]["value"] == 606
        assert page["settings"]["infiniteHealth"] and not page["controls"]["infiniteHealth"]["active"]
        # The retained desired plan is unapplied; ordinary readings and
        # actions are already owned by the confirmed run. A refresh cannot
        # silently repeat the preference mutation.
        counter = h.ok("pack_status")
        assert [call["call"] for call in counter["calls"]] == ["observe"]
        owner = page["controls"]["gold"]["binding"]
        written = h.ok("pack_action", control="gold", value=607, **owner)
        assert written["result"]["workbench"]["controls"]["gold"]["value"] == 607
        assert written["result"]["workbench"]["waiting"]
        h.overlay.force_outcome.clear()
        applied = h.ok("pack_connect")
        assert applied["result"]["workbench"]["controls"]["infiniteHealth"]["active"]
        assert not applied["result"]["workbench"].get("waiting", False)
    finally:
        h.close()

    unknown = work / "preference-unknown"
    unknown.mkdir()
    h = Harness(binary, unknown)
    try:
        h.ok("pack_set_desired", control="infiniteHealth", value=True)
        h.overlay.skip_effect.add(142)
        failed = h.fail("pack_connect", "outcome_unknown")
        assert [call["call"] for call in failed["calls"]] == ["observe", "perform"]
        assert failed["calls"][1]["operation"] == 142
        assert failed["completedUnconfirmed"] and not failed["earlierAction"]
        assert not failed["state"]["workbench"]["connected"] and h.overlay.fields["lifeLock"] is False
        # A fresh same-target read does not require a game restart or replay.
        check = h.ok("pack_status")
        assert [call["call"] for call in check["calls"]] == ["observe"]
        page = check["result"]["workbench"]
        assert page["connected"] and page["currentIssues"] and not page.get("waiting", False)
        assert h.overlay.fields["lifeLock"] is False
        assert [call["call"] for call in h.ok("pack_connect")["calls"]] == ["observe"]
        gold = page["controls"]["gold"]["binding"]
        packet(h.ok("pack_action", control="gold", value=615, **gold), 1, 615)
        reset = h.ok("pack_local_disable_all")
        assert not reset["calls"] and not reset["desired"]["infiniteHealth"]
        assert reset["result"]["workbench"]["shortcutFeedback"] == "unconfirmed"
        disconnected = h.ok("pack_local_disconnect")
        assert not disconnected["calls"] and not disconnected["result"]["workbench"]["connected"]
        assert not h.ok("pack_status")["calls"]
    finally:
        h.close()
    broken = work / "physical-unknown"
    broken.mkdir()
    h = Harness(binary, broken)
    try:
        connected = h.ok("pack_connect")["result"]["workbench"]
        native = h.overlay.handle
        def abort_write(call):
            if call["call"] == "perform":
                return {"failure": {"code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown"}}
            return native(call)
        h.overlay.handle = abort_write
        failed = h.fail("pack_action", "outcome_unknown", control="gold", value=615,
                        **connected["controls"]["gold"]["binding"])
        assert not failed["completedUnconfirmed"] and not failed["earlierAction"]
        earlier = h.fail("pack_connect", "outcome_unknown")
        assert earlier["earlierAction"] and earlier["earlierRequestID"] == "host-request"
        assert not earlier["calls"]
        reset = h.ok("pack_local_disable_all")
        assert not reset["calls"] and reset["result"]["workbench"]["shortcutFeedback"] == "unconfirmed"
        detached = h.ok("pack_local_disconnect")
        assert not detached["calls"] and not detached["result"]["workbench"]["connected"]
    finally:
        h.close()

    observation = work / "observation-unavailable"
    observation.mkdir()
    h = Harness(binary, observation)
    try:
        h.ok("pack_connect")
        native = h.overlay.handle
        h.overlay.handle = lambda call: {"receipt": "bad"} if call["call"] == "observe" else native(call)
        failed = h.fail("pack_status", "observation_unavailable")
        assert not failed["completedUnconfirmed"] and not failed["earlierAction"]
        assert not failed["state"]["workbench"]["connected"]
        h.overlay.handle = native
        fresh = h.ok("pack_status")
        assert fresh["result"]["workbench"]["connected"] and not fresh["result"]["workbench"].get("currentIssues")
        assert [call["call"] for call in fresh["calls"]] == ["observe"]
    finally:
        h.close()
    unavailable = work / "known-unavailable-route"
    unavailable.mkdir()
    h = Harness(binary, unavailable)
    try:
        h.overlay.waiting_for_profile = True
        assert h.ok("pack_connect")["result"]["workbench"]["waiting"]
        h.overlay.refusal = {"code": "restart_required", "presentation": "host.backend.error.sessionRestartRequired"}
        rejected = h.fail("pack_status", "restart_required")
        page = rejected["state"]["workbench"]
        assert not page["connected"] and not page.get("waiting", False)
        assert not rejected["completedUnconfirmed"] and not rejected["earlierAction"]
        assert page["currentIssues"] == [{"id": "runtime", "text": {"key": "host.backend.error.sessionRestartRequired"}}]
        passive = h.ok("pack_status")
        assert [call["call"] for call in passive["calls"]] == ["runs"], passive
        assert passive["result"]["workbench"]["currentIssues"] == page["currentIssues"]
        saved = h.ok("pack_set_desired", control="infiniteAmmo", value=True)
        assert not saved["calls"]
        assert saved["desired"]["infiniteAmmo"] and saved["result"]["workbench"]["currentIssues"] == page["currentIssues"]
        h.overlay.no_game = True
        gone = h.ok("pack_status")["result"]["workbench"]
        assert not gone.get("currentIssues") and not gone["connected"]
    finally:
        h.close()
    unknown_wait = work / "unknown-ended-wait"
    unknown_wait.mkdir()
    h = Harness(binary, unknown_wait)
    try:
        h.overlay.waiting_for_profile = True
        assert h.ok("pack_connect")["result"]["workbench"]["waiting"]
        h.overlay.refusal = {"code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown"}
        lost = h.fail("pack_connect", "outcome_unknown")
        assert [call["call"] for call in lost["calls"]] == ["observe"]
        assert not lost["completedUnconfirmed"]
        assert not lost["state"]["workbench"].get("waiting", False)
        pure = h.ok("pack_status")
        assert not pure["calls"] and not pure["result"]["workbench"]["connected"]
        saved = h.ok("pack_set_desired", control="infiniteAmmo", value=True)
        assert not saved["calls"] and saved["desired"]["infiniteAmmo"]
    finally:
        h.close()
    print("deadcells_pack_preference_refusal_receipts_ok")


def check_health_preference_restore(binary, work):
    harness = Harness(binary, work)
    try:
        staged = harness.ok("set_desired", feature="infiniteHealth", value=True)
        assert staged["result"]["desired"]["infiniteHealth"] is True and not staged["calls"]
        before = harness.ok("live_state")
        assert values(before["result"]["live"])["lifeLock"] is False
        applied = harness.ok("live_apply_preferences", pid=1234, runId=12)
        packet(applied, 142, 1 << PREFERENCE_FLAGS.index("lifeLock"),
               target=100 | (100 << 9) | (100 << 18), payload=struct.pack("<i", 0).hex())
        assert values(applied["result"]["live"])["lifeLock"] is True
        assert applied["desired"]["infiniteHealth"] is True
    finally:
        harness.close()


def build_live_commands_fixture(work):
    main = work / "main.swift"
    main.write_text((Path(__file__).with_name("fixtures") / "LiveCommands/main.swift").read_text())
    binary = work / "commands"
    sources = [
        WORKER / "DeadCellsLiveFields.swift", WORKER / "DeadCellsLiveObservation.swift",
        WORKER / "DeadCellsLivePayload.swift", WORKER / "DeadCellsLiveReceipt.swift",
        Path(__file__).with_name("fixtures") / "ObservationProjection.swift",
        Path(__file__).with_name("fixtures") / "DeadCellsFixtureState.swift",
        WORKER / "DeadCellsLiveCommands.swift", WORKER / "DeadCellsPreferences.swift",
        ROOT / "Sources/Backend/State/WorkerMailboxLifecycle.swift",
        WORKER / "DeadCellsPackSession.swift", WORKER / "DeadCellsPackWorkbench.swift",
        CATALOG / "DeadCellsLiveCatalog.swift",
        ROOT / "Sources/Core/Runtime/BackendWire.swift", ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
        ROOT / "Sources/Core/Runtime/WorkbenchState.swift",
        ROOT / "Sources/Backend/State/WorkerObservation.swift",
        ROOT / "Sources/Backend/WorkerAdapter.swift", ROOT / "Sources/Backend/State/BackendFiles.swift",
    ]
    build_probe("deadcells_scripted_commands", flags=(),
                          harness_sources=[main, *sources], output=binary)
    return binary


def check_pack_host_peer(binary, work):
    """The native Host bridge must not fabricate readbacks or scope evidence."""
    import io
    from PackLivePeer import serve
    fixture = work / "host-peer"
    fixture.mkdir()
    (fixture / "config.json").write_text(json.dumps({"binary": str(binary), "protocol": json.loads((WORKER.parent / "module.json").read_text())["protocolVersion"]}))
    running = {"running": True, "run": 12}
    refused = {**running, "refusePreferences": True}
    next_run = {**running, "run": 13}
    steps = [
        ({"running": False}, "hello", {}),
        ({"running": False}, "pack_status", {}),
        ({"running": False}, "pack_set_desired", {"control": "infiniteHealth", "value": True}),
        ({**running, "waiting": True}, "pack_connect", {}),
        (refused, "pack_connect", {}),
        (refused, "pack_status", {}),
        (refused, "pack_action", {"control": "gold", "value": 607, "pid": 1234, "runId": 12, "metricOwner": 71}),
        (next_run, "pack_action", {"control": "gold", "value": 608, "pid": 1234, "runId": 12, "metricOwner": 71}),
        (next_run, "pack_action", {"control": "gold", "value": 609, "pid": 1234, "runId": 13, "metricOwner": 71}),
        (next_run, "pack_connect", {}),
        (next_run, "pack_disconnect", {}),
        ({"running": True, "pid": 4321, "run": 1, "readings": {"money": 0, "life": 60},
          "omitInfection": True, "ammo": None}, "pack_connect", {}),
        ({"running": True, "pid": 4321, "run": 1, "readings": {"money": 0, "life": 60},
          "omitInfection": True, "ammo": None}, "pack_status", {}),
        (next_run, "shutdown", {}),
    ]
    def requests():
        for index, (target, command, params) in enumerate(steps):
            (fixture / "target.json").write_text(json.dumps(target))
            yield json.dumps({"id": str(index), "command": command, "params": params})
    stdout = io.StringIO()
    serve(fixture, requests(), stdout)
    replies = [json.loads(line) for line in stdout.getvalue().splitlines()]
    trace = [json.loads(line) for line in (fixture / "requests.jsonl").read_text().splitlines()]
    assert [reply["id"] for reply in replies] == [str(i) for i in range(len(steps))]
    assert replies[2]["targetScope"] == {"kind": "independent"}
    assert replies[3]["result"]["workbench"]["waiting"] and not replies[3]["result"]["workbench"]["connected"]
    rejected = replies[4]
    assert rejected["ok"] is False and rejected["error"]["code"] == "blocked"
    assert rejected["targetScope"] == {"kind": "process", "pid": 1234}
    page = rejected["state"]["workbench"]
    assert page["connected"] and page["waiting"] and page["controls"]["gold"]["value"] == 606
    assert [call["call"] for call in trace[5]["calls"]] == ["observe"], trace[5]
    assert replies[6]["result"]["workbench"]["controls"]["gold"]["value"] == 607
    assert replies[7]["ok"] is False and replies[7]["error"]["code"] == "stale_run"
    stale = replies[7]["state"]["workbench"]["controls"]["gold"]
    assert stale["value"] == 607 and stale["binding"]["runId"] == 13
    assert trace[7]["money"] == 607 and trace[8]["money"] == 609
    assert replies[8]["result"]["workbench"]["controls"]["gold"]["value"] == 609
    applied = replies[9]["result"]["workbench"]
    assert applied["controls"]["infiniteHealth"]["active"] and not applied.get("waiting", False)
    detached = replies[10]["result"]["workbench"]
    assert not detached["connected"] and detached["settings"]["infiniteHealth"]
    assert sum(call.get("operation") == 142 for row in trace[:11] for call in row["calls"]) == 2
    replacement = replies[11]["result"]["workbench"]["controls"]
    assert replies[11]["targetScope"] == {"kind": "process", "pid": 4321}
    assert replacement["gold"]["value"] == 0 and replacement["gold"]["binding"] == {"pid": 4321, "runId": 1, "metricOwner": 71}
    assert replacement["health"]["value"] == 60 and "value" not in replacement["malaise"]
    assert "value" not in replacement["ammo"] and "capacity" not in replacement["ammo"]
    assert [call["call"] for call in trace[12]["calls"]] == ["observe"]
    print("deadcells_pack_host_peer_actual_receipts_ok")


def check_pack_launch_readiness(binary, work):
    """The actual Worker launch receipt has no native target or connection."""
    fixture = work / "pack-launch-readiness"
    fixture.mkdir()
    h = Harness(binary, fixture)
    try:
        h.overlay.no_game = True
        h.ok("pack_set_desired", control="infiniteHealth", value=True)
        launch = h.ok("pack_launch")
        page = launch["result"]["workbench"]
        assert launch["target"] == {"kind": "independent"}
        assert not page["connected"] and not page.get("waiting", False)
        assert "status" not in page  # Only the Host knows when a launch attempt ends.
        assert "value" not in page["controls"]["gold"]
        assert [call["call"] for call in launch["calls"]] == ["launch"], launch
        h.overlay.no_game = False
        h.overlay.waiting_for_profile = True
        waiting = h.ok("pack_connect")
        page = waiting["result"]["workbench"]
        assert waiting["target"] == {"kind": "observation"}
        assert not page["connected"] and page["waiting"]
        assert [call["call"] for call in waiting["calls"]] == ["observe"]
        assert "value" not in page["controls"]["gold"]
        h.overlay.waiting_for_profile = False
        connected = h.ok("pack_connect")
        page = connected["result"]["workbench"]
        assert page["connected"] and page["controls"]["gold"]["binding"] == {"pid": 1234, "runId": 12, "metricOwner": 71}
        assert page["controls"]["infiniteHealth"]["active"]
        assert [call["call"] for call in connected["calls"]] == ["observe", "perform"]
        assert connected["calls"][1]["operation"] == 142
    finally:
        h.close()
    print("deadcells_actual_pack_launch_and_readiness_ok")


def check_pack_preference_owner_after_passive(binary, work):
    """A passive read cannot consume a replacement game's preference apply."""
    fixture = work / "preference-owner-after-passive"
    fixture.mkdir()
    h = Harness(binary, fixture)
    try:
        h.ok("pack_set_desired", control="infiniteHealth", value=True)
        first = h.ok("pack_connect")
        assert first["result"]["workbench"]["controls"]["infiniteHealth"]["active"]
        assert [call["call"] for call in first["calls"]] == ["observe", "perform"]
        assert first["calls"][1]["operation"] == 142
        same = h.ok("pack_status")
        assert [call["call"] for call in same["calls"]] == ["observe"]
        assert [call["call"] for call in h.ok("pack_connect")["calls"]] == ["observe"]

        def peer(pid, run):
            h.ok("fixture_pid", pid=pid)
            h.overlay.run_id = run
            h.overlay.fields["lifeLock"] = False
            observation = h.ok("pack_status")
            assert [call["call"] for call in observation["calls"]] == ["observe"]
            assert observation["target"] == {"kind": "process", "pid": pid}
            assert not observation["result"]["workbench"]["controls"]["infiniteHealth"]["active"]

        def explicit(pid):
            accepted = h.ok("pack_connect")
            assert accepted["target"] == {"kind": "process", "pid": pid}
            assert [call["call"] for call in accepted["calls"]] == ["observe", "perform"]
            assert accepted["calls"][1]["operation"] == 142
            assert accepted["result"]["workbench"]["controls"]["infiniteHealth"]["active"]

        peer(4321, 1)
        explicit(4321)
        # A passive intervening process also retires the earlier attach proof
        # if the same PID returns. Reading either target performs no mutation.
        peer(5678, 2)
        peer(4321, 1)
        explicit(4321)
    finally:
        h.close()
    print("deadcells_passive_replacement_does_not_consume_preference_owner_ok")


def check_commands(binary, work):
    check_pack_host_peer(binary, work)
    check_pack_launch_readiness(binary, work)
    check_pack_preference_owner_after_passive(binary, work)
    lifecycle = subprocess.run([binary, "--runtime-ready-lifecycle"], check=True, capture_output=True,
                               text=True, timeout=20)
    assert "deadcells_ready_lifecycle_scoping_ok" in lifecycle.stdout, lifecycle
    check_progress_and_area_kills(binary, work)
    check_lost_command_proofs(binary, work)
    check_workbench_percent_writes(binary, work)
    check_health_preference_restore(binary, work)
    check_pack_workbench(binary, work)
    check_metric_locks(binary, work)
    check_malaise_metric_owner(binary, work)
    check_pack_mutation_group_retention(binary, work)
    check_pack_preference_reset(binary, work)
    check_pack_preference_refusal(binary, work)

    # --- Only a plain live_state may connect ----------------------------------
    harness = Harness(binary, work)
    for command, params, attaching in (("live_observe", {}, False), ("live_state", {"readOnly": True}, False),
                                       ("live_state", {}, True)):
        call, = harness.ok(command, **params)["calls"]
        assert call["call"] == "observe" and call["attaching"] is attaching, (command, params, call)
    harness.fail("live_observe", "invalid_value", readOnly=True)
    harness.close()

    # --- Status, launch and the full payload ---------------------------------
    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.overlay.no_game = True
    stopped = harness.ok("live_launch")
    assert stopped["target"] == {"kind": "independent"}
    assert stopped["result"] == {"connected": False, "desired": stopped["result"]["desired"],
                                 "live": {"phase": "stopped", "rows": []}}, stopped
    # Launch opens the game and never reads or connects to it.
    assert [call["call"] for call in stopped["calls"]] == ["launch"], stopped
    harness.overlay.no_game = False
    ready = harness.ok("live_state")
    live = ready["result"]["live"]
    assert ready["target"] == {"kind": "process", "pid": 1234}
    assert live["phase"] == "ready" and live["pid"] == 1234 and live["runId"] == 12
    assert len(live["rows"]) == 48 and live["rows"][-1]["id"] == "areaKills"
    assert live["rows"][-1]["value"] == 20
    assert values(live)["money"] == 606 and values(live)["heroInfection"] == 12.5
    assert {row["id"] for row in live["rows"] if row["editable"]} == {
        "money", "cells", "debt", "life", "healings", "tacticTier", "brutalityTier", "survivalTier",
        "curseCounter", "heroInfection", "gameTimeS", "stopGameTime", "lifeLock", "gameSpeed",
        "unlimitedJumps", "invincible", "noSkillCooldowns", "noKnockback", "unlimitedFlasks",
        "oneHitKills", "invisible", "rapidFire", "infiniteGold", "infiniteCells", "infiniteAmmo",
        "blueprintDropChance", "scrollFragments", "freeMovement", "movementSpeed", "damageMultiplier",
        "cellsMultiplier", "equipmentDropChance", "extraFoodDropChance", "extraGemDropChance",
        "ignoreDoorConditions", "extraJumps", "revealHidden", "maxLife", "areaKills",
        "bossStemCells", "forgeInvestedPlus", "forgeInvestedPlusPlus", "forgeInvestedS",
        "recyclingLevel", "goldReservesLevel", "activeBossCells",
    }
    assert live["encounter"] == {"sceneId": 35, "levelId": "PrisonStart", "remainingEnemies": 23,
                                 "totalEnemies": 43, "mapRevealed": False, "shopRerollAvailable": True}
    assert live["ownedDlc"] == ["RiseOfTheGiant", "Purple"]
    assert live["mutations"] == ["Poison"]
    assert live["ammunition"] == {"weapon1": {"current": 7, "capacity": 12, "token": 2}}
    assert [item["slot"] for item in live["loadout"]] == ["weapon1", "skill1", "amulet"]
    assert live["loadout"][0]["affixes"] == ["QualityUp", "Fire"]
    assert [choice["id"] for choice in live["exitChoices"]] == ["Giant"]
    assert [choice["id"] for choice in live["mutationChoices"]] == ["Poison", "Frenzy"]
    assert [choice["id"] for choice in live["activeMutations"]] == ["Poison"]
    assert live["activeMutations"][0]["canAdd"] is True
    assert live["equipment"][0]["title"] == "Quick Sword"
    assert live["equipment"][0]["quality"] == 1 and live["equipment"][0]["legendary"] is False
    assert live["equipment"][0]["canMakeLegendary"] is True
    assert live["equipment"][1]["ranged"] is True and live["equipment"][2]["canMakeLegendary"] is False
    assert list(live["compatibleAffixChoices"]) == ["Fire", "Freeze"]
    assert [choice["id"] for choice in live["spawnChoices"]] == [
        "QuickSword", "BeginnerBow", "Amulet1", "PaidWhip", "IceShield"]
    assert live["permanentRunes"]["grants"][1]["choice"]["id"] == "TeleportKey"
    assert [choice["id"] for choice in live["blueprintDiscovery"]["choices"]] == [
        "IceShield", "GuillainThief"]
    assert live["outfitSelection"]["currentID"] == "SkinBase"
    assert [choice["id"] for choice in live["outfitSelection"]["choices"]] == [
        "SkinBase", "SkinPaid", "GuillainThief"]
    assert live["headSelection"]["currentID"] == "BaseFlame"
    assert [choice["id"] for choice in live["headSelection"]["choices"]] == [
        "BaseFlame", "FreeFlame", "PremiumFlame"]
    # Same exact wardrobe owner keeps the same choices in the typed projection.
    repeated = harness.ok("live_state")["result"]["live"]
    assert repeated["outfitSelection"] == live["outfitSelection"] and repeated["headSelection"] == live["headSelection"]
    assert repeated["collectorSelection"]["choice"]["id"] == "QuickSword"
    assert repeated["wardrobeWitness"] == {
        "generation": 61, "outfitID": "SkinBase", "headID": "BaseFlame"}

    # --- live_set scalars, readback and desired settings --------------------
    written = harness.ok("live_set", field="money", value=173)
    packet(written, 1, 173)
    assert values(written["result"]["live"])["money"] == 173
    assert written["result"]["desired"]["gameSpeed"] == 1.0
    packet(harness.ok("live_set", field="gameTimeS", value=123.45), 12, 12345)
    assert values(harness.ok("live_state")["result"]["live"])["gameTimeS"] == 123.45
    frozen = harness.ok("live_set", field="stopGameTime", value=True)
    packet(frozen, 13, 1)
    assert frozen["result"]["desired"]["stopGameTime"] is True
    toggled = harness.ok("live_set", field="invincible", value=True)
    packet(toggled, 125, 1)
    assert toggled["result"]["desired"]["invincible"] is True
    packet(harness.ok("live_set", field="noMalaise", value=True), 122, 1)
    assert harness.ok("status")["result"]["desired"]["noMalaise"] is True
    packet(harness.ok("live_set", field="cells", value=5), 2, 5)
    packet(harness.ok("live_set", field="heroInfection", value=25.5), 11, 2550)
    assert values(harness.ok("live_state")["result"]["live"])["heroInfection"] == 25.5
    packet(harness.ok("live_set", field="movementSpeed", value=1.25), 153, 125)
    assert harness.ok("status")["result"]["desired"]["movementSpeed"] == 1.25

    # Rejections happen before any packet is sent.
    for params in ({"field": "money", "value": 100_000_000},
                   {"field": "gameTimeS", "value": 604800.01},
                   {"field": "gameTimeS", "value": True},
                   {"field": "stopGameTime", "value": 1},
                   {"field": "cells", "value": 5.0},
                   {"field": "unknown", "value": 1},
                   {"field": "money", "value": 5, "extra": 1},
                   {"field": "ammo", "value": 1, "runId": 12, "slot": "skill1", "token": 2}):
        refused = harness.fail("live_set", "invalid_value", **params)
        assert not refused["calls"], refused

    # A game method that clamps a value returns fresh state with value_adjusted.
    overlay = harness.overlay
    overlay.post[1] = lambda state: state.fields.update(money=100)
    adjusted = harness.fail("live_set", "value_adjusted", field="money", value=173)
    assert adjusted["error"]["presentation"] == "deadcells.live.valueAdjusted"
    assert adjusted["error"]["arguments"] == ["173", "100"], adjusted
    assert values(adjusted["state"]["live"])["money"] == 100
    assert adjusted["stateTarget"] == {"kind": "process", "pid": 1234}
    overlay.post.clear()
    # A flag that changes during the edit uses localized on/off labels.
    overlay.post[122] = lambda state: state.fields.update(noMalaise=False)
    adjusted = harness.fail("live_set", "value_adjusted", field="noMalaise", value=True)
    assert adjusted["error"]["arguments"] == ["deadcells.live.flagOn", "deadcells.live.flagOff"], adjusted["error"]
    overlay.post.clear()
    harness.ok("live_set", field="noMalaise", value=True)
    # An unchanged readback is action_unavailable with the fresh state.
    overlay.skip_effect.add(1)
    unchanged = harness.fail("live_set", "action_unavailable", field="money", value=999)
    assert values(unchanged["state"]["live"])["money"] == 100
    overlay.skip_effect.clear()
    # Unavailable Malaise omits its row and reports malaise_unavailable.
    overlay.no_infection = True
    overlay.skip_effect.add(11)
    malaise = harness.fail("live_set", "malaise_unavailable", field="heroInfection", value=5)
    assert malaise["error"]["presentation"] == "deadcells.live.malaiseUnavailable"
    assert "heroInfection" not in values(malaise["state"]["live"])
    overlay.skip_effect.clear()
    overlay.no_infection = False
    harness.ok("live_state")

    # Ammunition is bound to the displayed magazine token.
    ammo = harness.ok("live_set", field="ammo", value=5, runId=12, slot="weapon1", token=2)
    packet(ammo, 171, 5, target=2)
    assert ammo["result"]["live"]["ammunition"]["weapon1"]["current"] == 5
    assert not harness.fail("live_set", "stale_item", field="ammo", value=5, runId=12,
                            slot="weapon1", token=99)["calls"]
    harness.fail("live_set", "invalid_value", field="ammo", value=13, runId=12, slot="weapon1", token=2)
    harness.fail("live_set", "stale_run", field="ammo", value=5, runId=13, slot="weapon1", token=2)
    overlay.skip_effect.add(171)
    blocked_ammo = harness.fail("live_set", "blocked", field="ammo", value=4, runId=12, slot="weapon1",
                                token=2)
    assert blocked_ammo["state"]["live"]["ammunition"]["weapon1"]["current"] == 5
    overlay.skip_effect.clear()

    # --- Preferences: desired-vs-observed packing and readback ---------------
    harness.ok("set_desired", feature="gameSpeed", value=1.5)
    harness.ok("set_desired", feature="stopGameTime", value=True)
    harness.ok("set_desired", feature="cellsMultiplier", value=3)
    harness.ok("set_desired", feature="blueprintDropChance", value=25)
    harness.ok("set_desired", feature="equipmentDropChance", value=10)
    pending = harness.ok("live_state")["result"]["live"]
    assert pending.get("preferencesPending") is True
    read_only = harness.ok("live_state", readOnly=True)["result"]["live"]
    assert "preferencesPending" not in read_only
    harness.fail("live_apply_preferences", "stale_run", pid=999, runId=12)
    harness.fail("live_apply_preferences", "stale_run", pid=1234, runId=13)
    applied = harness.ok("live_apply_preferences", pid=1234, runId=12)
    # live_set also synced desired: stopGameTime, noMalaise and invincible are set.
    mask = 1 | (1 << PREFERENCE_FLAGS.index("noMalaise")) | (1 << PREFERENCE_FLAGS.index("invincible"))
    packed = mask | (26 << 17) | (2 << 24)
    target = 150 | (125 << 9) | (100 << 18)
    call = packet(applied, 142, packed, target=target, payload=struct.pack("<i", 11).hex())
    assert call["method"] == "live_apply_preferences"
    assert values(applied["result"]["live"])["gameSpeed"] == 1.5
    assert values(applied["result"]["live"])["movementSpeed"] == 1.25
    assert values(applied["result"]["live"])["cellsMultiplier"] == 3
    assert values(applied["result"]["live"])["blueprintDropChance"] == 25
    assert values(applied["result"]["live"])["equipmentDropChance"] == 10
    assert values(applied["result"]["live"])["stopGameTime"] is True
    assert values(applied["result"]["live"])["invincible"] is True
    assert values(applied["result"]["live"])["noMalaise"] is True
    assert "preferencesPending" not in harness.ok("live_state")["result"]["live"]
    harness.fail("live_apply_preferences", "invalid_value", pid=1234, runId=12)
    # A contradictory preference readback retires the observed run, not a completed transport.
    harness.ok("set_desired", feature="gameSpeed", value=1.5)
    harness.ok("set_desired", feature="movementSpeed", value=1.5)
    harness.ok("set_desired", feature="stopGameTime", value=True)
    harness.ok("set_desired", feature="cellsMultiplier", value=3)
    harness.ok("set_desired", feature="blueprintDropChance", value=25)
    harness.ok("set_desired", feature="equipmentDropChance", value=10)
    overlay.post[142] = lambda state: state.fields.update(movementSpeed=1.0)
    unknown = harness.fail("live_apply_preferences", "outcome_unknown", pid=1234, runId=12)
    assert unknown["error"]["presentation"] == "host.backend.error.targetOutcomeUnknown"
    overlay.post.clear()
    assert [call["call"] for call in harness.ok("live_state")["calls"]] == ["observe"]
    harness.close()

    # --- live_disable, encounter, mutations and shop ------------------------
    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    harness.ok("set_desired", feature="invincible", value=True)
    disabled = harness.ok("live_disable", resetDesired=True)
    packet(disabled, 101)
    assert disabled["result"]["desired"]["invincible"] is False
    assert values(disabled["result"]["live"])["invincible"] is False
    assert "preferencesPending" not in harness.ok("live_state")["result"]["live"]
    harness.fail("live_disable", "invalid_value", resetDesired=1)

    revealed = harness.ok("live_encounter", action="reveal", runId=12, sceneId=35)
    packet(revealed, 106, target=35)
    assert revealed["result"]["live"]["encounter"]["mapRevealed"] is True
    teleported = harness.ok("live_encounter", action="teleporters", runId=12, sceneId=35)
    packet(teleported, 160, target=35)
    assert teleported["result"]["live"]["activatedTeleporters"] == 2
    exit_reply = harness.ok("live_encounter", action="exit", runId=12, sceneId=35, id="Giant")
    packet(exit_reply, 108, target=35, payload=b"Giant".hex())
    assert exit_reply["result"]["live"]["exitReached"] == "Giant"
    stale_scene = harness.fail("live_encounter", "stale_scene", action="reveal", runId=12, sceneId=36)
    assert "state" not in stale_scene and not stale_scene["calls"]
    overlay.force_outcome[106] = "stale_scene"
    target_stale = harness.fail("live_encounter", "stale_scene", action="reveal", runId=12, sceneId=35)
    assert target_stale["state"]["live"]["encounter"]["sceneId"] == 35
    overlay.force_outcome.clear()
    unavailable = harness.fail("live_encounter", "exit_unavailable", action="exit", runId=12, sceneId=35,
                               id="Locked")
    assert "state" not in unavailable
    harness.fail("live_encounter", "invalid_value", action="spawn", runId=12, sceneId=35)
    overlay.map_revealed = False
    overlay.skip_effect.add(106)
    blocked_reveal = harness.fail("live_encounter", "action_unavailable", action="reveal", runId=12,
                                  sceneId=35)
    assert "state" not in blocked_reveal
    overlay.skip_effect.clear()

    added = harness.ok("live_mutation", action="add", runId=12, id="Frenzy")
    packet(added, 102, payload=b"Frenzy".hex())
    assert added["result"]["live"]["mutations"] == ["Poison", "Frenzy"]
    harness.fail("live_mutation", "action_unavailable", action="add", runId=12, id="Poison")
    harness.fail("live_mutation", "action_unavailable", action="add", runId=12, id="Retired")
    removed = harness.ok("live_mutation", action="remove", runId=12, id="Poison")
    packet(removed, 103, payload=b"Poison".hex())
    harness.fail("live_mutation", "action_unavailable", action="remove", runId=12, id="Poison")
    harness.fail("live_mutation", "action_unavailable", action="add", runId=12, id="Unknown")
    harness.fail("live_mutation", "invalid_value", action="add", runId=12, id=5)
    harness.fail("live_mutation", "stale_run", action="add", runId=13, id="Poison")
    overlay.skip_effect.add(102)
    ignored = harness.fail("live_mutation", "action_unavailable", action="add", runId=12, id="Poison")
    assert "state" not in ignored
    overlay.skip_effect.clear()
    harness.ok("live_mutation", action="add", runId=12, id="Poison")
    reset = harness.ok("live_reset_mutations", runId=12)
    packet(reset, 133)
    assert reset["result"]["live"]["mutations"] == []
    harness.fail("live_reset_mutations", "invalid_value", runId=12, extra=1)
    overlay.force_outcome[133] = "blocked"
    harness.fail("live_reset_mutations", "mutation_reset_unavailable", runId=12)
    overlay.force_outcome.clear()

    shop = harness.ok("live_refresh_shop", runId=12, sceneId=35)
    packet(shop, 113, target=35)
    assert shop["result"]["live"]["shopReroll"] == {"previousUses": 2, "remainingUses": 1}
    restock = harness.ok("live_restock_shop", runId=12, sceneId=35)
    packet(restock, 140, target=35)
    assert restock["result"]["live"]["shopRestock"] == {"stocked": 2}
    harness.fail("live_refresh_shop", "stale_scene", runId=12, sceneId=36)
    overlay.force_outcome[113] = "shop_unavailable"
    harness.fail("live_refresh_shop", "shop_unavailable", runId=12, sceneId=35)
    overlay.force_outcome.clear()
    overlay.force_outcome[140] = "shop_restock_unavailable"
    harness.fail("live_restock_shop", "shop_restock_unavailable", runId=12, sceneId=35)
    overlay.force_outcome.clear()

    scroll = harness.ok("live_add_scroll", runId=12)
    packet(scroll, 111)
    flask = harness.ok("live_refill_flasks", runId=12)
    packet(flask, 112)
    assert values(flask["result"]["live"])["healings"] == 3
    overlay.force_outcome[111] = "scroll_unavailable"
    harness.fail("live_add_scroll", "scroll_unavailable", runId=12)
    overlay.force_outcome.clear()
    overlay.force_outcome[112] = "blocked"
    harness.fail("live_refill_flasks", "blocked", runId=12)
    overlay.force_outcome.clear()
    harness.fail("live_add_scroll", "invalid_value", runId=12, extra=1)
    overlay.detail_override[140] = "0"
    harness.fail("live_restock_shop", "outcome_unknown", runId=12, sceneId=35)
    overlay.detail_override.clear()
    assert [call["call"] for call in harness.ok("live_state")["calls"]] == ["observe"]
    harness.close()

    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    overlay.detail_override[113] = "bad"
    harness.fail("live_refresh_shop", "outcome_unknown", runId=12, sceneId=35)
    overlay.detail_override.clear()
    assert [call["call"] for call in harness.ok("live_state")["calls"]] == ["observe"]
    harness.close()

    # --- Runes, collector and blueprint discovery ---------------------------
    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    rune = harness.ok("live_grant_rune", runId=12, profileGeneration=41, runeId="LadderKey")
    packet(rune, 135, 0, target=41)
    grant = rune["result"]["live"]["permanentRunes"]["grants"][0]
    assert grant["owned"] is True and grant["active"] is True and grant["available"] is False
    harness.fail("live_grant_rune", "blocked", runId=12, profileGeneration=41, runeId="TeleportKey")
    harness.fail("live_grant_rune", "stale_profile", runId=12, profileGeneration=42, runeId="WallJumpKey")
    harness.fail("live_grant_rune", "invalid_value", runId=12, profileGeneration=41, runeId="QuickSword")
    harness.fail("live_grant_rune", "invalid_value", runId=12, profileGeneration=41, runeId="Unknown")
    overlay.skip_effect.add(135)
    harness.fail("live_grant_rune", "outcome_unknown", runId=12, profileGeneration=41, runeId="WallJumpKey")
    overlay.skip_effect.clear()
    harness.close()

    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    harness.ok("live_blueprint_discovery", runId=12, profileGeneration=41, action="options")
    discovery = harness.ok("live_blueprint_discovery", runId=12, profileGeneration=41, action="discover",
                           id="IceShield")
    packet(discovery, 152, 4, target=41)
    assert [choice["id"] for choice in discovery["result"]["live"]["blueprintDiscovery"]["choices"]] == [
        "GuillainThief"]
    harness.fail("live_blueprint_discovery", "blocked", runId=12, profileGeneration=41, action="discover",
                 id="IceShield")
    harness.fail("live_blueprint_discovery", "invalid_value", runId=12, profileGeneration=41,
                 action="discover", id="Whip")
    harness.fail("live_blueprint_discovery", "stale_profile", runId=12, profileGeneration=42,
                 action="discover", id="GuillainThief")
    harness.fail("live_blueprint_discovery", "invalid_value", runId=12, profileGeneration=41, action="other")
    overlay.skip_effect.add(152)
    harness.fail("live_blueprint_discovery", "outcome_unknown", runId=12, profileGeneration=41,
                 action="discover", id="GuillainThief")
    overlay.skip_effect.clear()
    harness.close()

    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    collector = harness.ok("live_complete_collector", runId=12, profileGeneration=41, menuID=7,
                           id="QuickSword")
    packet(collector, 147, 41, target=7, payload=b"QuickSword".hex())
    selection = collector["result"]["live"]["collectorSelection"]
    assert selection["unlocked"] is True and selection["investedCells"] == 0
    assert selection["choice"]["id"] == "QuickSword"
    harness.fail("live_complete_collector", "stale_scene", runId=12, profileGeneration=41, menuID=8,
                 id="QuickSword")
    harness.fail("live_complete_collector", "stale_scene", runId=12, profileGeneration=41, menuID=7,
                 id="IceShield")
    harness.fail("live_complete_collector", "stale_profile", runId=12, profileGeneration=42, menuID=7,
                 id="QuickSword")
    harness.fail("live_complete_collector", "invalid_value", runId=12, profileGeneration=41, menuID=7,
                 id="Unknown")
    overlay.post[147] = lambda state: state.collector.__setitem__(4, False)
    harness.fail("live_complete_collector", "outcome_unknown", runId=12, profileGeneration=41, menuID=7,
                 id="QuickSword")
    overlay.post.clear()
    harness.close()

    # --- Equipment: level, quality, affix, reforge, legendary, spawn --------
    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    level = harness.ok("live_gear_level", runId=12, slot="weapon1", token=2, level=5)
    packet(level, 123, 0, target=2, payload=struct.pack("<i", 5).hex())
    assert level["result"]["live"]["loadout"][0]["level"] == 5
    harness.fail("live_gear_level", "stale_item", runId=12, slot="weapon1", token=9, level=5)
    harness.fail("live_gear_level", "invalid_value", runId=12, slot="weapon1", token=2, level=51)
    harness.fail("live_gear_level", "invalid_value", runId=12, slot="unknown", token=2, level=5)

    quality = harness.ok("live_gear_quality", runId=12, slot="weapon1", token=2, quality=2)
    packet(quality, 139, 0, target=2, payload=struct.pack("<i", 2).hex())
    assert quality["result"]["live"]["equipment"][0]["quality"] == 2
    harness.fail("live_gear_quality", "invalid_value", runId=12, slot="amulet", token=9, quality=1)
    harness.fail("live_gear_quality", "invalid_value", runId=12, slot="weapon1", token=2, quality=4)
    harness.fail("live_gear_quality", "stale_item", runId=12, slot="weapon1", token=9, quality=1)

    added_affix = harness.ok("live_affix", action="add", runId=12, slot="weapon1", token=2, id="Freeze")
    packet(added_affix, 104, 0, target=2, payload=b"Freeze".hex())
    assert [affix["id"] for affix in added_affix["result"]["live"]["equipment"][0]["affixes"]] == [
        "Fire", "Freeze"]
    harness.fail("live_affix", "affix_unavailable", action="add", runId=12, slot="weapon1", token=2,
                 id="Trait1")
    harness.fail("live_affix", "affix_unavailable", action="remove", runId=12, slot="weapon1", token=2,
                 id="Trait1")
    harness.fail("live_affix", "stale_item", action="add", runId=12, slot="weapon1", token=9, id="Fire")
    harness.fail("live_affix", "invalid_value", action="other", runId=12, slot="weapon1", token=2, id="Fire")
    removed_affix = harness.ok("live_affix", action="remove", runId=12, slot="weapon1", token=2, id="Freeze")
    packet(removed_affix, 105, 0, target=2, payload=b"Freeze".hex())
    overlay.skip_effect.add(104)
    ignored_affix = harness.fail("live_affix", "action_unavailable", action="add", runId=12, slot="weapon1",
                                 token=2, id="Fire")
    assert "state" not in ignored_affix
    overlay.skip_effect.clear()
    overlay.post[104] = lambda state: state.loadout[0].update(itemId="OtherSword")
    changed_item = harness.fail("live_affix", "stale_item", action="add", runId=12, slot="weapon1",
                                token=2, id="Fire")
    assert changed_item["state"]["live"]["loadout"][0]["itemId"] == "OtherSword"
    overlay.post.clear()
    overlay.loadout[0]["itemId"] = "QuickSword"

    reforged = harness.ok("live_reforge", runId=12, slot="weapon1", token=2)
    packet(reforged, 132, 0, target=2)
    assert reforged["result"]["live"]["loadout"][0]["affixes"][0] == "Freeze"
    harness.fail("live_reforge", "invalid_value", runId=12, slot="amulet", token=9)
    harness.fail("live_reforge", "stale_item", runId=12, slot="weapon1", token=9)

    legendary = harness.ok("live_make_legendary", runId=12, slot="weapon1", token=2)
    packet(legendary, 146, 0, target=2)
    assert legendary["result"]["live"]["equipment"][0]["legendary"] is True
    assert legendary["result"]["live"]["equipment"][0]["canMakeLegendary"] is False
    harness.fail("live_make_legendary", "blocked", runId=12, slot="weapon1", token=2)
    harness.fail("live_make_legendary", "blocked", runId=12, slot="amulet", token=9)
    harness.fail("live_make_legendary", "stale_item", runId=12, slot="weapon1", token=9)
    harness.close()

    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    spawned = harness.ok("live_spawn_equipment", runId=12, sceneId=35, id="QuickSword", level=3, quality=1)
    packet(spawned, 100, 3, target=35,
           payload=(struct.pack("<i", 1) + b"QuickSword").hex())
    assert spawned["result"]["live"]["spawnedItem"] == "QuickSword"
    assert spawned["result"]["live"]["spawnedLevel"] == 3
    harness.fail("live_spawn_equipment", "stale_scene", runId=12, sceneId=36, id="QuickSword", level=3,
                 quality=1)
    harness.fail("live_spawn_equipment", "action_unavailable", runId=12, sceneId=35, id="LockedAxe",
                 level=3, quality=1)
    harness.fail("live_spawn_equipment", "action_unavailable", runId=12, sceneId=35, id="Unknown",
                 level=3, quality=1)
    harness.fail("live_spawn_equipment", "invalid_value", runId=12, sceneId=35, id="QuickSword",
                 level=0, quality=1)
    harness.fail("live_spawn_equipment", "invalid_value", runId=12, sceneId=35, id="QuickSword",
                 level=3, quality=4)
    overlay.detail_override[100] = "0"
    harness.fail("live_spawn_equipment", "outcome_unknown", runId=12, sceneId=35, id="QuickSword",
                 level=3, quality=1)
    overlay.detail_override.clear()
    harness.close()

    # --- Wardrobe and stale run ---------------------------------------------
    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    outfit = harness.ok("live_outfit", runId=12, generation=61, id="GuillainThief")
    packet(outfit, 141, 1, target=61, payload=b"GuillainThief".hex())
    assert outfit["result"]["live"]["wardrobeWitness"] == {
        "generation": 62, "outfitID": "GuillainThief", "headID": "BaseFlame"}
    assert outfit["result"]["live"]["outfitSelection"]["currentID"] == "GuillainThief"
    head = harness.ok("live_head", runId=12, generation=62, id="FreeFlame")
    packet(head, 145, 1, target=62, payload=b"FreeFlame".hex())
    assert head["result"]["live"]["wardrobeWitness"]["headID"] == "FreeFlame"
    assert head["result"]["live"]["headSelection"]["currentID"] == "FreeFlame"
    back = harness.ok("live_outfit", runId=12, generation=63, id="SkinBase")
    packet(back, 141, 1, target=63, payload=b"SkinBase".hex())
    assert back["result"]["live"]["wardrobeWitness"] == {
        "generation": 64, "outfitID": "SkinBase", "headID": "FreeFlame"}
    harness.fail("live_outfit", "outfit_unavailable", runId=12, generation=65, id="SkinBase")
    harness.fail("live_outfit", "outfit_unavailable", runId=12, generation=64, id="SkinDLC")
    harness.fail("live_head", "head_unavailable", runId=12, generation=64, id="ForbiddenFlame")
    harness.fail("live_outfit", "invalid_value", runId=12, generation=64, id=5)
    overlay.skip_effect.add(141)
    harness.fail("live_outfit", "outcome_unknown", runId=12, generation=64, id="SkinPaid")
    overlay.skip_effect.clear()
    harness.close()

    harness = Harness(binary, work)
    overlay = harness.overlay
    harness.ok("live_state")
    harness.ok("live_set", field="money", value=50)
    harness.overlay.run_id = 13
    stale = harness.fail("live_set", "stale_run", field="money", value=51)
    assert stale["state"]["live"]["runId"] == 13
    assert values(stale["state"]["live"])["money"] == 50
    assert stale["stateTarget"] == {"kind": "process", "pid": 1234}
    after = harness.ok("live_set", field="money", value=51)
    assert values(after["result"]["live"])["money"] == 51
    harness.close()

    print("Dead Cells live commands: all command families, ownership and readback vectors passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-live-commands-") as path:
        work = Path(path)
        check_commands(build_live_commands_fixture(work), work)
