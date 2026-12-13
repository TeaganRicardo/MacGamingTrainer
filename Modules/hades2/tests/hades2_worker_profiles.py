"""Compare offline Hades II profile replies and persisted documents against the Python worker."""

from datetime import datetime
import json
from unittest.mock import patch

from core.protocol import JsonlRequestRouter
from games.hades2.adapter import Hades2Adapter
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

    def compare(*batch):
        nonlocal total
        total += len(batch)
        for index, item in enumerate(batch):
            item.setdefault("id", str(index))
        (root / "requests.json").write_text(json.dumps(batch))
        actual = run(root, "swift", journey="hades2.worker.profiles")
        session = FakeResidentSession(pid=123)
        session.live = False
        with patch("logging.exception"), patch("logging.error"), patch("logging.warning"):
            adapter = Hades2Adapter(context=oracle, resident_session=session, time_warp_controller=FakeTimeWarpController())
            router = JsonlRequestRouter(adapter, save_data_root=root / "save", target_running_probe=lambda: False)
            for item, result in zip(batch, actual, strict=True):
                if item["command"] == "save_profile" and result["ok"]:
                    name = result["result"]["name"]
                    stamp = next(row["updatedAt"] for row in result["result"]["profiles"] if row["name"] == name)
                    assert datetime.fromisoformat(stamp).tzinfo
                    adapter.profile_service._store._timestamp = lambda stamp=stamp: stamp
                expected = router.handle(item)
                for reply in (result, expected):
                    if "error" in reply:
                        reply["error"].pop("diagnostic", None)
                assert result == expected, (item, {k: (result.get(k), expected.get(k)) for k in result.keys() | expected.keys()
                                                   if result.get(k) != expected.get(k)})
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
    pending = {"schemaVersion": 1, "pid": 123, "identity": "fixture",
               "requests": [{"id": "a", "method": "set_feature", "requestId": "pending",
                             "outcome": "unknown", "receipt": None}]}
    for context in (native, oracle):
        (context.data_dir / "runtime-recovery.json").write_text(json.dumps(pending))
    for version in (2, 14, 15, wide, True):
        for context in (native, oracle):
            (context.data_dir / "desired-state.json").write_text(json.dumps(dict(desired, schemaVersion=version)))
        compare(request("reload_preferences"), request("load_profile", "V4"), request("reload_preferences"))
    for context in (native, oracle):
        assert json.loads((context.data_dir / "runtime-recovery.json").read_text()) == pending
    print(f"Hades II offline profiles: {total} Host replies and persisted documents match Python")
