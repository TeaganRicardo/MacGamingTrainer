"""Hades hot and detached Save operations against independent historical receipts."""

import hashlib
import json
import os
import shutil
from pathlib import Path

from hades_save import build_save, check_edited_save, root_state, roots, sized
from hades_save_evidence import captured_results, check_receipt, verified_checkpoint


def substitute(value, replacements):
    raw = json.dumps(value)
    for original, token in replacements:
        raw = raw.replace(original, token)
    return json.loads(raw)


def legacy_snapshot(saves, snapshots, manifest):
    snapshot_id = manifest["snapshotId"]
    checkpoint = snapshots / snapshot_id
    for row in manifest["files"]:
        name = row["relativePath"]
        target = checkpoint / "files" / row["rootId"] / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(saves / name, target)
    (checkpoint / "manifest.json").write_text(json.dumps(manifest))
    verified_checkpoint(snapshots, snapshot_id)
    return snapshot_id


def check_backups(saves, snapshots, request, run):
    evidence = captured_results("hades_save_backup_receipts.json.gz")
    files = {
        "activeProfile": b"SGB1" + sized("Profile1"),
        "Profile1.sav": build_save(70),
        "Profile1_Temp.sav": build_save(113),
        "Profile1.v.sav": b"validator",
        "Profile1.ctrls": b"bindings",
        "Profile1.sjson": b"settings",
        "Profile2.sav": build_save(2),
    }
    for name, data in files.items():
        (saves / name).write_bytes(data)
    (saves / "Hades.log").write_bytes(b"unrelated")

    def compare(*batch):
        replies = run(*batch)
        for req, actual in zip(batch, replies, strict=True):
            expected = evidence["replies"][req["id"]]
            stable = actual
            if req["id"] == "list":
                row, = actual["result"]["snapshots"]
                assert Path(row["path"]).resolve() == (snapshots / row["id"]).resolve()
                assert row["id"] == sid and row["createdAtNs"].isdigit()
                stable = substitute(actual, (
                    (row["path"], "$path"), (sid, "$snapshot"), (row["createdAt"], "$time"),
                    (row["createdAtNs"], "$tick"), (row["createdAt"][:16].replace("T", " "), "$minute"),
                ))
                # Core added these fields after the receipts were captured.
                assert stable["result"].pop("leftovers") == []
                usage = stable["result"]["storageUsage"]
                for field in ("interruptedCount", "interruptedBytes", "unknownInterruptedSizes"):
                    assert usage.pop(field) == 0
            assert stable == expected, (req["id"], actual)
        return replies

    # The validator, not the timestamp of the recovery copy, selects the active document.
    stamp = 1_700_000_000_000_000_000
    os.utime(saves / "Profile1.sav", ns=(stamp, stamp))
    os.utime(saves / "Profile1_Temp.sav", ns=(stamp + 2, stamp + 2))
    validator = saves / "Profile1.v.sav"

    def check_default_open(name, **params):
        opened, = run(request("open-default", "save_editor_open", **params))
        assert opened["ok"], opened
        selection = {"kind": "currentFile", "rootId": "main", "relativePath": name}
        assert opened["result"]["source"] == selection
        assert opened["result"]["sourceSHA256"] == hashlib.sha256(files[name]).hexdigest()

    for delta, expected in ((-1, "Profile1.sav"), (0, "Profile1.sav"), (1, "Profile1_Temp.sav")):
        os.utime(validator, ns=(stamp, stamp + delta))
        live, = compare(request(f"source-{delta}"))
        assert live["result"]["defaultSource"]["relativePath"] == expected, (delta, live)
        check_default_open(expected)

    validator.unlink()
    no_validator, = run(request("no-validator"))
    assert no_validator["ok"], no_validator
    listing = no_validator["result"]
    assert listing["defaultSource"] == {"rootId": "main", "relativePath": "Profile1.sav"}
    assert {row["relativePath"] for row in listing["sources"]} == {"Profile1.sav", "Profile1_Temp.sav", "Profile2.sav"}
    assert (saves / "activeProfile").read_bytes() == files["activeProfile"]
    check_default_open("Profile1.sav")
    validator.write_bytes(files[validator.name])
    os.utime(validator, ns=(stamp, stamp + 1))
    check_default_open("Profile1.sav", source={"rootId": "main", "relativePath": "Profile1.sav"})

    backup = request("backup", "core.save.backup")
    receipt, replay = run(backup, backup)
    assert receipt == replay and receipt["ok"], receipt
    snapshot = receipt["result"]["operation"]
    assert snapshot["hot"] and snapshot["localizedPresentation"]["en"]["details"] == ["Save Slot 1"]
    sid = snapshot["id"]
    inventory, listing = compare(request("live"), request("list", "core.save.list"))
    selected = inventory["result"]["defaultSource"]
    assert selected == {"rootId": "main", "relativePath": "Profile1_Temp.sav"}
    assert len(listing["result"]["snapshots"]) == 1
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile2"))
    (saves / "Profile2.sav").write_bytes(build_save(22))
    (saves / "Profile3.sav").write_bytes(build_save(3))
    current, archived = compare(request("current"), request("from_backup", snapshotId=sid))
    assert current["result"]["defaultSource"]["relativePath"] == "Profile2.sav"
    assert archived["result"]["defaultSource"] == selected
    assert archived["result"]["targets"] == current["result"]["sources"] != archived["result"]["sources"]
    old = legacy_snapshot(saves, snapshots, evidence["manifests"]["old"])
    compare(request("from_python", snapshotId=old))
    restored, = run(request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert restored["ok"], restored
    operation = restored["result"]["operation"]
    assert operation["restored"] and operation["hot"] and operation["snapshotId"] == sid
    assert {name: (saves / name).read_bytes() for name in files} == files
    assert not (saves / "Profile3.sav").exists() and (saves / "Hades.log").read_bytes() == b"unrelated"
    checkpoint = verified_checkpoint(snapshots, operation["previousSnapshotId"])
    assert (checkpoint / "main/Profile2.sav").read_bytes() == build_save(22)
    check_restored_selection(request, run, operation["previousSnapshotId"], evidence["selectors"])
    assert {name: (saves / name).read_bytes() for name in files} == files
    assert not (saves / "Profile3.sav").exists()
    (saves / "activeProfile").unlink()
    no_marker, = compare(request("no_marker"))
    assert no_marker["result"]["defaultSource"] is None
    unmarked = legacy_snapshot(saves, snapshots, evidence["manifests"]["unmarked"])
    (saves / "activeProfile").write_bytes(files["activeProfile"])
    no_default, = compare(request("unmarked_backup", snapshotId=unmarked))
    assert no_default["result"]["defaultSource"] is None
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile99"))
    missing, = compare(request("absent_slot"))
    assert missing["result"]["defaultSource"] is None
    # Open the active checkpoint by default, just as the picker does. Apply
    # must change its Darkness only and retain both original files in backup.
    (saves / "activeProfile").write_bytes(files["activeProfile"])
    opened, staged, applied = run(
        request("resume", "save_editor_open", target=selected),
        request("edit", "save_editor_stage", workspaceId="$resume", baselineGeneration="$resume",
                entryId="resource:MetaPoints", operation="set", value={"luaType": "number", "value": 120}),
        request("apply", "save_editor_apply", workspaceId="$resume", baselineGeneration="$resume"),
    )
    assert opened["result"]["source"] == dict(selected, kind="currentFile")
    assert staged["result"]["actions"][0]["before"] == "113"
    receipt = applied["result"]
    assert receipt["verified"] and receipt["target"] == selected
    check_edited_save(saves / "Profile1_Temp.sav", roots(root_state(120)))
    assert (saves / "Profile1.sav").read_bytes() == files["Profile1.sav"]
    checkpoint = verified_checkpoint(snapshots, receipt["previousSnapshotId"])
    for name in ("Profile1.sav", "Profile1_Temp.sav"):
        assert (checkpoint / "main" / name).read_bytes() == files[name]
    backup_path = Path(snapshot["path"]).resolve()
    assert backup_path == (snapshots / sid).resolve()
    (backup_path / "files/main/activeProfile").write_bytes(b"SGB1" + sized("Profile2"))
    corrupt, = run(request("corrupt", snapshotId=sid))
    invalid, = compare(request("invalid", snapshotId=1))
    assert corrupt["error"]["code"] == "snapshot_invalid", corrupt
    assert invalid["error"]["code"] == "save_editor_invalid", invalid
    print("Hades Swift Save: real Host backup, replay, inventory, hot restore and checkpoint verified")
    check_damaged_save(saves, snapshots, request, run)



def check_damaged_save(saves, snapshots, request, run):
    def key(name):
        return {"rootId": "main", "relativePath": name}

    def contents():
        return {file.name: file.read_bytes() for file in saves.iterdir() if file.is_file()}

    def assert_refused(reply, code):
        assert not reply["ok"] and reply["error"]["code"] == code, reply

    source, target = "Profile51.sav", "Profile52.sav"
    intact = build_save(155)
    corrupted = bytearray(build_save(21))
    corrupted[4] ^= 0x40
    future = bytearray(corrupted)
    future[8:12] = (27).to_bytes(4, "little")
    for name, data in ((source, intact), (target, corrupted),
                       ("Profile53.sav", future), ("Profile54.sav", b"truncated container")):
        (saves / name).write_bytes(data)
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile52"))
    baseline = contents()

    def preview(label="plan", *, origin=source, destination=target, **extra):
        return request(label, "save_editor_preview_recovery", source=key(origin), target=key(destination), **extra)

    def confirm(label="confirm", plan="$plan"):
        return request(label, "save_editor_confirm_recovery", confirmationId=plan)

    inventory, = run(request("damage"), stopped=True)
    files = inventory["result"]
    assert files["defaultSource"] is None, files
    src_names = {row["relativePath"] for row in files["sources"]}
    target_names = {row["relativePath"] for row in files["recoveryTargets"]}
    assert source in src_names and not {target, "Profile53.sav", "Profile54.sav"} & src_names
    assert {target, "Profile54.sav"} <= target_names and "Profile53.sav" not in target_names
    issues = {row["relativePath"]: row["code"] for row in files["sourceIssues"]}
    assert {name: issues[name] for name in (target, "Profile53.sav", "Profile54.sav")} == {
        target: "save_checksum_mismatch", "Profile53.sav": "save_unsupported_format",
        "Profile54.sav": "save_invalid_format",
    }, issues

    healthy, unsupported, same, busy_preview, busy_confirm = run(
        preview("healthy", destination="Profile1.sav"), preview("unsupported", destination="Profile53.sav"),
        preview("same", origin=target), preview(), confirm(),
    )
    assert_refused(healthy, "save_target_not_damaged")
    assert_refused(unsupported, "save_unsupported_format")
    assert_refused(same, "invalid_request")
    assert busy_preview["ok"], busy_preview
    assert_refused(busy_confirm, "save_target_running")
    assert contents() == baseline

    standalone, = run(preview("standalone"), stopped=True)
    assert standalone["ok"] and contents() == baseline, standalone
    stale, = run(confirm("stale", standalone["result"]["confirmationId"]), stopped=True)
    assert_refused(stale, "recovery_confirmation_required")

    old, plan, rejected, issued, again = run(
        preview("retired"), preview(), confirm("old", "$retired"), confirm(), confirm("again"), stopped=True
    )
    assert old["ok"] and plan["ok"], (old, plan)
    assert plan["result"]["sourceSHA256"] == hashlib.sha256(intact).hexdigest(), plan
    assert plan["result"]["targetSHA256"] == hashlib.sha256(corrupted).hexdigest(), plan
    assert_refused(rejected, "recovery_confirmation_required")
    assert_refused(again, "recovery_confirmation_required")
    result = issued["result"]
    assert result["recovered"] and result["verified"] and result["installedSHA256"] == plan["result"]["sourceSHA256"]
    assert contents() == dict(baseline, **{target: intact})
    snapshot = verified_checkpoint(snapshots, result["previousSnapshotId"])
    for name in ("activeProfile", source, target, "Profile53.sav", "Profile1_Temp.sav"):
        assert (snapshot / "main" / name).read_bytes() == baseline[name]
    (saves / target).write_bytes(corrupted)
    archived, from_snapshot = run(
        preview(snapshotId=result["previousSnapshotId"]), confirm(), stopped=True
    )
    assert archived["result"]["source"] == dict(key(source), kind="managedBackup",
                                                 snapshotId=result["previousSnapshotId"]), archived
    assert from_snapshot["ok"] and contents() == dict(baseline, **{target: intact}), from_snapshot
    print("Hades Swift recovery: detached live and managed source; corrupt bytes, marker and siblings preserved.")


def check_restored_selection(request, run, previous, expected):
    # The old inventory still names Profile3. It is now an archived source
    # only, never a live destination. The validator remains a backup member.
    removed = {"rootId": "main", "relativePath": "Profile3.sav"}
    validator = dict(removed, relativePath="Profile1.v.sav")
    live = dict(removed, relativePath="Profile2.sav")
    alternate = dict(removed, relativePath="Profile1_Temp.sav")

    def edit(label, op, **params):
        return request(label, "save_editor_" + op, workspaceId="$archived", baselineGeneration="$archived", **params)

    batch = [
        request("gone", "save_editor_open", source=removed),
        request("validator", "save_editor_open", source=validator),
        request("incomplete", "save_editor_open", source={"rootId": "main"}),
        request("carried", "save_editor_open", snapshotId=previous, source=removed, target=removed),
        request("archived", "save_editor_open", snapshotId=previous, source=removed, target=live),
        edit("staged", "stage", entryId="resource:MetaPoints", operation="set", value={"luaType": "number", "value": 48}),
        edit("gone-target", "target", target=removed), edit("validator-target", "target", target=validator),
        edit("absent-target", "target"), edit("confirmed", "target", target=alternate),
    ]
    actual = {reply["id"]: reply for reply in run(*batch)}
    native = actual["archived"]["result"]
    assert native["source"] == dict(removed, kind="managedBackup", snapshotId=previous)
    matches = (
        (previous, "$previous"), (native["workspaceId"], "$workspace"),
        (native["baselineGeneration"], "$generation"),
    )
    assert {req["id"] for req in batch} == expected.keys()
    # The recorded worker reported a vanished live slot as a failed operation.
    expected = dict(expected, gone={"code": "save_not_found", "presentation": "hades.saveEditor.error.sourceMissing"})
    for label, recorded in expected.items():
        reply = actual[label]
        if label in ("archived", "staged", "confirmed"):
            assert reply["ok"], (label, reply)
            stable = substitute(reply["result"], matches)
            if label in ("archived", "confirmed"):
                # The structural planner now advertises retained-draft support
                # on workspace summaries. Assert it separately, retaining the
                # exact historical receipt comparison for every other field.
                assert stable.pop("retainsDrafts") is True, (label, reply)
            check_receipt(stable, recorded, label=label)
        else:
            assert not reply["ok"] and {key: reply["error"][key] for key in recorded} == recorded, (label, reply)
    assert actual["confirmed"]["result"]["review"] == actual["staged"]["result"]
