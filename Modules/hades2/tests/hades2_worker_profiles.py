"""Check offline profiles and durable settings against frozen pre-migration replies and documents.

The gzip file holds plain JSON captured from Python at f5a07cd9, not output regenerated
by this test. Only manifest build, validated save timestamps and the explicit v25→v26
diagnostics-envelope protocol migration vary. The byte-preserving exports, error fields,
sparse replies and committed documents remain independently comparable.
"""

from datetime import datetime
import errno
import gzip
from hashlib import sha256
import json
from pathlib import Path

TOGGLES = ("invincibility", "infiniteHealth", "infiniteMana", "infiniteMoney", "infiniteRerolls",
           "instantCastCooldown", "hexAlwaysReady", "infiniteAmmo", "autoMiniGames", "boonRarityEnabled",
           "forceEnableRerolls", "moneyMultiplierEnabled", "resourceMultiplierEnabled")
STAT_MINIMUMS = {"grasp": 0, "dodge": 0, "crit": 0, "chargeSpeed": 10, "moveSpeed": 10, "sprintSpeed": 10,
                 "dashSpeed": 10, "attackSpeed": 10, "castRadius": 10, "castDuration": 0.3, "attackRange": 10,
                 "specialRange": 10, "dashInterval": 0.05, "manaCost": 0, "enemyProjectileSpeed": 10,
                 "manaRegen": 0, "enemyDamage": 0, "enemyHealth": 10}


def check_profiles(root, run):
    directory = root / "Library/Application Support/MacGamingTrainer/hades2"
    folder = directory / "profiles"
    folder.mkdir(parents=True, exist_ok=True)
    with gzip.open(Path(__file__).with_name("fixtures") / "hades2_profile_contract.json.gz", "rt", encoding="utf-8") as f:
        expected = iter(json.load(f)["batches"])
    game_version = "1." + json.loads((root / "module.json").read_text())["supportedBuild"]["bundleVersion"]
    stamps = {}
    total = 0

    def profile(name):
        return folder / (sha256(name.encode()).hexdigest()[:24] + ".json")

    def seed(name, **fields):
        document = dict(fields, name=name, updatedAt="2026-12-13")
        profile(name).write_text(json.dumps(document))

    def request(command, name=None, **params):
        if name is not None:
            params["name"] = name
        return {"command": command, "params": params}

    def expand(value):
        if isinstance(value, list):
            return [expand(item) for item in value]
        if not isinstance(value, dict):
            return value
        fields = {key: expand(item) for key, item in value.items()}
        if fields.get("updatedAt") == "$save-time":
            fields["updatedAt"] = stamps[fields["name"]]
        if fields.get("version") == "$game-version":
            fields["version"] = game_version
        return fields

    def compare(*batch):
        nonlocal total
        total += len(batch)
        for index, item in enumerate(batch):
            item.setdefault("id", str(index))
        (root / "requests.json").write_text(json.dumps(batch))
        actual = run(root, "swift", journey="hades2.worker.profiles")
        contract = next(expected)
        for item, row, vector in zip(batch, actual, contract["replies"], strict=True):
            if item["command"] == "save_profile" and row["ok"]:
                name = row["result"]["name"]
                stamp = next(r["updatedAt"] for r in row["result"]["profiles"] if r["name"] == name)
                assert datetime.fromisoformat(stamp).tzinfo
                stamps[name] = stamp
            # Machine error codes, arguments and localized presentation are stable.
            # The OS diagnostic is checked separately on the actual write-failure path.
            reply = row
            if "error" in reply:
                reply = {**reply, "error": {key: val for key, val in row["error"].items() if key != "diagnostic"}}
            wanted = expand(vector)
            # This capture predates the canonical diagnostics envelope. Only
            # its outer module protocol identity changed for these profile
            # operations; keep the frozen capture and every other field exact.
            assert wanted["moduleProtocolVersion"] == 25
            wanted["moduleProtocolVersion"] = 26
            assert reply == wanted, (item, {k: (reply.get(k), wanted.get(k)) for k in reply.keys() | wanted.keys()
                                            if reply.get(k) != wanted.get(k)})
        docs = {p.relative_to(directory).as_posix(): json.loads(p.read_bytes()) for p in directory.rglob("*.json")}
        assert docs == expand(contract["documents"]), (item, docs)
        return actual

    desired = dict.fromkeys(TOGGLES, True)
    desired.update(
        godMode=False, gardenQoL=True, damageEnabled=False, damageMultiplier=3.25, gameSpeed=1.125,
        boonRarity={"target": "Epic", "allowLegendary": True, "forceDuo": True, "multiplier": 45},
        statLocks=dict(STAT_MINIMUMS),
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
        source, copy = profile(name).stem, profile("Copy").stem
        operations.extend([
            *(request(action, name) for action in ("load_profile", "save_profile", "delete_profile")),
            request(manage, action="export", profileId=source),
            request(manage, "Copy", action="copy", profileId=source),
            request(manage, "Copy", action="copy", profileId=source),
            request(manage, action="export", profileId=copy), request(manage, action="delete", profileId=copy),
            request(manage, action="delete", profileId=copy),
        ])
    compare(*operations, request(manage, action="copy", profileId="../bad"), request("load_profile", "预设"))
    check_desired(directory, request, compare, desired, wide)
    assert next(expected, None) is None, "Unexercised profile contract batches"
    print(f"Hades II offline profiles and desired settings: {total} worker replies and persisted documents match the independent contract")


def check_desired(directory, request, compare, desired, wide):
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
    (directory / "desired-state.json").write_text(json.dumps(initial))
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
    lock = directory / "desired-state.json.lock"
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
    lock.rmdir()

    pending = {"schemaVersion": 1, "pid": 123, "identity": "fixture",
               "requests": [{"id": "a", "method": "set_feature", "requestId": "pending",
                             "outcome": "unknown", "receipt": None}]}
    (directory / "runtime-recovery.json").write_text(json.dumps(pending))
    for version in (2, 14, 15, wide, True):
        (directory / "desired-state.json").write_text(json.dumps(dict(desired, schemaVersion=version)))
        rows = compare(request("reload_preferences"), request("load_profile", "V4"), setting("gameSpeed", 3),
                       gathering("flora", None), chaos(None), rarity(), request("reset_desired"), request("reload_preferences"))
        assert rows[-1]["result"]["status"] == "restart_required"
        assert all(row["ok"] == (version not in (15, wide)) for row in rows[1:-1])
    assert json.loads((directory / "runtime-recovery.json").read_text()) == pending
