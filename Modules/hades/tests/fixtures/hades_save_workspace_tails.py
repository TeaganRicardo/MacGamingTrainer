"""Additional Hades I workspace invariants through the offline Save Host."""

from hashlib import sha256
import sys

from hades_save import Entries, build_save, check_edited_save, root_state, roots
from hades_save_evidence import typed_counter, verified_checkpoint
from hades_save_scope_native import SOURCE, TARGET, occurrence
from headless_worker import WorkerSession


def result(reply):
    assert reply["ok"], reply
    return reply["result"]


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
    assert action["typedKey"] == append_key and action["typedValue"] == append_value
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
    # The watchdog's fixture-worker launcher expects the same private process
    # group that BackendProcess provides. Give the headless session one too.
    private_group = "import os, sys; os.setpgid(0, 0); os.execv(sys.argv[1], sys.argv[1:])"
    owned_worker = [sys.executable, "-I", "-S", "-c", private_group, worker, manifest, "--game", "hades"]
    with WorkerSession(owned_worker, home=owned_home, manifest=manifest) as owner:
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
