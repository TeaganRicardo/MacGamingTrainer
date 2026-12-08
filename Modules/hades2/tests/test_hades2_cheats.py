"""Hades II declarative cheat catalog, bilingual labels, v6->v7 profile migration, and Swift parity."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from games.hades2.cheats import HADES2_CHEAT_CATALOG  # noqa: E402
from games.hades2.command_contract import COMMAND_SPECS as HADES2_COMMAND_SPECS  # noqa: E402
from games.hades2.persistence import UnsupportedSchemaVersionError  # noqa: E402
from games.hades2.profile_service import PROFILE_SCHEMA_VERSION as HADES2_PROFILE_SCHEMA_VERSION, Hades2ProfileService  # noqa: E402
from games.hades2.schema import MULTIPLIER_RULES, STAT_RULES, TOGGLES  # noqa: E402
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test  # noqa: E402

HADES2_CHEAT_CATALOG.validate_commands(HADES2_COMMAND_SPECS)
hades2_protocol = json.loads((ROOT / "Modules/hades2/module.json").read_text(encoding="utf-8"))["protocolVersion"]
assert hades2_protocol == 25
assert HADES2_PROFILE_SCHEMA_VERSION == 7

for hades2_def in HADES2_CHEAT_CATALOG.definitions:
    assert hades2_def.label.zh_cn and "{term:" not in hades2_def.label.zh_cn, hades2_def.id
    assert hades2_def.label.en and "{term:" not in hades2_def.label.en, hades2_def.id
    if hades2_def.help_label is not None:
        assert hades2_def.help_label.zh_cn and "{term:" not in hades2_def.help_label.zh_cn, hades2_def.id
        assert hades2_def.help_label.en and "{term:" not in hades2_def.help_label.en, hades2_def.id

assert {
    d.id for d in HADES2_CHEAT_CATALOG.definitions if d.kind == "toggle" and d.action.command == "set_desired"
} == set(TOGGLES)
assert (
    set(MULTIPLIER_RULES)
    | set(STAT_RULES)
    | {"gameSpeed", "health", "mana", "armor", "runGold", "rerolls", "spellCharge", "biomeTime"}
) == set(HADES2_CHEAT_CATALOG.ids_for_kind("value"))
assert HADES2_CHEAT_CATALOG.resolve_id("godMode") == "invincibility"
assert HADES2_CHEAT_CATALOG.resolve_id("applyNextRoomReward") == "applyWorldExit"
assert HADES2_CHEAT_CATALOG.resolve_shortcut_id("applyNextRoomReward") == "applyWorldExit"
assert HADES2_CHEAT_CATALOG.resolve_id("gardenQoL") is None
assert HADES2_CHEAT_CATALOG.resolve_id("damageEnabled") is None
assert HADES2_CHEAT_CATALOG.migrate_shortcut_payload(
    {
        "_layoutVersion": 1,
        "applyNextRoomReward": {"keyCode": 13, "modifiers": 6144, "keyLabel": "W"},
        "applyWorldExit": {"keyCode": 14, "modifiers": 6144, "keyLabel": "E"},
    }
) == {
    "_layoutVersion": 1,
    "applyWorldExit": {"keyCode": 14, "modifiers": 6144, "keyLabel": "E"},
}

with tempfile.TemporaryDirectory(prefix="mgt-hades2-cheat-defs-") as td2:
    hades2_service = Hades2ProfileService(Path(td2))
    v6_profile_path = hades2_service.path("LegacyWorldExit")
    v6_profile_path.write_text(
        json.dumps(
            {
                "schemaVersion": 6,
                "desiredSchemaVersion": 13,
                "name": "LegacyWorldExit",
                "updatedAt": "2026-11-24T12:00:00+0000",
                "desired": {"invincibility": True},
                "shortcuts": {
                    "_layoutVersion": 1,
                    "applyNextRoomReward": {"keyCode": 13, "modifiers": 6144, "keyLabel": "W"},
                    "damageEnabled": {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"},
                },
            }
        ),
        encoding="utf-8",
    )
    migrated_hades2 = hades2_service.load("LegacyWorldExit")
    assert migrated_hades2["shortcuts"] == {
        "_layoutVersion": 1,
        "applyWorldExit": {"keyCode": 13, "modifiers": 6144, "keyLabel": "W"},
    }
    future_v8_path = hades2_service.path("FutureV8")
    future_v8_payload = json.dumps(
        {
            "schemaVersion": HADES2_PROFILE_SCHEMA_VERSION + 1,
            "desiredSchemaVersion": 13,
            "name": "FutureV8",
            "updatedAt": "2026-11-24T12:00:00+0000",
            "desired": {"invincibility": False},
        },
        sort_keys=True,
    ).encode("utf-8")
    future_v8_path.write_bytes(future_v8_payload)
    try:
        hades2_service.load("FutureV8")
    except UnsupportedSchemaVersionError as error:
        assert error.kind == "Profile"
    else:
        raise AssertionError("future Hades II v8 profile was loaded")
    assert future_v8_path.read_bytes() == future_v8_payload

with tempfile.TemporaryDirectory(prefix="mgt-hades2-cheat-swift-") as td:
    root = Path(td)
    hades2_catalog_json = root / "hades2_python_catalog.json"
    hades2_catalog_json.write_text(json.dumps(HADES2_CHEAT_CATALOG.to_list()), encoding="utf-8")
    harness = """
import Foundation
import TrainerCore
import Hades2CheatsFixture

struct PythonCheatSpec: Decodable {
    struct ActionSpec: Decodable { let command: String; let valueParam: String? }
    let id: String; let kind: String; let action: ActionSpec; let shortcutId: String?; let aliases: [String]?
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs("Assertion failed: \\(message)\\n", stderr); exit(1) }
}

@main
struct Hades2CheatHarness {
    static func main() throws {
        check(Hades2CheatCatalog.catalog.validationErrors().isEmpty, "Hades2 catalog reported validation errors")
        check(Hades2CheatCatalog.catalog.resolveID("godMode") == "invincibility", "Hades2 godMode alias did not resolve")
        check(Hades2CheatCatalog.catalog.resolveID("applyNextRoomReward") == "applyWorldExit", "Hades2 applyNextRoomReward alias did not resolve")
        check(Hades2CheatCatalog.catalog.resolveShortcutID("applyNextRoomReward") == "applyWorldExit", "Hades2 applyNextRoomReward shortcut alias did not resolve")
        check(Hades2CheatCatalog.catalog.resolveID("gardenQoL") == nil, "Hades2 retired gardenQoL resolved")
        check(Hades2CheatCatalog.catalog.resolveID("damageEnabled") == nil, "Hades2 retired damageEnabled resolved")
        let data2 = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let pythonDefs2 = try JSONDecoder().decode([PythonCheatSpec].self, from: data2)
        check(pythonDefs2.count == Hades2CheatCatalog.catalog.definitions.count, "hades2 cheat definition count drifted")
        for (py, sw) in zip(pythonDefs2, Hades2CheatCatalog.catalog.definitions) {
            check(py.id == sw.id, "hades2 id drifted: \\(py.id) vs \\(sw.id)")
            check(py.kind == sw.kind.rawValue, "hades2 kind drifted for \\(py.id)")
            check(py.action.command == sw.action.command, "hades2 command drifted for \\(py.id)")
            check(py.action.valueParam == sw.action.valueParam, "hades2 valueParam drifted for \\(py.id)")
            check(py.shortcutId == sw.shortcutID, "hades2 shortcutID drifted for \\(py.id)")
            check((py.aliases ?? []) == sw.aliases, "hades2 aliases drifted for \\(py.id)")
        }
        print("hades2_cheats_ok")
    }
}
"""
    main_swift = root / "main.swift"
    main_swift.write_text(harness, encoding="utf-8")
    binary = root / "test-hades2-cheats"
    compile_swift_test(
        modules=[
            SwiftModule(
                SWIFT_CORE_MODULE,
                [ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift", ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift"],
            ),
            SwiftModule("Hades2CheatsFixture", [ROOT / "Modules/hades2/frontend/Hades2Cheats.swift"], (SWIFT_CORE_MODULE,)),
        ],
        harness_sources=[main_swift],
        output=binary,
        cwd=ROOT,
    )
    proc = subprocess.run([str(binary), str(hades2_catalog_json)], cwd=ROOT, text=True, capture_output=True)
    assert proc.returncode == 0, proc.stdout + "\n" + proc.stderr
    assert "hades2_cheats_ok" in proc.stdout

print("test_hades2_cheats_ok")
