"""Read-only physical occurrence parity against the real Hades workspace and Host worker."""

from dataclasses import fields
import json

from games.hades.save_workspace import HadesSaveWorkspace
from games.hades.save_document import HadesSaveValueError
from hades_save import Entries, RawNumber, build_save, environment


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

    # Preserve all labels and typed data. No mutation instructions for raw records.
    def readonly(row):
        row.pop("warning")
        row.update(editable=False, operations=[])
        return row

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
        expected = readonly(ws.detail(f"p:{ws.baseline_generation}:{path}")["row"])
        assert result(f"d{i}")["row"] == normalize(expected, generation), (path, result(f"d{i}"), expected)
    for i, (path, offset, limit) in enumerate(pages):
        expected = ws.query(domain="advanced", parentId=f"p:{ws.baseline_generation}:{path}", offset=offset, limit=limit)
        expected["rows"] = [readonly(row) for row in expected["rows"]]
        assert result(f"p{i}") == normalize(expected, generation), (path, result(f"p{i}"), expected)
    for name in headers:
        expected = readonly(ws.detail(name, language="zh-CN")["row"])
        assert result(name)["row"] == normalize(expected, generation)
    assert result("h:timestamp")["row"]["typedValue"] == {"luaType": "string", "value": str(0x0102030405060708)}
    for i, params in enumerate(searches):
        options = json.loads(json.dumps(params).replace("$open", ws.baseline_generation))
        expected = ws.query(domain="advanced", **options)
        expected["rows"] = [readonly(row) for row in expected["rows"]]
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
    fresh = readonly(ws.detail(f"p:{ws.baseline_generation}:0")["row"])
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
    print("Hades Swift Save: physical detail, nested owner pages, baseline rotation and MRU verified")
