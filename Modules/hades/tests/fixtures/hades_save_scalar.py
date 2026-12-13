"""Differential Host edits of existing physical Hades Hero numbers, on disposable saves."""

import json
import struct

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, RawNumber, build_save, environment


def check_scalar(home, saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    hero = Entries([("Health", 42.5), ("Health", 51.25), ("MaxHealth", 99),
                    ("Note", b"\xff\x81"), ("Future", RawNumber("010000000000f07f")),
                    ("Missing", None), ("Health", True)])
    raw = build_save(state={"CurrentRun": {"Hero": hero}, "GameState": {"Unknown": {"Health": 19}}},
                     extra=(b"\xff", None, RawNumber("0000000000000080")))
    oracle, py_service = environment(home / "scalar", running=True)
    for directory in (oracle, saves):
        (directory / "Profile1.sav").write_bytes(raw)
    destination = saves / "Profile2.sav"
    untouched = {path: path.read_bytes() for path in saves.iterdir()}
    count = len(service.list_state()["snapshots"])
    second = "0/1/1/3"

    def edit(tag, command, doc="open", generation=None, **params):
        return request(tag, "save_editor_" + command, workspaceId="$" + doc,
                       baselineGeneration="$" + (generation or doc), **params)

    def stage(tag, value, path=second, doc="open", generation=None, operation="set"):
        return edit(tag, "stage", doc, generation, entryId="p:$open:" + path, operation=operation,
                    value=value if isinstance(value, dict) else save_values.typed(value))

    apply = edit("apply", "apply", draftEntryIds=["p:stale:0/1/1/1", "resource:GiftPoints"])
    rejected = ("0/1/1/2", "0/1/1/7", "0/1/1/9", "0/1/1/13", "0/1/1/03", "0/3/1/1",
                "0/1/1", "0/1/1/30", "0/1/2/1")
    batch = [
        request("open", "save_editor_open", source=source, target=target),
        request("other", "save_editor_open", source=source),
        edit("page", "query", domain="advanced", parentId="p:$open:0/1/1", language="zh-CN", limit=6),
        edit("detail", "detail", entryId="p:$open:" + second),
        stage("cross", 9, doc="other"), stage("same", 51.25), stage("signed", -0.0),
        stage("decimal", 42),
        stage("hex", {"luaType": "number", "encoding": "ieee754", "value": "0000000000004540"}),
        stage("nan", {"luaType": "number", "encoding": "ieee754", "value": "010000000000f07f"}),
        stage("revert", 51.25), stage("maximum", 112, path="0/1/1/5"),
        edit("remove", "unstage", entryId="p:$open:0/1/1/5"),
        stage("first", 43, path="0/1/1/1"), stage("both", 64),
        edit("mixed", "stage", entryId="resource:MetaPoints", operation="set", value=save_values.typed(33)),
        edit("cancel", "cancel"),
        stage("change", 77.125), stage("repeat", 77.125),
        *[stage(f"reject{i}", 9, path) for i, path in enumerate(rejected)],
        stage("wrong-type", {"luaType": "boolean", "value": True}),
        stage("boolean", {"luaType": "number", "value": True}),
        stage("inexact", {"luaType": "number", "value": 9007199254740993}),
        stage("wide-negative", {"luaType": "number", "value": -(2**64 + 1)}),
        stage("unset", 19, operation="unset"),
        edit("review", "review", language="zh-CN"),
        edit("baseline", "detail", entryId="p:$open:" + second),
        apply, apply, edit("retry", "apply", generation="apply"),
        stage("stale", 3), stage("stale-id", 3, generation="apply"),
        edit("after", "detail", generation="apply", entryId="p:$apply:" + second),
    ]
    replies = run(*batch)
    first_apply, retry_apply = [reply for reply in replies if reply["id"] == "apply"]
    assert first_apply == retry_apply
    by_id = {r["id"]: r for r in replies}
    for name in ("cross", "boolean", "inexact", "wide-negative", "wrong-type", "unset", "retry", "stale", "stale-id",
                 *(f"reject{i}" for i in range(len(rejected)))):
        assert not by_id[name]["ok"], by_id[name]
    assert by_id["stale"]["error"]["code"] == "stale_baseline"
    for name in ("cross", "stale-id", "inexact", "wide-negative", "boolean"):
        assert by_id[name]["error"]["code"] == "save_editor_invalid", by_id[name]
    assert by_id["wide-negative"]["error"]["presentation"] == "hades.saveEditor.error.invalidTypedValue"
    results = {label: reply["result"] for label, reply in by_id.items() if reply["ok"]}
    opened = results["open"]
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    gen = ws.baseline_generation
    owner = "p:" + gen + ":0/1/1"
    identifier = owner + "/3"

    def compare(label, expected):
        # Python also supports deletion and key edits. This slice only offers set on existing values.
        expected = json.loads(json.dumps(expected).replace(gen, opened["baselineGeneration"])
                              .replace(ws.identifier, opened["workspaceId"]))
        for row in expected.get("actions", []) + expected.get("rows", []):
            if row["valueType"] == "number":
                row["operations"] = ["set"]
            else:
                row.update(editable=False, operations=[])
        if "row" in expected:
            expected["row"]["operations"] = ["set"]
        assert results[label] == expected, (label, results[label], expected)

    compare("page", ws.query(domain="advanced", parentId=owner, language="zh-CN", limit=6))
    compare("detail", ws.detail(identifier))
    for tag in ("same", "signed", "decimal", "hex", "nan", "revert", "maximum", "remove", "first", "both", "mixed",
                "cancel", "change", "repeat", "boolean", "inexact", "wide-negative"):
        params = next(req["params"] for req in batch if req["id"] == tag)
        if tag == "cancel":
            compare(tag, ws.cancel(baseline_generation=gen))
        elif tag == "remove":
            compare(tag, ws.unstage(owner + "/5", baseline_generation=gen))
        else:
            entry = params["entryId"].replace("$open", gen)
            try:
                review = ws.stage(entry, "set", params["value"], baseline_generation=gen)
            except ValueError:
                assert tag in ("boolean", "inexact", "wide-negative")
            else:
                compare(tag, review)
    # The exact same number reopens a different Host editor when entered as raw IEEE bytes.
    decimal = results["decimal"]["actions"][0]
    assert decimal["typedValue"] == save_values.typed(42)
    assert results["hex"]["actions"] == [dict(decimal, typedValue={
        "luaType": "number", "encoding": "ieee754", "value": "0000000000004540",
    })]
    compare("review", ws.review("zh-CN"))
    compare("baseline", ws.detail(identifier))
    receipt = ws.apply(baseline_generation=gen, draft_entry_ids=apply["params"]["draftEntryIds"])
    applied = results["apply"]
    assert applied["continuousDraftEntryIds"] == receipt["continuousDraftEntryIds"] == ["resource:GiftPoints"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 1
    assert applied["baselineGeneration"] != opened["baselineGeneration"]
    assert results["after"]["row"]["typedValue"] == save_values.typed(77.125)
    assert len(service.list_state()["snapshots"]) == count + 1
    checkpoint = service.store.load_verified_snapshot(applied["previousSnapshotId"])
    assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == untouched[destination]
    assert all(path.read_bytes() == data for path, data in untouched.items() if path != destination)

    # Compression choices can differ. Check the complete expanded payload against an
    # independent one-token substitution, including NaN bits and trailing Lua roots.
    before = HadesSaveDocument.from_bytes(raw)
    prior = encode_lua(before.lua_values)
    old, new = [b"N" + struct.pack("<d", amount) for amount in (51.25, 77.125)]
    assert prior.count(old) == 1
    for path in (destination, oracle / "Profile2.sav"):
        doc = HadesSaveDocument.load(path)
        assert doc.header == before.header and encode_lua(doc.lua_values) == prior.replace(old, new)
        assert doc.to_bytes() == path.read_bytes()

    # Fresh Host and fresh generation. Revert the same duplicate, preserving all other bytes.
    opened_again, same, changed, restored = run(
        request("open", "save_editor_open", source=target, target=target),
        stage("same", 77.125), stage("change", 51.25), edit("restore", "apply"),
    )
    assert opened_again["result"]["baselineGeneration"] != applied["baselineGeneration"]
    assert same["result"]["count"] == 0 and changed["result"]["count"] == 1
    assert restored["result"]["verified"]
    restored_doc = HadesSaveDocument.load(destination)
    assert restored_doc.header == before.header and encode_lua(restored_doc.lua_values) == prior
    print("Hades Swift Save: exact physical Hero edits, retry and reopen/revert verified")
