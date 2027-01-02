"""Exact published Hades feature catalog, independently of retired Python."""


import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from command_metadata import load_command_rows
from hades_connected_vectors import ALIASES, METRIC_GATES


def definition(identifier, kind, command, value=None, shortcut=False):
    return {"id": identifier, "kind": kind, "action": {"command": command, "valueParam": value},
            "shortcutId": identifier if shortcut else None,
            "aliases": [ALIASES[identifier]] if identifier in ALIASES else []}


published = [definition(name, "toggle", "set_feature", "value", True) for name in (
    "invincibility", "infiniteHealth", "infiniteMoney", "infiniteRerolls", "infiniteCast", "fullGodGauge", "infiniteAmmo",
    "forceEnableRerolls", "autoFishing", "boonRarityEnabled", "moneyMultiplierEnabled",
    "resourceMultiplierEnabled",
)]
published += [definition(name, "toggle", "set_boon_rarity", name) for name in ("forceLegendary", "forceDuo")]
published += [definition(name, "value", "set_feature", "value") for name in (
    "gameSpeed", "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier",
    "dashBonus", "dodgeBonus", "dashIntervalMultiplier", "criticalBonus", "enemyProjectileSpeedMultiplier",
    "enemyHealthMultiplier", "attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier",
    "chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier",
    "moneyMultiplier", "resourceMultiplier",
)]
published += [definition(name, "value", "set_value", "value") for name in ("health", "maxHealth", "money", "rerolls", "godGauge", "biomeTime")]
published += [definition(gate[:-2], "lock", "set_feature", "value") for gate in (*METRIC_GATES, "biomeTimeLocked")]
published += [definition(name, "lock", command, "locked") for name, command in (
    ("healthLock", "lock_vital"), ("moneyLock", "lock_resource"), ("rerollsLock", "lock_rerolls"),
)]
published += [definition(name, "one_shot", command, shortcut=shortcut) for name, command, shortcut in (
    ("generateFishing", "generate_fishing", True), ("generateChaosGate", "generate_chaos_gate", True),
    ("spawnReward", "spawn_reward", False), ("gainResource", "gain_resource", False),
    ("openSellTraits", "open_sell_traits", True), ("disableAll", "disable_all", True),
)]
commands = {row["name"] for row in load_command_rows(ROOT / "Modules/hades/module.json")}
assert {row["action"]["command"] for row in published} <= commands


module = ROOT / "Modules/hades"
workbench = json.loads((module / "workbench.json").read_text())
layout = workbench["shortcuts"]
actual = {}


def register(identifier, kind, action, shortcut=False):
    assert identifier not in actual, identifier
    aliases = sorted(old for old, new in layout["aliases"].items() if new == identifier)
    actual[identifier] = {"id": identifier, "kind": kind,
                          "action": {"command": action["command"], "valueParam": action.get("valueParam")},
                          "shortcutId": identifier if shortcut else None, "aliases": aliases}


def register_row(row):
    kind = {"speed": "value", "percent": "value", "select": "value", "action": "one_shot"}.get(row["kind"], row["kind"])
    register(row["id"], kind, row["action"], row.get("shortcut", False))
    if multiplier := row.get("multiplier"):
        register(multiplier["id"], "value", multiplier["action"])
    if paired := row.get("pairedAction"):
        register(paired["id"], "one_shot", paired["action"], paired.get("shortcut", False))
    for option in row.get("options", []):
        register_row(option)


for section in workbench["sections"]:
    for group in section["groups"]:
        for row in group.get("rows", []):
            register_row(row)
        for metric in group.get("metrics", []):
            register(metric["id"], "value", metric["edit"]["action"])
            if maximum := metric.get("maximumEdit"):
                register(maximum["id"], "value", maximum["action"])
            if lock := metric.get("lock"):
                register(lock["id"], "lock", lock["action"])
                if lock["action"]["command"] == "set_feature":
                    assert lock["id"] == metric["id"] + "Lock"
                    # Saved settings keep the key the countdown lock had as a switch.
                    gate = "freezeTightDeadline" if metric["id"] == "biomeTime" else metric["id"] + "Locked"
                    assert lock["action"]["params"] == {"feature": gate}
register("disableAll", "one_shot", workbench["session"]["disableAll"], True)

# All pinned legacy definitions still route to their original commands. The
# former one-shot spawnReward split into the three original visible groups.
for expected in published:
    identifier = expected["id"]
    if identifier == "spawnReward":
        for suffix in ("Olympian", "Pickup", "Special"):
            row = actual["spawn" + suffix]
            assert row["kind"] == expected["kind"] and row["action"] == expected["action"]
            assert row["shortcutId"] == "spawn" + suffix
    else:
        assert actual[identifier] == expected, (identifier, actual[identifier], expected)

# Extra visible controls are the original context-specific rows that the
# old frontend defined independently of HadesCheatCatalog.
expected_extra = {"boonRarityTarget", "fishingChance", "chaosGateChance", "applyWorldExit",
                  "applyWorldOccurrence", "generateChamberObject", "spawnOlympian", "spawnPickup", "spawnSpecial"}
assert set(actual) - {row["id"] for row in published} == expected_extra
assert {row["action"]["command"] for row in actual.values()} <= commands
speed = next(row for section in workbench["sections"] for group in section["groups"]
             for row in group.get("rows", []) if row["id"] == "gameSpeed")
assert speed["help"] == "hades.gameSpeed.hint"
assert "freezeTightDeadline" in layout["retired"] and "freezeTightDeadline" not in actual
assert layout["aliases"] == {old: new for new, old in ALIASES.items()}
print("hades_cheats_ok")
print("test_hades_cheats_ok")
