"""Compare Hades I relationship rows and physical edits through the real fixture Host."""

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import build_save
from hades_save_page_samples import relationships_save
from hades_save_comparison import compare_stored_rows, environment


def check_relationships(home, saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, py_service = environment(home / "relationships", running=True)
    raw = relationships_save()
    previous = build_save(998)
    for folder in (oracle, saves):
        (folder / "Profile1.sav").write_bytes(raw)
        (folder / "Profile2.sav").write_bytes(previous)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def query(label, **params):
        return edit(label, "query", domain="relationships", **params)

    def stage(label, location, value):
        return edit(label, "stage", entryId=location, operation="set",
                    value=value if isinstance(value, dict) else save_values.typed(value))

    gift = "p:$open:0/1/1"
    progress, granted = gift + "/1/5", gift + "/1/3"
    interactions, unlocked = "p:$open:0/1/3/1", "p:$open:0/1/5/1"
    batch = [
        stage("same", progress, 5), stage("change", progress, 8), stage("revert", progress, 5),
        stage("replace", granted + "/1", "e\u0301"), stage("companion", unlocked, True),
        edit("undo", "unstage", entryId=unlocked), edit("cancel", "cancel"),
        stage("unknown", gift + "/1/7", 8), stage("missing-name", gift + "/5/1", 8),
        stage("foreign", "p:$open:0/1/5/3", 8), stage("key", gift + "/1/4", 8),
        *(stage("raw" + key, granted + "/" + key, 8) for key in ("3", "5", "7")),
        edit("resetRaw", "cancel"),
        stage("progress", progress, 11), stage("count", interactions, 31),
        stage("unlock", unlocked, True), stage("string", granted + "/1", "e\u0301"),
        *(stage("valid64-" + value, granted + "/9", {"luaType": "string", "encoding": "base64", "value": value})
          for value in ("", "SW5r", "Zh==", "gAB=")),
        stage("bom", granted + "/13", {"luaType": "string", "encoding": "base64", "value": "eA=="}),
        stage("bytes", granted + "/9", {"luaType": "string", "encoding": "base64", "value": "gAA="}),
        stage("nil", interactions[:-1] + "3", "present"), stage("clear", interactions[:-1] + "3", None),
        edit("baseline", "detail", entryId=progress), edit("review", "review", language="zh-CN"),
    ]
    invalid64 = ["====", "aa=a", "/w=Z", "/w===", "/w==AAAA", "gAA", "TW!u", "TQ==\n", "a===", "AAAA===="]
    blocked = [
        *(stage("bad64-" + value, granted + "/9", {"luaType": "string", "encoding": "base64", "value": value})
          for value in invalid64),
        stage("table-set", granted, 8), stage("bad-index", granted + "/01", 8),
        stage("invalid", granted + "/1", {"luaType": "string", "encoding": "base64", "value": "?"}),
        stage("bad-bool", unlocked, {"luaType": "boolean", "value": 1}),
        query("not-a-table", parentId=progress), query("bad-owner", parentId=gift + "/7"),
    ]
    apply = edit("apply", "apply", draftEntryIds=[granted + "/9"])
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target),
                           *batch, *blocked, edit("retained", "review", language="zh-CN"),
                           apply, apply, stage("stale", progress, 13))
    actual = {r["id"]: r for r in replies}
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    gen = ws.baseline_generation
    for value in invalid64:
        try:
            save_values.from_typed({"luaType": "string", "encoding": "base64", "value": value})
        except ValueError:
            continue
        raise AssertionError(("unexpected Python Base64 acceptance", value))
    accepted = [v for v in invalid64 if actual["bad64-" + v]["ok"]]
    assert not accepted, accepted
    for value in invalid64:
        assert actual["bad64-" + value]["error"]["presentation"] == "hades.saveEditor.error.invalidTypedValue"
    assert actual["retained"]["result"] == actual["review"]["result"]
    compare_stored_rows(ws, opened, batch, actual)
    assert all(not actual[item["id"]]["ok"] for item in blocked), [x["id"] for x in blocked if actual[x["id"]]["ok"]]
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 6
    assert applied["continuousDraftEntryIds"] == [] and (saves / "Profile1.sav").read_bytes() == raw
    ws.apply(baseline_generation=gen)
    expected = HadesSaveDocument.load(oracle / "Profile2.sav")
    saved = HadesSaveDocument.load(saves / "Profile2.sav")
    assert saved.header == expected.header and encode_lua(saved.lua_values) == encode_lua(expected.lua_values)
    sid = applied["previousSnapshotId"]
    checkpoint = service.store.load_verified_snapshot(sid)
    assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == previous
    _, same, restore = run(request("open", "save_editor_open", source=target, target=target),
                           stage("unchanged", progress, 11),
                           request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert same["result"]["count"] == 0 and restore["result"]["operation"]["restored"]
    assert (saves / "Profile2.sav").read_bytes() == previous

    print("Hades Swift Save: relationship edits, retry, reopen and rollback verified")
