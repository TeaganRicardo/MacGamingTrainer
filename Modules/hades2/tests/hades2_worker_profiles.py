"""Compare offline Hades II profile replies and persisted documents against the Python worker."""

from concurrent.futures import ThreadPoolExecutor, wait
from datetime import datetime
import errno
import fcntl
from hashlib import sha256
import json
import os
from threading import Event
from time import monotonic, sleep
from unittest.mock import patch

from core.protocol import JsonlRequestRouter
from games.hades2.adapter import Hades2Adapter
from games.hades2.persistence import UnsupportedSchemaVersionError, migrate_legacy_root_data_dir
from games.hades2.preferences import DESIRED_STATE_SCHEMA_VERSION, Hades2PreferenceStore
from games.hades2.profile_service import Hades2ProfileService
from games.hades2.schema import STAT_RULES, TOGGLES
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context
from hades2_resident_session_fakes import FakeResidentSession


def check_profiles(root, run):
    native = hades2_adapter_context(root)
    oracle = hades2_adapter_context(root / "oracle")
    service = Hades2ProfileService(oracle.data_dir / "profiles")
    total = 0

    def seed(name, **fields):
        document = dict(fields, name=name, updatedAt="2026-12-13")
        for context in (native, oracle):
            target = Hades2ProfileService(context.data_dir / "profiles").path(name)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(json.dumps(document))

    def documents(context):
        folder = context.data_dir
        return {p.relative_to(folder): json.loads(p.read_text()) for p in folder.rglob("*.json")}

    def request(command, name=None, **params):
        if name is not None:
            params["name"] = name
        return {"command": command, "params": params}

    def machine_reply(reply):
        if "error" not in reply:
            return reply
        error = {key: value for key, value in reply["error"].items() if key != "diagnostic"}
        return {**reply, "error": error}

    def compare(*batch):
        nonlocal total
        total += len(batch)
        for index, item in enumerate(batch):
            item.setdefault("id", str(index))
        (root / "requests.json").write_text(json.dumps(batch))
        actual = run(root, "swift", journey="hades2.worker.profiles")
        session = FakeResidentSession()
        session.detach()
        with (patch("logging.exception"), patch("logging.error"), patch("logging.warning"),
              patch("games.hades2.adapter.locate_target", return_value=None)):
            adapter = Hades2Adapter(context=oracle, resident_session=session, time_warp_controller=FakeTimeWarpController())
            router = JsonlRequestRouter(adapter, save_data_root=root / "save", target_running_probe=lambda: False)
            for item, result in zip(batch, actual, strict=True):
                if item["command"] == "save_profile" and result["ok"]:
                    name = result["result"]["name"]
                    stamp = next(row["updatedAt"] for row in result["result"]["profiles"] if row["name"] == name)
                    assert datetime.fromisoformat(stamp).tzinfo
                    adapter.profile_service._store._timestamp = lambda stamp=stamp: stamp
                expected = router.handle(item)
                result, expected = machine_reply(result), machine_reply(expected)
                assert result == expected, (item, {k: (result.get(k), expected.get(k)) for k in result.keys() | expected.keys()
                                                   if result.get(k) != expected.get(k)})
        assert not session.calls and not adapter.time_warp.calls
        assert documents(native) == documents(oracle)
        return actual

    desired = dict.fromkeys(TOGGLES, True)
    desired.update(
        godMode=False, gardenQoL=True, damageEnabled=False, damageMultiplier=3.25, gameSpeed=1.125,
        boonRarity={"target": "Epic", "allowLegendary": True, "forceDuo": True, "multiplier": 45},
        statLocks={k: rule["min"] for k, rule in STAT_RULES.items()},
        vitalLocks={"health": {"current": 40, "max": 20}, "armor": {"current": 42}, "mana": {"current": 0, "max": 3}},
        elementLocks={"Water": 100.0, "Fire": True, "Unknown": 10}, rerollsLock=7, biomeTimerFrozen=True,
        resourceLocks={"Money": 7, "Ashes": 9, "": 1, "bad": 1.5}, chaosGateProbability=45.5,
        gatheringProbabilities={"flora": 20, "digging": 50.5, "unknown": 12, "fish": 200},
        nextRoomReward="never", nextOccurrenceTarget="never",
    )
    chord = {"keyCode": 1, "modifiers": 256, "keyLabel": "S"}
    shortcuts = {"godMode": chord, "applyNextRoomReward": chord, "invincibility": dict(chord, keyCode=2)}
    current = dict(schemaVersion=7, desiredSchemaVersion=14, desired=desired)
    seed("旧版", schemaVersion=3, desired=desired, shortcuts={"godMode": 1, "damageEnabled": 2, "other": True})
    seed("Legacy", schemaVersion=3, desiredSchemaVersion=False, desired=desired)
    seed("V4", schemaVersion=4, desired=dict(desired, nextRoomRewardToken=None), shortcuts=shortcuts)
    for version in (5, 6, 7):
        seed(f"V{version}", **dict(current, schemaVersion=version), shortcuts=shortcuts)
    for version in range(15):
        seed(f"Nested{version}", **dict(current, desiredSchemaVersion=version))
    seed("Old", **dict(current, schemaVersion=2))
    seed("BadOuter", **dict(current, schemaVersion=False))
    seed("BadInner", **dict(current, desiredSchemaVersion=14.0))
    seed("Opaque", **current, shortcuts={"_layoutVersion": 42, "other": {"n": 2**70}})
    seed("MalformedLayout", **current, shortcuts={"_layoutVersion": True, "invincibility": chord})
    wide = 10**32 - 1
    for name, outer, inner in (("Future", 8, 14), ("Nested", 7, 15), ("Wide", 7, wide), ("Both", wide, wide),
                               ("Outer", 8, False), ("Obsolete", 2, wide)):
        seed(name, **dict(current, schemaVersion=outer, desiredSchemaVersion=inner), opaque={"n": 2**70})

    replay = request("load_profile", "旧版")
    compare(
        request("reload_preferences"), request("load_profile", "BadOuter"), request("load_profile", "BadInner"),
        request("list_profiles"), request("save_profile", "Default"), replay,
        *(request("load_profile", name) for name in ("Legacy", "V4", "V5", "V6", "V7")),
        *(request("load_profile", f"Nested{v}") for v in range(15)),
        replay, request("reload_preferences"), request("save_profile", "  预设  ", shortcuts=shortcuts),
        request("save_profile", "Opaque", shortcuts={"_layoutVersion": 2}), request("load_profile", "Opaque"),
        request("save_profile", "MalformedLayout"), request("load_profile", "MalformedLayout"),
        request("load_profile", "Old"), request("load_profile", "Obsolete"), request("save_profile", "Old"),
        request("save_profile", "nested/name"), request("save_profile", " "), request("save_profile", 3),
        request("save_profile", "bad", shortcuts=[]), request("load_profile", "missing"),
        request("delete_profile", "missing"), request("delete_profile", "Default"),
    )
    manage = "manage_newer_profile"
    operations = []
    for name in ("Future", "Nested", "Wide", "Both", "Outer"):
        source, copy = service.path(name).stem, service.path("Copy").stem
        operations.extend([
            *(request(action, name) for action in ("load_profile", "save_profile", "delete_profile")),
            request(manage, action="export", profileId=source),
            request(manage, "Copy", action="copy", profileId=source),
            request(manage, "Copy", action="copy", profileId=source),
            request(manage, action="export", profileId=copy), request(manage, action="delete", profileId=copy),
            request(manage, action="delete", profileId=copy),
        ])
    compare(*operations, request(manage, action="copy", profileId="../bad"), request("load_profile", "预设"))
    check_desired((native, oracle), request, compare, desired, wide)
    print(f"Hades II offline profiles and desired settings: {total} Host replies and persisted documents match Python")


def check_desired(contexts, request, compare, desired, wide):
    def setting(feature, value):
        return request("set_desired", feature=feature, value=value)

    def gathering(family, probability):
        return request("set_gathering_desired", family=family, probability=probability)

    def chaos(probability):
        return request("set_chaos_gate_desired", probability=probability)

    def rarity(**fields):
        params = {"target": "Epic", "forceDuo": False, "forceLegendary": True}
        return request("set_boon_rarity_desired", **{**params, **fields})

    # A visible lock is not the same as an enabled feature. Enabling one unlimited
    # counter removes only its own desired lock; detached active values stay false.
    initial = dict(desired, schemaVersion=14, infiniteMoney=False, infiniteRerolls=False)
    for context in contexts:
        (context.data_dir / "desired-state.json").write_text(json.dumps(initial))
    first = dict(setting("infiniteMoney", True), id="first")
    replies = compare(
        first, setting("infiniteMoney", True), setting("infiniteRerolls", True),
        setting("infiniteMoney", False), first, setting("infiniteMoney", False),
        dict(first, params={"feature": "infiniteMoney", "value": False}), setting("infiniteMoney", False),
        request("save_profile", "Locks"), setting("gameSpeed", 0), request("load_profile", "Locks"),
        setting("gameSpeed", 10), request("reset_desired"), setting("gameSpeed", 1),
        request("observe_status"), setting("gameSpeed", 1),
    )
    assert replies[-2]["result"]["status"] == "not_running"
    assert replies[-1]["result"] == replies[12]["result"]
    assert replies[0]["result"]["desiredLocks"]["resources"] == {"Ashes": 9}
    assert replies[0]["result"]["desiredLocks"]["rerolls"] == 7
    assert replies[2]["result"]["desiredLocks"]["rerolls"] is None
    assert replies[0] == replies[4] and replies[5]["result"]["infiniteMoney"] is False
    assert replies[6]["error"]["code"] == "duplicate_conflict"
    assert all(replies[i]["result"] == {} for i in (1, 7, 13))
    assert all(replies[i]["result"]["activeFeatures"]["gameSpeed"] is False for i in (9, 11))
    compare(
        request("reload_preferences"), *(setting(key, True) for key in TOGGLES),
        *(setting(key, value) for key in ("moneyMultiplier", "resourceMultiplier", "damageMultiplier")
          for value in (1, 3.75, 100)), setting("gameSpeed", 0.25),
        *(rarity(target=target) for target in ("Common", "Rare", "Epic", "Heroic")),
        *(gathering(family, 55.5) for family in ("flora", "mining", "digging", "shades", "fishing")),
        gathering("flora", 0), gathering("mining", 100), gathering("digging", None),
        chaos(0), chaos(100), chaos(None), chaos(27.5), request("reload_preferences"),
    )
    # Reopen the same durable document. A failed edit preserves it and forces
    # the next successful edit to publish a full state instead of a patch.
    retry = setting("gameSpeed", True)
    replies = compare(
        request("reload_preferences"), setting("gameSpeed", 0.25), retry, setting("gameSpeed", 0.25), retry,
        setting("invincibility", 1), setting([], True), setting("godMode", True), setting("gameSpeed", 10.1),
        setting("damageMultiplier", 0), setting("moneyMultiplier", None), setting("resourceMultiplier", "2"),
        rarity(multiplier=None), rarity(forceDuo=0), rarity(target="bad"), request("set_boon_rarity_desired", target="Epic"),
        request("set_gathering_desired"), request("set_gathering_desired", family="flora"),
        gathering("bad", False), gathering("flora", -1), gathering("flora", True),
        request("set_chaos_gate_desired"), chaos(False), chaos(100.1), request("reload_preferences"),
    )
    assert replies[1]["result"] == {} and replies[2] == replies[4]
    assert replies[0]["result"] == replies[3]["result"] == replies[-1]["result"]
    assert all(not row["ok"] for row in replies[4:-1])

    # Simulate a failed durable write for both stores; no in-memory edit should leak.
    for context in contexts:
        lock = context.data_dir / "desired-state.json.lock"
        lock.unlink()
        lock.mkdir()
    failures = compare(request("reload_preferences"), setting("gameSpeed", 4), request("reset_desired"))
    assert all(
        row["error"]["code"] == "persistence_failed"
        and row["error"]["presentation"] == "hades2.error.localWriteFailed"
        and row["error"].get("diagnostic") == f"NSPOSIXErrorDomain (code {errno.EISDIR})"
        and row["state"] == failures[0]["result"]
        for row in failures[1:]
    )
    for context in contexts:
        (context.data_dir / "desired-state.json.lock").rmdir()

    pending = {"schemaVersion": 1, "pid": 123, "identity": "fixture",
               "requests": [{"id": "a", "method": "set_feature", "requestId": "pending",
                             "outcome": "unknown", "receipt": None}]}
    for context in contexts:
        (context.data_dir / "runtime-recovery.json").write_text(json.dumps(pending))
    for version in (2, 14, 15, wide, True):
        for context in contexts:
            (context.data_dir / "desired-state.json").write_text(json.dumps(dict(desired, schemaVersion=version)))
        rows = compare(request("reload_preferences"), request("load_profile", "V4"), setting("gameSpeed", 3),
                       gathering("flora", None), chaos(None), rarity(), request("reset_desired"), request("reload_preferences"))
        assert rows[-1]["result"]["status"] == "restart_required"
        assert all(row["ok"] == (version not in (15, wide)) for row in rows[1:-1])
    for context in contexts:
        assert json.loads((context.data_dir / "runtime-recovery.json").read_text()) == pending


def check_legacy(root, run):
    """Exercise both workers at the durable boundaries of the flat Hades II handover."""

    def home(name):
        folder = root / name
        folder.mkdir()
        for file in ("host", "worker", "module.json"):
            (folder / file).symlink_to(root / file)
        target = hades2_adapter_context(folder).data_dir
        target.parent.mkdir(parents=True)
        return folder, target, target.parent / "desired-state.json", target / "desired-state.json"

    def start(folder, *, warning=False, load=False):
        batch = [{"id": "1", "command": "reload_preferences", "params": {}}]
        if load:
            batch.append({"id": "2", "command": "load_profile", "params": {"name": "Old"}})
        (folder / "requests.json").write_text(json.dumps(batch))
        first, *rest = run(folder, "swift", journey="hades2.worker.profiles")
        assert first["ok"], first
        state = first["result"]
        assert state.get("warnings", []) == (["hades2.warning.dataMigrationFailed"] if warning else []), folder
        return state["invincibility"], rest

    data = b'{"schemaVersion": 14, "invincibility": true}\r\n'
    marker = dict(schemaVersion=DESIRED_STATE_SCHEMA_VERSION + 1, relocatedTo="hades2/desired-state.json")
    folder, target, old, new = home("fresh")
    assert start(folder) == (False, []) and not new.exists()
    assert json.loads(old.read_bytes()) == dict(marker, sourceWasPresent=False)
    assert migrate_legacy_root_data_dir(target) == [] and start(folder) == (False, [])
    store = Hades2PreferenceStore(old)
    assert not store.load()[1] and store.write_blocked_error is not None

    folder, target, old, new = home("legacy")
    old.write_bytes(data)
    root_dir = old.parent
    Hades2ProfileService(root_dir / "profiles").save("Old", {"invincibility": True})
    for path in ("backups/sig/manifest.json", "diagnostics/item", "diagnostics/block", "desired-state.json.corrupt-7"):
        (root_dir / path).parent.mkdir(exist_ok=True, parents=True)
        (root_dir / path).write_bytes(b"original")
    (target / "diagnostics").mkdir(parents=True)
    (target / "diagnostics/block").write_bytes(b"retained")
    assert start(folder) == (True, []) and new.read_bytes() == data
    assert old.read_bytes() == (json.dumps(dict(marker, sourceWasPresent=True), sort_keys=True) + "\n").encode()
    assert (target / "diagnostics/block").read_bytes() == b"retained"
    assert (root_dir / "diagnostics/block").read_bytes() == b"original"
    for path in ("backups/sig/manifest.json", "diagnostics/item", "desired-state.json.corrupt-7"):
        assert (target / path).read_bytes() == b"original" and not (root_dir / path).exists()
    assert not (root_dir / "profiles").exists()
    assert Hades2ProfileService(target / "profiles").load("Old")["desired"]["invincibility"]
    assert migrate_legacy_root_data_dir(target) == [] and Hades2PreferenceStore(new).load()[1]

    # Both histories exist. A retry after archiving must not replace the new file.
    for payload in (b"broken\r\n", data.replace(b"true", b"false")):
        old.write_bytes(payload)
        assert start(folder) == (True, []) and new.read_bytes() == data
        archive = target / "legacy-desired-state" / (sha256(payload).hexdigest() + ".json")
        assert archive.read_bytes() == payload
        old.write_bytes(payload)
        assert migrate_legacy_root_data_dir(target) == [] and archive.read_bytes() == payload

    # A crash can leave the source + staged copy, the marker + staged copy,
    # or the marker + committed destination. Both runtimes can finish the handover.
    for phase in ("staged", "marked", "installed"):
        folder, target, old, new = home(phase)
        target.mkdir()
        pending = target / ".legacy-desired-state.json"
        old.write_bytes(data if phase == "staged" else json.dumps(marker).encode())
        # A pre-namespace writer may change the source between staging and marker publication.
        (new if phase == "installed" else pending).write_bytes(b"stale" if phase == "staged" else data)
        assert start(folder) == (True, []) and new.read_bytes() == data and not pending.exists()
        assert migrate_legacy_root_data_dir(target) == [] and new.read_bytes() == data
        assert start(folder) == (True, [])

    folder, target, old, new = home("missing")
    old.write_text(json.dumps(marker))
    Hades2ProfileService(target / "profiles").save("Old", {"invincibility": False})
    _, (failure,) = start(folder, warning=True, load=True)
    assert failure["error"]["code"] == "persistence_failed" and not new.exists()
    assert json.loads(old.read_text()) == marker
    (target / ".legacy-desired-state.json").write_bytes(data)
    assert migrate_legacy_root_data_dir(target) == [] and start(folder) == (True, [])

    folder, target, old, new = home("not-a-marker")
    old.write_text(json.dumps(dict(marker, sourceWasPresent=1)))
    original = old.read_bytes()
    assert start(folder) == (False, []) and new.read_bytes() == original

    folder, target, old, new = home("malformed")
    old.write_bytes(b"\xff")
    assert start(folder, warning=True) == (False, []) and old.read_bytes() == b"\xff" and not new.exists()
    old.write_bytes(b"broken")
    assert start(folder) == (False, []) and not new.exists()
    quarantined, = target.glob("desired-state.json.corrupt-*")
    assert quarantined.read_bytes() == b"broken"

    folder, target, old, new = home("locked-out")
    old.write_bytes(data)
    lock = old.parent / "desired-state.json.lock"
    lock.mkdir()
    assert start(folder, warning=True) == (False, [])
    assert old.read_bytes() == data and not new.exists() and not (target / ".legacy-desired-state.json").exists()
    lock.rmdir()
    assert start(folder) == (True, []) and new.read_bytes() == data

    folder, target, old, new = home("completed")
    old.write_text(json.dumps(marker))
    target.mkdir()
    new.write_bytes(data)
    old.parent.chmod(0o555)
    try:
        assert start(folder) == (True, [])
        assert not (old.parent / "desired-state.json.lock").exists()
    finally:
        old.parent.chmod(0o755)

    # Make the pending copy durable but refuse publishing the old-reader
    # marker. Either implementation must be able to resume from those files.
    if os.geteuid() != 0:
        folder, target, old, new = home("readonly-root")
        target.mkdir()
        old.write_bytes(data)
        (old.parent / "desired-state.json.lock").touch()
        old.parent.chmod(0o555)
        try:
            assert start(folder, warning=True) == (False, [])
        finally:
            old.parent.chmod(0o755)
        assert old.read_bytes() == data and not new.exists()
        assert (target / ".legacy-desired-state.json").read_bytes() == data
        assert migrate_legacy_root_data_dir(target) == [] and new.read_bytes() == data

        # The reverse direction: interrupt Python's final rename, then let
        # Swift complete the publication. An unrelated item move failure
        # warns without preventing edits to the migrated preferences.
        folder, target, old, new = home("readonly-item")
        old.write_bytes(data)
        pending = target / ".legacy-desired-state.json"
        replace = os.replace

        def interrupt(source, destination):
            if source == pending:
                raise OSError("interrupted before final rename")
            return replace(source, destination)

        with patch("games.hades2.persistence.os.replace", side_effect=interrupt), patch("logging.warning"):
            assert migrate_legacy_root_data_dir(target)
        assert pending.read_bytes() == data and not new.exists()
        Hades2ProfileService(target / "profiles").save("Old", {"invincibility": False})
        source = old.parent / "diagnostics"
        source.mkdir()
        (source / "report").write_bytes(data)
        (target / "diagnostics").mkdir()
        source.chmod(0o555)
        try:
            enabled, (loaded,) = start(folder, warning=True, load=True)
        finally:
            source.chmod(0o755)
        assert enabled and loaded["ok"] and not pending.exists()
        assert Hades2PreferenceStore(new).load()[0]["invincibility"] is False
        assert (source / "report").read_bytes() == data and start(folder) == (False, [])
        assert (target / "diagnostics/report").read_bytes() == data and not source.exists()

    check_handover_writers(home, start, data)
    print("Hades II legacy startup: Python/Swift restart, collision and migration checks passed")


def check_handover_writers(home, start, data):
    replace = os.replace
    folder, target, old, new = home("python-first")
    old.write_bytes(data.replace(b"true", b"false"))
    native = None

    def publish(source, destination):
        nonlocal native
        # The old Python writer holds desired-state.json.lock and has already
        # rechecked the schema. The Swift worker must wait for its final rename.
        if destination == old:
            native = pool.submit(start, folder)
            wait([native], timeout=1)
            assert not new.exists() and not native.done()
        return replace(source, destination)

    with ThreadPoolExecutor() as pool:
        with patch("core.persistence.os.replace", side_effect=publish):
            Hades2PreferenceStore(old).save({"invincibility": True})
        assert native.result() == (True, [])
    assert start(folder) == (True, []) and Hades2PreferenceStore(new).load()[0]["invincibility"]
    assert not (target / "legacy-desired-state").exists()

    # Reverse the order. Stall migration on the destination lock, observe its
    # old-path lock, then let an older writer pass its pre-lock schema check.
    folder, target, old, new = home("native-first")
    old.write_bytes(data)
    target.mkdir()
    flock = fcntl.flock
    entering = Event()

    def lock(fd, operation):
        entering.set()
        return flock(fd, operation)

    with ThreadPoolExecutor() as pool, patch("logging.exception"):
        with (target / "desired-state.json.lock").open("a") as gate, (old.parent / "desired-state.json.lock").open("a") as probe:
            flock(gate, fcntl.LOCK_EX)
            native = pool.submit(start, folder)
            deadline = monotonic() + 10
            while not native.done() and monotonic() < deadline:
                try:
                    flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    break
                flock(probe, fcntl.LOCK_UN)
                sleep(0.01)
            else:
                raise AssertionError("Swift did not lock the old file before the new one")
            with patch("core.persistence.fcntl.flock", side_effect=lock):
                writer = pool.submit(Hades2PreferenceStore(old).save, {"invincibility": False})
                assert entering.wait(5)
        assert native.result() == (True, [])
        assert isinstance(writer.exception(), UnsupportedSchemaVersionError)
    assert start(folder) == (True, []) and new.read_bytes() == data
    assert json.loads(old.read_bytes())["relocatedTo"] == "hades2/desired-state.json"
