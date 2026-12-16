"""Hades I declarative cheat catalog, schema migrations, runtime translation, and Swift parity."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from core.adapter import AdapterError, GameAdapterContext  # noqa: E402
from games.hades.adapter import HadesAdapter  # noqa: E402
from games.hades.cheats import HADES_CHEAT_CATALOG  # noqa: E402
from games.hades.command_contract import COMMAND_SPECS  # noqa: E402
from games.hades.lldb_worker import _runtime_feature_document  # noqa: E402
from games.hades.preferences import HadesPreferenceStore  # noqa: E402
from games.hades.profiles import HadesProfileStore  # noqa: E402
from games.hades.schema import DEFAULT_FEATURES, DEFAULT_PREFERENCES, PREFERENCE_SCHEMA_VERSION  # noqa: E402
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test  # noqa: E402

HADES_CHEAT_CATALOG.validate_commands(COMMAND_SPECS)
assert PREFERENCE_SCHEMA_VERSION == 10
to_legacy = HADES_CHEAT_CATALOG.alias_map()
canonical_to_legacy = {canonical: alias for alias, canonical in to_legacy.items()}


class FakeRuntime:
    def __init__(self) -> None:
        self.connected = False
        self.events: list[tuple[str, object]] = []
        self.speed = 1.0
        self.state: dict[str, object] = {
            "connected": False,
            "heroReady": True,
            "invincible": False,
            "health": 80,
            "maxHealth": 100,
            "money": 250,
            "rerolls": 3,
            "godGauge": 0,
            "boonRarityTarget": "Heroic",
            "healthLocked": False,
            "moneyLocked": False,
            "rerollsLocked": False,
            "features": {},
            "activeFeatures": {},
            "dormantFeatures": {},
            "resources": {},
            "traits": [],
            "world": None,
            "pid": 77,
            "target": {"heroId": "run:hero:1"},
        }

    def status(self):
        return {**self.state, "connected": self.connected}

    def connect(self, _pid, _exe, features=None):
        self.events.append(("connect", dict(features or {})))
        self.connected = True
        self.state["connected"] = True
        self.state["features"] = dict(features or {})
        self.state["activeFeatures"] = {"fullHealth": bool((features or {}).get("fullHealth"))}
        self.state["dormantFeatures"] = {"forceRerolls": bool((features or {}).get("forceRerolls"))}
        return self.status()

    def set_game_speed(self, value: float):
        self.events.append(("set_game_speed", value))
        self.speed = value
        return value

    def current_game_speed(self) -> float:
        return self.speed

    def command(self, name: str, params: dict[str, object]):
        self.events.append((name, dict(params)))
        if name == "set_feature":
            features = dict(self.state["features"])  # type: ignore[arg-type]
            features[params["feature"]] = params["value"]  # type: ignore[index]
            self.state["features"] = features
            if params["feature"] == "moneyNoDecrease" and params["value"]:
                self.state["moneyLocked"] = False
                self.state["moneyLock"] = None
            if params["feature"] == "rerollsNoDecrease" and params["value"]:
                self.state["rerollsLocked"] = False
                self.state["rerollsLock"] = None
            self.state["activeFeatures"] = {"fullHealth": bool(features.get("fullHealth"))}
        elif name == "configure":
            features = dict(params["features"])  # type: ignore[arg-type]
            self.state["features"] = features
            self.state["activeFeatures"] = {"fullHealth": bool(features.get("fullHealth"))}
        elif name == "configure_locks":
            self.state["moneyLock"] = params.get("money")
            self.state["moneyLocked"] = params.get("money") is not None
        elif name == "lock_resource":
            locked = bool(params["locked"])
            self.state["moneyLocked"] = locked
            self.state["moneyLock"] = self.state["money"] if locked else None
        elif name == "disable_all":
            self.state["features"] = {canonical_to_legacy.get(k, k): v for k, v in DEFAULT_FEATURES.items()}
            self.state["activeFeatures"] = {}
            self.state["dormantFeatures"] = {}
        return self.status()

    def disconnect(self):
        self.connected = False
        self.state["connected"] = False
        return self.status()

    def close(self) -> None:
        pass


module_protocol = json.loads((ROOT / "Modules/hades/module.json").read_text(encoding="utf-8"))["protocolVersion"]
assert module_protocol == 10

with tempfile.TemporaryDirectory(prefix="mgt-hades-cheats-") as td:
    root = Path(td)
    pref_store = HadesPreferenceStore(root / "preferences.json")

    v9_features = {
        k: v for k, v in DEFAULT_PREFERENCES.items()
        if k not in {"attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier"}
    }
    pref_store.path.write_text(json.dumps({"schemaVersion": 9, "features": dict(v9_features, criticalBonus=5)}),
                               encoding="utf-8")
    assert pref_store.load() == {**DEFAULT_PREFERENCES, "criticalBonus": 5}
    v8_features = {
        k: v for k, v in v9_features.items()
        if k not in {"criticalBonus", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier"}
    }
    v7_features = {k: v for k, v in v8_features.items() if k not in {"dodgeBonus", "dashIntervalMultiplier"}}
    pref_store.path.write_text(json.dumps({"schemaVersion": 8, "features": dict(v8_features, dodgeBonus=7.5)}),
                               encoding="utf-8")
    assert pref_store.load() == {**DEFAULT_PREFERENCES, "dodgeBonus": 7.5}
    v6_features = {k: v for k, v in v7_features.items() if k not in {"autoFishing", "freezeTightDeadline"}}
    pref_store.path.write_text(json.dumps({"schemaVersion": 7, "features": dict(v7_features, autoFishing=True)}),
                               encoding="utf-8")
    assert pref_store.load() == {**DEFAULT_PREFERENCES, "autoFishing": True}
    pref_store.path.write_text(json.dumps({"schemaVersion": 6, "features": v6_features}), encoding="utf-8")
    assert pref_store.load() == DEFAULT_PREFERENCES
    v5_features = {
        k: v
        for k, v in v6_features.items()
        if k
        not in {
            "moneyMultiplierEnabled",
            "resourceMultiplierEnabled",
            "moneyMultiplier",
            "resourceMultiplier",
            "resourceLocks",
        }
    }
    v4_features = {k: v for k, v in v5_features.items() if k not in {"fishingChance", "chaosGateChance"}}
    v3_features = {k: v for k, v in v4_features.items() if k not in {"boonForceLegendary", "boonForceDuo"}}
    v2_features = {canonical_to_legacy.get(k, k): v for k, v in v3_features.items()}
    v2_features["fullHealth"] = True
    v2_features["moneyNoDecrease"] = True
    v2_features["forceRerolls"] = True

    pref_store.path.write_text(json.dumps({"schemaVersion": 1, "features": v2_features}), encoding="utf-8")
    assert pref_store.load()["infiniteHealth"] is True
    pref_store.path.write_text(json.dumps({"schemaVersion": 1, "features": DEFAULT_PREFERENCES}), encoding="utf-8")
    try:
        pref_store.load()
    except AdapterError as error:
        assert error.code == "preferences_failed"
    else:
        raise AssertionError("schema 1 accepted unshipped current canonical keys")

    pref_store.path.write_text(json.dumps({"schemaVersion": 2, "features": v2_features}), encoding="utf-8")
    migrated_prefs = pref_store.load()
    assert migrated_prefs["infiniteHealth"] is True
    assert migrated_prefs["infiniteMoney"] is True
    assert migrated_prefs["forceEnableRerolls"] is True
    assert migrated_prefs["boonForceLegendary"] is False
    assert migrated_prefs["boonForceDuo"] is False
    assert migrated_prefs["fishingChance"] is None
    assert migrated_prefs["chaosGateChance"] is None
    assert migrated_prefs["moneyMultiplier"] == 2
    assert migrated_prefs["resourceLocks"] == {}
    assert "fullHealth" not in migrated_prefs

    pref_store.path.write_text(json.dumps({"schemaVersion": 3, "features": v3_features}), encoding="utf-8")
    migrated_v3 = pref_store.load()
    assert migrated_v3["boonForceLegendary"] is False and migrated_v3["boonForceDuo"] is False
    assert migrated_v3["fishingChance"] is None and migrated_v3["chaosGateChance"] is None

    pref_store.path.write_text(json.dumps({"schemaVersion": 4, "features": v4_features}), encoding="utf-8")
    migrated_v4 = pref_store.load()
    assert migrated_v4["fishingChance"] is None and migrated_v4["chaosGateChance"] is None

    pref_store.path.write_text(json.dumps({"schemaVersion": 5, "features": v5_features}), encoding="utf-8")
    migrated_v5 = pref_store.load()
    assert migrated_v5["moneyMultiplierEnabled"] is False and migrated_v5["resourceLocks"] == {}

    pref_store.path.write_text(json.dumps({"schemaVersion": 6, "features": v5_features}), encoding="utf-8")
    try:
        pref_store.load()
    except AdapterError as error:
        assert error.code == "preferences_failed"
    else:
        raise AssertionError("schema 6 accepted v5 keys missing economy modifiers")

    future_pref_payload = json.dumps({"schemaVersion": PREFERENCE_SCHEMA_VERSION + 1, "features": {"futureToggle": True}})
    pref_store.path.write_text(future_pref_payload, encoding="utf-8")
    try:
        pref_store.load()
    except AdapterError as error:
        assert error.code == "preferences_unsupported_schema"
    else:
        raise AssertionError("future preferences were loaded")
    try:
        pref_store.save(migrated_prefs)
    except AdapterError as error:
        assert error.code == "preferences_unsupported_schema"
    else:
        raise AssertionError("future v7 preferences were overwritten by save")
    assert pref_store.path.read_text(encoding="utf-8") == future_pref_payload
    pref_store.path.unlink()

    pref_store.save(migrated_prefs)
    context = GameAdapterContext("hades", "Hades", module_protocol, ROOT / "Modules/hades", {})
    runtime = FakeRuntime()
    adapter = HadesAdapter(
        context,
        runtime=runtime,
        locate_process=lambda: (77, "/tmp/Hades/Game.macOS"),
        preferences=pref_store,
    )

    state = adapter.dispatch("connect", {}, "connect")
    connect_sent = next(payload for cmd, payload in runtime.events if cmd == "connect")
    assert connect_sent["fullHealth"] is True  # type: ignore[index]
    assert connect_sent["moneyNoDecrease"] is True  # type: ignore[index]
    assert connect_sent["forceRerolls"] is True  # type: ignore[index]
    assert "infiniteHealth" not in connect_sent  # type: ignore[operator]
    assert state["features"]["infiniteHealth"] is True
    assert state["activeFeatures"] == {"infiniteHealth": True}
    assert state["dormantFeatures"] == {"forceEnableRerolls": True}

    toggled = adapter.dispatch("set_feature", {"feature": "infiniteHealth", "value": False}, "toggle-off")
    assert runtime.events[-1] == ("set_feature", {"feature": "fullHealth", "value": False})
    assert toggled["features"]["infiniteHealth"] is False

    adapter.dispatch("set_feature", {"feature": "infiniteMoney", "value": False}, "gold-off")
    adapter.dispatch("lock_resource", {"resource": "Money", "locked": True, "target": {"heroId": "run:hero:1"}}, "lock-gold")
    assert pref_store.load()["moneyLock"] == 250
    unlocked = adapter.dispatch("set_feature", {"feature": "infiniteMoney", "value": True}, "gold-inf")
    assert runtime.events[-1] == ("set_feature", {"feature": "moneyNoDecrease", "value": True})
    assert unlocked["moneyLocked"] is False and pref_store.load()["moneyLock"] is None

    profiles = HadesProfileStore(root / "profiles")
    profiles.root.mkdir(parents=True, exist_ok=True)
    v2_profile = {
        "schemaVersion": 2,
        "gameID": "hades",
        "name": "Legacy",
        "updatedAt": "2026-11-24T00:00:00+00:00",
        "features": v2_features,
        "shortcuts": {
            "_layoutVersion": 1,
            "fullHealth": {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"},
            "rerollsNoDecrease": {"keyCode": 21, "modifiers": 6144, "keyLabel": "4"},
        },
    }
    profiles.path("Legacy").write_text(json.dumps(v2_profile), encoding="utf-8")
    loaded = adapter.dispatch("load_profile", {"name": "Legacy"}, "load-legacy")
    assert loaded["features"]["infiniteHealth"] is True
    assert loaded["shortcuts"]["infiniteHealth"] == {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"}
    assert loaded["shortcuts"]["infiniteRerolls"] == {"keyCode": 21, "modifiers": 6144, "keyLabel": "4"}
    assert "fullHealth" not in loaded["shortcuts"]
    configure_sent = [payload for cmd, payload in runtime.events if cmd == "configure"][-1]
    assert configure_sent["features"]["fullHealth"] is True  # type: ignore[index]

    future_profile = json.dumps({**v2_profile, "schemaVersion": PREFERENCE_SCHEMA_VERSION + 1, "name": "Future", "features": {"future": True}})
    profiles.path("Future").write_text(future_profile, encoding="utf-8")
    try:
        profiles.load_record("Future")
    except AdapterError as error:
        assert error.code == "profile_unsupported_schema"
    else:
        raise AssertionError("future v7 profile was loaded")
    assert profiles.path("Future").read_text(encoding="utf-8") == future_profile

ambiguous_features = {**DEFAULT_FEATURES, "fullHealth": False}
try:
    _runtime_feature_document(ambiguous_features)
except AdapterError as error:
    assert error.code == "invalid_value"
else:
    raise AssertionError("ambiguous canonical+alias feature document was accepted")

with tempfile.TemporaryDirectory(prefix="mgt-hades-cheat-swift-") as td:
    root = Path(td)
    catalog_json = root / "python_catalog.json"
    catalog_json.write_text(json.dumps(HADES_CHEAT_CATALOG.to_list()), encoding="utf-8")
    harness = """
import Foundation
import TrainerCore
import HadesCheatsFixture

struct PythonCheatSpec: Decodable {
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
        let pythonDefs = try JSONDecoder().decode([PythonCheatSpec].self, from: data)
        check(pythonDefs.count == HadesCheatCatalog.catalog.definitions.count, "cheat definition count drifted")
        for (py, sw) in zip(pythonDefs, HadesCheatCatalog.catalog.definitions) {
            check(py.id == sw.id, "id drifted: \\(py.id) vs \\(sw.id)")
            check(py.kind == sw.kind.rawValue, "kind drifted for \\(py.id)")
            check(py.action.command == sw.action.command, "command drifted for \\(py.id)")
            check(py.action.valueParam == sw.action.valueParam, "valueParam drifted for \\(py.id)")
            check(py.shortcutId == sw.shortcutID, "shortcutID drifted for \\(py.id)")
            check((py.aliases ?? []) == sw.aliases, "aliases drifted for \\(py.id)")
        }
        print("hades_cheats_ok")
    }
}
"""
    main_swift = root / "main.swift"
    main_swift.write_text(harness, encoding="utf-8")
    binary = root / "test-hades-cheats"
    compile_swift_test(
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
