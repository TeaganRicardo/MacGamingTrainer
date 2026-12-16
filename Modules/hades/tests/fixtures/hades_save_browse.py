"""Physical occurrence and SGB1 header edit parity against the real Hades workspace and Host worker."""

from dataclasses import fields
import json

from games.hades import save_values
from games.hades.save_workspace import HadesSaveWorkspace
from games.hades.save_document import HadesSaveDocument, HadesSaveValueError, LuaTable, encode_lua
from hades_save import Entries, RawNumber, build_save
from hades_save_comparison import compare_stored_rows, environment


def check_browse(home, saves, request, run):
    nested = Entries([
        ("duplicate", 1), ("duplicate", 2), (True, b"\xff\x00"), (1, "numeric"),
        (Entries([("opaque", b"\xfe")]), RawNumber("010000000000f07f")),
        ("negative zero", RawNumber("0000000000000080")), ("array", [1, None, 2]),
    ])
    extra = {"TextLinesRecord": {"InspectHouse01": True}, "GameState": {"RunHistory": [{"Money": 11}]},
             "Raw": Entries([(Entries([("marker", b"\xff")]), {"marker": "Straße"}),
                             ("FistKillTrait", 4), ("FistKillTrait", 5)])}
    original = build_save(state={"A": 1, "B": 2, "C": 3, "Nested": nested}, extra=(False, None, extra))
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, service = environment(home / "browse")
    for folder in (saves, oracle):
        (folder / "Profile1.sav").write_bytes(original)
    ws = HadesSaveWorkspace.open(service, source=source, target=target)

    def open_file(tag):
        return request(tag, "save_editor_open", source=source, target=target)

    def detail(tag, path, doc="open", generation=None):
        return request(tag, "save_editor_detail", workspaceId="$" + doc,
                       entryId=f"p:${generation or doc}:{path}")

    def page(tag, path, offset=0, limit=100, doc="open", generation=None):
        return request(tag, "save_editor_query", workspaceId="$" + doc, domain="advanced", query="",
                       parentId=f"p:${generation or doc}:{path}", offset=offset, limit=limit)

    paths = ("0", "0/1", "0/3", "0/7", "0/7/1", "0/7/3", "0/7/5", "0/7/8", "0/7/8/0",
             "0/7/9", "0/7/11", "0/7/13", "0/7/13/3", "1", "2")
    pages = (("0/7", 0, 1), ("0/7", 1, 3), ("0/7", 3, 200), ("0/7", 14, 1),
             ("0/7", 17, 1), ("0/7/8", 0, 2), ("0/7/13", 0, 9))
    headers = ["h:" + field.name for field in fields(ws.document.header)]
    searches = [
        {}, {"offset": 4, "limit": 1}, {"offset": 10, "limit": 2}, {"offset": 12, "limit": 1},
        {"offset": 17, "limit": 5}, {"offset": 999}, {"query": "保存时间戳"}, {"query": "file header", "language": "zh-CN"},
        {"query": " "}, {"query": "duplicate key"}, {"query": "opaque"}, {"query": "base64:"},
        {"query": "冥王圣殿"}, {"query": "挑战记录 #1"}, {"query": "STRASSE"}, {"query": "marker", "language": "zh-CN"},
        {"parentId": "p:$open:3/3", "query": "Obol", "language": "zh-CN"},
        {"parentId": "p:$open:3/5"}, {"parentId": "p:$open:3/5/0"}, {"parentId": "p:$open:0/7", "query": "opaque"},
    ]
    invalid = ("4", "", "0/-1", "0//1", "0/1/1", "0/18446744073709551616")
    batch = [open_file("open"), open_file("other")]
    batch += [detail(f"d{i}", path) for i, path in enumerate(paths)]
    batch += [page(f"p{i}", *values) for i, values in enumerate(pages)]
    batch += [request(name, "save_editor_detail", workspaceId="$open", entryId=name, language="zh-CN")
              for name in [*headers, "h:unknown"]]
    batch += [request(f"q{i}", "save_editor_query", workspaceId="$open", domain="advanced", **params)
              for i, params in enumerate(searches)]
    batch += [detail(f"invalid{i}", path) for i, path in enumerate(invalid)]
    batch += [
        page("scalar", "0/1"), detail("cross", "0/3", "other", "open"),
        page("cross-parent", "0/7", doc="other", generation="open"),
        detail("independent", "0/3", "other"),
        request("stage", "save_editor_stage", workspaceId="$open", baselineGeneration="$open",
                entryId="resource:MetaPoints", operation="set", value={"luaType": "number", "value": 33}),
        detail("refresh", "0"),
        request("apply", "save_editor_apply", workspaceId="$open", baselineGeneration="$open"),
        detail("stale", "0/3"), page("stale-parent", "0/7"),
        detail("fresh", "0", generation="apply"), page("fresh-parent", "0/7", generation="apply"),
        request("close", "save_editor_close", workspaceId="$open"),
        detail("closed", "0/3", generation="apply"), detail("other-again", "0/3", "other"),
    ]
    replies = {r["id"]: r for r in run(*batch)}

    def result(tag):
        assert replies[tag]["ok"], replies[tag]
        return replies[tag]["result"]

    opened = result("open")
    generation = opened["baselineGeneration"]
    assert generation != result("other")["baselineGeneration"]

    def normalize(expected, current):
        return json.loads(json.dumps(expected).replace(ws.baseline_generation, current)
                          .replace(ws.identifier, opened["workspaceId"]))

    for i, path in enumerate(paths):
        expected = ws.detail(f"p:{ws.baseline_generation}:{path}")["row"]
        assert result(f"d{i}")["row"] == normalize(expected, generation), (path, result(f"d{i}"), expected)
    for i, (path, offset, limit) in enumerate(pages):
        expected = ws.query(domain="advanced", parentId=f"p:{ws.baseline_generation}:{path}", offset=offset, limit=limit)
        assert result(f"p{i}") == normalize(expected, generation), (path, result(f"p{i}"), expected)
    for name in headers:
        expected = ws.detail(name, language="zh-CN")["row"]
        assert result(name)["row"] == normalize(expected, generation)
    assert result("h:timestamp")["row"]["typedValue"] == {"luaType": "string", "value": str(0x0102030405060708)}
    for i, params in enumerate(searches):
        options = json.loads(json.dumps(params).replace("$open", ws.baseline_generation))
        expected = ws.query(domain="advanced", **options)
        assert result(f"q{i}") == normalize(expected, generation), (params, result(f"q{i}"), expected)
    for tag in ["h:unknown", "scalar", "cross", "cross-parent", "stale", "stale-parent", *(f"invalid{i}" for i in range(len(invalid)))]:
        assert replies[tag]["error"]["code"] == "save_editor_invalid", replies[tag]
    assert replies["closed"]["error"]["code"] == "invalid_request"
    assert result("independent") == result("other-again")
    assert result("refresh") == result("d0")
    assert result("stage")["count"] == 1
    applied = result("apply")
    assert applied["workspaceId"] == opened["workspaceId"] and applied["baselineGeneration"] != generation
    old_generation = ws.baseline_generation
    ws.stage("resource:MetaPoints", "set", {"luaType": "number", "value": 33}, baseline_generation=old_generation)
    ws.apply(baseline_generation=old_generation)
    assert old_generation != ws.baseline_generation
    try:
        ws.detail(f"p:{old_generation}:0/3")
    except HadesSaveValueError as error:
        assert error.code == replies["stale"]["error"]["code"]
    else:
        raise AssertionError("An old occurrence survived Apply")
    fresh = ws.detail(f"p:{ws.baseline_generation}:0")["row"]
    assert result("fresh")["row"] == normalize(fresh, applied["baselineGeneration"])
    assert result("fresh") != result("refresh")
    assert result("fresh-parent")["baselineGeneration"] == applied["baselineGeneration"]
    assert (saves / "Profile1.sav").read_bytes() == original

    # Eight clean documents. Touch doc0 only by physical read; opening doc8
    # must retire doc1, leaving doc0 available with its original generation.
    batch = [open_file(f"doc{i}") for i in range(8)]
    batch += [page("touch", "0/7", doc="doc0"), open_file("doc8"),
              detail("evicted", "0", "doc1"), page("retained", "0/7", doc="doc0")]
    replies = {r["id"]: r for r in run(*batch)}
    assert result("touch") == result("retained")
    assert replies["evicted"]["error"]["code"] == "invalid_request"
    check_header_fields(home, saves, request, run)
    check_structural(home, saves, request, run)
    print("Hades Swift Save: physical detail, nested owner pages, baseline rotation and MRU verified")


def check_header_fields(home, saves, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, service = environment(home / "headers", running=True)
    raw = build_save(state={"GameState": {"CompletedRunsCache": 2, "AccumulatedMetaPointsCache": 40,
                                          "SpentShrinePointsCache": 3, "Flags": {"HardMode": True}}})
    previous = build_save(333)
    for folder in (saves, oracle):
        (folder / "Profile1.sav").write_bytes(raw)
        (folder / "Profile2.sav").write_bytes(previous)

    def edit(tag, op, **kw):
        return request(tag, "save_editor_" + op, workspaceId="$open", baselineGeneration="$open", **kw)

    def set_field(tag, key, value):
        return edit(tag, "stage", entryId=key, operation="set", value=save_values.typed(value))

    opened = request("open", "save_editor_open", source=source, target=target)
    labels = "h:notable_lua_data"
    original = [(1, "SwordWeapon"), (2, b"Trait\xfe".decode("utf-8", "surrogateescape"))]
    mixed = [(1, "é"), (2, "e\u0301"), (3, ""), (4, b"\xff\x00".decode("utf-8", "surrogateescape"))]
    timestamp = str(0x0102030405060708)
    batch = [set_field("formatted", "h:timestamp", "00" + timestamp), set_field("same", "h:timestamp", timestamp),
             set_field("signed", "h:easy_mode", -0.0), set_field("clear", "h:easy_mode", 0),
             set_field("fullwidth", "h:timestamp", "１２３"), set_field("stamp", "h:timestamp", str(2**64 - 1)),
             set_field("runs", "h:completed_runs", 2**32 - 1), set_field("mode", "h:easy_mode", 255), set_field("hard", "h:hard_mode", 0),
             set_field("meta", "h:accumulated_meta_points", 2**31), set_field("heat", "h:active_shrine_points", 99),
             set_field("where", "h:location", b"\xef\xbb\xbf\x00\xff".decode("utf-8", "surrogateescape")),
             set_field("map", "h:map_name", "é"), set_field("next", "h:next_map_name", "e\u0301"),
             set_field("differentShape", labels, LuaTable(0, 2, original)),
             set_field("sameLabels", labels, LuaTable(2, 0, original)),
             set_field("empty", labels, LuaTable()), edit("undo", "unstage", entryId=labels),
             set_field("mixed", labels, LuaTable(4, 0, mixed)),
             edit("cn", "review", language="zh-CN")]
    invalid = [set_field("badStamp", "h:timestamp", str(2**64)), set_field("numeric", "h:timestamp", 12),
               set_field("badMode", "h:hard_mode", 256), set_field("negative", "h:completed_runs", -1),
               set_field("tooBig", "h:active_shrine_points", 2**32), set_field("labels", "h:notable_lua_data", "not a list"),
               set_field("bool", "h:easy_mode", True), set_field("fraction", "h:completed_runs", 2.5),
               set_field("oversize", "h:map_name", "x" * 16384)]
    invalid += [set_field("labels" + str(i), labels, LuaTable(len(entries), 0, entries))
                for i, entries in enumerate(([(1, "x"), (1, "y")], [(1, "x"), (3, "y")],
                                             [(2, "x"), (1, "y")], [(True, "x")], [(1, 2)], [(1, "x" * 16384)]))]
    invalid += [edit("badCounts", "stage", entryId=labels, operation="set",
                     value=dict(save_values.typed(LuaTable(4, 0, mixed)), hashSize=1))]
    loaded, *replies = run(opened, *batch, *invalid, edit("retained", "review"), edit("write", "apply"),
                           set_field("stale", "h:timestamp", "1"))
    ws = HadesSaveWorkspace.open(service, source=source, target=target)
    actual = {reply["id"]: reply for reply in replies}
    compare_stored_rows(ws, loaded, batch, actual)
    assert all(not actual[item["id"]]["ok"] for item in invalid)
    assert actual["stale"]["error"]["code"] == "stale_baseline"
    assert actual["retained"]["result"] == actual["mixed"]["result"]
    ws.apply(baseline_generation=ws.baseline_generation)
    assert (saves / "Profile2.sav").read_bytes() == (oracle / "Profile2.sav").read_bytes()
    assert (saves / "Profile1.sav").read_bytes() == raw
    applied = actual["write"]["result"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 10
    sid = applied["previousSnapshotId"]
    restore, = run(request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert restore["result"]["operation"]["restored"] and (saves / "Profile2.sav").read_bytes() == previous

    # Matching explicit and physical writes retain both intents, but only
    # implicit projections belong in effects. Returning to baseline withdraws one.
    batch, conflicts = [], set()
    for name, suffix, value, original in (("completed_runs", "1", 7, 2), ("accumulated_meta_points", "3", 8, 40),
                                          ("active_shrine_points", "5", 9, 3), ("hard_mode", "7/1", False, 1)):
        cache, field = "p:$open:0/1/" + suffix, "h:" + name
        batch += [set_field(name + "first", field, 14), set_field(name + "badCache", cache, value),
                  set_field(name + "remove", field, original), set_field(name + "cache", cache, value),
                  set_field(name + "badField", field, 14), set_field(name + "both", field, int(value)),
                  set_field(name + "implicit", field, original)]
        conflicts.update((name + "badCache", name + "badField"))
    loaded, *replies = run(opened, *batch)
    actual = {reply["id"]: reply for reply in replies}
    assert all(actual[tag]["error"]["presentation"].endswith("headerConflict") for tag in conflicts)
    ws = HadesSaveWorkspace.open(service, source=source, target=target)
    compare_stored_rows(ws, loaded, [item for item in batch if item["id"] not in conflicts], actual)
    assert (saves / "Profile2.sav").read_bytes() == previous
    print("Hades Swift Save: all ten SGB1 fields, explicit/projected conflicts, hot Apply and restore verified")


def check_structural(home, saves, request, run):
    # A removed pair and root shift later tokens. Review must still refer to
    # the original occurrences, including the owner of the exposed cache.
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, service = environment(home / "structural", running=True)
    game = Entries([("discard", 6), ("Resources", {"MetaPoints": 5, "GiftPoints": 8}),
                    ("CompletedRunsCache", 17), ("CompletedRunsCache", 2), ("more", [1, 2]),
                    ("Flags", {"HardMode": False}), ("Flags", {}), ("Other", None)])
    raw = build_save(state={"GameState": game}, extra=(False, {"raw": "old"}, b"\xff"))
    previous = build_save(333)
    for folder in (saves, oracle):
        (folder / "Profile1.sav").write_bytes(raw)
        (folder / "Profile2.sav").write_bytes(previous)

    def edit(label, op, **params):
        return request(label, "save_editor_" + op, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, path, op, value=None):
        return edit(label, "stage", entryId="p:$open:" + path, operation=op, value=value)

    typed = save_values.typed
    pair = {"key": typed("\udcff"), "value": typed(LuaTable(1, 1, [(1, -0.0), ("x", "e\u0301")]))}
    logical = "resource:MetaPoints"
    batch = [
        stage("removePair", "0/1/0", "unset"), stage("exposeCache", "0/1/7", "unset"),
        # Renaming the last Flags exposes HardMode without an edited cache leaf.
        stage("exposeMode", "0/1/12", "set", typed("OldFlags")),
        # A renamed nil owner is filled at its original index by the paired writes.
        stage("renameNil", "0/1/14", "set", typed("MetaUpgradesUnlocked")),
        edit("mirror", "stage", entryId="mirror:1", operation="set", value=typed(True)),
        stage("rename", "0/1/3/2", "set", typed("Extra")), stage("physical", "0/1/3/1", "set", typed(19)),
        edit("semantic", "stage", entryId=logical, operation="set", value=typed(19)),
        stage("removeRoot", "1", "unset"), stage("shifted", "2/1", "set", typed(-0.0)),
        stage("append", "0/1/9", "append", pair), edit("undo", "unstage", entryId="p:$open:0/1/9"),
        stage("again", "0/1/9", "append", pair), edit("cn", "review", language="zh-CN"),
    ]
    denied = [
        stage("alias", "0/1/3/1", "set", typed(20)), stage("paired", "0/1/3/3", "unset"),
        stage("ancestor", "0/1", "append", pair), stage("badKey", "0/1/9", "append", dict(pair, key=typed(None))),
        stage("main", "0", "unset"), edit("header", "stage", entryId="h:completed_runs", operation="set", value=typed(9)),
    ]
    drafts = [logical, "p:$open:2/1", "resource:GiftPoints", "h:map_name", "resource:unknown"]
    apply = edit("apply", "apply", draftEntryIds=drafts)
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target), *batch, *denied,
                           edit("kept", "review", language="zh-CN"), apply, apply, stage("stale", "2/1", "unset"))
    actual = {r["id"]: r for r in replies}
    ws = HadesSaveWorkspace.open(service, source=source, target=target)
    compare_stored_rows(ws, opened, batch, actual)
    assert not [item["id"] for item in denied if actual[item["id"]]["ok"]]
    assert actual["kept"]["result"] == actual["cn"]["result"]
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    result = actual["apply"]["result"]
    expected = ws.apply(baseline_generation=ws.baseline_generation, draft_entry_ids=drafts)
    assert result["verified"] and result["hot"] and result["changeCount"] == expected["changeCount"]
    assert result["continuousDraftEntryIds"] == expected["continuousDraftEntryIds"]
    saved = HadesSaveDocument.load(saves / "Profile2.sav")
    reference = HadesSaveDocument.load(oracle / "Profile2.sav")
    assert saved.header.hard_mode == 0
    assert saved.header == reference.header and encode_lua(saved.lua_values) == encode_lua(reference.lua_values)
    assert (saves / "Profile1.sav").read_bytes() == raw
    restore, = run(request("restore", "core.save.restore", snapshotId=result["previousSnapshotId"], preserveCurrent=True))
    assert restore["result"]["operation"]["restored"] and (saves / "Profile2.sav").read_bytes() == previous
