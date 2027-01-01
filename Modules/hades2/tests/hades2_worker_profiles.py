"""Check offline profiles and durable settings against frozen pre-migration replies and documents.

The gzip file holds plain JSON captured from Python at f5a07cd9, not output regenerated
by this test. Only manifest build, validated save timestamps and the diagnostics envelope and
the explicit desired-state migrations vary. The byte-preserving exports, error fields,
sparse replies and committed documents remain independently comparable.
"""

import base64
import errno
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from profile_contract_helpers import ProfileArchiveComparator, profile_path, profile_request as request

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
    archive = Path(__file__).with_name("fixtures") / "hades2_profile_contract.json.gz"
    game_version = "1." + json.loads((root / "module.json").read_text())["supportedBuild"]["bundleVersion"]

    def exchange(*batch):
        (root / "requests.json").write_text(json.dumps(batch))
        return run(root, "swift", journey="hades2.worker.profiles")

    def profile(name):
        return profile_path(folder, name, digest_prefix_length=24)

    nested_id = profile("Nested").stem
    copy_id = profile("Copy").stem
    saved_profile_docs = {
        f"profiles/{profile(name).name}" for name in ("预设", "Opaque", "MalformedLayout", "Locks", "Old")
    }
    nested_profile_doc = f"profiles/{profile('Nested').name}"

    observed_locks = {}

    def migrate_diagnostics_envelope(wanted):
        # v16 exposes the damage lock in the desiredLocks group. A sparse
        # update carries that group only when one of its members changed.
        nonlocal observed_locks
        assert wanted["moduleProtocolVersion"] == 25
        updated = {**wanted, "moduleProtocolVersion": 26}
        for key in ("result", "state"):
            payload = updated.get(key, {})
            # The archived disconnected state predates the primed Magick control.
            if "armorLocked" in payload:
                payload.update(primedMana=None, primedManaLocked=False, primedManaLock=None)
            if "setArmor" in payload.get("capabilities", {}):
                payload["capabilities"]["setPrimedMana"] = False
            if "desiredLocks" in payload:
                observed_locks = dict(payload["desiredLocks"],
                                      damageMultiplier=payload.get("damageMultiplier", 1) != 1
                                      if "damageMultiplier" in payload else observed_locks["damageMultiplier"])
                payload["desiredLocks"] = observed_locks
            elif "damageMultiplier" in payload and observed_locks["damageMultiplier"] != (payload["damageMultiplier"] != 1):
                observed_locks = dict(observed_locks, damageMultiplier=payload["damageMultiplier"] != 1)
                payload["desiredLocks"] = observed_locks
        error = updated.get("error")
        if isinstance(error, dict) and error.get("code") == "unsupported_schema":
            args = error.get("arguments")
            if isinstance(args, list) and len(args) == 3 and args[2] == "14":
                actual = "17" if args[1] == "15" else args[1]
                updated["error"] = {**error, "arguments": [args[0], actual, "16"]}
        result = updated.get("result")
        if isinstance(result, dict):
            changed_result = None
            profiles_list = result.get("profiles")
            if isinstance(profiles_list, list):
                new_profiles = []
                changed_list = False
                for entry in profiles_list:
                    if (
                        isinstance(entry, dict)
                        and entry.get("id") in (nested_id, copy_id)
                        and entry.get("newerPayloadVersion") == "15"
                    ):
                        new_profiles.append({**entry, "newerPayloadVersion": "17"})
                        changed_list = True
                    else:
                        new_profiles.append(entry)
                if changed_list:
                    changed_result = {**result, "profiles": new_profiles}
            profile_bytes = result.get("profileBytes")
            if isinstance(profile_bytes, str):
                raw = base64.b64decode(profile_bytes)
                if b'"desiredSchemaVersion": 15' in raw:
                    raw = raw.replace(b'"desiredSchemaVersion": 15', b'"desiredSchemaVersion": 17', 1)
                    changed_result = dict(changed_result or result, profileBytes=base64.b64encode(raw).decode("ascii"))
            if changed_result is not None:
                updated["result"] = changed_result
        return updated

    def migrate_documents(documents):
        updated = {}
        for relative_path, doc in documents.items():
            if relative_path == "desired-state.json":
                version = doc.get("schemaVersion")
                if version == 14:
                    doc = {**doc, "schemaVersion": 16, "damageMultiplierLocked": doc["damageMultiplier"] != 1}
                elif version == 15:
                    doc = {**doc, "schemaVersion": 17}
            elif relative_path == nested_profile_doc and doc.get("desiredSchemaVersion") == 15:
                doc = {**doc, "desiredSchemaVersion": 17}
            elif relative_path in saved_profile_docs and doc.get("desiredSchemaVersion") == 14:
                desired = doc["desired"]
                doc = {**doc, "desiredSchemaVersion": 16,
                       "desired": dict(desired, damageMultiplierLocked=desired["damageMultiplier"] != 1)}
            updated[relative_path] = doc
        return updated

    comparator = ProfileArchiveComparator(
        archive, directory, exchange,
        saved_name=lambda item, reply: reply["result"]["name"],
        game_version=game_version,
        transform_reply=migrate_diagnostics_envelope,
        transform_documents=migrate_documents,
    )
    compare = comparator.compare

    def seed(name, **fields):
        document = dict(fields, name=name, updatedAt="2026-12-13")
        profile(name).write_text(json.dumps(document))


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
    for name, outer, inner in (("Future", 8, 14), ("Nested", 7, 17), ("Wide", 7, wide), ("Both", wide, wide),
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
    comparator.assert_exhausted()
    print(f"Hades II offline profiles and desired settings: {comparator.total} worker replies and persisted documents match the independent contract")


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
    for version in (2, 14, 17, wide, True):
        (directory / "desired-state.json").write_text(json.dumps(dict(desired, schemaVersion=version)))
        rows = compare(request("reload_preferences"), request("load_profile", "V4"), setting("gameSpeed", 3),
                       gathering("flora", None), chaos(None), rarity(), request("reset_desired"), request("reload_preferences"))
        assert rows[-1]["result"]["status"] == "restart_required"
        assert all(row["ok"] == (version not in (17, wide)) for row in rows[1:-1])
    assert json.loads((directory / "runtime-recovery.json").read_text()) == pending
