"""Compare Hades preset mutations through BackendProcess against isolated Python state."""

from datetime import datetime
import json
from unittest.mock import patch

from core.adapter import GameAdapterContext
from core.protocol import JsonlRequestRouter
from games.hades import config
from games.hades.adapter import HadesAdapter
from games.hades.profiles import HadesProfileStore
from games.hades.recovery import HadesRecoveryJournal
from games.hades.schema import DEFAULT_FEATURES


def check_profile_worker(root, manifest, host, invoke, records):
    native, oracle = root / "swift-profiles", root / "python-profiles"
    chord = {"keyCode": 1, "modifiers": 256, "keyLabel": "S"}
    legacy = {"moneyNoDecrease": chord, "fullHealth": chord, "infiniteHealth": dict(chord, keyCode=2)}
    future = dict(records["Future"], opaque={"name": "nested", "n": 2**69})
    rows = {**records, "旧版": dict(records["旧版"], shortcuts=legacy), "Future": future}
    rows["Wide"] = dict(future, schemaVersion=2**64 + 1)
    rows["Huge"] = dict(future, schemaVersion=10**32 - 1)
    rows["Opaque"] = dict(records["Current"], shortcuts={"_layoutVersion": 42, "unknown": {"n": 2**69}})
    context = GameAdapterContext.from_manifest(manifest, home=oracle)
    store = HadesProfileStore(context.data_dir / "profiles")
    total = 0
    rows["Locked"] = dict(records["Current"], features=dict(records["Current"]["features"], moneyLock=0))
    for home in (native, oracle):
        profiles = HadesProfileStore(GameAdapterContext.from_manifest(manifest, home=home).data_dir / "profiles")
        profiles.root.mkdir(parents=True)
        for name, fields in rows.items():
            document = {"gameID": "hades", "name": name, "updatedAt": "2026-12-12", **fields}
            profiles.path(name).write_text(json.dumps(document))

    def documents(home):
        directory = GameAdapterContext.from_manifest(manifest, home=home).data_dir
        return {p.relative_to(directory): json.loads(p.read_text()) for p in directory.rglob("*.json")}

    def request(command, name=None, **params):
        if name is not None:
            params["name"] = name
        return {"command": command, "params": params}

    def compare(*batch):
        nonlocal total
        total += len(batch)
        for n, item in enumerate(batch):
            item.setdefault("id", str(n))
        actual = invoke(native, host, batch)["replies"]
        with patch.object(config, "HOME", oracle), patch("logging.exception"):
            adapter = HadesAdapter(context, runtime=object(), locate_process=lambda: None,
                                   recovery=HadesRecoveryJournal(context.data_dir / "runtime-request.json"))
            router = JsonlRequestRouter(adapter, save_data_root=oracle / "save", target_running_probe=lambda: False)
            for item, result in zip(batch, actual, strict=True):
                # Preserve the worker's clock for Python's independent write.
                if item["command"] == "save_profile" and result["ok"]:
                    name = item["params"]["name"].strip()
                    stamp = next(row["updatedAt"] for row in result["result"]["profiles"] if row["name"] == name)
                    assert datetime.fromisoformat(stamp).tzinfo
                    adapter.profiles._store._timestamp = lambda stamp=stamp: stamp
                expected = router.handle(item)
                for receipt in (result, expected):
                    if "error" in receipt:
                        receipt["error"].pop("diagnostic", None)  # OS and codec messages differ.
                assert result == expected, (item, result, expected)
        assert documents(native) == documents(oracle)
        return actual

    replay = request("load_profile", "旧版")
    future_id = store.path("Future").stem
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
        request(manage, profileId=store.path("Copy").stem, action="export"),
        request(manage, profileId=future_id, action="delete"),
        request(manage, profileId=future_id, action="delete"), request(manage, profileId="../other", action="copy"),
    )
    compare(
        *(request(manage, action="export", profileId=store.path(name).stem) for name in ("Wide", "Huge")),
        *(request(action, "Wide") for action in ("load_profile", "save_profile", "delete_profile")),
        request(manage, "Wide Copy", action="copy", profileId=store.path("Wide").stem),
        request(manage, action="export", profileId=store.path("Wide Copy").stem),
        request(manage, action="delete", profileId=store.path("Wide Copy").stem),
    )
    assert replies[2]["result"]["shortcuts"] == {"infiniteMoney": chord, "infiniteHealth": dict(chord, keyCode=2)}
    compare(request("status"), request("load_profile", "预设"), request("status"))
    compare(request("status"), request("load_profile", "Current"), request("status"))

    def set_feature(key, value):
        return request("set_feature", feature=key, value=value)

    edits = [request("load_profile", "Locked")]
    for key, initial in DEFAULT_FEATURES.items():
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
    compare(*edits, request("save_profile", "Edited"), request("status"))
    compare(request("status"), request("disable_all"), request("status"))
    compare(request("status"), request("load_profile", "Edited"), request("reload_preferences"))
    for name in ("Invalid", "Future"):
        for home in (native, oracle):
            folder = GameAdapterContext.from_manifest(manifest, home=home).data_dir
            (folder / "preferences.json").write_text(json.dumps(records[name]))
        compare(set_feature("dashBonus", 2), request("save_profile", "Current"),
                request("load_profile", "Current"), request("status"), request("disable_all"), request("status"))
    # Offline edits keep an unresolved live request intact, including after restart.
    for home in (native, oracle):
        folder = GameAdapterContext.from_manifest(manifest, home=home).data_dir
        (folder / "preferences.json").write_text(json.dumps(records["旧版"]))
        (folder / "runtime-request.json").write_text(json.dumps({"pid": 77, "identity": "fixture", "method": "set_feature"}))
    edit = set_feature("gameSpeed", 1.25)
    compare(edit, set_feature("gameSpeed", 2), edit, request("status"))
    restarted = compare(request("status"), request("reload_preferences"))
    assert restarted[0]["result"]["status"] == "restart_required"
    assert restarted[0]["result"]["features"]["gameSpeed"]["desired"] == 2

    # §10.1: unlike the legacy writer, never clobber unreadable version metadata.
    directory = GameAdapterContext.from_manifest(manifest, home=native).data_dir
    preferences = directory / "preferences.json"
    profiles = HadesProfileStore(directory / "profiles")
    bad = [b"{}", b'{"schemaVersion":0}', b'{"schemaVersion":true}', b'{"schemaVersion":-1}', b'{"schemaVer']
    attempts = []
    for i, raw in enumerate(bad):
        preferences.write_bytes(raw)
        writes = [dict(request("load_profile", "Current"), id="load"),
                  dict(set_feature("dashBonus", 2), id="edit"), dict(request("disable_all"), id="reset")]
        assert all(not r["ok"] for r in invoke(native, host, writes)["replies"])
        assert preferences.read_bytes() == raw, raw
        name = f"Invalid-{i}"
        profiles.path(name).write_bytes(raw)
        for command in ("load_profile", "save_profile", "delete_profile"):
            attempts.append(dict(request(command, name), id=str(len(attempts))))
    preferences.write_text(json.dumps(records["旧版"]))
    assert all(not r["ok"] for r in invoke(native, host, attempts)["replies"])
    for i, raw in enumerate(bad):
        assert profiles.path(f"Invalid-{i}").read_bytes() == raw
    print(f"Hades Swift profiles and preferences: {total} Host receipts and persisted documents matched Python; "
          f"{len(attempts) + len(bad) * len(writes)} unreadable-version requests refused with bytes intact")
