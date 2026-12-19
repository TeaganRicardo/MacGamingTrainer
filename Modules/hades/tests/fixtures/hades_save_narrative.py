"""Stored Hades I narrative records through the fixture Host vs the Python editor."""

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, build_save
from hades_save_page_samples import narrative_save
from hades_save_comparison import compare_stored_rows, environment


def check_narrative(home, saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, py_service = environment(home / "story", running=True)
    raw = narrative_save()
    previous = build_save(998)
    for folder in (oracle, saves):
        (folder / "Profile1.sav").write_bytes(raw)
        (folder / "Profile2.sav").write_bytes(previous)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def query(label, **params):
        return edit(label, "query", domain="narrative", **params)

    def stage(label, path, value):
        return edit(label, "stage", entryId=path, operation="set", value=save_values.typed(value))

    scene, book, state = [f"p:$open:0/{i}" for i in (1, 3, 5)]
    entry, flags = book + "/1/1", state + "/1"
    batch = [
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
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    gen = ws.baseline_generation
    compare_stored_rows(ws, opened, batch, actual)
    assert not [item["id"] for item in blocked if actual[item["id"]]["ok"]]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert actual["shadow"]["result"]["effectCount"] == 0 and actual["effective"]["result"]["effectCount"] == 1
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 10
    assert (saves / "Profile1.sav").read_bytes() == raw
    ws.apply(baseline_generation=gen)
    expected = HadesSaveDocument.load(oracle / "Profile2.sav")
    saved = HadesSaveDocument.load(saves / "Profile2.sav")
    assert saved.header.hard_mode == 0 and saved.header == expected.header
    assert encode_lua(saved.lua_values) == encode_lua(expected.lua_values)
    sid = applied["previousSnapshotId"]
    checkpoint = service.store.load_verified_snapshot(sid)
    assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == previous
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
    assert explicit["result"]["rows"][0]["typedValue"] == save_values.typed(False)
    assert changed["result"]["count"] == 1 and saved["result"]["verified"]
    duplicates.entries[1][1]["InspectHouse01"] = True
    expected = HadesSaveDocument.from_bytes(build_save(state=duplicates))
    result = HadesSaveDocument.load(saves / "Profile2.sav")
    assert encode_lua(result.lua_values) == encode_lua(expected.lua_values) and result.header == expected.header
    assert (saves / "Profile1.sav").read_bytes() == raw
    print("Hades Swift Save: six narrative owners, dialogue search, header projection, hot retry and rollback verified")
