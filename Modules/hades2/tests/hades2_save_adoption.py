"""Offline Hades II workspace, hot/cold Apply and staged-launch race through the Swift worker."""
from itertools import count
from pathlib import Path
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import stage
from headless_worker import WorkerSession


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-hades2-save-adoption-") as temporary:
        base = Path(temporary).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        manifest = base / "module.json"
        argv = [worker, manifest, "--game", "hades2"]
        home = base / "home"
        source, target = (base / "saves" / name for name in ("Profile1.sav", "Profile2.sav"))
        original_source, original_target = source.read_bytes(), target.read_bytes()
        sequence = count()
        def command(session, name, *, refusal=None, **params):
            reply = session.send({"id": str(next(sequence)), "command": "save_editor_" + name, "params": params})
            if refusal is not None:
                assert not reply["ok"] and reply["error"]["code"] == refusal, (name, reply)
                return reply["error"]
            assert reply["ok"], (name, reply)
            return reply["result"]

        def scope(result):
            return {k: result[k] for k in ("workspaceId", "baselineGeneration")}
        def selection(path):
            return {"rootId": "main", "relativePath": path.name}
        def amount(path):
            return read_save(path).roots[0]["GameState"]["Resources"]["MetaCurrency"]
        def stage_amount(owner, new):
            return command(session, "stage", **owner, entryId="resource:MetaCurrency",
                           operation="set", value=new, language="en")

        with WorkerSession(argv, home=home, manifest=manifest) as session:
            # A default open selects and edits the same active slot.
            opened = command(session, "open")
            assert opened["source"]["relativePath"] == opened["target"]["relativePath"] == source.name
            own = scope(opened)
            stage_amount(own, 345)
            receipt = command(session, "apply", **own)
            assert receipt["verified"] and amount(source) == 345
            assert target.read_bytes() == original_target
            command(session, "close", **scope(receipt))
            source.write_bytes(original_source)

            own = scope(command(session, "open", source=selection(source), target=selection(target)))
            running = base / ".target-running"
            running.touch()
            def applied(hot):
                nonlocal own
                result = command(session, "apply", **own)
                assert result["applied"] and result["verified"] and result["hot"] is hot and not result["runtimeReloaded"]
                assert result["baselineGeneration"] != own["baselineGeneration"]
                own = scope(result)
                assert source.read_bytes() == original_source
                return result

            def retained(expected):
                assert target.read_bytes() == expected
                review = command(session, "review", **own)
                assert review["count"] == 1 and review["baselineGeneration"] == own["baselineGeneration"]

            stage_amount(own, 30)
            command(session, "apply", **own, allowRunning=False, refusal="save_target_running")
            retained(original_target)
            for invalid in (None, 1, "true", [], {}):
                command(session, "apply", **own, allowRunning=invalid, refusal="invalid_request")
                retained(original_target)
            result = applied(True)
            backup = base / "data/saves/snapshots" / result["previousSnapshotId"] / "files/main/Profile2.sav"
            assert backup.read_bytes() == original_target and amount(target) == 30
            stage_amount(own, 31)
            applied(True)
            assert amount(target) == 31
            running.unlink()
            stage_amount(own, 29)
            applied(False)
            assert amount(target) == 29
            installed = target.read_bytes()
            stage_amount(own, 32)
            (base / ".launch-after-staging").touch()
            command(session, "apply", **own, refusal="save_target_running")
            assert running.is_file(), "the refusal was not after the staged replacement"
            retained(installed)
            applied(True)
            assert amount(target) == 32
            command(session, "close", **own)

            # The shipping limit is eight. A ninth open cannot evict any dirty draft.
            workspaces = []
            for index in range(8):
                owner = scope(command(session, "open", source=selection(source), target=selection(target)))
                stage_amount(owner, 100 + index)
                workspaces.append(owner)
            error = command(session, "open", source=selection(source), refusal="workspace_limit")
            assert error["presentation"] == "host.save.error.workspaceLimit"
            for owner in workspaces:
                assert command(session, "review", **owner)["count"] == 1
            command(session, "close", **workspaces[0])
            assert command(session, "review", **workspaces[0], refusal="invalid_request")["presentation"] == "host.save.error.workspaceExpired"
            command(session, "open", source=selection(source))
        # Production binds the service once per worker, so a new binding has no old workspaces.
        with WorkerSession(argv, home=home, manifest=manifest) as session:
            for owner in workspaces[1:]:
                error = command(session, "review", **owner, refusal="invalid_request")
                assert error["presentation"] == "host.save.error.workspaceExpired"
        assert source.read_bytes() == original_source and amount(target) == 32
        print("hades2_swift_save_adoption_dirty_hot_cold_staged_race_ok", flush=True)
