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
from games.hades2 import config, diagnostics, preparation, transport_client
from games.hades2.adapter import Hades2Adapter
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context
from hades2_swift_diagnostic_oracle import expected_swift_reply


def compare_report(root, expected, actual, stale):
    # The native worker reports itself, not the Python interpreter/binding.
    assert actual["state"] == {} and actual["total"] == 51
    assert actual["passed"] == sum(row["ok"] for row in actual["checks"])
    for left, right in zip(expected["checks"], actual["checks"], strict=True):
        key = left["id"]
        if key == "backendProcess":
            assert Path(right["detail"]).resolve() == (root / "worker").resolve() and right["ok"]
            left["detail"] = right["detail"]
        elif key == "install" and not stale:
            # Foundation's resolved /tmp and Python's /private/tmp refer to the same fixture.
            assert Path(left["detail"]).resolve() == Path(right["detail"]).resolve()
            left["detail"] = right["detail"]
        elif key == "symbols":
            # Python uses the checkout resource while Swift uses the installed path.
            assert Path(left["detail"]).resolve() == Path(right["detail"]).resolve()
            left["detail"] = right["detail"]
        elif key == "python":
            assert right["id"] == "nativeRuntime" and right["detail"].startswith("Swift · ") and right["ok"]
            left.update(id="nativeRuntime", name="hades2.diagnostics.check.nativeRuntime", detail=right["detail"])
        elif key in ("lldb", "lldbPython"):
            name = "lldb" if key == "lldb" else "nativeDebugger"
            left.update(id=name, name="hades2.diagnostics.check." + name, status="unknown", ok=False,
                        detail="hades2.diagnostics.detail.unavailable")
        elif stale and key in ("install", "gameBuild", "officialText"):
            # Python still passes the stale install. Swift must not certify it after selection failed.
            assert left["ok"]
            left.update(status="unknown", ok=False, detail="hades2.diagnostics.detail.unavailable")
        assert left == right, (left, right)
    expected["passed"] = sum(row["ok"] for row in expected["checks"])


def expected_swift_scan_reply(reply, command, unreadable_plist):
    """Project only the intentional diagnostic differences in this detached oracle."""
    error = reply.get("error")
    if error is None:
        return reply
    identity = command, error["code"], error["presentation"]
    arguments = error.get("arguments", [])
    expected = dict(error)
    if identity == ("scan", "invalid_request", "hades2.error.uuidLookupFailed"):
        assert arguments == ["（arm64）"], error
        expected.update(diagnostic="No Mach-O UUID matched the arm64 architecture.", arguments=[" (arm64)"])
    elif identity == ("set_resource", "invalid_request", "hades2.error.amountRange"):
        [limit] = arguments
        expected["diagnostic"] = f"Quantity must be an integer from 0 to {limit}."
    elif identity == ("set_resource", "invalid_request", "hades2.error.selectResource"):
        expected["diagnostic"] = "Select a resource."
    elif identity == ("scan", "operation_failed", "host.backend.error.operationFailed"):
        assert str(unreadable_plist()) in error["diagnostic"], error
        expected["diagnostic"] = "NSCocoaErrorDomain (code 257)"
    else:
        return expected_swift_reply(reply)
    return {**reply, "error": expected}


def expected_file_diagnostic(reference, **changes):
    """Only the affected file rows may differ from the detached reference."""
    report = reference["result"]
    assert changes.keys() <= {row["id"] for row in report["checks"]}
    checks = [{**row, **changes.get(row["id"], {})} for row in report["checks"]]
    result = {**report, "checks": checks, "passed": sum(row["ok"] for row in checks)}
    return {**reference, "id": "1", "result": result}


def check_save_root_refresh(root, run):
    manifest = root / "module.json"
    original = manifest.read_bytes()
    configured = json.loads(original)
    configured["saveManagement"]["roots"][0]["path"] = "~/FixtureSaves"
    saves = root / "FixtureSaves"
    saves.mkdir()
    states = {"initial": True, "file": False, "missing": False, "directory": True}
    requests = [{"id": kind, "command": "diagnostics", **({"fixtureSaveRoot": kind} if kind != "initial" else {})}
                for kind in states]
    (root / "scans.json").write_text("[]")
    (root / "requests.json").write_text(json.dumps(requests))
    manifest.write_text(json.dumps(configured))
    try:
        replies = run(root, "swift", journey="hades2.worker.scan")
    finally:
        manifest.write_bytes(original)

    first = replies[0]
    report = first["result"]
    assert first["ok"] and first["targetScope"] == {"kind": "observation"} and report["state"] == {}
    assert report["total"] == len(report["checks"]) == 51
    row = next(row for row in report["checks"] if row["id"] == "saves")
    assert row == {"id": "saves", "name": "hades2.diagnostics.check.saves", "ok": True, "detail": str(saves)}, row
    for (kind, present), reply in zip(states.items(), replies, strict=True):
        expected = {**expected_file_diagnostic(first, saves={"ok": present}), "id": kind}
        assert reply == expected, (kind, next(row for row in reply["result"]["checks"] if row["id"] == "saves"))
    return len(replies)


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
        symbols = root / "backend/symbols.json"
        source_symbols = root / "runtime/symbols.json"
        source_symbols.parent.mkdir()
        source_symbols.symlink_to(symbols)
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

        def compare(*steps, stale=()):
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
                  patch.object(preparation, "UUID", build["uuid"]), patch("logging.exception"),
                  patch.dict(os.environ, {"HOME": str(root)}),
                  patch.object(diagnostics, "__file__", str(root / "backend/diagnostics.py")),
                  patch.object(diagnostics, "bounded_run", return_value=SimpleNamespace(returncode=1, stdout="", stderr="")),
                  patch.object(diagnostics, "probe_worker_lldb", return_value=(False, "unavailable")),
                  patch.object(transport_client, "debugger_worker_configuration", return_value=(None, None, None)),
                  patch("core.diagnostics.platform.platform", return_value="fixture")):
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
                if requests[index]["command"] == "diagnostics":
                    compare_report(root, left["result"], right["result"], index in stale)
                left = expected_swift_scan_reply(left, requests[index]["command"], lambda: plist)
                assert left == right, (index, {k: (left.get(k), right.get(k)) for k in left.keys() | right.keys()
                                              if left.get(k) != right.get(k)})
            total += len(actual)
            return actual

        def checks(reply):
            return {row["id"]: row for row in reply["result"]["checks"]}

        def native_reports(frames, *commands):
            # No process evidence may be requested for a cold report. Only scans consume frames.
            (root / "scans.json").write_text(json.dumps(frames))
            (root / "requests.json").write_text(json.dumps([
                {"id": str(index), "command": command} for index, command in enumerate(commands)
            ]))
            return run(root, "swift", journey="hades2.worker.scan")

        cold = checks(native_reports([], "diagnostics")[0])
        assert not any(cold[key]["ok"] for key in ("install", "gameBuild", "officialText", "symbols", "saves"))
        assert cold["gameBuild"]["detail"] == "hades2.error.gameNotInstalled"
        assert cold["symbols"] == {
            "id": "symbols", "name": "hades2.diagnostics.check.symbols", "ok": False, "detail": str(symbols),
        }, cold["symbols"]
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

        # Validation is local, even without a reader. Only a valid edit can
        # report connection loss. Either failure invalidates the patch baseline.
        def resource(amount, name="Money"):
            return {"command": "set_resource", "params": {"amount": amount, "resource": name}}

        invalid = dict(resource(True), id="invalid")
        replies = compare(reset, invalid, set_money, resource(-1), resource(1.5), resource(1000000),
                          resource(0, ""), resource(999999), set_money, invalid, resource(0))
        assert replies[0]["result"] == replies[1]["state"] == replies[2]["result"]
        assert replies[1] == replies[9] and "catalogGeneration" not in replies[9]["state"]
        assert all(replies[i]["error"]["presentation"] == "hades2.error.amountRange" for i in (1, 3, 4, 5))
        assert replies[6]["error"]["presentation"] == "hades2.error.selectResource"
        assert replies[7]["error"]["code"] == replies[10]["error"]["code"] == "disconnected"
        assert replies[7]["state"] == replies[8]["result"] and replies[8]["result"]["catalogGeneration"] is None
        assert [path.read_bytes() for path in observed_files] == before

        report = {"command": "diagnostics"}

        file_scan, missing_report = compare([], report)
        missing = checks(missing_report)
        assert missing["gameBuild"]["ok"] and missing["officialText"]["status"] == "warning"
        assert not missing["symbols"]["ok"] and not missing["saves"]["ok"]
        saves = root / expected["saveManagement"]["roots"][0]["path"].removeprefix("~/")
        saves.mkdir(parents=True)
        symbols.parent.mkdir()
        symbols.write_text("{}")
        text = primary / "Contents/Resources/Content/Game/Text/zh-CN/HelpText.sjson"
        text.parent.mkdir(parents=True)
        text.write_text('Id="WeaponUpgrade" DisplayName="测试"')
        current = [(4242, primary)]
        replies = compare(current, report, set_money, current + [(1212, alternate)], report, "failed", report,
                          selected, report, [], report, dict(report, id="1"), set_money, stale=(4, 6))
        healthy = checks(replies[1])
        assert all(healthy[k]["ok"] for k in ("gameBuild", "install", "officialText", "saves", "symbols"))
        assert healthy["symbols"] == {**cold["symbols"], "ok": True}, healthy["symbols"]
        assert healthy["officialText"]["detail"] == "测试"
        assert healthy["process"]["status"] == "unknown" and healthy["process"]["detailArguments"] == ["4242"]
        assert replies[2]["result"]["pid"] == 4242 and replies[12]["result"]["pid"] is None
        assert checks(replies[8])["gameBuild"]["status"] == "warning" and not checks(replies[8])["officialText"]["ok"]
        assert checks(replies[10])["gameBuild"]["ok"] and "detailArguments" not in checks(replies[10])["process"]
        assert replies[1] == replies[11]
        file_report = replies[10]
        file_replies = 0

        def compare_files(scan, **changes):
            nonlocal file_replies
            # A fresh worker, as in the old comparison: no connected reader
            # or cached Save-root resource values carried from another case.
            scanned, diagnosed = native_reports([{}], "scan", "diagnostics")
            assert scanned == {**scan, "id": "0"}, scanned
            expected_report = expected_file_diagnostic(file_report, **changes)
            assert diagnosed == expected_report, diagnosed
            file_replies += 2

        def build_warning(version, steam_build):
            return {
                "ok": False, "status": "warning", "detail": "hades2.error.unverifiedBuildWarning",
                "detailArguments": [version, steam_build, build["uuid"].upper()],
            }

        # A newly selected incompatible bundle does have fresh evidence: do not
        # replace it with either the previous successful scan or an unknown.
        cold, _, failed, latest = native_reports(
            [{"4242": str(primary)}, {"4242": str(wrong_slice)}], "diagnostics", "scan", "scan", "diagnostics"
        )
        assert checks(cold)["gameBuild"]["ok"] and checks(cold)["officialText"]["ok"]
        assert failed["error"]["presentation"] == "hades2.error.uuidLookupFailed"
        latest = checks(latest)
        assert Path(latest["install"]["detail"]).resolve() == wrong_slice
        assert latest["gameBuild"]["detail"] == "hades2.error.uuidLookupFailed"
        assert latest["gameBuild"]["status"] == "warning" and not latest["officialText"]["ok"]
        # A selected installation keeps one shared index for Save. A new diagnostic
        # needs current name evidence even from a file outside the description watchlist.
        pinned = root / "Selected.app"
        shutil.copytree(primary, pinned)
        source = pinned / text.relative_to(primary)
        source.unlink()
        source = source.with_name("AltText.sjson")
        source.write_text('Id="WeaponUpgrade" DisplayName="甲"')
        inode = source.stat().st_ino
        (root / "scans.json").write_text("[]")
        (root / "requests.json").write_text(json.dumps([
            {"id": "first", "command": "diagnostics"},
            {"id": "changed", "command": "diagnostics", "fixtureText": 'Id="WeaponUpgrade" DisplayName="乙"'},
            {"id": "missing", "command": "diagnostics", "fixtureText": 'Id="OtherUpgrade" DisplayName="乙"'},
            {"id": "restored", "command": "diagnostics", "fixtureText": 'Id="WeaponUpgrade" DisplayName="丙"'},
        ]))
        pinned_rows = run(root, "swift", journey="hades2.worker.scan")
        assert source.stat().st_ino == inode
        names = [checks(reply)["officialText"] for reply in pinned_rows]
        assert [row["detail"] for row in names] == [
            "甲", "乙", "hades2.diagnostics.detail.missingWeaponUpgrade", "丙",
        ], names
        assert [row["status"] for row in names] == ["passed", "passed", "warning", "passed"]
        assert [row["ok"] for row in names] == [True, True, False, True]
        shutil.rmtree(pinned)
        saves.rmdir()
        saves.symlink_to(root)
        compare_files(file_scan, saves={"ok": False})
        saves.unlink()
        saves.write_text("not a directory")
        compare_files(file_scan, saves={"ok": False})
        saves.unlink()
        file_replies += check_save_root_refresh(root, run)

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
        for version in (int(build["bundleVersion"]), False, 0, ""):
            install(steam, version, build["steamBuildID"])
            changed, _, noop = compare([], {"command": "reload_preferences"}, set_money)
            assert changed["result"]["warnings"] == [key] and noop["result"] == {}
            label = "—" if version in (0, "") else str(version)
            compare_files(changed, saves={"ok": False}, gameBuild=build_warning(label, build["steamBuildID"]))
        install(steam, build["bundleVersion"], build["steamBuildID"])
        (steam / f"appmanifest_{config.STEAM_APP_ID}.acf").unlink()
        fallback, noop = compare([], set_money)
        assert fallback["result"]["steamBuild"] is None and noop["result"] == {}
        compare_files(fallback, saves={"ok": False}, gameBuild=build_warning(build["bundleVersion"], "—"))
        (primary / "Contents/Info.plist").write_bytes(b"invalid")
        assert compare([])[0]["state"]["status"] == "incompatible"
        print(f"Hades II detached scan: {total} Python-paired Host replies + "
              f"{9 + file_replies} native installation and file evidence replies")
