"""Exact published Hades feature catalog, independently of retired Python."""

MGT_PLATFORM = "both"

import json
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from command_metadata import load_command_rows
from hades_connected_vectors import ALIASES
from offline_xctest import run_offline_xctest
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule


def definition(identifier, kind, command, value=None, shortcut=False):
    return {"id": identifier, "kind": kind, "action": {"command": command, "valueParam": value},
            "shortcutId": identifier if shortcut else None,
            "aliases": [ALIASES[identifier]] if identifier in ALIASES else []}


published = [definition(name, "toggle", "set_feature", "value", True) for name in (
    "invincibility", "infiniteHealth", "infiniteMoney", "infiniteRerolls", "fullGodGauge", "infiniteAmmo",
    "forceEnableRerolls", "autoFishing", "freezeTightDeadline", "boonRarityEnabled", "moneyMultiplierEnabled",
    "resourceMultiplierEnabled",
)]
published += [definition(name, "toggle", "set_boon_rarity", name) for name in ("forceLegendary", "forceDuo")]
published += [definition(name, "value", "set_feature", "value") for name in (
    "gameSpeed", "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier",
    "dashBonus", "dodgeBonus", "dashIntervalMultiplier", "criticalBonus", "enemyProjectileSpeedMultiplier",
    "enemyHealthMultiplier", "attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier",
    "moneyMultiplier", "resourceMultiplier",
)]
published += [definition(name, "value", "set_value", "value") for name in ("health", "maxHealth", "money", "rerolls", "godGauge")]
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


with tempfile.TemporaryDirectory(prefix="mgt-hades-cheat-swift-") as td:
    root = Path(td)
    catalog_json = root / "published_catalog.json"
    catalog_json.write_text(json.dumps(published), encoding="utf-8")
    harness = """
import Foundation
import XCTest
import TrainerCore
import HadesCheatsFixture

struct PublishedCheatSpec: Decodable {
    struct ActionSpec: Decodable { let command: String; let valueParam: String? }
    let id: String; let kind: String; let action: ActionSpec; let shortcutId: String?; let aliases: [String]?
}

final class FixtureContracts: XCTestCase {
    func testPublishedCatalog() throws {
        XCTAssertTrue(HadesCheatCatalog.catalog.validationErrors().isEmpty, "Hades catalog reported validation errors")
        let data = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_CATALOG"])))
        let published = try JSONDecoder().decode([PublishedCheatSpec].self, from: data)
        XCTAssertTrue(published.count == HadesCheatCatalog.catalog.definitions.count, "cheat definition count drifted")
        for (expected, sw) in zip(published, HadesCheatCatalog.catalog.definitions) {
            XCTAssertTrue(expected.id == sw.id, "id drifted: \\(expected.id) vs \\(sw.id)")
            XCTAssertTrue(expected.kind == sw.kind.rawValue, "kind drifted for \\(expected.id)")
            XCTAssertTrue(expected.action.command == sw.action.command, "command drifted for \\(expected.id)")
            XCTAssertTrue(expected.action.valueParam == sw.action.valueParam, "valueParam drifted for \\(expected.id)")
            XCTAssertTrue(expected.shortcutId == sw.shortcutID, "shortcutID drifted for \\(expected.id)")
            XCTAssertTrue((expected.aliases ?? []) == sw.aliases, "aliases drifted for \\(expected.id)")
        }
        print("hades_cheats_ok")
    }
}
"""
    main_swift = root / "main.swift"
    main_swift.write_text(harness, encoding="utf-8")
    run_offline_xctest("hades_cheats",
        modules=[
            SwiftModule(
                SWIFT_CORE_MODULE,
                [ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift", ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift"],
            ),
            SwiftModule("HadesCheatsFixture", [ROOT / "Modules/hades/frontend/HadesCheats.swift"], (SWIFT_CORE_MODULE,)),
        ],
        test_sources=[main_swift],
        methods=["testPublishedCatalog"],
        inputs={"CATALOG": catalog_json},
        cwd=ROOT,
    )


print("test_hades_cheats_ok")
