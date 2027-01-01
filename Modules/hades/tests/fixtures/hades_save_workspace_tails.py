"""Additional Hades I workspace invariants through the offline Save Host."""

from hashlib import sha256
import json
import struct
import sys

from hades_save import Entries, build_save, check_edited_save, container, root_state, roots, sized
from hades_save_evidence import editor_value, typed_counter, verified_checkpoint
from hades_save_scope_native import SOURCE, TARGET, occurrence
from headless_worker import WorkerSession


def result(reply):
    assert reply["ok"], reply
    return reply["result"]


def save_session(worker, manifest, home, *, running=False):
    # Give the watchdog's launcher the private group BackendProcess normally creates.
    private_group = (
        "import os, sys; os.setpgid(0, 0); os.environ['MGT_TEST_HADES_RUNNING'] = sys.argv[1]; "
        "os.execv(sys.argv[2], sys.argv[2:])"
    )
    argv = [sys.executable, "-I", "-S", "-c", private_group, "1" if running else "0",
            worker, manifest, "--game", "hades"]
    protocol = json.loads(manifest.with_name("fixture-hello.json").read_text())["hostProtocolRange"]
    return WorkerSession(argv, home=home, manifest=manifest, protocol_range=protocol)


def check_workspace_tails(saves, snapshots, request, run, *, worker, manifest):
    source, target = (saves / key["relativePath"] for key in (SOURCE, TARGET))
    native = root_state()
    game = native["GameState"]
    original, previous = build_save(state=native), build_save(921)
    source.write_bytes(original)
    target.write_bytes(previous)
    outside = saves.parent / target.name
    sentinel = build_save(781, "outside-selected-save-root")
    outside.write_bytes(sentinel)

    def opened(label="open"):
        return request(label, "save_editor_open", source=SOURCE, target=TARGET)

    def edit(label, command, document="open", **params):
        ref = "$" + document
        return request(label, "save_editor_" + command, workspaceId=ref, baselineGeneration=ref, **params)

    def assign(label, entry, value, document="open"):
        wire = {"luaType": "string", "value": value} if isinstance(value, str) else typed_counter(value)
        return edit(label, "stage", document, entryId=entry, operation="set", value=wire)

    def archive(receipt):
        return verified_checkpoint(snapshots, receipt["previousSnapshotId"]) / "main" / target.name

    append_key, append_value = typed_counter(True), {"luaType": "string", "encoding": "base64", "value": "/wA="}
    appended_table = occurrence(native, "GameState", "UnknownFutureField").replace("$open", "$first")
    replies = {r["id"]: r for r in run(
        opened(),
        edit("outside", "target", target=dict(TARGET, relativePath="../" + target.name)),
        assign("darkness", "resource:MetaPoints", 18),
        assign("rank", "aspectRank:SwordWeapon:2", 3),
        assign("times", occurrence(native, "GameState", "TimesCleared"), 50),
        assign("marker", occurrence(native, "GameState", "UnknownFutureField", "Marker"), "edited-fixed-source"),
        edit("first", "apply"),
        assign("selection", "aspectSelection:SwordWeapon", 1, "first"),
        edit("append", "stage", "first", entryId=appended_table, operation="append",
             value={"key": append_key, "value": append_value}),
        edit("second", "apply", "first"),
    )}
    outside_error = replies["outside"]
    assert not outside_error["ok"] and outside_error["error"]["code"] == "save_editor_invalid", outside_error
    one, two = (result(replies[label]) for label in ("first", "second"))
    action = next(a for a in result(replies["append"])["actions"] if a["operation"] == "append")
    assert action["value"] == {"key": editor_value(append_key), "value": editor_value(append_value)}
    assert result(replies["append"])["count"] == 2
    assert one["source"] == two["source"] == dict(SOURCE, kind="currentFile")
    assert one["target"] == two["target"] == TARGET
    assert one["sourceSHA256"] == two["sourceSHA256"] == sha256(original).hexdigest()
    assert one["verified"] and two["verified"] and one["hot"] and two["hot"]
    assert one["changeCount"] == 4 and two["changeCount"] == 2
    assert archive(one).read_bytes() == previous
    assert sha256(archive(two).read_bytes()).hexdigest() == one["installedSHA256"]
    game["Resources"]["MetaPoints"] = 18
    game["TimesCleared"] = 50
    game["UnknownFutureField"]["Marker"] = "edited-fixed-source"
    game["WeaponUnlocks"]["SwordWeapon"] = {2: 3}
    game["LastWeaponUpgradeData"]["SwordWeapon"] = {"Index": 2}
    game["LastInteractedWeaponUpgrade"] = {"WeaponName": "SwordWeapon", "ItemIndex": 2}
    check_edited_save(archive(two), roots(native))
    game["LastWeaponUpgradeData"]["SwordWeapon"]["Index"] = 1
    game["LastInteractedWeaponUpgrade"]["ItemIndex"] = 1
    game["UnknownFutureField"] = Entries([*game["UnknownFutureField"].items(), (True, b"\xff\x00")])
    check_edited_save(target, roots(native))
    assert source.read_bytes() == original and outside.read_bytes() == sentinel

    left, right = "BackstabMetaUpgrade", "FirstStrikeMetaUpgrade"
    for semantic_first in (False, True):
        test = root_state()
        test["GameState"]["MetaUpgradesUnlocked"] = {left: True, right: False}
        raw, prior = build_save(state=test), build_save(922)
        source.write_bytes(raw)
        target.write_bytes(prior)
        raw_id = occurrence(test, "GameState", "MetaUpgradesUnlocked", left)
        edits = [("mirror:1", True), (raw_id, False)]
        if not semantic_first:
            edits.reverse()
        batch = [opened(), assign("admitted", *edits[0]), assign("refused", *edits[1]),
                 edit("retained", "review")]
        if semantic_first:
            match = occurrence(test, "GameState", "MetaUpgradesUnlocked", right)
            batch.append(assign("matching", match, True))
        batch.append(edit("apply", "apply"))
        responses = {r["id"]: r for r in run(*batch)}
        denied = responses["refused"]
        assert not denied["ok"] and denied["error"]["presentation"] == "hades.saveEditor.error.overlappingActions", denied
        pending = result(responses["admitted"])
        assert pending == result(responses["retained"]) and pending["count"] == 1
        if semantic_first:
            assert len(pending["actions"][0]["effects"]) == 1
            assert result(responses["matching"])["count"] == 2
        receipt = result(responses["apply"])
        assert receipt["verified"] and archive(receipt).read_bytes() == prior
        test["GameState"]["MetaUpgradesUnlocked"] = {left: semantic_first, right: semantic_first}
        check_edited_save(target, roots(test))
        assert source.read_bytes() == raw

    # Keep the originating worker and its dirty workspace alive while the
    # production Host sends the foreign token to another worker and HOME.
    owned_home = saves.parent / "origin-worker"
    owned_saves = owned_home / "saves"
    owned_saves.mkdir(parents=True)
    owner_source = build_save(39, "own-source")
    owner_target = build_save(40, "own-target")
    (owned_saves / source.name).write_bytes(owner_source)
    (owned_saves / target.name).write_bytes(owner_target)
    before_other = (source.read_bytes(), target.read_bytes())
    checkpoint_ids = {path.name for path in snapshots.iterdir()}
    with save_session(worker, manifest, owned_home) as owner:
        session = result(owner.send(opened("owner-open")))
        token = {"workspaceId": session["workspaceId"], "baselineGeneration": session["baselineGeneration"]}
        mutation = {"entryId": "resource:MetaPoints", "operation": "set", "value": typed_counter(77)}
        draft = result(owner.send(request("owner-stage", "save_editor_stage", **token, **mutation)))

        replies = run(
            opened("second-open"),
            request("foreign-review", "save_editor_review", **token),
            request("foreign-stage", "save_editor_stage", **token, **mutation),
            request("local-review", "save_editor_review", workspaceId="$second-open"),
        )
        assert result(replies[0])["workspaceId"] != session["workspaceId"]
        for wrong in replies[1:3]:
            assert not wrong["ok"], wrong
            error = wrong["error"]
            assert (error["code"], error["presentation"]) == ("invalid_request", "host.save.error.workspaceExpired")
            assert "arguments" not in error, error
        assert result(replies[3])["count"] == 0
        assert result(owner.send(request("owner-review", "save_editor_review", **token))) == draft
        assert draft["count"] == 1
    assert (source.read_bytes(), target.read_bytes()) == before_other
    assert (owned_saves / source.name).read_bytes() == owner_source and (owned_saves / target.name).read_bytes() == owner_target
    assert {path.name for path in snapshots.iterdir()} == checkpoint_ids
    print("Hades Swift Save: path rejection, typed append after Apply, both Mirror conflict orders and live worker isolation")
    check_external_mixed_apply(saves.parent / "external-mixed-worker", request, worker, manifest)
    check_duplicate_physical_members(saves, snapshots, request, run)


def check_external_mixed_apply(home, request, worker, manifest):
    saves = home / "saves"
    saves.mkdir(parents=True)
    source, target = (saves / key["relativePath"] for key in (SOURCE, TARGET))
    marker = saves / "activeProfile"
    snapshots = home / "Library/Application Support/MacGamingTrainer/hades/saves/snapshots"
    native = root_state()
    game = native["GameState"]
    original = build_save(state=native)
    source.write_bytes(original)
    target.write_bytes(build_save(920, "target-at-open"))
    target.chmod(0o600)
    marker.write_bytes(b"SGB1" + sized("Profile1"))
    target_first = build_save(999, "external-before-first")
    target_second = build_save(700, "external-before-second")
    marker_value = "edited-fixed-source"
    binary = {"luaType": "string", "encoding": "base64", "value": "/wA="}

    def archive(receipt):
        return verified_checkpoint(snapshots, receipt["previousSnapshotId"]) / "main" / target.name

    def header():
        raw = bytearray(container(b"", compressed=b"")[8:-4])
        struct.pack_into("<I", raw, struct.calcsize("<IQ") + len(sized(b"RoomPreRun\xff")), 6)
        return bytes(raw)

    with save_session(worker, manifest, home, running=True) as session:
        def call(label, command, **params):
            return result(session.send(request(label, "save_editor_" + command, **params)))

        opened = call("open-pinned", "open", source=SOURCE, target=TARGET)
        ref = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}

        def physical(*keys):
            return occurrence(native, *keys).replace("$open", ref["baselineGeneration"])

        for label, key, value in (
            ("balance", "resource:MetaPoints", 18),
            ("mirror", "mirror:1", True),
            ("rank", "aspectRank:SwordWeapon:2", 3),
            ("clears", physical("GameState", "TimesCleared"), 50),
            ("cache", physical("GameState", "CompletedRunsCache"), 6),
            ("gift", physical("GameState", "Gift", "NPC_Nyx_01", "Value"), 4),
            ("dialogue", physical("TextLinesRecord", "NyxFirstMeeting"), False),
            ("marker", physical("GameState", "UnknownFutureField", "Marker"), marker_value),
        ):
            wire = {"luaType": "string", "value": value} if isinstance(value, str) else typed_counter(value)
            call(label, "stage", **ref, entryId=key, operation="set", value=wire)

        marker.write_bytes(b"SGB1" + sized("Profile2"))
        target.write_bytes(target_first)
        first = call("first-mixed-apply", "apply", **ref, allowRunning=True)
        assert first["changeCount"] == 8
        assert first["baselineGeneration"] != ref["baselineGeneration"]
        assert archive(first).read_bytes() == target_first

        game["Resources"]["MetaPoints"] = 18
        game["TimesCleared"], game["CompletedRunsCache"] = 50, 6
        game["UnknownFutureField"]["Marker"] = marker_value
        game["Gift"]["NPC_Nyx_01"]["Value"] = 4
        native["TextLinesRecord"]["NyxFirstMeeting"] = False
        game["MetaUpgradesUnlocked"] = {"BackstabMetaUpgrade": True, "FirstStrikeMetaUpgrade": True}
        game["WeaponUnlocks"]["SwordWeapon"] = {2: 3}
        game["LastWeaponUpgradeData"]["SwordWeapon"] = {"Index": 2}
        game["LastInteractedWeaponUpgrade"] = {"WeaponName": "SwordWeapon", "ItemIndex": 2}
        check_edited_save(target, roots(native), header=header())
        assert first["installedSHA256"] == sha256(target.read_bytes()).hexdigest()

        ref["baselineGeneration"] = first["baselineGeneration"]
        assert call("empty-after-first", "review", **ref)["count"] == 0
        call("next-selection", "stage", **ref, entryId="aspectSelection:SwordWeapon", operation="set",
             value=typed_counter(1))
        drafted = call("next-append", "stage", **ref, entryId=physical("GameState", "UnknownFutureField"),
                       operation="append", value={"key": typed_counter(True), "value": binary})
        action = next(item for item in drafted["actions"] if item["operation"] == "append")
        assert action["value"] == {"key": True, "value": binary}

        target.write_bytes(target_second)
        assert call("review-after-external-write", "review", **ref) == drafted
        assert drafted["count"] == 2 and target.read_bytes() == target_second
        second = call("second-mixed-apply", "apply", **ref, allowRunning=True)
        assert second["changeCount"] == 2 and second["baselineGeneration"] != ref["baselineGeneration"]
        assert archive(second).read_bytes() == target_second
        assert {path.name for path in snapshots.iterdir()} == {first["previousSnapshotId"], second["previousSnapshotId"]}
        for receipt in (first, second):
            assert receipt["workspaceId"] == opened["workspaceId"] and receipt["target"] == TARGET
            assert receipt["source"] == dict(SOURCE, kind="currentFile")
            assert receipt["sourceSHA256"] == opened["sourceSHA256"] == sha256(original).hexdigest()
            assert receipt["applied"] and receipt["verified"] and receipt["hot"] and not receipt["runtimeReloaded"]

        game["LastWeaponUpgradeData"]["SwordWeapon"]["Index"] = 1
        game["LastInteractedWeaponUpgrade"]["ItemIndex"] = 1
        game["UnknownFutureField"] = Entries([*game["UnknownFutureField"].items(), (True, b"\xff\x00")])
        check_edited_save(target, roots(native), header=header())
        assert second["installedSHA256"] == sha256(target.read_bytes()).hexdigest()
        assert source.read_bytes() == original and marker.read_bytes() == b"SGB1" + sized("Profile2")
        assert target.stat().st_mode & 0o777 == 0o600
    print("Hades Swift Save: one pinned workspace preserves both mixed Apply rounds across external target writes")


def check_duplicate_physical_members(saves, snapshots, request, run):
    state = root_state()
    game = state["GameState"]
    game["UnknownFutureField"] = Entries([
        ("Duplicate", 1), ("Duplicate", 2), (True, "bool"), (1, "numeric"), ("Last", 3),
    ])
    game["WeaponUnlocks"] = {"SwordWeapon": Entries([(2, 1), (2, 2), (3, "malformed")])}
    raw, previous = build_save(state=state), build_save(935)
    source, target = (saves / key["relativePath"] for key in (SOURCE, TARGET))
    source.write_bytes(raw)
    target.write_bytes(previous)
    table = occurrence(state, "GameState", "UnknownFutureField").replace("$open", "$duplicate-open")
    opened, equipment, *edits, applied = run(
        request("duplicate-open", "save_editor_open", source=SOURCE, target=TARGET),
        request("duplicate-equipment", "save_editor_query", workspaceId="$duplicate-open", domain="equipment"),
        request("unset-first", "save_editor_stage", workspaceId="$duplicate-open", baselineGeneration="$duplicate-open",
                entryId=table + "/1", operation="unset"),
        request("replace-second", "save_editor_stage", workspaceId="$duplicate-open", baselineGeneration="$duplicate-open",
                entryId=table + "/3", operation="set", value=typed_counter(17)),
        request("replace-binary", "save_editor_stage", workspaceId="$duplicate-open", baselineGeneration="$duplicate-open",
                entryId=table + "/9", operation="set",
                value={"luaType": "string", "encoding": "base64", "value": "/wA="}),
        request("duplicate-apply", "save_editor_apply", workspaceId="$duplicate-open", baselineGeneration="$duplicate-open"),
    )
    assert result(opened)["source"] == dict(SOURCE, kind="currentFile")
    assert not any(row["id"] == "aspectRank:SwordWeapon:2" for row in result(equipment)["rows"])
    assert [result(edit)["count"] for edit in edits] == [1, 2, 3]
    receipt = result(applied)
    assert receipt["verified"] and receipt["hot"] and receipt["changeCount"] == 3
    archive = verified_checkpoint(snapshots, receipt["previousSnapshotId"])
    assert (archive / "main" / target.name).read_bytes() == previous
    game["UnknownFutureField"] = Entries([("Duplicate", 17), (True, "bool"), (1, "numeric"), ("Last", b"\xff\x00")])
    check_edited_save(target, roots(state))
    assert source.read_bytes() == raw
    print("Hades Swift Save: mixed physical removal and edits preserve distinct boolean, numeric and binary entries")
