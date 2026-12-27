"""Exact physical Hero edits and retry/reopen receipts from an offline Hades I Save."""

from hashlib import sha256
from math import copysign
import struct

from hades_save import Entries, RawNumber, build_save, check_edited_save, roots
from hades_save_evidence import captured_results, check_results, typed_counter, verified_checkpoint


def check_scalar(saves, snapshots, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    hero = Entries([("Health", 42.5), ("Health", 51.25), ("MaxHealth", 99),
                    ("Note", b"\xff\x81"), ("Future", RawNumber("010000000000f07f")),
                    ("Missing", None), ("Health", True)])
    state = {"CurrentRun": {"Hero": hero}, "GameState": {"Unknown": {"Health": 19}}}
    extra = (b"\xff", None, RawNumber("0000000000000080"))
    prior = roots(state, *extra)
    (saves / "Profile1.sav").write_bytes(build_save(state=state, extra=extra))
    destination = saves / "Profile2.sav"
    destination.write_bytes(build_save(371, "unchanged-before-scalar"))
    untouched = {path: path.read_bytes() for path in saves.iterdir()}
    before_snapshots = {path.parent.name for path in snapshots.glob("*/manifest.json")}
    second = "0/1/1/3"

    def edit(tag, command, doc="open", generation=None, **params):
        return request(tag, "save_editor_" + command, workspaceId="$" + doc,
                       baselineGeneration="$" + (generation or doc), **params)

    def stage(tag, value, path=second, doc="open", generation=None, operation="set"):
        if isinstance(value, dict):
            wire = value
        elif isinstance(value, float) and value == 0 and copysign(1, value) < 0:
            wire = {"luaType": "number", "encoding": "ieee754", "value": "0000000000000080"}
        else:
            wire = typed_counter(value)
        return edit(tag, "stage", doc, generation, entryId="p:$open:" + path, operation=operation, value=wire)

    apply = edit("apply", "apply", draftEntryIds=["p:stale:0/1/1/1", "resource:GiftPoints"])
    rejected = ("0/1/1/03", "0/1/1/30", "0/1/2/1")
    probes = [
        *(stage(f"physical{i}", 9, path) for i, path in enumerate((
            "0/1/1/2", "0/1/1/7", "0/1/1/9", "0/1/1/13", "0/3/1/1"))),
        edit("clearKey", "cancel"), stage("boolean-change", True), stage("unset", 19, operation="unset"), edit("clear", "cancel"),
        stage("replaceTable", 9, "0/1/1"), edit("reset", "cancel"),
    ]
    batch = [
        request("open", "save_editor_open", source=source, target=target),
        request("other", "save_editor_open", source=source),
        *probes, edit("page", "query", domain="advanced", parentId="p:$open:0/1/1", language="zh-CN", limit=6),
        edit("detail", "detail", entryId="p:$open:" + second),
        stage("cross", 9, doc="other"), stage("same", 51.25), stage("signed", -0.0),
        stage("decimal", 42),
        stage("hex", {"luaType": "number", "encoding": "ieee754", "value": "0000000000004540"}),
        stage("nan", {"luaType": "number", "encoding": "ieee754", "value": "010000000000f07f"}),
        stage("revert", 51.25), stage("maximum", 112, path="0/1/1/5"),
        edit("remove", "unstage", entryId="p:$open:0/1/1/5"),
        stage("first", 43, path="0/1/1/1"), stage("both", 64),
        edit("mixed", "stage", entryId="resource:MetaPoints", operation="set", value=typed_counter(33)),
        edit("cancel", "cancel"),
        stage("change", 77.125), stage("repeat", 77.125),
        *[stage(f"reject{i}", 9, path) for i, path in enumerate(rejected)],
        stage("boolean", {"luaType": "number", "value": True}),
        stage("inexact", {"luaType": "number", "value": 9007199254740993}),
        stage("wide-negative", {"luaType": "number", "value": -(2**64 + 1)}),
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
    refused = {"cross", "boolean", "inexact", "wide-negative", "retry", "stale", "stale-id",
               *(f"reject{i}" for i in range(len(rejected)))}
    for name in refused:
        assert not by_id[name]["ok"], by_id[name]
    assert by_id["stale"]["error"]["code"] == "stale_baseline"
    for name in ("cross", "stale-id", "inexact", "wide-negative", "boolean"):
        assert by_id[name]["error"]["code"] == "save_editor_invalid", by_id[name]
    assert by_id["wide-negative"]["error"]["presentation"] == "hades.saveEditor.error.invalidTypedValue"
    results = {label: reply["result"] for label, reply in by_id.items() if reply["ok"]}
    opened = results["open"]
    expected = captured_results("hades_save_scalar_receipts.json.gz")
    assert expected.keys() == {item["id"] for item in batch} - refused - {"open", "other", "apply", "after"}
    check_results(opened, by_id, expected, batch)
    # The exact same number reopens a different Host editor when entered as raw IEEE bytes.
    decimal = results["decimal"]["actions"][0]
    assert decimal["value"] == 42
    assert results["hex"]["actions"] == [dict(decimal, valueType="object", value={
        "luaType": "number", "encoding": "ieee754", "value": "0000000000004540",
    })]
    applied = results["apply"]
    assert applied["continuousDraftEntryIds"] == ["resource:GiftPoints"]
    assert applied["verified"] and applied["hot"] and applied["changeCount"] == 1
    assert applied["baselineGeneration"] != opened["baselineGeneration"]
    assert results["after"]["row"]["value"] == 77.125
    assert applied["installedSHA256"] == sha256(destination.read_bytes()).hexdigest()
    sid = applied["previousSnapshotId"]
    after_snapshots = {path.parent.name for path in snapshots.glob("*/manifest.json")}
    assert after_snapshots == before_snapshots | {sid} and sid not in before_snapshots
    assert (verified_checkpoint(snapshots, sid) / "main/Profile2.sav").read_bytes() == untouched[destination]
    assert all(path.read_bytes() == data for path, data in untouched.items() if path != destination)

    # Only the second Health number changes. This one-token substitution
    # holds every other physical occurrence, NaN bit pattern and extra root fixed.
    old, new = [b"N" + struct.pack("<d", amount) for amount in (51.25, 77.125)]
    assert prior.count(old) == 1
    check_edited_save(destination, prior.replace(old, new))

    # Fresh Host and fresh generation. Revert the same duplicate, preserving all other bytes.
    opened_again, same, changed, restored = run(
        request("open", "save_editor_open", source=target, target=target),
        stage("same", 77.125), stage("change", 51.25), edit("restore", "apply"),
    )
    assert opened_again["result"]["baselineGeneration"] != applied["baselineGeneration"]
    assert same["result"]["count"] == 0 and changed["result"]["count"] == 1
    assert restored["result"]["verified"]
    assert restored["result"]["installedSHA256"] == sha256(destination.read_bytes()).hexdigest()
    check_edited_save(destination, prior)
    # A neighboring integer and a real with the identical rounded bits must
    # not replay a legacy integer stage. The test never applies these drafts.
    def raw_number(value):
        return {"luaType": "number", "value": value}

    exact = stage("wide-replay", raw_number(-(2**64)))
    _, bad, bad_unset, staged, replayed, collided, real_collision = run(
        request("open", "save_editor_open", source=target, target=target),
        stage("wide-inexact", raw_number(-(2**64 + 1))),
        stage("wide-unset", raw_number(-(2**64 + 1)), operation="unset"), exact, exact,
        stage("wide-replay", raw_number(-(2**64 + 1))),
        stage("wide-replay", raw_number(float(-(2**64)))),
    )
    assert bad["error"]["presentation"] == "hades.saveEditor.error.invalidTypedValue"
    assert not bad_unset["ok"] and not bad_unset["error"].get("outcomeUnknown")
    # The shipped Pack validates the supplied typed value before the shared
    # workspace's operation admission. No request is allowed to mutate the file.
    assert (bad_unset["error"]["code"], bad_unset["error"]["presentation"]) == (
        "save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
    )
    assert staged["ok"] and staged == replayed and staged["result"]["count"] == 1
    assert staged["result"]["actions"][0]["value"] == -(2**64)
    assert collided["error"]["code"] == real_collision["error"]["code"] == "duplicate_conflict"
    check_edited_save(destination, prior)
    assert all(path.read_bytes() == data for path, data in untouched.items() if path != destination)
    print("Hades Swift Save: exact physical Hero edits, retry and reopen/revert verified")
