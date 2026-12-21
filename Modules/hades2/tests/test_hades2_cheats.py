"""Hades II declarative cheat catalog, bilingual labels, shortcut identity, and Swift parity."""

from __future__ import annotations

MGT_PLATFORM = "both"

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
    harness = """
import Foundation
import XCTest
import TrainerCore
import Hades2CheatsFixture

struct PublishedCheatSpec: Decodable {
    struct ActionSpec: Decodable { let command: String; let valueParam: String? }
    let id: String; let kind: String; let action: ActionSpec; let shortcutId: String?; let aliases: [String]?
}

struct Corpus: Decodable {
    let definitions: [PublishedCheatSpec]
    let labels: [String: [String: String]]
}

enum Shortcut: String { case applyWorldExit }

final class FixtureContracts: XCTestCase {
    func testPublishedCatalog() throws {
        XCTAssertTrue(Hades2CheatCatalog.catalog.validationErrors().isEmpty, "Hades2 catalog reported validation errors")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("godMode") == "invincibility", "Hades2 godMode alias did not resolve")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("applyNextRoomReward") == "applyWorldExit", "Hades2 applyNextRoomReward alias did not resolve")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveShortcutID("applyNextRoomReward") == "applyWorldExit", "Hades2 applyNextRoomReward shortcut alias did not resolve")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("gardenQoL") == nil, "Hades2 retired gardenQoL resolved")
        XCTAssertTrue(Hades2CheatCatalog.catalog.resolveID("damageEnabled") == nil, "Hades2 retired damageEnabled resolved")
        let data2 = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_CATALOG"])))
        let expected = try JSONDecoder().decode(Corpus.self, from: data2)
        XCTAssertTrue(expected.definitions.count == Hades2CheatCatalog.catalog.definitions.count, "hades2 cheat definition count drifted")
        for (published, sw) in zip(expected.definitions, Hades2CheatCatalog.catalog.definitions) {
            XCTAssertTrue(published.id == sw.id, "hades2 id drifted: \\(published.id) vs \\(sw.id)")
            XCTAssertTrue(published.kind == sw.kind.rawValue, "hades2 kind drifted for \\(published.id)")
            XCTAssertTrue(published.action.command == sw.action.command, "hades2 command drifted for \\(published.id)")
            XCTAssertTrue(published.action.valueParam == sw.action.valueParam, "hades2 valueParam drifted for \\(published.id)")
            XCTAssertTrue(published.shortcutId == sw.shortcutID, "hades2 shortcutID drifted for \\(published.id)")
            XCTAssertTrue((published.aliases ?? []) == sw.aliases, "hades2 aliases drifted for \\(published.id)")
            for key in [sw.label.rawKey, sw.help?.rawKey].compactMap({ $0 }) {
                for (language, table) in expected.labels {
                    let value = table[key] ?? ""
                    XCTAssertTrue(!value.isEmpty && !value.contains("{term:"), "missing or unresolved label \\(language): \\(key)")
                }
            }
        }
        // Exercise the same Core importer used by Hades II profile shortcuts.
        let defaults = UserDefaults(suiteName: "h2-catalog-" + UUID().uuidString)!
        let storage = TrainerShortcutStorage<Shortcut>(moduleID: "hades2", defaults: defaults)
        var shortcuts = TrainerShortcutStore(orderedActions: [.applyWorldExit], defaultLayout: [:], storage: storage)
        let aliases = Hades2CheatCatalog.legacyAliases.compactMapValues(Shortcut.init(rawValue:))
        let canonical: [String: Any] = ["keyCode": 14, "modifiers": 6144, "keyLabel": "E"]
        let current = shortcuts.applyProfile([
            "_layoutVersion": 1,
            "applyNextRoomReward": ["keyCode": 13, "modifiers": 6144, "keyLabel": "W"],
            "applyWorldExit": canonical,
            "damageEnabled": ["keyCode": 19, "modifiers": 6144, "keyLabel": "2"],
        ], legacyActionAliases: aliases)
        XCTAssertTrue(current == .applied, "legacy profile was refused")
        let payload = shortcuts.payload()
        XCTAssertTrue(Set(payload.keys) == ["_layoutVersion", "applyWorldExit"], "alias or retired shortcut leaked")
        XCTAssertTrue(payload["_layoutVersion"] as? Int == 1, "profile layout version changed")
        XCTAssertTrue(payload["applyWorldExit"] as? NSDictionary == canonical as NSDictionary, "alias overrode canonical shortcut")
        print("hades2_cheats_ok")
    }
}
"""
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
