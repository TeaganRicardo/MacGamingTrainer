"""Check Hades offline profiles/preferences against the pre-migration wire and disk contract."""

import base64
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from profile_contract_helpers import ProfileArchiveComparator, profile_path, profile_request as request


# Historical input domains and defaults, independent of the current implementation.
FEATURES = {
    **dict.fromkeys(("invincibility", "infiniteMoney", "infiniteRerolls", "fullGodGauge", "infiniteHealth",
                     "infiniteAmmo", "forceEnableRerolls", "autoFishing", "freezeTightDeadline",
                     "boonRarityEnabled", "moneyMultiplierEnabled", "resourceMultiplierEnabled"), False),
    "damageMultiplier": 1, "incomingDamageMultiplier": 1, "moveSpeedMultiplier": 1, "attackSpeedMultiplier": 1,
    "dashBonus": 0, "dodgeBonus": 0, "dashIntervalMultiplier": 1, "criticalBonus": 0,
    "enemyProjectileSpeedMultiplier": 1, "enemyHealthMultiplier": 1, "attackHitboxMultiplier": 1,
    "specialHitboxMultiplier": 1, "castDurationMultiplier": 1, "moneyMultiplier": 2, "resourceMultiplier": 2,
}


def preference_records():
    current = {**FEATURES, "boonRarityTarget": "Heroic", "boonForceLegendary": True, "boonForceDuo": False,
               "fishingChance": 0, "chaosGateChance": 12.5, "gameSpeed": 1.25, "healthLock": {"current": 8, "max": 10},
               "moneyLock": None, "rerollsLock": 0, "resourceLocks": {"Gems": 4}}
    legacy = dict(invincibility=True, moneyNoDecrease=True, rerollsNoDecrease=False, fullGodGauge=False,
                  damageMultiplier=2, moveSpeedMultiplier=3, attackSpeedMultiplier=4, dashBonus=5)
    records = {
        "Current": {"schemaVersion": 10, "features": current, "shortcuts": {"_layoutVersion": 1}},
        "旧版": {"schemaVersion": 1, "features": legacy},
        "Future": {"schemaVersion": 13},
        "Invalid": {"schemaVersion": 10, "features": dict(current, gameSpeed=True)},
    }
    previous = dict(current)
    for version, omitted in [
        (9, ["attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier"]),
        (8, ["criticalBonus", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier"]),
        (7, ["dodgeBonus", "dashIntervalMultiplier"]),
        (6, ["autoFishing", "freezeTightDeadline"]),
        (5, ["moneyMultiplierEnabled", "resourceMultiplierEnabled", "moneyMultiplier", "resourceMultiplier", "resourceLocks"]),
        (4, ["fishingChance", "chaosGateChance"]),
        (3, ["boonForceLegendary", "boonForceDuo"]),
    ]:
        previous = {key: value for key, value in previous.items() if key not in omitted}
        records[str(version)] = {"schemaVersion": version, "features": previous}
    aliases = {"infiniteHealth": "fullHealth", "infiniteMoney": "moneyNoDecrease",
               "infiniteRerolls": "rerollsNoDecrease", "forceEnableRerolls": "forceRerolls"}
    records["2"] = {"schemaVersion": 2, "features": {aliases.get(key, key): val for key, val in previous.items()}}
    return records


def check_profile_worker(native, run, records):
    directory = native / "Library/Application Support/MacGamingTrainer/hades"
    folder = directory / "profiles"
    folder.mkdir(parents=True)
    fixture = Path(__file__).with_name("fixtures") / "hades_profile_contract.json.gz"
    # Keep the v10 archive immutable. Its legacy settings always applied
    # non-neutral effects. The edit batch can return a target to neutral
    # without releasing its already enabled lock. Values added in v12 stay neutral.
    added_metrics = dict.fromkeys(("chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier"), 1)
    added = added_metrics | {"infiniteCast": False}
    metrics = added_metrics | {key: value for key, value in FEATURES.items()
                       if key.endswith(("Multiplier", "Bonus")) and key not in ("moneyMultiplier", "resourceMultiplier")}
    editing = False
    armed = set()

    def with_locks(fields):
        fields = added | fields
        enabled = {key for key, neutral in metrics.items() if fields[key] != neutral}
        if editing:
            armed.update(enabled)
            enabled = armed
        return fields | {key + "Locked": key in enabled for key in metrics}

    # The archive gave these requests shared read, write and value errors and never named the loaded profile.
    sent = []
    not_found = {"code": "profile_not_found", "presentation": "hades.error.profileNotFound"}
    damaged = {"code": "profile_read_failed", "presentation": "hades.error.profileCorrupt"}
    outcomes = {
        ("load_profile", "missing"): not_found, ("delete_profile", "missing"): not_found,
        ("manage_newer_profile", "delete"): not_found, ("load_profile", "Invalid"): damaged,
        ("save_profile", "invalid"): {"code": "invalid_value", "presentation": "hades.error.profileShortcutsInvalid"},
    }

    def reply_v12(row):
        item = next(item for item in sent if item["id"] == row["id"])
        command, params = item["command"], item["params"]
        if not row["ok"]:
            row["error"] = outcomes.get((command, params.get("name", params.get("action"))), row["error"])
        elif command == "load_profile":
            row["result"]["loadedProfile"] = params["name"]
        for key in ("result", "state"):
            state = row.get(key, {})
            if "features" in state:
                state["features"] = with_locks(state["features"])
            for profile in state.get("profiles", []):
                if profile.get("newerSchemaVersion") == "11":
                    profile["newerSchemaVersion"] = "13"
            if "profileBytes" in state:
                raw = base64.b64decode(state["profileBytes"])
                state["profileBytes"] = base64.b64encode(raw.replace(b'"schemaVersion": 11,', b'"schemaVersion": 13,')).decode()
        return row

    def documents_v12(documents):
        for path, document in documents.items():
            if document.get("schemaVersion") == 11:
                document["schemaVersion"] = 13
            elif document.get("schemaVersion") == 10 and (
                    path == "preferences.json" or document.get("name") in ("Opaque", "预设", "Edited")):
                document["schemaVersion"] = 12
                fields = added | document["features"]
                document["features"] = fields | {key + "Locked": fields[key] != neutral for key, neutral in metrics.items()}
        return documents

    comparator = ProfileArchiveComparator(
        fixture, directory, run,
        saved_name=lambda item, reply: item["params"]["name"].strip(),
        transform_reply=reply_v12, transform_documents=documents_v12,
    )

    def compare(*batch):
        sent[:] = batch
        return comparator.compare(*batch)

    def profile(name):
        return profile_path(folder, name)

    chord = {"keyCode": 1, "modifiers": 256, "keyLabel": "S"}
    legacy = {"moneyNoDecrease": chord, "fullHealth": chord, "infiniteHealth": dict(chord, keyCode=2)}
    future = dict(records["Future"], opaque={"name": "nested", "n": 2**69})
    rows = {**records, "旧版": dict(records["旧版"], shortcuts=legacy), "Future": future}
    rows["Wide"] = dict(future, schemaVersion=2**64 + 1)
    rows["Huge"] = dict(future, schemaVersion=10**32 - 1)
    rows["Opaque"] = dict(records["Current"], shortcuts={"_layoutVersion": 42, "unknown": {"n": 2**69}})
    rows["Locked"] = dict(records["Current"], features=dict(records["Current"]["features"], moneyLock=0))
    for name, fields in rows.items():
        document = {"gameID": "hades", "name": name, "updatedAt": "2026-12-12", **fields}
        profile(name).write_text(json.dumps(document))

    replay = request("load_profile", "旧版")
    future_id = profile("Future").stem
    manage = "manage_newer_profile"
    replies = compare(
        request("status"), request("save_profile", "default"),
        replay, request("save_profile", "  预设  ", shortcuts={"_layoutVersion": 2, "infiniteMoney": chord}),
        *(request("load_profile", name) for name in ("2", "3", "4", "5", "6", "7", "8", "9", "Current")),
        replay, request("reload_preferences"), request("list_profiles"),
        request("save_profile", "Opaque", shortcuts={"_layoutVersion": 1}), request("load_profile", "Opaque"),
        request("load_profile", "Invalid"), request("load_profile", "missing"),
        request("save_profile", "../bad"), request("save_profile", "invalid", shortcuts=[]),
        request("delete_profile", "missing"), request("delete_profile", "default"),
        *(request(action, "Future") for action in ("save_profile", "load_profile", "delete_profile")),
        request(manage, profileId=future_id, action="export"),
        request(manage, "Copy", profileId=future_id, action="copy"),
        request(manage, "Copy", profileId=future_id, action="copy"),
        request(manage, profileId=profile("Copy").stem, action="export"),
        request(manage, profileId=future_id, action="delete"),
        request(manage, profileId=future_id, action="delete"), request(manage, profileId="../other", action="copy"),
    )
    compare(
        *(request(manage, action="export", profileId=profile(name).stem) for name in ("Wide", "Huge")),
        *(request(action, "Wide") for action in ("load_profile", "save_profile", "delete_profile")),
        request(manage, "Wide Copy", action="copy", profileId=profile("Wide").stem),
        request(manage, action="export", profileId=profile("Wide Copy").stem),
        request(manage, action="delete", profileId=profile("Wide Copy").stem),
    )
    assert replies[2]["result"]["shortcuts"] == {"infiniteMoney": chord, "infiniteHealth": dict(chord, keyCode=2)}
    compare(request("status"), request("load_profile", "预设"), request("status"))
    compare(request("status"), request("load_profile", "Current"), request("status"))

    def set_feature(key, value):
        return request("set_feature", feature=key, value=value)

    edits = [request("load_profile", "Locked")]
    for key, initial in FEATURES.items():
        boolean = type(initial) is bool
        edits.extend([set_feature(key, True if boolean else 3), set_feature(key, 1 if boolean else True)])
    for key, values in {
        "gameSpeed": [0, 1.125, 10, 10.01, True], "dashBonus": [0, 20, 1.1, 21],
        "moneyMultiplier": [0.99, 1, 100, 101], "damageMultiplier": [0.099, 0.1, 100, 101],
        "dodgeBonus": [-0.01, 0, 12.5, 100, 100.01, True],
        "dashIntervalMultiplier": [0.099, 0.1, 1, 1.25, 100, 101, True],
        "criticalBonus": [-0.01, 0, 5.5, 100, 100.01, True],
        "enemyHealthMultiplier": [0.099, 0.1, 1, 2, 100, 101, True],
        "enemyProjectileSpeedMultiplier": [0.099, 0.1, 1, 2, 100, 101, True],
        "attackHitboxMultiplier": [0.099, 0.1, 1, 2, 100, 101, True],
        "specialHitboxMultiplier": [0.099, 0.1, 1, 2, 100, 101, True],
        "castDurationMultiplier": [0.099, 0.1, 1, 2, 100, 101, True],
        "healthLock": [None], "forceRerolls": [True], "boonForceDuo": [True], "nonexistent": [True],
    }.items():
        edits.extend(set_feature(key, value) for value in values)
    for chance in ("set_fishing_chance", "set_chaos_gate_chance"):
        edits.extend(request(chance, chance=n) for n in (0, 100, None, -1, 100.1, True, 24.5))
        edits.append(request(chance))
    boon = "set_boon_rarity"
    edits.extend([request(boon, target="Epic", forceLegendary=True, forceDuo=True),
                  request(boon, target="Rare", forceLegendary=False),
                  request(boon, target="Rare", forceLegendary=False, forceDuo=0),
                  request(boon, target="unknown", forceLegendary=False, forceDuo=False)])
    editing = True
    compare(*edits, request("save_profile", "Edited"), request("status"))
    editing = False
    compare(request("status"), request("disable_all"), request("status"))
    compare(request("status"), request("load_profile", "Edited"), request("reload_preferences"))
    for name in ("Invalid", "Future"):
        (directory / "preferences.json").write_text(json.dumps(records[name]))
        compare(set_feature("dashBonus", 2), request("save_profile", "Current"),
                request("load_profile", "Current"), request("status"), request("disable_all"), request("status"))
    # Offline edits keep an unresolved live request intact, including after restart.
    (directory / "preferences.json").write_text(json.dumps(records["旧版"]))
    (directory / "runtime-request.json").write_text(json.dumps({"pid": 77, "identity": "fixture", "method": "set_feature"}))
    edit = set_feature("gameSpeed", 1.25)
    compare(edit, set_feature("gameSpeed", 2), edit, request("status"))
    restarted = compare(request("status"), request("reload_preferences"))
    assert restarted[0]["result"]["status"] == "restart_required"
    assert restarted[0]["result"]["features"]["gameSpeed"]["desired"] == 2

    # §10.1: unlike the legacy writer, never clobber unreadable version metadata.
    comparator.assert_exhausted()
    preferences = directory / "preferences.json"
    bad = [b"{}", b'{"schemaVersion":0}', b'{"schemaVersion":true}', b'{"schemaVersion":-1}', b'{"schemaVer']
    attempts = []
    for i, raw in enumerate(bad):
        preferences.write_bytes(raw)
        writes = [dict(request("load_profile", "Current"), id="load"),
                  dict(set_feature("dashBonus", 2), id="edit"), dict(request("disable_all"), id="reset")]
        assert all(not r["ok"] for r in run(*writes))
        assert preferences.read_bytes() == raw, raw
        name = f"Invalid-{i}"
        profile(name).write_bytes(raw)
        for command in ("load_profile", "save_profile", "delete_profile"):
            attempts.append(dict(request(command, name), id=str(len(attempts))))
    preferences.write_text(json.dumps(records["旧版"]))
    for reply in run(*attempts):
        assert {key: reply["error"][key] for key in damaged} == damaged, reply
    for i, raw in enumerate(bad):
        assert profile(f"Invalid-{i}").read_bytes() == raw
    # A path that cannot be read is neither missing nor damaged.
    profile("Unreadable").mkdir()
    unread, = run(dict(request("load_profile", "Unreadable"), id="unreadable"))
    assert (unread["error"]["code"], unread["error"]["presentation"]) == (
        "profile_read_failed", "hades.error.profileReadFailed"), unread
    print(f"Hades Swift profiles and preferences: {comparator.total} worker replies and persisted documents matched the independent contract; "
          f"{len(attempts) + len(bad) * len(writes)} unreadable-version requests refused with bytes intact")


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().with_name("fixtures")))
    from hades_storage_contract import exchange

    host, worker, manifest = map(Path, sys.argv[1:4])
    with TemporaryDirectory(prefix="hades-profiles-") as temporary:
        home = Path(temporary).resolve()

        def run(*batch):
            return exchange(home, host, worker, manifest, *batch)

        check_profile_worker(home, run, preference_records())
    assert not {"core", "games", "debugger"}.intersection(sys.modules)
