"""Verify desired and profile on-disk schema boundaries through a detached Swift worker."""

from hashlib import sha256
import json
from pathlib import Path

from portable_worker_fixture import worker_exchange


def check_schema(root, worker, manifest):
    def data(home):
        return home / "Library/Application Support/MacGamingTrainer/hades2"

    def send(home, *commands):
        requests = [{"id": str(index), "command": name, "params": params}
                    for index, (name, params) in enumerate(commands)]
        rows = worker_exchange(worker, manifest, home, requests)
        assert [row["id"] for row in rows] == [request["id"] for request in requests]
        return rows

    reload = ("reload_preferences", {})
    write = ("set_desired", {"feature": "invincibility", "value": True})
    legacy = {"godMode": True, "nextRoomReward": "RoomRewardMoney", "gardenQoL": True,
              "boonRarity": {"target": "Epic", "allowLegendary": True, "allowDuo": False}}

    # Reading compatible history does not rewrite it; explicitly saving emits
    # only the current durable fields, with the version's historic alias rules.
    for version in (None, 2):
        home = root / f"desired-{version}"
        prefs = data(home) / "desired-state.json"
        prefs.parent.mkdir(parents=True)
        doc = legacy if version is None else dict(legacy, schemaVersion=version)
        original = (json.dumps(doc) + "\r\n").encode()
        prefs.write_bytes(original)
        read, = send(home, reload)
        assert read["ok"] and read["result"]["invincibility"], read
        rarity = {"target": "Epic", "multiplier": 100, "forceLegendary": version == 2, "forceDuo": False}
        assert read["result"]["boonRarity"] == rarity and prefs.read_bytes() == original
        edited, = send(home, write)
        assert edited["ok"], edited
        upgraded = json.loads(prefs.read_bytes())
        assert upgraded["schemaVersion"] == 16 and upgraded["invincibility"] and upgraded["boonRarity"] == rarity
        assert not {"godMode", "gardenQoL", "nextRoomReward", "nextRoomRewardToken", "boonChoiceCount"} & upgraded.keys()

    home = root / "future"
    directory = data(home)
    directory.mkdir(parents=True)
    prefs = directory / "desired-state.json"
    original = b'{"schemaVersion":17, "godMode":true,"unowned":123456789012345678901}\r\n'
    prefs.write_bytes(original)
    read, set_result, reset = send(home, reload, write, ("reset_desired", {}))
    assert read["ok"] and not read["result"]["invincibility"], read
    for row in (set_result, reset):
        assert not row["ok"] and row["error"]["code"] == "unsupported_schema", row
        assert row["error"]["presentation"] == "hades2.error.preferenceNewerFormat", row
    assert prefs.read_bytes() == original and not list(directory.glob("desired-state.json.corrupt-*"))

    # Invalid declarations are corruption, not a newer schema. Preserve the
    # exact bytes (including whitespace) in the quarantine file on first load.
    for label, version in (("string", "1"), ("null", None), ("bool", True)):
        home = root / ("invalid-" + label)
        prefs = data(home) / "desired-state.json"
        prefs.parent.mkdir(parents=True)
        original = (json.dumps(dict(legacy, schemaVersion=version)) + "\r\n").encode()
        prefs.write_bytes(original)
        read, = send(home, reload)
        quarantined, = prefs.parent.glob("desired-state.json.corrupt-*")
        assert read["ok"] and not read["result"]["invincibility"] and not prefs.exists()
        assert quarantined.read_bytes() == original

    home = root / "profiles"
    directory = data(home)
    profiles = directory / "profiles"
    profiles.mkdir(parents=True)
    def file(name):
        return profiles / (sha256(name.encode()).hexdigest()[:24] + ".json")

    chord = {"keyCode": 5, "modifiers": 6144, "keyLabel": "G"}
    raw = {"gardenQoL": True, "statLocks": {"grasp": 30.0, "enemyHealth": 9},
           "elementLocks": {"Fire": "oops", "Water": 4.0},
           "resourceLocks": {"Money": "oops", "MetaCurrency": 12.0}}
    def seed(name, fields):
        original = (json.dumps({"name": name, "desired": raw, **fields}) + "\r\n").encode()
        file(name).write_bytes(original)
        return original

    seed("normalized", {"schemaVersion": 7, "desiredSchemaVersion": 14, "updatedAt": "2026-12-13",
                        "shortcuts": {"_layoutVersion": 1, "infiniteHealth": chord, "gardenQoL": chord}})
    opened, = send(home, ("load_profile", {"name": "normalized"}))
    assert opened["ok"] and opened["result"]["loadedProfile"] == "normalized", opened
    assert opened["result"]["shortcuts"] == {"_layoutVersion": 1, "infiniteHealth": chord}
    disk = json.loads((directory / "desired-state.json").read_bytes())
    assert disk["statLocks"] == {"grasp": 30} and disk["elementLocks"] == {"Water": 4}
    assert disk["resourceLocks"] == {"MetaCurrency": 12} and "gardenQoL" not in disk

    old = seed("old", {"updatedAt": ""})
    future = seed("future", {"schemaVersion": 8, "updatedAt": "2026-12-13", "opaque": [True, 9]})
    bad = {name: seed(name, {"schemaVersion": version}) for name, version in (("bool", True), ("null", None))}
    listed, old_load, *refused = send(home, ("list_profiles", {}), ("load_profile", {"name": "old"}),
        *((command, {"name": "future"}) for command in ("load_profile", "save_profile", "delete_profile")))
    visible = {row["name"]: row for row in listed["result"]["profiles"]}
    assert set(visible) == {"future", "normalized"} and visible["future"]["newerSchemaVersion"]
    assert file("old").read_bytes() == old and not old_load["ok"] and old_load["error"]["code"] == "unsupported_schema"
    assert all(not row["ok"] and row["error"]["code"] == "unsupported_schema" for row in refused)
    assert file("future").read_bytes() == future
    for name, content in bad.items():
        quarantined, = profiles.glob(file(name).name + ".corrupt-*")
        assert not file(name).exists() and quarantined.read_bytes() == content

    saved, deleted = send(home, ("save_profile", {"name": "old", "shortcuts": {"infiniteHealth": chord}}),
        ("manage_newer_profile", {"action": "delete", "profileId": file("future").stem}))
    assert saved["ok"] and deleted["ok"] and not file("future").exists()
    assert {row["name"] for row in deleted["result"]["profiles"]} == {"normalized", "old"}
    current = json.loads(file("old").read_bytes())
    assert current["schemaVersion"] == 7 and current["desiredSchemaVersion"] == 16
    assert current["shortcuts"] == {"infiniteHealth": chord}
    assert "gardenQoL" not in current["desired"] and "mature_garden" not in current["desired"]

    # Current-schema validation fails closed without overwriting or quarantining.
    for label, payload in (
        ("unknown-key", {"schemaVersion": 15, "godMode": True}),
        ("vital-current-gt-max", {"schemaVersion": 15, "vitalLocks": {"health": {"current": 40, "max": 20}}}),
        ("out-of-range-damage", {"schemaVersion": 15, "damageMultiplier": 0}),
    ):
        strict_home = root / ("strict-desired-" + label)
        strict_dir = data(strict_home)
        strict_dir.mkdir(parents=True)
        strict_prefs = strict_dir / "desired-state.json"
        original_strict = (json.dumps(payload) + "\r\n").encode()
        strict_prefs.write_bytes(original_strict)
        read, set_result, reset = send(strict_home, reload, write, ("reset_desired", {}))
        assert read["ok"] and not read["result"]["invincibility"], (label, read)
        for row in (set_result, reset):
            assert not row["ok"] and row["error"]["code"] == "persistence_failed", (label, row)
            assert row["error"]["presentation"] == "hades2.error.preferenceWriteBlocked", (label, row)
        assert strict_prefs.read_bytes() == original_strict and not list(strict_dir.glob("desired-state.json.corrupt-*"))

    strict_profile = {
        "name": "strict-invalid",
        "schemaVersion": 7,
        "desiredSchemaVersion": 15,
        "updatedAt": "2026-12-13",
        "desired": {"gardenQoL": True},
        "shortcuts": {"infiniteHealth": chord},
    }
    strict_profile_path = file("strict-invalid")
    strict_profile_bytes = (json.dumps(strict_profile) + "\r\n").encode()
    strict_profile_path.write_bytes(strict_profile_bytes)
    bad_load, = send(home, ("load_profile", {"name": "strict-invalid"}))
    assert not bad_load["ok"] and bad_load["error"]["code"] == "invalid_request", bad_load
    assert bad_load["error"]["presentation"] == "hades2.error.profileCorrupt", bad_load
    assert strict_profile_path.read_bytes() == strict_profile_bytes
    assert not list(profiles.glob(strict_profile_path.name + ".corrupt-*"))


def check_historical_profiles(root, worker, manifest):
    """Load the original v3-v6 envelopes using the shipping Worker, never rewriting historical bytes."""
    fixtures = Path(__file__).with_name("fixtures") / "profiles"
    directory = root / "Library/Application Support/MacGamingTrainer/hades2"
    profiles = directory / "profiles"
    profiles.mkdir(parents=True)

    def chord(key, label, modifiers=6144):
        return {"keyCode": key, "modifiers": modifiers, "keyLabel": label}

    # Expected shortcuts are explicit: v3 integer digits, v4 chord format,
    # v5 custom modifiers, v6 layout marker and renamed world-action identity.
    cases = {
        "profile-v3-0.1": (True, 2, 3, True, {
            "invincibility": chord(18, "1"), "infiniteHealth": chord(19, "2"),
            "infiniteMana": chord(20, "3"), "instantCastCooldown": chord(21, "4"),
            "hexAlwaysReady": chord(23, "5"), "infiniteAmmo": chord(22, "6"),
            "autoMiniGames": chord(28, "8"), "moneyMultiplierEnabled": chord(25, "9"),
            "disableAll": chord(29, "0"),
        }),
        "profile-v4-desired-v3": (True, 1, 4, True, {
            "invincibility": chord(18, "1"), "disableAll": chord(29, "0"),
        }),
        "profile-v4-desired-v4": (False, 1, 5, True, {"invincibility": chord(18, "1")}),
        "profile-v5-desired-v4": (True, 1, 2, False, {
            "invincibility": chord(7, "X", 768), "disableAll": chord(38, "J"),
        }),
        "profile-v6-desired-v13": (True, 3, 2, False, {
            "_layoutVersion": 1, "applyWorldExit": chord(13, "W"),
        }),
    }
    originals = {}
    expected_names = set()
    for filename, (invincible, damage, money, money_enabled, shortcuts) in cases.items():
        original = (fixtures / (filename + ".json")).read_bytes()
        name = json.loads(original)["name"]
        expected_names.add(name)
        profile = profiles / (sha256(name.encode()).hexdigest()[:24] + ".json")
        profile.write_bytes(original)
        originals[profile] = original
        (loaded,) = worker_exchange(worker, manifest, root, [
            {"id": "load", "command": "load_profile", "params": {"name": name}},
        ])
        assert loaded["ok"] is True, (filename, loaded)
        result = loaded["result"]
        assert result["loadedProfile"] == name and result["shortcuts"] == shortcuts, (filename, result)
        expected = {"invincibility": invincible, "damageMultiplier": damage,
                    "moneyMultiplier": money, "moneyMultiplierEnabled": money_enabled}
        desired = json.loads((directory / "desired-state.json").read_bytes())
        for values in (result, desired):
            assert {key: values[key] for key in expected} == expected, (filename, values)
        assert desired["schemaVersion"] == 16
        assert desired["damageMultiplierLocked"] is (damage != 1)
        assert not {"godMode", "gardenQoL", "damageEnabled", "nextRoomReward", "nextRoomRewardToken",
                    "nextOccurrenceTarget", "nextOccurrenceToken"} & desired.keys(), (filename, desired)
        assert all(path.read_bytes() == data for path, data in originals.items()), filename

    (listed,) = worker_exchange(worker, manifest, root, [
        {"id": "list", "command": "list_profiles", "params": {}},
    ])
    assert listed["ok"] is True and {row["name"] for row in listed["result"]["profiles"]} == expected_names
    assert all(path.read_bytes() == data for path, data in originals.items())
    print("hades2_historical_profile_envelopes_ok: 5 original profiles")
