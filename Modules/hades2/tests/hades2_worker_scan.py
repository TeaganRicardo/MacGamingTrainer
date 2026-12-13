"""Exercise the detached scan over synthetic installations and recorded process selections."""

import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

from core.protocol import JsonlRequestRouter
from core.target_probe import AmbiguousTargetError, LocatedTarget
from games.hades2 import config, preparation
from games.hades2.adapter import Hades2Adapter
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context


def check_scan(sandbox, run):
    with tempfile.TemporaryDirectory(prefix="h2-scan-", dir="/tmp") as directory:
        root = Path(directory).resolve()
        for name in ("host", "worker"):
            (root / name).symlink_to(sandbox / name)
        expected = json.loads((sandbox / "module.json").read_bytes())
        build = expected["supportedBuild"]
        for arch in ("x86_64", "arm64"):
            subprocess.run(["xcrun", "clang", "-arch", arch, "-x", "c", "-", "-o", root / arch],
                           input=b"int main(void) {return 0;}", check=True)
        subprocess.run(["xcrun", "lipo", "-create", root / "x86_64", root / "arm64", "-output", root / "fat"], check=True)
        build["uuid"] = preparation._uuid(root / "fat")
        (root / "module.json").write_text(json.dumps(expected))
        steam = root / "Library/Application Support/Steam/steamapps"

        def install(folder, version, build_id, binary="fat"):
            bundle = folder / "common/Hades II/Hades II.app"
            exe = bundle / "Contents/MacOS/Hades II"
            exe.parent.mkdir(parents=True, exist_ok=True)
            info = {"CFBundleIdentifier": config.BUNDLE_IDENTIFIER, "CFBundleExecutable": "Hades II",
                    "CFBundleVersion": version}
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            shutil.copyfile(root / binary, exe)
            if build_id:
                (folder / f"appmanifest_{config.STEAM_APP_ID}.acf").write_text(f'"AppState" {{ "buildid" "{build_id}" }}')
            return bundle

        total = 0

        def compare(*steps):
            nonlocal total
            preparation.invalidate_compatibility_cache()
            # Use shipping status/error projection with a transport that has
            # neither an attachment nor any facility to make one.
            transport = SimpleNamespace(pid=None, alive=lambda: False)
            speed = FakeTimeWarpController()
            context = hades2_adapter_context(root / "oracle")
            requests, frames, replies = [], [], []
            with (patch("games.hades2.adapter.locate_target") as locate, patch.object(config, "HOME", root),
                  patch.object(preparation, "locate_target", return_value=None) as discovery,
                  patch.object(preparation, "UUID", build["uuid"]), patch("logging.exception")):
                adapter = Hades2Adapter(context=context, transport=transport, time_warp_controller=speed,
                                        identity=lambda *_: None)
                router = JsonlRequestRouter(adapter, save_data_root=root / "save", target_running_probe=lambda: False)
                discovery.side_effect = AssertionError("second lookup")
                for number, step in enumerate(steps):
                    if isinstance(step, dict):
                        item = dict(step)
                    else:
                        item = {"command": "scan"}
                        rows = None if step == "failed" else {str(k): str(v) for k, v in step}
                        frames.append(rows)
                        locate.side_effect = None
                        locate.return_value = None
                        if rows is None:
                            locate.side_effect = OSError(5, "fixture")
                        elif len(rows) > 1:
                            locate.side_effect = AmbiguousTargetError()
                        elif rows:
                            pid, bundle = step[0]
                            locate.return_value = LocatedTarget(pid, bundle / "Contents/MacOS/Hades II", bundle)
                    item.setdefault("id", str(number))
                    requests.append(item)
                    replies.append(router.handle(item))
            assert not speed.calls and locate.call_count == len(frames)
            (root / "scans.json").write_text(json.dumps(frames))
            (root / "requests.json").write_text(json.dumps(requests))
            actual = run(root, "swift", journey="hades2.worker.scan")
            for index, (left, right) in enumerate(zip(replies, actual, strict=True)):
                if left.get("error", {}).get("code") == "operation_failed":
                    # POSIX and Foundation describe a failed read in different words.
                    for row in (left, right):
                        assert str(plist) in row["error"].pop("diagnostic")
                assert left == right, (index, {k: (left.get(k), right.get(k)) for k in left.keys() | right.keys()
                                              if left.get(k) != right.get(k)})
            total += len(actual)
            return actual

        assert compare([])[0]["error"]["code"] == "not_installed"
        primary = install(steam, build["bundleVersion"], build["steamBuildID"])
        plist = primary / "Contents/Info.plist"
        alternate = install(root / "alt", "1.123", "9000")
        wrong_slice = install(root / "intel", "421", "100", "x86_64")
        selected = [(4242, alternate)]
        set_money = {"command": "set_desired", "params": {"feature": "infiniteMoney", "value": True}}
        replies = compare([], selected, set_money, selected + [(1212, primary)], set_money, "failed",
                          {"command": "scan", "id": "0"}, selected, [(4141, wrong_slice)], set_money, [])
        assert replies[0]["result"]["warnings"] == []
        assert replies[1]["result"]["version"] == "1.123" and replies[1]["result"]["steamBuild"] == "9000"
        assert replies[1]["result"]["warnings"] == ["hades2.error.unverifiedBuildWarning"]
        assert set(replies[2]["result"]) == {"infiniteMoney", "desiredFeatures"}
        assert replies[4]["result"]["pid"] == 4242 and replies[5]["state"]["status"] == "disconnected"
        assert replies[0] == replies[6] and replies[8]["state"]["status"] == "incompatible"
        assert replies[9]["result"]["status"] == "incompatible" and replies[10]["result"]["status"] == "not_running"
        reset = {"command": "runtime_reset"}
        disconnect = {"command": "disconnect"}
        status = {"command": "status"}
        catalog = {"command": "catalog", "params": {"generation": "stale"}}
        observed_files = [hades2_adapter_context(home).data_dir / "desired-state.json"
                          for home in (root, root / "oracle")]
        before = [path.read_bytes() for path in observed_files]
        first, same, retired = compare(status, reset, disconnect)
        assert first["state"] == same["result"] == retired["result"]
        assert [path.read_bytes() for path in observed_files] == before
        replies = compare(reset, [], reset, disconnect, reset, catalog, set_money, selected, status,
                          set_money, reset, set_money, disconnect, {"command": "status", "id": "8"}, set_money, [])
        assert "catalogGeneration" not in replies[0]["result"]
        assert replies[1]["result"] == replies[2]["result"]
        assert replies[3]["result"] == replies[4]["result"]
        assert replies[3]["result"]["catalogGeneration"] is None and replies[3]["result"]["status"] == "disconnected"
        assert replies[5]["result"] == replies[6]["result"] == replies[11]["result"] == {}
        assert replies[8] == replies[13] and replies[8]["error"]["code"] == "disconnected"
        assert replies[8]["state"]["pid"] == 4242 and replies[8]["state"]["desiredFeatures"]["infiniteMoney"]
        assert replies[9]["result"] == replies[10]["result"] == replies[12]["result"] == replies[14]["result"]
        assert replies[15]["result"]["catalogGeneration"] is None

        # Python inspects the expected bundle paths even when discovery falls
        # back to the conventional installation. Resolve only the leaf's kind.
        executable = primary / "Contents/MacOS/Hades II"
        for leaf in (plist, executable):
            copy = leaf.with_name(leaf.name + ".copy")
            leaf.rename(copy)
            leaf.symlink_to(copy.name)
            linked, changed, ambiguous = compare([], selected, selected + [(1212, primary)])
            assert linked["result"]["warnings"] == [] and changed["result"]["pid"] == 4242
            assert ambiguous["error"]["presentation"] == "hades2.error.multipleProcesses"
            if leaf == executable:
                shutil.copyfile(root / "x86_64", copy)
                assert compare([])[0]["error"]["presentation"] == "hades2.error.uuidLookupFailed"
                shutil.copyfile(root / "fat", copy)
            leaf.unlink()
            for destination in ("missing", "."):
                leaf.symlink_to(destination)
                assert compare([])[0]["error"]["code"] == "not_installed"
                leaf.unlink()
            copy.rename(leaf)

        pending = dict(schemaVersion=1, pid=4242, identity="birth-A", requests=[
            dict(id="known", method="set_resource", requestId="later", outcome="confirmed", receipt={"applied": True}),
        ])
        for home in (root, root / "oracle"):
            journal = hades2_adapter_context(home).data_dir / "runtime-recovery.json"
            journal.write_text(json.dumps(pending))
        for reply in compare(selected, [(1717, primary)], []):
            assert reply["result"]["status"] == "restart_required"
            assert reply["result"]["recovery"]["receipt"] == {"applied": True}
        replies = compare(selected, disconnect, reset, status, reset, disconnect)
        assert replies[1]["result"] == replies[2]["result"] == replies[5]["result"]
        assert replies[1]["result"]["status"] == "disconnected"
        assert replies[3]["state"]["status"] == "restart_required"
        assert replies[3]["state"] == replies[4]["result"] == dict(replies[0]["result"], catalogGeneration=None)
        for home in (root, root / "oracle"):
            journal = hades2_adapter_context(home).data_dir / "runtime-recovery.json"
            assert journal.read_text() == json.dumps(pending)
            journal.unlink()

        key = "hades2.error.unverifiedBuildWarning"
        original = build["uuid"]
        build["uuid"] = "00000000-0000-0000-0000-000000000000"
        (root / "module.json").write_text(json.dumps(expected))
        drift = compare([])[0]["result"]
        assert drift["warnings"] == [key] and drift["warningArguments"][key][-1] == original
        build["uuid"] = original
        (root / "module.json").write_text(json.dumps(expected))
        plist.chmod(0)
        try:
            if not os.access(plist, os.R_OK):
                assert compare([])[0]["state"]["status"] == "incompatible"
        finally:
            plist.chmod(0o600)
        for version in (int(build["bundleVersion"]), False):
            install(steam, version, build["steamBuildID"])
            changed, _, noop = compare([], {"command": "reload_preferences"}, set_money)
            assert changed["result"]["warnings"] == [key] and noop["result"] == {}
        install(steam, build["bundleVersion"], build["steamBuildID"])
        (steam / f"appmanifest_{config.STEAM_APP_ID}.acf").unlink()
        fallback, noop = compare([], set_money)
        assert fallback["result"]["steamBuild"] is None and noop["result"] == {}
        (primary / "Contents/Info.plist").write_bytes(b"invalid")
        assert compare([])[0]["state"]["status"] == "incompatible"
        print(f"Hades II detached scan: {total} Host replies match Python")
