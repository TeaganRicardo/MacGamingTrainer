"""Exercise the normal Swift worker against a private Intel mailbox and real Lua 5.2."""

import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import time
from uuid import UUID

MODULE = Path(__file__).resolve().parents[2]
ROOT = MODULE.parents[1]
FIXTURES = Path(__file__).resolve().parent
sys.path[:0] = [str(MODULE / "tests"), str(ROOT / "tests"), str(ROOT / "Tools")]
from hades_lua_fixture import NATIVE
from games.hades.config import executable_uuid
from games.hades.world import runtime_definitions, runtime_definitions_identity
from lua_native_prerequisites import require_lua52_native
from macos_fixture_policy import read_fixture_line


def prepare(root):
    metadata = json.loads((MODULE / "module.json").read_bytes())
    process = "mgt" + root.name[-8:]
    suffix = f"Hades/Game.macOS.app/Contents/MacOS/{process}"
    metadata["targetApplication"].update(processName=process, executablePathSuffix=suffix)
    binary = root / suffix
    binary.parent.mkdir(parents=True)
    (binary.parents[1] / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": process}))
    lua, compiler, flags = require_lua52_native("Hades Direct", language="c")
    subprocess.run([compiler, "-arch", "x86_64", FIXTURES / "direct_target.c", "-o", binary], check=True)
    uuid = executable_uuid(binary)
    metadata["supportedBuild"]["uuid"] = uuid
    (root / "module.json").write_text(json.dumps(metadata))
    data = root / "backend"
    data.mkdir()
    for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json", "runtime.lua"):
        shutil.copyfile(MODULE / "backend" / name, data / name)
    helper = root / "native/libMGTHadesCommandMailbox.dylib"
    helper.parent.mkdir()
    # CI builds the Lua archive for the host. Compile the Intel slice from
    # that same pinned source tree if it isn't already in the archive.
    src = Path(lua).resolve().parent
    if (src / "lapi.c").exists() and subprocess.run(
        ["lipo", "-verify_arch", "x86_64", src / "liblua.a"], capture_output=True
    ).returncode:
        flags = ["-I", src, "-DLUA_COMPAT_ALL", *sorted(p for p in src.glob("*.c") if p.stem not in ("lua", "luac"))]
    build = ",".join(str(n) for n in UUID(uuid).bytes)
    subprocess.run([compiler, "-arch", "x86_64", "-dynamiclib", "-I", ROOT / "Native/CommandMailbox",
                    f"-DMGT_SUPPORTED_GAME_UUID_BYTES={build}", FIXTURES / "direct_consumer.c",
                    *flags, "-o", helper], check=True)
    expected = runtime_definitions_identity(runtime_definitions())
    (root / "setup.lua").write_text(NATIVE + '\nCurrentDeathAreaRoom={Name="DeathArea"}\n'
                                    f'expectedIdentity="{expected}"\n')
    return binary, helper


def elapsed(start):
    return round((time.monotonic() - start) * 1000, 3)


def run(root, target, helper, candidate, ordinary, on_cold=None, reads=4):
    root = root.resolve()
    env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root),
               MGT_MAILBOX_RENDEZVOUS_DIR=str(root), MGT_JSONL_SESSION_V1=str(root))
    (root / "session.json").write_text(json.dumps({"hostPID": os.getpid(), "version": 1, "inlineBytes": 1048576}))
    marker = root / "Library/Application Support/MacGamingTrainer/hades/runtime-request.json"
    report = {"read_ms": []}

    def line():
        return read_fixture_line(peer.stdout, deadline=time.monotonic() + 5, description="Hades Intel peer")

    def start(binary):
        return subprocess.Popen([binary, root / "module.json", "--game", "hades"], stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, cwd=root, env=env, bufsize=0)

    def request(command, name, *, cold=False, params=None):
        stamp = time.monotonic()
        worker.stdin.write(json.dumps(dict(command=command, id=name, params=params or {})).encode() + b"\n")
        if cold:
            while not (root / "received").exists():
                assert time.monotonic() - stamp < 5 and worker.poll() is None, "missing handoff"
                time.sleep(0.002)
            assert json.loads(marker.read_bytes())["method"] == "connect"
            try:
                if on_cold:
                    report.update(on_cold(peer))
                peer.stdin.write(b"B")
                report["heartbeat_gap_ms"] = int(line()) / 1e6
                assert line() == "ready"
            finally:
                (root / "release").touch()
        row = json.loads(worker.stdout.readline())
        assert row["id"] == name
        return row, elapsed(stamp)

    def check_speed(state, *, sampled):
        speed = state["features"]["gameSpeed"]
        assert speed["desired"] == 2.5, speed
        assert speed["actual"] == (1.75 if sampled else None), speed
        assert speed["active"] is (True if sampled else None), speed

    def observe(command, name, *, cold=False):
        row, duration = request(command, name, cold=cold)
        assert row["ok"] and row["targetScope"]["pid"] == peer.pid, row
        status = row["result"]
        assert status["heroReady"] and status["scene"] == "house" and status["health"] == 50, status
        check_speed(status, sampled=True)
        assert status["features"]["gameSpeed"]["errorPresentation"] is None
        if command == "diagnostics":
            speed = next(row for row in status["diagnostics"]["checks"] if row["id"] == "speed")
            assert speed["ok"] and speed["detailArguments"] == ["2.5", "1.75"], speed
        assert not marker.exists()
        return status["target"]["heroId"], duration

    with subprocess.Popen([target, helper, root], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          cwd=root, env=env, bufsize=0) as peer:
        try:
            assert line() == "started"
            with start(ordinary) as worker:
                missing, _ = request("connect", "no-peer")
                assert missing["error"]["presentation"] == "hades.error.directUnavailable", missing
                assert not marker.exists() and not (root / "received").exists()
                saved, _ = request("set_feature", "intent", params={"feature": "gameSpeed", "value": 2.5})
                check_speed(saved["result"], sampled=False)
            with start(candidate) as worker:
                assert request("hello", "hello")[0]["ok"]
                hero, report["cold_ms"] = observe("connect", "first", cold=True)
                assert line() == "delivered 1"
                assert observe("connect", "first")[0] == hero
                check_speed(request("observe_status", "passive")[0]["result"], sampled=False)
                check_speed(request("disconnect", "bye")[0]["result"], sampled=False)
                handoff = (root / "received").read_bytes()
                (root / "release").unlink()
                same, report["rejoin_ms"] = observe("connect", "again")
                assert same == hero and line() == "delivered 2"
                assert (root / "received").read_bytes() == handoff
                assert request("disconnect", "close")[0]["ok"]
            # The ordinary worker has no fixture handoff. It must acquire a
            # new lease, prove the old resident's identity and read fresh data.
            with start(ordinary) as worker:
                assert request("hello", "hello")[0]["ok"]
                same, report["worker_rejoin_ms"] = observe("connect", "warm")
                assert same == hero and line() == "delivered 3"
                for i in range(reads):
                    current, duration = observe("status", str(i))
                    assert current == hero and line() == f"delivered {i + 4}"
                    report["read_ms"].append(duration)
                for i, (mode, code) in enumerate((("generation", -1000), ("stack", -1001))):
                    (root / mode).touch()
                    failed, _ = request("status", mode)
                    assert line() == f"declined {code}"
                    assert failed["error"]["code"] == "runtime_not_ready" and not marker.exists(), failed
                    (root / mode).unlink()
                    assert observe("connect", "resume-" + mode)[0] == hero
                    assert line() == f"delivered {reads + 4 + i}"
                (root / "stale").touch()
                stale, _ = request("status", "stale")
                assert stale["error"]["code"] == "restart_required" and not marker.exists(), stale
                assert line() == f"delivered {reads + 6}"
                (root / "stale").unlink()
                assert observe("connect", "matching")[0] == hero and line() == f"delivered {reads + 7}"
                for i, (mode, code) in enumerate((("clock-wait", "runtime_not_ready"),
                                                  ("clock-invalid", "debugger_protocol"),
                                                  ("clock-code", "debugger_protocol"))):
                    (root / mode).touch()
                    failure, _ = request("status", mode)
                    assert failure["error"]["code"] == code and not marker.exists(), failure
                    assert line() == f"delivered {reads + 8 + 2 * i}"
                    check_speed(failure["state"], sampled=False)
                    (root / mode).unlink()
                    assert observe("connect", "recover-" + mode)[0] == hero
                    assert line() == f"delivered {reads + 9 + 2 * i}"
                assert observe("diagnostics", "clock")[0] == hero and line() == f"delivered {reads + 14}"
                (root / "clock-verify").touch()
                warning, _ = request("diagnostics", "clock-warning")
                assert line() == f"delivered {reads + 15}" and warning["ok"] and not marker.exists(), warning
                state = warning["result"]
                assert state["connected"] and state["heroReady"] and state["target"]["heroId"] == hero, state
                check_speed(state, sampled=False)
                speed = state["features"]["gameSpeed"]
                assert speed["errorPresentation"] == "host.timeWarp.error.verifyFailed", speed
                assert speed["errorArguments"] == ["2.5", "-"], speed
                check = next(row for row in state["diagnostics"]["checks"] if row["id"] == "speed")
                assert not check["ok"] and check["detail"] == speed["errorPresentation"], check
                assert check["detailArguments"] == speed["errorArguments"], check
                (root / "clock-verify").unlink()
                # A plain Status on this lease must recover, without another Connect.
                assert observe("status", "clock-recovered")[0] == hero and line() == f"delivered {reads + 16}"
                (root / "lose").touch()
                lost, _ = request("status", "lost")
                assert lost["error"]["code"] == "outcome_unknown", lost
                check_speed(lost["state"], sampled=False)
                assert line() == f"delivered {reads + 17}"
                pending = marker.read_bytes()
                assert json.loads(pending).get("outcome", "unknown") == "unknown"
            with start(ordinary) as worker:
                refused, _ = request("connect", "retry")
                assert refused["error"]["code"] == "restart_required" and marker.read_bytes() == pending
            (root / "done").touch()
            # Only the stale and lost observations lacked an eligible ACK.
            assert line() == f"clock {reads + 15}"
            assert line() == f"done {reads + 17}" and peer.wait(5) == 0
        finally:
            if peer.poll() is None:
                peer.kill()
    return report
