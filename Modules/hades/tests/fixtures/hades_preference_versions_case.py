"""Precise historical Hades preferences and profile envelopes for the Swift fixture."""

import json
from pathlib import Path
import tempfile

from hades_connected_vectors import ALIASES, METRIC_GATES, defaults, resident_features
from portable_worker_fixture import launch_worker_fixture

ADDED = {
    4: {"boonForceLegendary", "boonForceDuo"},
    5: {"fishingChance", "chaosGateChance"},
    6: {"moneyMultiplier", "resourceMultiplier", "moneyMultiplierEnabled", "resourceMultiplierEnabled", "resourceLocks"},
    7: {"autoFishing", "freezeTightDeadline"},
    8: {"dodgeBonus", "dashIntervalMultiplier"},
    9: {"criticalBonus", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier"},
    10: {"attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier"},
    12: {name + suffix for name in ("chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier")
         for suffix in ("", "Locked")} | {"infiniteCast"},
}
ADDED[11] = set(METRIC_GATES) - ADDED[12]
LEGACY = {"infiniteHealth": True, "infiniteMoney": True, "forceEnableRerolls": True}
BINDINGS = {
    "_layoutVersion": 1,
    "infiniteHealth": {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"},
    "infiniteRerolls": {"keyCode": 21, "modifiers": 6144, "keyLabel": "4"},
}


def historic(version, **changes):
    future = set().union(*(keys for added, keys in ADDED.items() if added > version))
    return {(ALIASES.get(key, key) if version < 3 else key): value
            for key, value in defaults(**changes).items() if key not in future}


def profile(name, version, features):
    return {"schemaVersion": version, "gameID": "hades", "name": name, "updatedAt": "2026-11-24T00:00:00+00:00",
            "features": features, "shortcuts": {ALIASES.get(key, key): chord for key, chord in BINDINGS.items()}}


def run(binary):
    expected, cases = {}, {}
    for version in range(1, 13):
        changes = LEGACY if version < 3 else {7: {"autoFishing": True}, 8: {"dodgeBonus": 7.5},
                                               9: {"criticalBonus": 5}, 10: {"damageMultiplier": 1.5, "dashBonus": 3},
                                               11: {"damageMultiplier": 1.5, "dashBonusLocked": True,
                                                    "freezeTightDeadline": True},
                                               12: {"chargeSpeedMultiplier": 2, "dashSpeedMultiplierLocked": True,
                                                    "infiniteCast": True}}.get(version, {})
        cases[str(version)] = {"schemaVersion": version, "features": historic(version, **changes)}
        expected[str(version)] = {"features": defaults(**changes)}
        if version < 11:
            for name in changes:
                if name + "Locked" in METRIC_GATES:
                    expected[str(version)]["features"][name + "Locked"] = True
    first_generation = {
        "invincibility": False, "moneyNoDecrease": False, "rerollsNoDecrease": False, "fullGodGauge": False,
        "damageMultiplier": 1, "moveSpeedMultiplier": 1, "attackSpeedMultiplier": 1, "dashBonus": 0,
        "boonRarityEnabled": False, "gameSpeed": 1,
    }
    cases["first-generation"] = {"schemaVersion": 1, "features": first_generation}
    expected["first-generation"] = {"features": defaults()}
    cases["extra-v1"] = {"schemaVersion": 1, "features": first_generation | {"unexpectedSetting": False}}
    cases["bad-v1"] = {"schemaVersion": 1, "features": defaults()}
    cases["bad-v6"] = {"schemaVersion": 6, "features": historic(5)}
    cases["ambiguous"] = {"schemaVersion": 12, "features": defaults() | {"fullHealth": False}}
    cases["future"] = {"schemaVersion": 13, "features": {"futureToggle": True}}
    for key in ("bad-v1", "extra-v1", "bad-v6", "ambiguous"):
        expected[key] = {"error": "preferences_failed"}
    expected["future"] = {"error": "preferences_unsupported_schema"}
    profiles = {
        "Legacy": profile("Legacy", 2, historic(2, **LEGACY)),
        "Future": profile("Future", 13, {"future": True}),
    }
    visible = resident_features(money=True) | {"fullHealth": True, "forceRerolls": True}
    with tempfile.TemporaryDirectory(prefix="hades-preference-versions-") as tmp:
        root = Path(tmp)
        (root / "versions.json").write_text(json.dumps({"cases": cases, "profiles": profiles}))
        result = launch_worker_fixture([binary, root, "preference-versions"], journey="hades.preference_versions",
                                       budgets={"hades.preference_versions": 15}, capture_output=True, text=True, check=True)
        rows = json.loads(result.stdout)
    assert rows["preferences"] == expected
    assert rows["profileFeatures"] == defaults(**LEGACY) and rows["shortcuts"] == BINDINGS
    assert rows["resident"] == visible
    assert rows["active"] == {"infiniteHealth": True} and rows["dormant"] == {"forceEnableRerolls": True}
    assert rows["toggle"] == resident_features(money=True) | {"forceRerolls": True}
    assert rows["unlocked"] == defaults(infiniteMoney=True)
    print(f"hades_preference_versions_ok {len(expected)}")
