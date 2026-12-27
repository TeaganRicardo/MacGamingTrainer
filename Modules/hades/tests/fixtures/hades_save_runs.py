"""Verify Hades I history and statistics receipts, occurrence edits and saved bytes."""

from base64 import b64encode
from copy import deepcopy
import struct

from hades_save import Entries, RawNumber, build_save, check_edited_save, container, roots, sized
from hades_save_evidence import captured_results, check_results, typed_counter, verified_checkpoint


def check_runs(saves, snapshots, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    rewards = Entries([(0, True), (2, False), ("0", False), (-1, False), (True, False)])
    traits = Entries([(1, {"Name": "Name1", "Rarity": "Rare", "Unknown": None}), (1, {"Name": b"\xff"}),
                      ("1", "unrelated"), (True, False), (1.5, 9)])
    current = {"GameplayTime": 60, "Money": 12, "Hero": {"Traits": traits, "Health": 98,
               "Weapons": {"SwordWeapon": True}}, "TraitCache": {"AmmoBoltTrait": True, "Unknown": False},
               "TextLinesRecord": {"InspectHouse01": True}, "MetaUpgradeCache": {"AmmoMetaUpgrade": 3},
               "RoomCountCache": {"A_Boss01": 4}, "WeaponsCache": {"BowWeapon": 1}, "Future": 8}
    history = Entries([(1, current), (1, {"Cleared": False}), ("1", 8), (True, 7), (0, 6), (2.5, {"Money": 1})])
    game = {"RunHistory": history, "CompletedRunsCache": 2, "AccumulatedMetaPointsCache": 40,
            "SpentShrinePointsCache": 3, "RecordLastClearedShrineReward": {"SwordWeapon": {"A_Boss01": rewards}},
            "RoomCountCache": {"A_Boss01": 2, "A_Combat25": 1, "Unknown": 0},
            "WeaponRecordsClearTime": Entries([("SwordWeapon", 12), ("SwordWeapon", 17), (b"\xff", 0)]),
            "TimesCleared": 2, "TimesClearedWeapon": {"SwordWeapon": 2}, "WeaponRecordsShrinePoints": {"BowWeapon": 4},
            "ConsecutiveClears": 1, "ConsecutiveClearsRecord": 3, "TotalRequiredEnemyKills": 65,
            "RecordClearedShrineThreshold": {"GunWeapon": {"A_Boss01": 10}},
            "ClearedWithMetaUpgrades": {"AmmoMetaUpgrade": 2}, "EncountersOccurredCache": {"BaseDevotion": 3},
            "EncountersCompletedCache": {"BaseDevotion": 2}}
    extra = (b"\xff", RawNumber("010000000000f87f"))
    raw = build_save(state={"GameState": game, "CurrentRun": current}, extra=extra)
    previous = build_save(345)
    (saves / "Profile1.sav").write_bytes(raw)
    (saves / "Profile2.sav").write_bytes(previous)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, path, value):
        typed = ({"luaType": "string", "encoding": "base64", "value": b64encode(value).decode("ascii")}
                 if isinstance(value, bytes) else typed_counter(value))
        return edit(label, "stage", entryId=path, operation="set", value=typed)

    def header_with_counters(completed, darkness, shrine):
        header = bytearray(container(b"", compressed=b"")[8:-4])
        struct.pack_into("<III", header, struct.calcsize("<IQ") + len(sized(b"RoomPreRun\xff")),
                         completed, darkness, shrine)
        return bytes(header)

    def page(label, domain="history", **params):
        return edit(label, "query", domain=domain, **params)

    state, active = "p:$open:0/1", "p:$open:0/3"
    past, time = state + "/1", active + "/1"
    heat, record = state + "/9/1/1", state + "/13"
    cache = state + "/3"
    trait = past + "/1/5/1"
    batch = [
        page("stats", "statistics"), page("history"), page("zh", language="zh-CN"), page("cn", "statistics", language="zh-CN"),
        page("inside", "statistics", offset=1, limit=1), page("tail", limit=2, offset=3), page("late", offset=300),
        page("run", parentId=past), page("descend", parentId=trait), page("leaf", parentId=trait + "/3"),
        page("reward", "statistics", parentId=heat), page("record", "statistics", query="热度奖励记录 #0"),
        page("deep", query="祝福与效果 #1"), page("search", query="rARE", language="zh-CN"),
        page("archive", query="挑战记录 #1"), page("cache", query="Cache"), page("all", query=" "),
        edit("detail", "detail", entryId=trait + "/1/3"), edit("table", "detail", entryId=active + "/5/1"),
        stage("same", time, 60), stage("fromStats", time, 61), stage("fromHistory", time, 65),
        edit("one", "review"), stage("undoBoth", time, 60), stage("fraction", cache, 3.5),
        stage("oversize", cache, 2**31), stage("negative", cache, -1), stage("boolean", cache, True),
        edit("undo", "unstage", entryId=cache), stage("runs", cache, 2**31 - 1),
        stage("darkness", state + "/5", 0), stage("shrine", state + "/7", 13), stage("elapsed", time, 77),
        stage("first", past + "/1/1", 66), stage("second", past + "/3/1", True),
        stage("opaque", trait + "/3/1", b"\xff\x01"), stage("claimed", heat + "/1", False),
        stage("faster", record + "/3", 12.5), edit("review", "review", language="zh-CN"),
    ]
    raw_paths = [past + "/5", past + "/7", past + "/9", past + "/11/1", trait + "/5", trait + "/7", trait + "/9",
                trait + "/1/5", record + "/5", heat + "/5", heat + "/7", heat + "/9", state + "/11/3",
                active + "/17", active + "/2", active + "/7/3"]
    batch[:0] = [*(stage(f"raw{i}", path, 1) for i, path in enumerate(raw_paths)), edit("clearRaw", "cancel")]
    rejected = [active + "/01", active + "/99", past + "/1"]
    blocked = [stage(f"bad{i}", path, 1) for i, path in enumerate(rejected)]
    apply = edit("apply", "apply")
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target), *batch, *blocked,
                           edit("retained", "review", language="zh-CN"), apply, apply, stage("stale", time, 88))
    actual = {r["id"]: r for r in replies}
    expected = captured_results("hades_save_runs_receipts.json.gz")
    assert {item["id"] for item in batch} == expected.keys()
    check_results(opened["result"], actual, expected, batch)
    physical_time = time.replace("$open", opened["result"]["baselineGeneration"])
    for domain in ("stats", "history"):
        assert [r["id"] for r in actual[domain]["result"]["rows"]].count(physical_time) == 1
    assert actual["one"]["result"]["count"] == 1 and actual["undoBoth"]["result"]["count"] == 0
    assert not [item["id"] for item in blocked if actual[item["id"]]["ok"]]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert actual["review"]["result"]["effectCount"] == 3
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 9
    assert (saves / "Profile1.sav").read_bytes() == raw
    # The fixture initially serializes the same value into two independent
    # occurrences. Editing the current run must not overwrite the older one.
    past_run = deepcopy(current)
    past_run["GameplayTime"] = 66
    past_run["Hero"]["Traits"].entries[1] = (1, {"Name": b"\xff\x01"})
    history.entries[0] = (1, past_run)
    history.entries[1] = (1, {"Cleared": True})
    current["GameplayTime"] = 77
    game["CompletedRunsCache"] = 2**31 - 1
    game["AccumulatedMetaPointsCache"] = 0
    game["SpentShrinePointsCache"] = 13
    rewards.entries[0] = (0, False)
    game["WeaponRecordsClearTime"].entries[1] = ("SwordWeapon", 12.5)
    check_edited_save(saves / "Profile2.sav", roots({"GameState": game, "CurrentRun": current}, *extra),
                      header=header_with_counters(2**31 - 1, 0, 13))
    sid = applied["previousSnapshotId"]
    assert (verified_checkpoint(snapshots, sid) / "main/Profile2.sav").read_bytes() == previous
    _, same, restore = run(request("open", "save_editor_open", source=target, target=target),
                           stage("unchanged", time, 77), request("restore", "core.save.restore", snapshotId=sid,
                                                                 preserveCurrent=True))
    assert same["result"]["count"] == 0 and restore["result"]["operation"]["restored"]
    assert (saves / "Profile2.sav").read_bytes() == previous

    duplicates = Entries([("CompletedRunsCache", 1), ("CompletedRunsCache", 2)])
    duplicate_source = build_save(state={"GameState": duplicates})
    (saves / "Profile1.sav").write_bytes(duplicate_source)
    _, empty, shadow, effective, written = run(request("open", "save_editor_open", source=source, target=target),
        page("empty", "statistics"), stage("shadow", state + "/1", 42), stage("effective", state + "/3", 11), apply)
    assert empty["result"]["total"] == 0 and shadow["result"]["effectCount"] == 0
    assert effective["result"]["effectCount"] == 1 and written["result"]["verified"]
    assert (saves / "Profile1.sav").read_bytes() == duplicate_source
    installed = Entries([("CompletedRunsCache", 42), ("CompletedRunsCache", 11)])
    check_edited_save(saves / "Profile2.sav", roots({"GameState": installed}),
                      header=header_with_counters(11, 40, 3))
    print("Hades Swift Save: statistics and history, shared time, physical duplicate edits, header projection and restore verified")
