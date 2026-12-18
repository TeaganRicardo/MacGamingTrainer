"""Native and Python backups interoperate even when the live and archived active profiles differ."""

from dataclasses import replace
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
from unittest.mock import patch

from core.adapter import GameAdapterContext
from core.protocol import JsonlRequestRouter
from games.hades.adapter import HadesAdapter
from hades_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture

sys.path.insert(0, str(Path(__file__).resolve().parent / "fixtures"))
from hades_save import Entries, RawNumber, build_save, root_state, sized
from hades_save_comparison import environment
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save_browse import check_browse
from hades_save_scalar import check_scalar
from hades_save_mirror import check_mirror
from hades_save_aspects import check_aspects
from hades_save_relationships import check_relationships
from hades_save_narrative import check_narrative
from hades_save_runs import check_runs
from hades_save_balances import check_balances
from hades_save_all import check_all
from hades_save_records import check_records


def check_save_worker(root, manifest, host, binary, fixture, suffix):
    home = root.resolve() / "save-checks"
    launcher = home / suffix
    launcher.parent.mkdir(parents=True)
    shutil.copy2(host, launcher)  # The fixture Host itself is the running target.
    context = GameAdapterContext.from_manifest(manifest, home=home)
    spec = context.save_management
    saves = home / spec.roots[0].path.removeprefix("~/")
    assert saves.is_relative_to(home)
    saves.mkdir(parents=True)
    spec = replace(spec, roots=(replace(spec.roots[0], path=str(saves)),))
    adapter = HadesAdapter(replace(context, save_management=spec), runtime=object(), locate_process=lambda: None)
    router = JsonlRequestRouter(adapter, target_running_probe=lambda: True)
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

    def request(label, command="save_editor_inventory", **params):
        return {"id": label, "command": command, "params": params}

    def run(*batch, stopped=False):
        inputs, output = home / "requests", home / "replies"
        inputs.write_text(json.dumps(batch))
        launch_fixture(
            [str(host if stopped else launcher), FixtureWorker(str(binary)), str(fixture), str(inputs), str(output)],
            check=True, journey="hades.save_provider", budgets=JOURNEY_BUDGETS,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
        )
        return json.loads(output.read_text())["replies"]

    def compare(*batch):
        replies = run(*batch)
        for req, actual in zip(batch, replies, strict=True):
            with patch("logging.exception"):
                expected = router.handle(req)
            if actual["ok"] and req["command"] == "save_editor_inventory":
                annotations = {"sourceIssues": [], "recoveryTargets": []}
                if req["id"] == "absent_slot":
                    annotations["sourceIssues"] = [{"rootId": "main", "relativePath": "Profile99.sav",
                                                    "code": "save_not_found",
                                                    "presentation": "hades.saveEditor.error.sourceMissing"}]
                expected["result"].update(annotations)
            assert actual == expected, (req, actual, expected)
        return replies

    # The validator, not the timestamp of the recovery copy, selects the active document.
    stamp = 1_700_000_000_000_000_000
    os.utime(saves / "Profile1.sav", ns=(stamp, stamp))
    for delta, expected in ((-1, "Profile1.sav"), (0, "Profile1.sav"), (1, "Profile1_Temp.sav")):
        os.utime(saves / "Profile1.v.sav", ns=(stamp, stamp + delta))
        live, = compare(request(f"source-{delta}"))
        assert live["result"]["defaultSource"]["relativePath"] == expected, (delta, live)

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
    old = router.handle(request("python", "core.save.backup"))["result"]["operation"]
    compare(request("from_python", snapshotId=old["id"]))
    restored, = run(request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert restored["ok"], restored
    operation = restored["result"]["operation"]
    assert operation["restored"] and operation["hot"] and operation["snapshotId"] == sid
    assert {name: (saves / name).read_bytes() for name in files} == files
    assert not (saves / "Profile3.sav").exists() and (saves / "Hades.log").read_bytes() == b"unrelated"
    checkpoint = router.save_service.store.load_verified_snapshot(operation["previousSnapshotId"])
    assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == build_save(22)
    check_restored_selection(router, request, run, operation["previousSnapshotId"])
    assert {name: (saves / name).read_bytes() for name in files} == files
    assert not (saves / "Profile3.sav").exists()
    (saves / "activeProfile").unlink()
    no_marker, = compare(request("no_marker"))
    assert no_marker["result"]["defaultSource"] is None
    unmarked = router.handle(request("unmarked", "core.save.backup"))["result"]["operation"]
    (saves / "activeProfile").write_bytes(files["activeProfile"])
    no_default, = compare(request("unmarked_backup", snapshotId=unmarked["id"]))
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
    document = HadesSaveDocument.load(saves / "Profile1_Temp.sav")
    assert document.lua_state["GameState"]["Resources"]["MetaPoints"] == 120
    assert (saves / "Profile1.sav").read_bytes() == files["Profile1.sav"]
    checkpoint = router.save_service.store.load_verified_snapshot(receipt["previousSnapshotId"])
    for name in ("Profile1.sav", "Profile1_Temp.sav"):
        assert (checkpoint["root"] / "files/main" / name).read_bytes() == files[name]
    check_resource_editor(home, saves, router.save_service, request, run)
    check_browse(saves, context.data_dir / "saves/snapshots", request, run)
    check_scalar(saves, context.data_dir / "saves/snapshots", request, run)
    check_mirror(saves, context.data_dir / "saves/snapshots", request, run)
    check_aspects(saves, context.data_dir / "saves/snapshots", request, run)
    check_relationships(saves, context.data_dir / "saves/snapshots", request, run)
    check_narrative(saves, context.data_dir / "saves/snapshots", request, run)
    check_runs(saves, context.data_dir / "saves/snapshots", request, run)
    check_balances(saves, context.data_dir / "saves/snapshots", request, run)
    check_all(saves, request, run)
    check_records(saves, context.data_dir / "saves/snapshots", request, run)
    backup_path = Path(snapshot["path"]).resolve()
    assert backup_path.is_relative_to(home)
    (backup_path / "files/main/activeProfile").write_bytes(b"SGB1" + sized("Profile2"))
    corrupt, = run(request("corrupt", snapshotId=sid))
    invalid, = compare(request("invalid", snapshotId=1))
    assert corrupt["error"]["code"] == "snapshot_invalid", corrupt
    assert invalid["error"]["code"] == "save_editor_invalid", invalid
    print("Hades Swift Save: real Host backup, replay, inventory, hot restore and checkpoint verified")
    check_damaged_save(saves, router.save_service, request, run)



def check_damaged_save(saves, service, request, run):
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
    snapshot = service.store.load_verified_snapshot(result["previousSnapshotId"])
    for name in ("activeProfile", source, target, "Profile53.sav", "Profile1_Temp.sav"):
        assert (snapshot["root"] / "files/main" / name).read_bytes() == baseline[name]
    (saves / target).write_bytes(corrupted)
    archived, from_snapshot = run(
        preview(snapshotId=result["previousSnapshotId"]), confirm(), stopped=True
    )
    assert archived["result"]["source"] == dict(key(source), kind="managedBackup",
                                                 snapshotId=result["previousSnapshotId"]), archived
    assert from_snapshot["ok"] and contents() == dict(baseline, **{target: intact}), from_snapshot
    print("Hades Swift recovery: detached live and managed source; corrupt bytes, marker and siblings preserved.")

def check_restored_selection(router, request, run, previous):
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
    identity = {}
    for req in batch:
        label = req["id"]
        reply = actual[label]
        with patch("logging.exception"):
            expected = router.handle(dict(req, params=req["params"] | identity))
        if label == "archived":
            identity = {key: expected["result"][key] for key in ("workspaceId", "baselineGeneration")}
        if label in ("archived", "staged", "confirmed"):
            for key, value in identity.items():
                expected = json.loads(json.dumps(expected).replace(value, native[key]))
            assert reply == expected, label
        else:
            for key in ("code", "presentation"):
                assert reply["error"][key] == expected["error"][key], (label, reply["error"], expected["error"])
    assert actual["confirmed"]["result"]["review"] == actual["staged"]["result"]


def check_resource_editor(home, saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    state = root_state()
    state["GameState"]["UnknownFutureField"] = Entries([
        ("duplicate", 1), ("duplicate", 2), (1, b"\xff\x00"), (True, RawNumber("010000000000f07f")),
    ])
    original = build_save(state=state, extra=(b"\x80", False, None))
    (saves / "Profile1.sav").write_bytes(original)
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile1"))
    archived, = run(request("archive", "core.save.backup"))
    sid = archived["result"]["operation"]["id"]
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile2"))
    (saves / "Profile1.sav").write_bytes(build_save(91))
    before = {file: file.read_bytes() for file in saves.iterdir()}
    destination = saves / "Profile2.sav"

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
        edit("query", language="zh-CN", domain="resources"),
        edit("detail", entryId="resource:GiftPoints"),
        stage("absent-zero", "Gems", 0), stage("same", "MetaPoints", 12),
        stage("darkness", "MetaPoints", 33), stage("keys", "LockKeys", 9007199254740991),
        ieee("malformed", "not-hex"), ieee("nonfinite", "000000000000f07f"),
        ieee("create", "0000000000000080"), stage("negative", "MetaPoints", -1), stage("boolean", "MetaPoints", True),
        stage("fraction", "MetaPoints", 1.5), stage("overflow", "MetaPoints", 9007199254740992),
        stage("unknown", "UnknownFutureField", 10), edit("review", language="zh-CN"),
        edit("target", baselineGeneration="$open", target=dict(target, relativePath="Profile3.sav")),
        apply, apply, stage("stale", "MetaPoints", 88), edit("close"), dict(edit("review"), id="closed"),
    ]
    replies = run(*batch)
    assert replies[-5] == replies[-4]  # same Apply ID, one write and one checkpoint
    by_id = {r["id"]: r for r in replies}
    for name in ("malformed", "nonfinite", "negative", "boolean", "fraction", "overflow", "unknown", "stale", "closed"):
        assert not by_id[name]["ok"], by_id[name]
    assert by_id["stale"]["error"]["code"] == "stale_baseline"
    assert by_id["target"]["error"]["code"] == "save_editor_invalid"
    results = {k: r["result"] for k, r in by_id.items() if r["ok"]}
    opened = results["open"]
    assert opened["source"] == dict(source, snapshotId=sid, kind="managedBackup")
    assert opened["domains"] == ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history", "advanced"]
    assert opened["target"] == target
    baseline = opened["baselineGeneration"]
    assert results["absent-zero"]["count"] == results["same"]["count"] == 0

    # A different disposable root runs the original workspace. Never mix
    # writers or use the Python editor to repair Swift output.
    py_saves, py_service = environment(home / "oracle", running=True)
    (py_saves / "Profile1.sav").write_bytes(original)
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    def projected(rows):
        normalized = json.loads(json.dumps(rows).replace(ws.baseline_generation, baseline))
        return normalized
    assert results["query"]["rows"] == projected(ws.query(domain="resources", language="zh-CN")["rows"])
    assert results["detail"]["row"] == dict(ws.detail("resource:GiftPoints")["row"], baselineGeneration=baseline)
    for name in ("darkness", "keys", "create"):
        params = next(req["params"] for req in batch if req["id"] == name)
        review = ws.stage(params["entryId"], "set", params["value"], baseline_generation=ws.baseline_generation)
        assert results[name] == dict(review, baselineGeneration=baseline), (results[name], review)
    assert results["review"] == dict(ws.review("zh-CN"), baselineGeneration=baseline)
    receipt = ws.apply(baseline_generation=ws.baseline_generation, draft_entry_ids=drafts)
    assert receipt["verified"]
    applied = results["apply"]
    assert applied["target"] == target  # Failed retarget left the previously selected slot intact.
    assert applied["continuousDraftEntryIds"] == receipt["continuousDraftEntryIds"] == ["resource:GiftPoints"]
    assert applied["applied"] and applied["hot"] and applied["verified"] and applied["changeCount"] == 3
    assert applied["baselineGeneration"] != baseline and opened["sourceSHA256"] == applied["sourceSHA256"]
    previous = service.store.load_verified_snapshot(applied["previousSnapshotId"])
    assert (previous["root"] / "files/main/Profile2.sav").read_bytes() == before[destination]
    assert all(file.read_bytes() == raw for file, raw in before.items() if file != destination)
    native = HadesSaveDocument.load(destination)
    expected = HadesSaveDocument.load(py_saves / "Profile2.sav")
    assert native.header == expected.header == HadesSaveDocument.from_bytes(original).header
    assert encode_lua(native.lua_values) == encode_lua(expected.lua_values)
    # Ambiguous physical owners must never select a convenient first occurrence.
    ambiguous = root_state()
    ambiguous["GameState"]["Resources"] = Entries([
        ("MetaPoints", 9), ("MetaPoints", 11), ("LockKeys", False), ("GiftPoints", 8),
    ])
    for custom in (ambiguous, {"GameState": {"Resources": 9}}, {}):
        raw = build_save(state=custom)
        (saves / "Profile1.sav").write_bytes(raw)
        (py_saves / "Profile1.sav").write_bytes(raw)
        opened, page, preview = run(
            request("open", "save_editor_open", source=source), edit("query", domain="resources"),
            stage("preview", "MetaPoints", 17),
        )
        baseline = opened["result"]["baselineGeneration"]
        ws = HadesSaveWorkspace.open(py_service, source=source)
        assert opened["result"]["target"] is None
        assert page["result"]["rows"] == projected(ws.query(domain="resources")["rows"])
        assert preview["ok"] == (custom == {})
        assert (saves / "Profile1.sav").read_bytes() == raw
    print("Hades Swift Save: verified typed resource drafts, Python byte parity and hot Apply")
