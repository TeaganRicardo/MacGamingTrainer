"""Compare Hades I relationship rows and physical edits through the real fixture Host."""

import json
from pathlib import Path

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, RawNumber, build_save, environment


def check_relationships(home, saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, py_service = environment(home / "relationships", running=True)
    catalog = json.loads((Path(__file__).resolve().parents[2] / "backend/save_catalog.json").read_text())
    npc = "NPC_Achilles_01"
    assist = "AchillesPatroclusAssistTrait"
    traits = Entries([(1, "é"), ("1", "string"), (True, "boolean"), (2.5, "fraction"),
                      (2, b"\xff"), (3, "Straße:é"), (4, b"\xef\xbb\xbfx")], array=1)
    gifts = Entries([(npc, Entries([("Value", 4), ("NewTraits", traits), ("Value", 5), ("Opaque", 999)])),
                     (npc, {"Value": 6}), ("DefaultGiftData", {"Value": 50}), ("NotAnNPC", {"Value": None})])
    state = {"Gift": gifts, "NPCInteractions": {npc: 12, "NPC_Dusa_01": None},
             "AssistUnlocks": {assist: False, npc: True}, "Other": RawNumber("010000000000f87f")}
    raw = build_save(state={"GameState": state}, extra=(b"\xfe", None, RawNumber("0000000000000080")))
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
        query("english"), query("chinese", language="zh-CN"), query("first", limit=1), query("inside", offset=4, limit=1),
        query("last", offset=99), query("grants", parentId=granted), query("parent", parentId=gift + "/1", language="zh-CN"),
        query("owners", query=catalog["names"][npc]["zh-CN"] + " 赠礼"),
        query("trait", query="Newly granted trait #1", language="zh-CN"), query("index", query="新获信物与效果 #2"),
        query("sharp-s", query="STRASSE:"), query("composed", query="straße:é"),
        query("decomposed", query="straße:e\u0301"),
        query("unlocks", query=catalog["names"][assist]["en"].upper(), language="zh-CN"),
        edit("table", "detail", entryId=granted), edit("value", "detail", entryId=progress, language="zh-CN"),
        stage("same", progress, 5), stage("change", progress, 8), stage("revert", progress, 5),
        stage("replace", granted + "/1", "e\u0301"), stage("companion", unlocked, True),
        edit("undo", "unstage", entryId=unlocked), edit("cancel", "cancel"),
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
        stage("table-set", granted, 8), stage("key", gift + "/1/4", 8), stage("unknown", gift + "/1/7", 8),
        stage("missing-name", gift + "/5/1", 8), stage("foreign", "p:$open:0/1/5/3", 8),
        stage("invalid", granted + "/1", {"luaType": "string", "encoding": "base64", "value": "?"}),
        stage("bad-bool", unlocked, {"luaType": "boolean", "value": 1}),
        query("not-a-table", parentId=progress), query("bad-owner", parentId=gift + "/7"),
        *(stage("bad" + key, granted + "/" + key, 8) for key in ("01", "3", "5", "7")),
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
    for item in batch:
        label = item["id"]
        params = json.loads(json.dumps(item["params"]).replace("$open", gen))
        del params["workspaceId"], params["baselineGeneration"]
        op = item["command"].removeprefix("save_editor_")
        if op in ("stage", "unstage", "detail"):
            params["entry_id"] = params.pop("entryId")
        if op in ("stage", "unstage", "cancel"):
            params["baseline_generation"] = gen
        expected = getattr(ws, op)(**params)
        # Native structural edits aren't exposed: tables browse, existing values support set.
        for row in expected.get("actions", []) + expected.get("rows", []) + ([expected["row"]] if "row" in expected else []):
            if row["hasChildren"]:
                row.update(editable=False, operations=[])
            else:
                row["operations"] = ["set"]
        normalized = json.loads(json.dumps(expected).replace(gen, opened["result"]["baselineGeneration"])
                                .replace(ws.identifier, opened["result"]["workspaceId"]))
        assert actual[label]["ok"], (label, actual[label])
        assert actual[label]["result"] == normalized, (label, actual[label]["result"], normalized)

    assert actual["replace"]["result"]["count"] == 1  # canonically equivalent strings, distinct native bytes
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

    # Exercise the full installed name index, including raw IDs that the ordinary view must skip.
    ids = catalog["nativeIds"]
    complete = {"NPCInteractions": dict.fromkeys(ids["characters"], 1),
                "AssistUnlocks": dict.fromkeys(ids["traits"], True),
                "Gift": {key: {"Value": 1, "NewTraits": [assist]} for key in ids["characters"]}}
    data = build_save(state={"GameState": complete})
    for folder in (saves, oracle):
        (folder / "Profile1.sav").write_bytes(data)
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    pages = []
    for language in ("en", "zh-CN"):
        offset = 0
        while True:
            page = ws.query(domain="relationships", language=language, offset=offset, limit=131)
            pages.append((query(f"catalog{len(pages)}", language=language, offset=offset, limit=131), page))
            for row in page["rows"]:
                row.update(editable=not row["hasChildren"], operations=[] if row["hasChildren"] else ["set"])
            offset = page["nextOffset"]
            if offset == page["total"]:
                break
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target), *(q for q, _ in pages))
    for (_, page), reply in zip(pages, replies, strict=True):
        normalized = json.loads(json.dumps(page).replace(ws.baseline_generation, opened["result"]["baselineGeneration"])
                                .replace(ws.identifier, opened["result"]["workspaceId"]))
        assert reply["result"] == normalized, reply["id"]
    assert (saves / "Profile1.sav").read_bytes() == data
    print(f"Hades Swift Save: {page['total']} relationship rows per locale, physical edits, retry, reopen and rollback verified")
