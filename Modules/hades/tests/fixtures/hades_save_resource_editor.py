"""Verify archived Hades I resource edits and physical owner decisions offline."""

from hashlib import sha256
import json

from hades_save import Entries, RawNumber, build_save, check_edited_save, root_state, roots, sized
from hades_save_evidence import captured_results, check_receipt, check_results, verified_checkpoint


def check_resource_editor(saves, snapshots, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    state = root_state()
    state["GameState"]["UnknownFutureField"] = Entries([
        ("duplicate", 1), ("duplicate", 2), (1, b"\xff\x00"), (True, RawNumber("010000000000f07f")),
    ])
    extra = (b"\x80", False, None)
    original = build_save(state=state, extra=extra)
    (saves / "Profile1.sav").write_bytes(original)
    destination = saves / "Profile2.sav"
    destination.write_bytes(build_save(371, "unchanged-before-resource-edit"))
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile1"))
    archived, = run(request("archive", "core.save.backup"))
    sid = archived["result"]["operation"]["id"]
    assert (verified_checkpoint(snapshots, sid) / "main/Profile1.sav").read_bytes() == original
    previous_snapshots = {manifest.parent.name for manifest in snapshots.glob("*/manifest.json")}
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile2"))
    (saves / "Profile1.sav").write_bytes(build_save(91))
    before = {file: file.read_bytes() for file in saves.iterdir()}

    def edit(op, **params):
        return request(op, "save_editor_" + op, workspaceId="$open", **params)

    def stage(label, resource, value):
        return dict(edit("stage", baselineGeneration="$open", entryId="resource:" + resource,
                         operation="set", value={"luaType": "number", "value": value}), id=label)

    def ieee(label, raw):
        req = stage(label, "Gems", raw)
        req["params"]["value"]["encoding"] = "ieee754"
        return req

    drafts = ["resource:GiftPoints", "resource:MetaPoints", "p:old:0/3", "resource:NoSuchBalance"]
    apply = edit("apply", baselineGeneration="$open", draftEntryIds=drafts)
    batch = [
        request("open", "save_editor_open", snapshotId=sid, target=target),
        request("live", "save_editor_open", source=source),
        request("live-before", "save_editor_review", workspaceId="$live"),
        edit("query", language="zh-CN", domain="resources"),
        edit("detail", entryId="resource:GiftPoints"),
        stage("absent-zero", "Gems", 0), stage("same", "MetaPoints", 12),
        stage("darkness", "MetaPoints", 33), stage("keys", "LockKeys", 9007199254740991),
        ieee("malformed", "not-hex"), ieee("nonfinite", "000000000000f07f"),
        ieee("create", "0000000000000080"), stage("negative", "MetaPoints", -1), stage("boolean", "MetaPoints", True),
        stage("fraction", "MetaPoints", 1.5), stage("overflow", "MetaPoints", 9007199254740992),
        stage("unknown", "UnknownFutureField", 10), edit("review", language="zh-CN"),
        request("live-after", "save_editor_review", workspaceId="$live"),
        edit("target", baselineGeneration="$open", target=dict(target, relativePath="Profile3.sav")),
        apply, apply, stage("stale", "MetaPoints", 88), edit("close"), dict(edit("review"), id="closed"),
    ]
    replies = run(*batch)
    assert replies[-5] == replies[-4]  # same Apply ID, one write and one checkpoint
    by_id = {r["id"]: r for r in replies}
    for name in ("malformed", "nonfinite", "negative", "boolean", "fraction", "overflow", "unknown", "stale", "closed"):
        assert not by_id[name]["ok"], by_id[name]
    stale, closed = (by_id[name]["error"] for name in ("stale", "closed"))
    assert (stale["code"], stale["presentation"]) == ("stale_baseline", "host.saveEditor.staleBaseline")
    assert (closed["code"], closed["presentation"]) == ("invalid_request", "host.save.error.workspaceExpired")
    assert "arguments" not in stale and "arguments" not in closed
    assert by_id["target"]["error"]["code"] == "save_editor_invalid"
    results = {k: r["result"] for k, r in by_id.items() if r["ok"]}
    opened = results["open"]
    assert opened["source"] == dict(source, snapshotId=sid, kind="managedBackup")
    assert [item["id"] for item in opened["domains"]] == ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history", "advanced"]
    assert opened["target"] == target
    assert results["live"]["workspaceId"] != opened["workspaceId"]
    assert results["live"]["source"] == dict(source, kind="currentFile")
    assert results["live"]["sourceSHA256"] == sha256(before[saves / "Profile1.sav"]).hexdigest() != opened["sourceSHA256"]
    assert results["live-before"] == results["live-after"] and results["live-after"]["count"] == 0
    baseline = opened["baselineGeneration"]
    assert results["absent-zero"]["count"] == results["same"]["count"] == 0

    expected = captured_results("hades_save_resource_editor_receipts.json.gz")
    snapshot = expected["snapshot"]

    def normalized(result, workspace):
        return json.loads(json.dumps(result).replace(workspace["baselineGeneration"], "$generation")
                          .replace(workspace["workspaceId"], "$workspace"))

    check_receipt(normalized(results["query"]["rows"], opened), snapshot["rows"], domain="resources", language="zh-CN")
    check_receipt(normalized(results["detail"]["row"], opened), snapshot["giftRow"])
    check_results(opened, by_id, snapshot["stages"], batch)
    applied = results["apply"]
    assert applied["target"] == target  # Failed retarget left the previously selected slot intact.
    assert applied["continuousDraftEntryIds"] == ["resource:GiftPoints"]
    assert applied["applied"] and applied["hot"] and applied["verified"] and applied["changeCount"] == 3
    assert applied["baselineGeneration"] != baseline and opened["sourceSHA256"] == applied["sourceSHA256"]
    checkpoint = applied["previousSnapshotId"]
    installed_snapshots = {manifest.parent.name for manifest in snapshots.glob("*/manifest.json")}
    assert installed_snapshots == previous_snapshots | {checkpoint} and checkpoint not in previous_snapshots
    assert (verified_checkpoint(snapshots, checkpoint) / "main/Profile2.sav").read_bytes() == before[destination]
    assert all(file.read_bytes() == raw for file, raw in before.items() if file != destination)
    assert sha256(destination.read_bytes()).hexdigest() == applied["installedSHA256"]
    # This is the archived file's tree, not the newer live source or target.
    # Preserve every opaque value and write the exact negative-zero bits for Gems.
    balances = state["GameState"]["Resources"]
    balances["MetaPoints"] = 33
    balances["LockKeys"] = 9007199254740991
    balances["Gems"] = RawNumber("0000000000000080")
    check_edited_save(destination, roots(state, *extra))

    # Ambiguous physical owners must never select a convenient first occurrence.
    ambiguous = root_state()
    ambiguous["GameState"]["Resources"] = Entries([
        ("MetaPoints", 9), ("MetaPoints", 11), ("LockKeys", False), ("GiftPoints", 8),
    ])
    for case, custom in (
        ("ambiguous", ambiguous), ("malformed-owner", {"GameState": {"Resources": 9}}),
        ("missing-owner", {}),
    ):
        raw = build_save(state=custom)
        (saves / "Profile1.sav").write_bytes(raw)
        opened, page, preview = run(
            request("open", "save_editor_open", source=source), edit("query", domain="resources"),
            stage("preview", "MetaPoints", 17),
        )
        assert opened["result"]["target"] is None
        check_receipt(normalized(page["result"]["rows"], opened["result"]), expected[case], domain="resources", label=case)
        assert preview["ok"] == (case == "missing-owner")
        assert (saves / "Profile1.sav").read_bytes() == raw
    print("Hades Swift Save: verified archived resource drafts, exact saved bytes and hot Apply")
