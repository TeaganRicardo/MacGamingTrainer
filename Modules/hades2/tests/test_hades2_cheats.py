# mgt-test: both
"""Hades II declarative cheat catalog, bilingual labels, shortcut identity, and Swift parity."""

from __future__ import annotations


import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests")]

from command_metadata import load_command_rows  # noqa: E402
from module_contract_helpers import load_strings_table  # noqa: E402
from offline_xctest import run_offline_xctest  # noqa: E402
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule  # noqa: E402

MODULE = ROOT / "Modules/hades2"
manifest = MODULE / "module.json"
assert json.loads(manifest.read_bytes())["protocolVersion"] == 25


def definition(identifier, kind, command, parameter=None, shortcut=None, aliases=()):
    return {"id": identifier, "kind": kind, "action": {"command": command, "valueParam": parameter},
            "shortcutId": shortcut, "aliases": list(aliases)}


def toggle(name, aliases=()):
    return definition(name, "toggle", "set_desired", "value", name, aliases)


published = [
    toggle("invincibility", ("godMode",)),
    *(toggle(name) for name in (
        "infiniteHealth", "infiniteMana", "infiniteMoney", "infiniteRerolls", "forceEnableRerolls",
        "instantCastCooldown", "hexAlwaysReady", "infiniteAmmo", "autoMiniGames", "boonRarityEnabled",
    )),
    *(definition(name, "toggle", "set_boon_rarity_desired", name) for name in ("forceLegendary", "forceDuo")),
    *(toggle(name) for name in ("moneyMultiplierEnabled", "resourceMultiplierEnabled")),
]
for command, parameter, ids in (
    ("set_desired", "value", ("gameSpeed", "damageMultiplier", "moneyMultiplier", "resourceMultiplier")),
    ("set_vital", "value", ("health", "mana", "armor")),
    ("set_resource", "amount", ("runGold",)),
    ("set_rerolls", "amount", ("rerolls",)),
    ("set_counter", "value", ("spellCharge", "biomeTime")),
    ("set_stat", "value", (
        "grasp", "dodge", "crit", "enemyDamage", "enemyHealth", "chargeSpeed", "moveSpeed", "sprintSpeed", "dashSpeed",
        "attackSpeed", "manaRegen", "castRadius", "castDuration", "attackRange", "specialRange", "dashInterval", "manaCost",
        "enemyProjectileSpeed",
    )),
):
    published += [definition(name, "value", command, parameter) for name in ids]
for command, ids in (
    ("lock_vital", ("healthLock", "manaLock", "armorLock")),
    ("lock_resource", ("moneyLock",)), ("lock_rerolls", ("rerollsLock",)), ("lock_biome_time", ("biomeTimeLock",)),
):
    published += [definition(name, "lock", command, "locked") for name in ids]
published += [definition("matureGarden", "one_shot", "mature_garden", shortcut="matureGarden")]
published += [definition(name, "one_shot", "generate_gathering", shortcut=name) for name in (
    "generateFlora", "generateMining", "generateDigging", "generateShades", "generateFishing",
)]
published += [
    definition("applyWorldExit", "one_shot", "apply_world_exit", shortcut="applyWorldExit", aliases=("applyNextRoomReward",)),
    *(definition(name, "one_shot", command, shortcut=shortcut) for name, command, shortcut in (
        ("applyNextOccurrence", "apply_world_occurrence", "applyNextOccurrence"),
        ("generateChamberFacility", "generate_chamber_facility", "generateChamberFacility"),
        ("generateChaosGate", "generate_chaos_gate", "generateChaosGate"),
        ("spawnReward", "spawn_reward", "spawnOlympian"), ("spawnPickup", "spawn_reward", "spawnPickup"),
        ("spawnSpecial", "spawn_reward", "spawnSpecial"), ("acquireExactBoon", "spawn_reward", None),
        ("acquireChaosPair", "acquire_chaos_pair", None), ("openSellTraits", "open_sell_traits", "openSellTraits"),
        ("disableAll", "disable_all", "disableAll"),
    )),
]
assert len(published) == 67
assert {row["action"]["command"] for row in published} <= {row["name"] for row in load_command_rows(manifest)}

labels = {}
for language in ("en", "zh-CN"):
    module = json.loads((MODULE / f"frontend/Presentation/Localization/hades2.{language}.json").read_bytes())["entries"]
    host = load_strings_table(ROOT / f"Resources/Localization/{language}.lproj/Host.strings")
    labels[language] = module | host

with tempfile.TemporaryDirectory(prefix="mgt-hades2-cheat-swift-") as td:
    root = Path(td)
    hades2_catalog_json = root / "published-catalog.json"
    hades2_catalog_json.write_text(json.dumps({"definitions": published, "labels": labels}), encoding="utf-8")
    harness = (Path(__file__).parent / "fixtures/Hades2CheatCatalogTests.swift").read_text(encoding="utf-8")
    main_swift = root / "main.swift"
    main_swift.write_text(harness, encoding="utf-8")
    run_offline_xctest("hades2_cheats",
        modules=[
            SwiftModule(
                SWIFT_CORE_MODULE,
                [ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift", ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift",
                 ROOT / "Sources/Core/Input/HotkeyChord.swift", ROOT / "Sources/Core/Input/TrainerShortcutStore.swift"],
            ),
            SwiftModule("Hades2CheatsFixture", [ROOT / "Modules/hades2/frontend/Hades2Cheats.swift"], (SWIFT_CORE_MODULE,)),
        ],
        test_sources=[main_swift],
        methods=["testPublishedCatalog"],
        inputs={"CATALOG": hades2_catalog_json},
        cwd=ROOT,
    )


print("test_hades2_cheats_ok")
