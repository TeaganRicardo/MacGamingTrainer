"""Bilingual narrative receipts and byte-exact Hades I Save edits."""

import struct

from hades_save import Entries, RawNumber, build_save, check_edited_save, container, roots, sized
from hades_save_evidence import captured_results, check_results, typed_counter, verified_checkpoint


def check_narrative(saves, snapshots, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    scenes = Entries([("InspectHouse01", False), ("ZeusWithAthena01", True), ("InspectHouse01", True),
                      ("Inspect_KitchenIsland", False), ("Inspect_KitchenIsland", True), ("Unknown", None)])
    pages = Entries([("Amount", 8), (1, {"Unlocked": False}), ("1", False), (True, False), (2.5, False)])
    codex = {"ChthonicGods": {"NPC_Hades_01": pages, "NotAnEntry": {}}, "SelectedChapterName": "Items",
             "SelectedEntryNames": {"ChthonicGods": "PlayerUnit", "Unknown": 2}, "Unknown": None}
    game = {"Flags": Entries([("HardMode", True), ("HardMode", True), ("FistUnlocked", False)]),
            "QuestStatus": {"AchillesPatroclusReunion_A": True, "DefaultQuestItem": None},
            "Cosmetics": {"AsphodelReprieve": 2, "Cosmetic_UISkinBlood": True},
            "CosmeticsAdded": {"BossAddGems": True}, "Gift": {"NPC_Achilles_01": {"Value": 1}}}
    extra = (b"\xff", RawNumber("010000000000f87f"))
    raw = build_save(state={"TextLinesRecord": scenes, "CodexStatus": codex, "GameState": game}, extra=extra)
    previous = build_save(998)
    (saves / "Profile1.sav").write_bytes(raw)
    (saves / "Profile2.sav").write_bytes(previous)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def query(label, **params):
        return edit(label, "query", domain="narrative", **params)

    def stage(label, path, value):
        wire_value = {"luaType": "string", "value": value} if isinstance(value, str) else typed_counter(value)
        return edit(label, "stage", entryId=path, operation="set", value=wire_value)

    scene, book, state = [f"p:$open:0/{i}" for i in (1, 3, 5)]
    entry, flags = book + "/1/1", state + "/1"
    batch = [
        query("english"), query("zh", language="zh-CN"), query("small", limit=1), query("inside", offset=1, limit=1),
        query("tail", offset=9, limit=3), query("missing", offset=123),
        query("dialogue", query="冥王圣殿"), query("speaker", language="zh-CN", query="Storyteller"),
        query("chapter", parentId=book + "/1"), query("entry", parentId=entry, language="zh-CN"),
        query("slot", parentId=entry + "/3"), query("search", query="宝典解锁页 #1"),
        query("child", query="Hades UNLOCKED", language="zh-CN"), query("flag", query="地狱模式"),
        edit("detail", "detail", entryId=scene + "/3", language="zh-CN"), edit("table", "detail", entryId=entry),
        stage("same", flags + "/3", True), stage("shadow", flags + "/1", False), stage("effective", flags + "/3", False),
        edit("undo", "unstage", entryId=flags + "/3"), stage("not-bool", flags + "/3", 0), edit("cancel", "cancel"),
        stage("mode", flags + "/3", False), stage("played", scene + "/5", False),
        stage("amount", entry + "/1", 17), stage("unlocked", entry + "/3/1", True),
        stage("selected", book + "/3", "ChthonicGods"), stage("chosen", book + "/5/1", "NPC_Hades_01"),
        stage("quest", state + "/3/1", False), stage("cosmetic", state + "/5/1", 3),
        stage("purchased", state + "/7/1", False), stage("gift", state + "/9/1/1", 6),
        edit("baseline", "detail", entryId=scene + "/5"), edit("review", "review", language="zh-CN"),
    ]
    raw_paths = [scene + "/7", scene + "/11", scene + "/4", book + "/1/3", book + "/7",
                 entry + "/5", entry + "/7", entry + "/9", state + "/3/3", state + "/5/3"]
    batch[:0] = [*(stage(f"raw{i}", path, False) for i, path in enumerate(raw_paths)), edit("clearRaw", "cancel")]
    blocked = [stage("overlap", entry, False)]
    blocked += [query("foreign", parentId=state + "/9"), query("scalar", parentId=scene + "/5")]
    apply = edit("apply", "apply")
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target), *batch, *blocked,
                           edit("retained", "review", language="zh-CN"), apply, apply, stage("stale", scene + "/5", True))
    actual = {r["id"]: r for r in replies}
    # Fixed full replies from the historical comparison; only IDs are normalized.
    expected = captured_results("hades_save_narrative_receipts.json.gz")
    assert {item["id"] for item in batch} == expected.keys()
    check_results(opened["result"], actual, expected)
    assert not [item["id"] for item in blocked if actual[item["id"]]["ok"]]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert actual["shadow"]["result"]["effectCount"] == 0 and actual["effective"]["result"]["effectCount"] == 1
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 10
    assert (saves / "Profile1.sav").read_bytes() == raw
    # The effective dialogue/HardMode occurrences change, not the shadowing
    # entries, non-string keys, opaque fields or additional root values.
    scenes.entries[2] = ("InspectHouse01", False)
    pages.entries[0] = ("Amount", 17)
    pages.entries[1] = (1, {"Unlocked": True})
    codex["SelectedChapterName"] = "ChthonicGods"
    codex["SelectedEntryNames"]["ChthonicGods"] = "NPC_Hades_01"
    game["Flags"].entries[1] = ("HardMode", False)
    game["QuestStatus"]["AchillesPatroclusReunion_A"] = False
    game["Cosmetics"]["AsphodelReprieve"] = 3
    game["CosmeticsAdded"]["BossAddGems"] = False
    game["Gift"]["NPC_Achilles_01"]["Value"] = 6
    header = bytearray(container(b"", compressed=b"")[8:-4])
    hard_mode = struct.calcsize("<IQ") + len(sized(b"RoomPreRun\xff")) + struct.calcsize("<IIIB")
    header[hard_mode] = 0
    check_edited_save(saves / "Profile2.sav", roots({"TextLinesRecord": scenes, "CodexStatus": codex,
                                                   "GameState": game}, *extra), header=bytes(header))
    sid = applied["previousSnapshotId"]
    assert (verified_checkpoint(snapshots, sid) / "main/Profile2.sav").read_bytes() == previous
    _, same, restore = run(request("open", "save_editor_open", source=target, target=target),
                           stage("unchanged", flags + "/3", False),
                           request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert same["result"]["count"] == 0 and restore["result"]["operation"]["restored"]
    assert (saves / "Profile2.sav").read_bytes() == previous

    # An ambiguous collection is absent from the ordinary root page. An exact
    # physical occurrence still identifies its child, without inferring a sibling.
    duplicates = Entries([("TextLinesRecord", {"InspectHouse01": True}),
                          ("TextLinesRecord", {"InspectHouse01": False})])
    raw = build_save(state=duplicates)
    (saves / "Profile1.sav").write_bytes(raw)
    second_scene = "p:$open:0/3"
    _, empty, explicit, missing, changed, saved = run(
        request("open", "save_editor_open", source=source, target=target), query("empty"),
        query("explicit", parentId=second_scene), stage("missing", state + "/1", True),
        stage("exact", second_scene + "/1", True), edit("apply", "apply"))
    assert empty["result"]["total"] == 0 and not missing["ok"]
    assert explicit["result"]["rows"][0]["typedValue"] == typed_counter(False)
    assert changed["result"]["count"] == 1 and saved["result"]["verified"]
    duplicates.entries[1][1]["InspectHouse01"] = True
    check_edited_save(saves / "Profile2.sav", roots(duplicates))
    assert (saves / "Profile1.sav").read_bytes() == raw
    print("Hades Swift Save: six narrative owners, dialogue search, header projection, hot retry and rollback verified")
