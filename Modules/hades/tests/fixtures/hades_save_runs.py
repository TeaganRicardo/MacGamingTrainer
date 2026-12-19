"""Differential, occurrence-specific Hades I statistics and run history through the real Host."""

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, build_save
from hades_save_page_samples import runs_save
from hades_save_comparison import compare_stored_rows, environment


def check_runs(home, saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, py_service = environment(home / "runs", running=True)
    raw = runs_save()
    previous = build_save(345)
    for folder in (oracle, saves):
        (folder / "Profile1.sav").write_bytes(raw)
        (folder / "Profile2.sav").write_bytes(previous)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, path, value):
        return edit(label, "stage", entryId=path, operation="set", value=save_values.typed(value))

    def page(label, domain="history", **params):
        return edit(label, "query", domain=domain, **params)

    state, active = "p:$open:0/1", "p:$open:0/3"
    past, time = state + "/1", active + "/1"
    heat, record = state + "/9/1/1", state + "/13"
    cache = state + "/3"
    trait = past + "/1/5/1"
    batch = [
        stage("same", time, 60), stage("fromStats", time, 61), stage("fromHistory", time, 65),
        edit("one", "review"), stage("undoBoth", time, 60), stage("fraction", cache, 3.5),
        stage("oversize", cache, 2**31), stage("negative", cache, -1), stage("boolean", cache, True),
        edit("undo", "unstage", entryId=cache), stage("runs", cache, 2**31 - 1),
        stage("darkness", state + "/5", 0), stage("shrine", state + "/7", 13), stage("elapsed", time, 77),
        stage("first", past + "/1/1", 66), stage("second", past + "/3/1", True),
        stage("opaque", trait + "/3/1", b"\xff\x01".decode("utf-8", "surrogateescape")), stage("claimed", heat + "/1", False),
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
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    compare_stored_rows(ws, opened, batch, actual)
    assert actual["one"]["result"]["count"] == 1 and actual["undoBoth"]["result"]["count"] == 0
    assert not [item["id"] for item in blocked if actual[item["id"]]["ok"]]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert actual["review"]["result"]["effectCount"] == 3
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 9
    assert (saves / "Profile1.sav").read_bytes() == raw
    ws.apply(baseline_generation=ws.baseline_generation)
    expected = HadesSaveDocument.load(oracle / "Profile2.sav")
    saved = HadesSaveDocument.load(saves / "Profile2.sav")
    assert saved.header == expected.header and encode_lua(saved.lua_values) == encode_lua(expected.lua_values)
    sid = applied["previousSnapshotId"]
    checkpoint = service.store.load_verified_snapshot(sid)
    assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == previous
    _, same, restore = run(request("open", "save_editor_open", source=target, target=target),
                           stage("unchanged", time, 77), request("restore", "core.save.restore", snapshotId=sid,
                                                                 preserveCurrent=True))
    assert same["result"]["count"] == 0 and restore["result"]["operation"]["restored"]
    assert (saves / "Profile2.sav").read_bytes() == previous

    duplicates = Entries([("CompletedRunsCache", 1), ("CompletedRunsCache", 2)])
    (saves / "Profile1.sav").write_bytes(build_save(state={"GameState": duplicates}))
    _, empty, shadow, effective, written = run(request("open", "save_editor_open", source=source, target=target),
        page("empty", "statistics"), stage("shadow", state + "/1", 42), stage("effective", state + "/3", 11), apply)
    assert empty["result"]["total"] == 0 and shadow["result"]["effectCount"] == 0
    assert effective["result"]["effectCount"] == 1 and written["result"]["verified"]
    assert HadesSaveDocument.load(saves / "Profile2.sav").header.completed_runs == 11
    print("Hades Swift Save: statistics and history, shared time, physical duplicate edits, header projection and restore verified")
