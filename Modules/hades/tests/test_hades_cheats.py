"""Exact published Hades feature catalog, independently of retired Python."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(Path(__file__).parent / "fixtures")]
from command_metadata import load_command_rows
from hades_connected_vectors import ALIASES
from swiftpm_offline_fixture import build_offline_fixture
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
import TrainerCore
import HadesCheatsFixture

struct PublishedCheatSpec: Decodable {
    struct ActionSpec: Decodable { let command: String; let valueParam: String? }
    let id: String; let kind: String; let action: ActionSpec; let shortcutId: String?; let aliases: [String]?
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs("Assertion failed: \\(message)\\n", stderr); exit(1) }
}

@main
struct HadesCheatHarness {
    static func main() throws {
        check(HadesCheatCatalog.catalog.validationErrors().isEmpty, "Hades catalog reported validation errors")
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let published = try JSONDecoder().decode([PublishedCheatSpec].self, from: data)
        check(published.count == HadesCheatCatalog.catalog.definitions.count, "cheat definition count drifted")
        for (expected, sw) in zip(published, HadesCheatCatalog.catalog.definitions) {
            check(expected.id == sw.id, "id drifted: \\(expected.id) vs \\(sw.id)")
            check(expected.kind == sw.kind.rawValue, "kind drifted for \\(expected.id)")
            check(expected.action.command == sw.action.command, "command drifted for \\(expected.id)")
            check(expected.action.valueParam == sw.action.valueParam, "valueParam drifted for \\(expected.id)")
            check(expected.shortcutId == sw.shortcutID, "shortcutID drifted for \\(expected.id)")
            check((expected.aliases ?? []) == sw.aliases, "aliases drifted for \\(expected.id)")
        }
        print("hades_cheats_ok")
    }
}
"""
    main_swift = root / "main.swift"
    main_swift.write_text(harness, encoding="utf-8")
    binary = root / "test-hades-cheats"
    build_offline_fixture("hades_cheats",
        modules=[
            SwiftModule(
                SWIFT_CORE_MODULE,
                [ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift", ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift"],
            ),
            SwiftModule("HadesCheatsFixture", [ROOT / "Modules/hades/frontend/HadesCheats.swift"], (SWIFT_CORE_MODULE,)),
        ],
        harness_sources=[main_swift],
        output=binary,
        cwd=ROOT,
    )
    proc = subprocess.run([str(binary), str(catalog_json)], cwd=ROOT, text=True, capture_output=True)
    assert proc.returncode == 0, proc.stdout + "\n" + proc.stderr
    assert "hades_cheats_ok" in proc.stdout

print("test_hades_cheats_ok")
