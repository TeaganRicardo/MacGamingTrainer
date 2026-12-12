"""Native and Python backups interoperate even when the live and archived active profiles differ."""

from dataclasses import replace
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
from hades_save import build_save, sized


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
        "Profile1.sav": build_save(1),
        "Profile1_Temp.sav": build_save(11),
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

    def run(*batch):
        inputs, output = home / "requests", home / "replies"
        inputs.write_text(json.dumps(batch))
        launch_fixture(
            [str(launcher), FixtureWorker(str(binary)), str(fixture), str(inputs), str(output)],
            check=True, journey="hades.save_provider", budgets=JOURNEY_BUDGETS,
            env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
        )
        return json.loads(output.read_text())["replies"]

    def compare(*batch):
        replies = run(*batch)
        for req, actual in zip(batch, replies, strict=True):
            with patch("logging.exception"):
                expected = router.handle(req)
            assert actual == expected, (req, actual, expected)
        return replies

    backup = request("backup", "core.save.backup")
    receipt, replay = run(backup, backup)
    assert receipt == replay and receipt["ok"], receipt
    snapshot = receipt["result"]["operation"]
    assert snapshot["hot"] and snapshot["localizedPresentation"]["en"]["details"] == ["Save Slot 1"]
    sid = snapshot["id"]
    inventory, listing = compare(request("live"), request("list", "core.save.list"))
    assert inventory["result"]["defaultSource"]["relativePath"] == "Profile1.sav"
    assert len(listing["result"]["snapshots"]) == 1
    (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile2"))
    (saves / "Profile2.sav").write_bytes(build_save(22))
    (saves / "Profile3.sav").write_bytes(build_save(3))
    current, archived = compare(request("current"), request("from_backup", snapshotId=sid))
    assert current["result"]["defaultSource"]["relativePath"] == "Profile2.sav"
    assert archived["result"]["defaultSource"]["relativePath"] == "Profile1.sav"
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
    backup_path = Path(snapshot["path"]).resolve()
    assert backup_path.is_relative_to(home)
    (backup_path / "files/main/activeProfile").write_bytes(b"SGB1" + sized("Profile2"))
    corrupt, = run(request("corrupt", snapshotId=sid))
    invalid, = compare(request("invalid", snapshotId=1))
    assert corrupt["error"]["code"] == "snapshot_invalid", corrupt
    assert invalid["error"]["code"] == "save_editor_invalid", invalid
    print("Hades Swift Save: real Host backup, replay, inventory, hot restore and checkpoint verified")
