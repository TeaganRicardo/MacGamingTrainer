"""Opt-in Hades II Swift → pre-switch Python → Swift data rollback (macOS)."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
DATA = "Library/Application Support/MacGamingTrainer/hades2"
SAVES = "Library/Application Support/Supergiant Games/Hades II"
LEGACY_RUNTIME_CALL = "legacy-runtime-call"
NEW_CHORD = {"invincibility": {"keyCode": 2, "modifiers": 256, "keyLabel": "D"}}
OLD_CHORD = {"invincibility": {"keyCode": 1, "modifiers": 256, "keyLabel": "S"}}


def previous_worker():
    """Use only the pre-switch checkout in this process; no live transport."""
    from unittest.mock import patch

    home = Path.home()
    old = Path(os.environ["MGT_PREVIOUS_SOURCE"])
    sys.path[:0] = [str(old / "Backend"), str(old / "Modules/hades2/tests")]
    from core import server
    from core.target_probe import LocatedTarget
    from games.hades2.adapter import Hades2Adapter
    from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context
    from hades2_resident_session_fakes import FakeResidentSession

    def unexpected_runtime_call(*_args, **_kwargs):
        # Record the call even if the server catches the error or the Host terminates it.
        (home / LEGACY_RUNTIME_CALL).touch()
        raise AssertionError("Legacy worker attempted a runtime call during offline rollback")

    class OfflineSession(FakeResidentSession):
        attach = catalog = _reply = unexpected_runtime_call

    class OfflineClock(FakeTimeWarpController):
        current_speed = set_speed = reset = unexpected_runtime_call

    session = OfflineSession()
    session.detach()
    clock = OfflineClock()
    adapter = Hades2Adapter(context=hades2_adapter_context(home), resident_session=session,
                            time_warp_controller=clock, game_path=home / "Absent.app", identity=lambda _: None)
    target = LocatedTarget(4242, home / "Fixture.app/Contents/MacOS/Hades II", home / "Fixture.app")
    router = server.JsonlRequestRouter
    with (patch.object(server, "create_adapter", return_value=adapter),
          patch.object(server, "JsonlRequestRouter", lambda a: router(a, target_running_probe=lambda: False)),
          patch("games.hades2.adapter.locate_target", return_value=target)):
        server.main()


def save(amount):
    from games.hades2.save_document import Hades2SaveDocument, Hades2SaveHeader, LuaTable

    def table(**fields):
        return LuaTable(0, len(fields), list(fields.items()))

    game = table(Resources=table(MetaCurrency=float(amount)), GameplayTime=100.0,
                 TotalTime=200.0, TotalRequiredEnemyKills=300.0, UnknownFutureField="keep")
    header = Hades2SaveHeader(18, 0, amount, "Crossroads", 12, 34, 5, 20, 7, 0, 0,
                              ("GameState", "CurrentRun"), "Hub_Main", "F_Opening01")
    return Hades2SaveDocument(header, [table(GameState=game, CurrentRun=table())]).to_bytes()


def journey(staged, previous, outcome):
    from macos_fixture_policy import FixtureWorker, launch_fixture
    from hades2_session_contract import run

    home = staged / outcome
    home.mkdir()
    for name in ("worker", "host"):
        (home / name).symlink_to(staged / name)
    for name in ("module.json", "ui_terminology.json"):
        shutil.copyfile(staged / name, home / name)
    # Only a synthetic process listing and bundle identity; no game is launched.
    contents = home / "Fixture.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "MacOS/Hades II").touch()
    manifest = json.loads((home / "module.json").read_bytes())
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": manifest["targetApplication"]["bundleIdentifier"],
        "CFBundleExecutable": "Hades II",
    }))
    directory = home / DATA
    directory.mkdir(parents=True)
    saves = home / SAVES
    saves.mkdir(parents=True)
    (saves / "activeProfile").write_bytes(b"SGB1\x08\0\0\0Profile2")
    for name, value in (("Profile1.sav", 10), ("Profile2.sav", 20), ("Profile2_Temp.sav", 30)):
        (saves / name).write_bytes(save(value))
    marker = saves / "Profile2.v.sav"
    marker.write_bytes(b"marker")
    stamp = 1_700_000_000_000_000_000
    os.utime(saves / "Profile2.sav", ns=(stamp, stamp))
    os.utime(marker, ns=(stamp + 1, stamp + 1))
    receipt = {"applied": True, "requestId": "prior", "actionOutcome": "completed"} if outcome == "confirmed" else None
    row = dict(method="set_resource", requestId="prior", outcome=outcome)
    journal = directory / "runtime-recovery.json"
    journal.write_text(json.dumps(dict(schemaVersion=1, pid=4242, identity="birth-A",
                                       requests=[dict(row, id="event", receipt=receipt)])))
    baseline = {file: file.read_bytes() for file in saves.iterdir()}
    record = journal.read_bytes()
    slot = {"rootId": "main", "relativePath": "Profile2_Temp.sav"}
    target_hash = hashlib.sha256(baseline[saves / slot["relativePath"]]).hexdigest()
    for phase in ("new", "old", "return"):
        items = []

        def add(command, **params):
            items.append(dict(command=command, id=str(len(items)), params=params))

        if phase == "new":
            add("set_desired", feature="infiniteMoney", value=True)
            add("save_profile", name="新版", shortcuts=NEW_CHORD)
        else:
            add("reload_preferences")
            # Flip the current value before loading, so a no-op load cannot pass.
            add("set_desired", feature="infiniteMoney", value=phase == "return")
            add("load_profile", name="新版" if phase == "old" else "旧版")
            if phase == "old":
                add("set_desired", feature="infiniteMoney", value=False)
                add("save_profile", name="旧版", shortcuts=OLD_CHORD)
        add("list_profiles")
        add("save_editor_inventory")
        add("save_editor_open", source=slot, target=slot)
        add("observe_status")
        (home / "requests.json").write_text(json.dumps(items))
        if phase == "old":
            launch_fixture([str(home / "host"), FixtureWorker(sys.executable), str(Path(__file__).resolve()),
                            str(home), "python"], env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                                                          MGT_PREVIOUS_SOURCE=str(previous)),
                           journey="hades2.rollback.old", provisional=True, check=True, capture_output=True)
            assert not (home / LEGACY_RUNTIME_CALL).exists(), "Legacy worker attempted an offline runtime call"
            replies = json.loads((home / "python.json").read_bytes())
        else:
            (home / "scans.json").write_text(json.dumps([{"4242": str(home / "Fixture.app")}]))
            replies = run(home, "swift", journey="hades2.rollback.swift")
        assert [r["id"] for r in replies] == [item["id"] for item in items]
        for item, r in zip(items, replies, strict=True):
            assert r["ok"], (phase, item, r)
        assert journal.read_bytes() == record
        assert {file: file.read_bytes() for file in saves.iterdir()} == baseline
        results = [reply["result"] for reply in replies]
        profiles, inventory, opened, observed = results[-4:]
        if phase == "new":
            assert results[0]["infiniteMoney"] is True
        else:
            desired = phase == "old"
            assert results[0]["infiniteMoney"] is desired
            assert results[1]["infiniteMoney"] is not desired
            assert results[2]["infiniteMoney"] is desired
            assert results[2]["shortcuts"] == (NEW_CHORD if phase == "old" else OLD_CHORD)
        expected_profiles = {"新版": NEW_CHORD}
        if phase != "new":
            expected_profiles["旧版"] = OLD_CHORD
        assert len(profiles["profiles"]) == len(expected_profiles)
        assert {p["name"]: p["shortcuts"] for p in profiles["profiles"]} == expected_profiles
        assert inventory["defaultSource"] == slot
        assert {s["relativePath"] for s in inventory["sources"]} == {
            "Profile1.sav", "Profile2.sav", "Profile2_Temp.sav"
        }
        assert opened["source"] == dict(slot, kind="currentFile") and opened["target"] == slot
        assert opened["sourceSHA256"] == target_hash and opened["pendingCount"] == 0
        assert results[0]["status"] == observed["status"] == "restart_required"
        assert results[0]["recovery"] == dict(row, pid=4242, receipt=receipt)
        assert observed["recovery"] == dict(row, pid=4242)
        assert not {"lastAction", "requestId", "actionOutcome", "applied"} & observed.keys()
        print(f"{phase} ({outcome}): {len(items)} replies; profiles, checkpoint and journal verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path, help="pre-switch source checkout (89628264, parent of #1648)")
    args = parser.parse_args()
    previous = args.previous.resolve(strict=True)
    if previous == ROOT or not (previous / "Modules/hades2/backend/adapter.py").is_file():
        parser.error("expected a separate pre-switch Hades II checkout")
    sys.path[:0] = [str(ROOT / "Modules/hades2/tests"), str(ROOT / "tests")]
    from test_hades2_worker_reads import build

    with tempfile.TemporaryDirectory(dir="/tmp", prefix="h2-roll-") as directory:
        staged = Path(directory).resolve()
        build(staged)
        for outcome in ("unknown", "confirmed"):
            journey(staged, previous, outcome)


if __name__ == "__main__":
    if "MGT_PREVIOUS_SOURCE" in os.environ:
        previous_worker()
    else:
        main()
