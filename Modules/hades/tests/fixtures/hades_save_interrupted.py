"""Replay the interrupted hot Apply using only the Swift Save Host and synthetic files."""

import gzip
from hashlib import sha256
import json
from pathlib import Path

from hades_save import Entries, RawNumber, build_save, check_edited_save, roots, sized
from hades_save_evidence import check_results, verified_checkpoint


def check_interrupted_apply(saves, snapshots, request, run):
    evidence = saves.parent / "interrupted-install"
    evidence.mkdir()
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    untouched = [("duplicate", RawNumber("010000000000f07f")), ("duplicate", -0.0)]
    state = {"GameState": Entries([("discard", 1), ("Resources", {"MetaPoints": 12}), *untouched])}
    extra = (b"\x80", False, None)
    original = build_save(state=state, extra=extra)
    initial = {"Profile1.sav": original, "Profile2.sav": build_save(111), "Profile1_Temp.sav": build_save(33),
               "Profile2.v.sav": b"validator", "Profile2.ctrls": b"bindings", "Profile2.sjson": b"settings",
               "activeProfile": b"SGB1" + sized("Profile1"), "Hades.log": b"not a save"}
    newer = {"Profile1.sav": build_save(222), "Profile2.sav": build_save(333),
             "activeProfile": b"SGB1" + sized("Profile2")}
    before = initial | newer

    def read(folder):
        return {path.name: path.read_bytes() for path in folder.iterdir()}

    for name, data in initial.items():
        (saves / name).write_bytes(data)
    for name, data in newer.items():
        (evidence / ("new-" + name)).write_bytes(data)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    first, retry = edit("interrupt", "apply"), edit("retry", "apply")
    rows = run(
        request("open", "save_editor_open", target=target),
        edit("remove", "stage", entryId="p:$open:0/1/0", operation="unset"),
        edit("amount", "stage", entryId="resource:MetaPoints", operation="set",
             value={"luaType": "number", "value": 47}),
        edit("review", "review", language="en"),
        first, first, edit("retained", "review", language="en"),
        request("rolledBack", "core.save.list"), retry, retry, request("listed", "core.save.list"),
        request("reopened", "save_editor_open", target=target),
    )
    for label in ("interrupt", "retry"):
        sent, replay = [reply for reply in rows if reply["id"] == label]
        assert sent == replay, (label, sent, replay)
    actual = {row["id"]: row for row in rows}

    def result(label):
        reply = actual[label]
        assert reply["ok"], reply
        return reply["result"]

    with gzip.open(Path(__file__).with_name("hades_save_interrupted_receipts.json.gz"), "rt", encoding="utf-8") as f:
        old = json.load(f)
    opened = result("open")
    assert opened["source"] == dict(source, kind="currentFile")
    assert opened["sourceSHA256"] == sha256(original).hexdigest()
    assert not actual["interrupt"]["ok"]
    error = actual["interrupt"]["error"]
    assert {key: error[key] for key in old["error"]} == old["error"]
    assert error["diagnostic"] == "Interrupted post-install verification"
    assert set(old["results"]) == {"remove", "amount", "review", "retained"}
    check_results(opened, actual, old["results"])
    assert result("retained") == result("review")
    assert result("retained")["count"] == 2 and result("retained")["baselineGeneration"] == opened["baselineGeneration"]
    assert read(evidence / "rolled-back") == before
    rolled_back = result("rolledBack")
    assert not rolled_back["recoveryPaths"] and len(rolled_back["snapshots"]) == 1

    saved = result("retry")
    assert {key: saved[key] for key in old["apply"]} == old["apply"]
    assert saved["hot"] and saved["verified"] and not saved["runtimeReloaded"]
    assert saved["sourceSHA256"] == sha256(original).hexdigest()
    assert saved["baselineGeneration"] != opened["baselineGeneration"]
    assert saved["previousSnapshotId"] != rolled_back["snapshots"][0]["id"]
    reopened = result("reopened")
    assert reopened["source"] == dict(target, kind="currentFile")
    assert reopened["sourceSHA256"] == saved["installedSHA256"]

    attempted = (evidence / "attempt.sav").read_bytes()
    installed = before | {"Profile2.sav": attempted}
    assert read(saves) == installed
    assert sha256(attempted).hexdigest() == saved["installedSHA256"]
    wanted = {"GameState": Entries([("Resources", {"MetaPoints": 47}), *untouched])}
    check_edited_save(saves / "Profile2.sav", roots(wanted, *extra))
    checkpoint_ids = {saved["previousSnapshotId"], rolled_back["snapshots"][0]["id"]}
    assert {path.parent.name for path in snapshots.glob("*/manifest.json")} == checkpoint_ids
    listed = result("listed")
    assert not listed["recoveryPaths"] and len(listed["snapshots"]) == len(checkpoint_ids)
    assert {row["id"] for row in listed["snapshots"]} == checkpoint_ids
    for snapshot_id in checkpoint_ids:
        archive = verified_checkpoint(snapshots, snapshot_id)
        assert read(archive / "main") == {name: data for name, data in before.items() if name != "Hades.log"}

    restore, reopened = run(
        request("restore", "core.save.restore", snapshotId=saved["previousSnapshotId"], preserveCurrent=True),
        request("reopened", "save_editor_open", target=target),
    )
    assert restore["ok"] and reopened["ok"], (restore, reopened)
    operation = restore["result"]["operation"]
    assert operation["hot"] and operation["restored"] and not restore["result"]["recoveryPaths"]
    assert read(saves) == before
    assert reopened["result"]["sourceSHA256"] == sha256(newer["Profile2.sav"]).hexdigest()
    backup = verified_checkpoint(snapshots, operation["previousSnapshotId"])
    assert read(backup / "main") == {name: data for name, data in installed.items() if name != "Hades.log"}

    # Verify the actual Host error after the restored save is corrupted, not
    # just decoding the file or matching the localization key in source.
    good = newer["Profile2.sav"]
    damaged = good[:4] + bytes([good[4] ^ 1]) + good[5:]
    (saves / "Profile2.sav").write_bytes(damaged)
    (invalid,) = run(request("invalid", "save_editor_open", source=target))
    assert not invalid["ok"], invalid
    error = invalid["error"]
    assert (error["code"], error["presentation"]) == ("save_editor_invalid", "hades.saveEditor.error.checksumMismatch")
    localization = Path(__file__).resolve().parents[2] / "frontend/Presentation/Localization"
    for lang, expected in (("en", "This Hades save file failed checksum verification."),
                           ("zh-CN", "此 Hades 存档文件的校验和不匹配。")):
        strings = json.loads((localization / f"hades.{lang}.json").read_bytes())["entries"]
        assert strings[error["presentation"]] == expected
    assert read(saves) == before | {"Profile2.sav": damaged}
    assert {path.parent.name for path in snapshots.glob("*/manifest.json")} == checkpoint_ids | {
        operation["previousSnapshotId"],
    }
    print("Hades Swift Save: interrupted install, hot retry, checkpoints, restore and bilingual checksum error verified")
