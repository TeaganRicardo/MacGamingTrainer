"""Hades II Save command receipts, owned selections and typed refusals over shipping JSONL."""
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import stage
from headless_worker import WorkerSession


def exercise(worker):
    module = Path(__file__).resolve().parents[1]
    verbs = "inventory open target query detail stage unstage review cancel apply close preview_recovery confirm_recovery".split()
    metadata = {row["name"]: row["timeoutSeconds"] for row in json.loads((module / "commands.json").read_bytes())}
    assert {"save_editor_" + name for name in verbs} <= metadata.keys()
    assert all(metadata["save_editor_" + name] == 30 for name in ("apply", "query", "detail"))
    with TemporaryDirectory(prefix="mgt-hades2-save-commands-") as directory:
        base = Path(directory).resolve()
        stage(base, "record", module)
        src, dst = (base / "saves" / name for name in ("Profile1.sav", "Profile2.sav"))
        original, prior = src.read_bytes(), dst.read_bytes()
        source = {"rootId": "main", "relativePath": src.name}
        target = {"rootId": "main", "relativePath": dst.name}
        manifest = base / "module.json"
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            def send(name, params, *, ok=True):
                reply = session.send({"id": str(len(session.steps)), "command": "save_editor_" + name, "params": params})
                assert reply["ok"] is ok, (name, reply)
                return reply["result" if ok else "error"]

            def identity(result):
                return {k: result[k] for k in ("workspaceId", "baselineGeneration")}

            def refused(name, params, code="invalid_request", presentation=None):
                error = send(name, params, ok=False)
                assert error["code"] == code and (not presentation or error["presentation"] == presentation), (name, error)

            inventory = send("inventory", {})
            assert inventory["defaultSource"] == source and {r["relativePath"] for r in inventory["targets"]} == {src.name, dst.name}
            opened = send("open", {})
            own = identity(opened)
            assert (opened["profile"], opened["relativePath"], opened["target"]) == ("Profile1", src.name, source)
            assert send("target", own | {"target": target})["target"] == target
            page = send("query", own | {"domain": "resources", "search": "moon", "offset": 20, "limit": 50, "path": [], "language": "en"})
            assert (page["domain"], page["offset"], page["limit"], page["items"]) == ("resources", 20, 50, [])
            assert page["baselineGeneration"] == own["baselineGeneration"]
            scene = "HecatePostTrueEnding01"
            found = send("query", own | {"domain": "investigate", "search": "Hecate", "stateFilter": "recorded", "language": "zh-CN"})
            assert (found["offset"], found["limit"]) == (0, 100) and any(row["rawId"] == scene for row in found["items"])
            missing = send("query", own | {"domain": "investigate", "search": scene, "stateFilter": "notRecorded", "language": "en"})
            assert not any(row["rawId"] == scene for row in missing["items"])
            detail = send("detail", own | {"entryId": "investigate:" + scene, "language": "zh-CN"})
            assert (detail["scene"], detail["sourceStatus"], detail["language"]) == (scene, "available", "zh-CN")

            entry = "resource:MetaCurrency"
            mutation = {"entryId": entry, "operation": "set", "value": 500, "language": "en"}
            staged = send("stage", own | mutation)
            assert staged["count"] == 1 and staged["actions"][0]["entryId"] == entry
            assert send("unstage", own | {"entryId": entry})["actionCount"] == 0
            send("stage", own | mutation)
            assert send("review", own | {"language": "zh-CN"})["count"] == 1
            assert send("cancel", own | {"language": "en"})["count"] == 0
            send("stage", own | mutation)
            pending = send("review", own)

            prefix = "hades2.saveEditor.error."
            for baseline in (None, "previous-baseline", False):
                refused("stage", own | mutation | {"baselineGeneration": baseline}, presentation=prefix + "typedLuaConflict")
            for value in (None, 1, "true", [], {}):
                refused("apply", own | {"allowRunning": value})
            for name, params in (
                ("open", {"snapshotId": ""}), ("open", {"source": {"rootId": "main"}}),
                ("open", {"source": source | {"absolutePath": str(src)}}), ("target", own),
                ("target", own | {"target": target, "source": source}),
                ("target", own | {"target": target, "workspaceId": "closed-document"}),
                ("apply", {"workspaceId": False}), ("apply", {}), ("close", {}),
            ):
                refused(name, params)
            for name, params, presentation in (
                ("query", {"domain": "resources", "limit": 0}, "invalidQuery"),
                ("query", {"domain": "resources", "limit": 201}, "invalidQuery"),
                ("query", {"domain": "resources", "search": "x" * 257}, "invalidQuery"),
                ("query", {"domain": "resources", "language": "fr"}, "invalidQuery"),
                ("query", {"domain": "investigate", "stateFilter": "forged"}, "invalidQuery"),
                ("detail", {"entryId": entry}, "invalidQuery"),
                ("stage", {"entryId": "", "operation": "set", "value": 1}, "invalidMutation"),
                ("stage", {"entryId": entry, "operation": "raw", "value": 1}, "invalidMutation"),
                ("stage", mutation | {"language": "fr"}, "invalidQuery"),
                ("unstage", {"entryId": "", "language": "en"}, "invalidMutation"),
                ("unstage", {"entryId": entry, "language": "fr"}, "invalidQuery"),
                ("review", {"language": "fr"}, "invalidQuery"),
            ):
                refused(name, own | params, presentation=prefix + presentation)
            assert send("review", own) == pending
            assert src.read_bytes() == original and dst.read_bytes() == prior

            applied = send("apply", own | {"allowRunning": True})
            assert applied["verified"] and applied["baselineGeneration"] != own["baselineGeneration"]
            assert read_save(dst).roots[0]["GameState"]["Resources"]["MetaCurrency"] == 500 and src.read_bytes() == original
            backup = applied["previousSnapshotId"]
            snapshot = base / "data/saves/snapshots" / backup / "files/main" / dst.name
            assert snapshot.read_bytes() == prior
            assert send("close", {"workspaceId": own["workspaceId"]}) == {"closed": True}
            assert dst.name in {key["relativePath"] for key in send("inventory", {"snapshotId": backup})["sources"]}
            selected = send("open", {"snapshotId": backup, "source": target, "target": source})
            assert selected["source"] == target | {"kind": "managedBackup", "snapshotId": backup}
            assert selected["sourceSHA256"] == hashlib.sha256(prior).hexdigest() and selected["target"] == source
            send("close", identity(selected))

            # The old adapter only refused these native commands. Exercise the real two-step owner.
            refused("preview_recovery", {})
            refused("confirm_recovery", {}, code="recovery_confirmation_required",
                    presentation="host.save.error.recoveryConfirmationRequired")
            refused("preview_recovery", {"source": source, "target": target}, code="save_target_not_damaged")
            damaged = prior[:32]
            dst.write_bytes(damaged)
            preview = send("preview_recovery", {"source": source, "target": target})
            assert dst.read_bytes() == damaged and preview["targetSHA256"] == hashlib.sha256(damaged).hexdigest()
            recovered = send("confirm_recovery", {"confirmationId": preview["confirmationId"]})
            assert recovered["recovered"] and recovered["verified"]
            assert dst.read_bytes() == src.read_bytes() == original
            assert (snapshot.parents[3] / recovered["previousSnapshotId"] / "files/main" / dst.name).read_bytes() == damaged
            refused("confirm_recovery", {"confirmationId": preview["confirmationId"]}, code="recovery_confirmation_required")
        print("hades2_swift_save_thirteen_commands_typed_refusals_and_native_recovery_ok", flush=True)
