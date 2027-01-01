"""Connect the ordinary Swift worker to an owned Intel process through Direct, then use its mailbox and real Lua 5.2."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import time
from uuid import UUID

MODULE = Path(__file__).resolve().parents[2]
ROOT = MODULE.parents[1]
FIXTURES = Path(__file__).resolve().parent
sys.path[:0] = [str(MODULE / "tests"), str(ROOT / "tests"), str(ROOT / "Tools")]
from diagnostics_report_contract import assert_diagnostic_report  # noqa: E402
from hades_native_lua_fixture import NATIVE  # noqa: E402
from lua_native_prerequisites import require_lua52_native  # noqa: E402
from macho_uuid import CPU_TYPE_X86_64, macho_slice_uuid  # noqa: E402
from direct_peer_session import OwnedDirectSession, lose_settled_reply, settled_mailbox_record, send_direct_request, read_direct_reply  # noqa: E402

WORLD_PRESENTATION_FIELDS = frozenset(("names", "group", "section", "sectionNames"))


def runtime_definitions_identity():
    rewards = json.loads((MODULE / "data/world_catalog.json").read_text(encoding="utf-8"))["rewards"]
    definitions = {
        identifier: {key: value for key, value in row.items() if key not in WORLD_PRESENTATION_FIELDS}
        for identifier, row in rewards.items()
    }
    canonical = json.dumps(definitions, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()

UPDATE = "_ZN3sgg8HadesApp6UpdateEf"


def prepare(root, *, process_name=None):
    metadata = json.loads((MODULE / "module.json").read_bytes())
    process = process_name or ("mgt" + root.name[-8:])
    suffix = f"Hades/Game.macOS.app/Contents/MacOS/{process}"
    metadata["targetApplication"].update(processName=process, executablePathSuffix=suffix)
    binary = root / suffix
    binary.parent.mkdir(parents=True)
    (binary.parents[1] / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": process}))
    lua, compiler, flags = require_lua52_native("Hades Direct", language="c")
    subprocess.run([compiler, "-arch", "x86_64", FIXTURES / "direct_target.c", "-o", binary], check=True)
    # The shipping executable carries this entitlement. Without it macOS asks the
    # person at the Mac to approve each attach, and waits.
    entitlements = root / "entitlements.plist"
    entitlements.write_bytes(plistlib.dumps({"com.apple.security.get-task-allow": True}))
    subprocess.run(["codesign", "--sign", "-", "--entitlements", entitlements, binary], check=True, capture_output=True)
    uuid = macho_slice_uuid(binary, target_cputype=CPU_TYPE_X86_64, dashed=True)
    metadata["supportedBuild"]["uuid"] = uuid
    (root / "module.json").write_text(json.dumps(metadata))
    for table in (MODULE / "presentation/Localization").glob("*.json"):
        shutil.copyfile(table, root / table.name)
    (root / "backend").mkdir()
    shutil.copyfile(MODULE / "runtime/hades.lua", root / "backend/runtime.lua")
    (root / "data").mkdir()
    for name in ("catalog.json", "resource_catalog.json", "world_catalog.json", "save_catalog.json"):
        shutil.copyfile(MODULE / "data" / name, root / "data" / name)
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
    (root / "backend/symbols.json").write_text(json.dumps({"symbols": {UPDATE: update_symbol(binary)}}))
    expected = runtime_definitions_identity()
    (root / "setup.lua").write_text(NATIVE + '\nCurrentDeathAreaRoom={Name="DeathArea"}\n'
                                    f'expectedIdentity="{expected}"\n')
    return binary, helper


def update_symbol(binary):
    """Describe the fixture's update function as the shipping symbols.json describes the game's."""
    listing = subprocess.run(["nm", binary], capture_output=True, text=True, check=True).stdout
    address = next(int(row.split()[0], 16) for row in listing.splitlines() if row.endswith(" _" + UPDATE))
    rva = address - 0x100000000
    return {"rva": rva, "prefix": binary.read_bytes()[rva:rva + 16].hex()}


def elapsed(start):
    return round((time.monotonic() - start) * 1000, 3)


# Accepts the connection, then waits like an attach that nobody approves.
SILENT_SERVER = """import os, pathlib, time
pathlib.Path("server.pid").write_text(str(os.getpid()))
while b"vAttach" not in (packet := os.read(0, 4096)):
    if b"$" in packet:
        os.write(0, b"$OK#9a")
time.sleep(60)
"""


class Session(OwnedDirectSession):
    def __init__(self, root, target):
        super().__init__(root, target, "hades", "runtime-request.json", peer_description="Hades Intel peer")

    def send(self, worker, command, name, *, params=None):
        send_direct_request(worker, dict(command=command, id=name, params=params or {}))

    def request(self, worker, command, name, *, params=None):
        stamp = time.monotonic()
        self.send(worker, command, name, params=params)
        row = read_direct_reply(worker, name)
        return row, elapsed(stamp)

    def connect_once(self, binary, name):
        with self.start(binary) as worker:
            return self.request(worker, "connect", name)[0]


def refusals(session, worker, unavailable):
    """Each definite refusal releases the process without a mailbox and leaves nothing to recover."""
    root = session.root
    symbols = root / "backend/symbols.json"
    verified = symbols.read_bytes()
    table = json.loads(verified)
    table["symbols"][UPDATE]["prefix"] = "00" * 16

    def refused(binary, code):
        row = session.connect_once(binary, code)
        assert row["error"]["code"] == code, row
        assert not session.marker.exists(), row
        session.assert_running()
        return row["error"]["presentation"]

    assert refused(unavailable, "debugger_start") == "hades.error.directUnavailable"
    symbols.write_text(json.dumps(table))
    refused(worker, "incompatible")
    symbols.write_bytes(verified)
    for mode, code in (("loading", "runtime_not_ready"), ("refuse", "incompatible")):
        (root / mode).touch()
        refused(worker, code)
        (root / mode).unlink()


def unapproved(session, worker):
    """An attach that never gets approval ends without leaving its server behind."""
    server = session.root / "debugserver"
    server.write_text(f"#!{sys.executable}\n" + SILENT_SERVER)
    server.chmod(0o700)
    started = subprocess.run(["ps", "-o", "lstart=", "-p", str(session.peer.pid)], capture_output=True, text=True,
                             env=dict(os.environ, TZ="UTC", LC_ALL="C"), check=True).stdout
    # Ask the short-lived copy directly, so the test doesn't wait for a player's full budget.
    request = {"id": "wait", "pid": session.peer.pid, "identity": "ps-utc-v1:" + " ".join(started.split()),
               # Foundation's spelling of the resolved path.
               "executable": str(session.target).removeprefix("/private"), "socketPath": str(session.root / "unused.sock"),
               "milliseconds": 27000}
    reply = subprocess.run([worker, session.root / "module.json", "--bootstrap-mailbox"], capture_output=True,
                           input=json.dumps(request).encode() + b"\n", cwd=session.root, env=session.env,
                           timeout=20, check=True)
    row = json.loads(reply.stdout)
    assert row["error"]["code"] == "attach_denied" and row["state"]["pid"] is None, row
    assert row["state"]["cleanupPending"] is False and row["state"]["tainted"] is False, row
    try:
        os.kill(int((session.root / "server.pid").read_text()), 0)
    except ProcessLookupError:
        pass
    else:
        raise AssertionError("the waiting server was left behind")
    session.assert_running()
    server.unlink()


def signalled(session, worker):
    """A signal the game handles while attached reaches it once and does not stop the connection."""
    loading = session.root / "loading"
    loading.touch()
    with session, session.start(worker) as connecting:
        session.send(connecting, "connect", "signal")
        session.wait(session.traced, "the connection never attached")
        os.kill(session.peer.pid, signal.SIGUSR1)
        time.sleep(1)
        loading.unlink()
        row = json.loads(connecting.stdout.readline())
        assert row["ok"] and row["result"]["heroReady"], row
        assert session.line().split()[2] == "1"
        session.assert_running()


def unknown(session, worker):
    """An interrupted connection lets the process go, and is never repeated for it.

    Each case starts a new process behind the previous one's unresolved record,
    as restarting the game does. That record must not block the new process.
    """
    root, marker = session.root, session.marker

    def held():
        pending = marker.read_bytes()
        document = json.loads(pending)
        assert document["pid"] == session.peer.pid and document["schemaVersion"] == 5 and len(document["requests"]) == 1
        record = document["requests"][0]
        assert record["method"] == "connect" and record["outcome"] == "unknown", record
        return pending

    def blocked():
        session.assert_running()
        pending = held()
        refused = session.connect_once(worker, "retry")
        assert refused["error"]["code"] == "outcome_unknown" and refused["error"]["earlierAction"], refused
        assert marker.read_bytes() == pending

    with session:
        (root / "hang").touch()
        row = session.connect_once(worker, "hang")
        assert row["error"]["code"] == "outcome_unknown", row
        blocked()
        (root / "hang").unlink()
    with session:
        (root / "crash").touch()
        row = session.connect_once(worker, "crash")
        assert row["error"]["code"] == "outcome_unknown", row
        # Rosetta ends a process that faulted, once a debugger lets it go. Xcode's LLDB does the same.
        session.peer.wait(5)
        held()
        (root / "crash").unlink()
    with session:
        # The worker dies while its connection is attached and waiting for a frame.
        (root / "loading").touch()
        with session.start(worker) as lost:
            session.send(lost, "connect", "lost")
            session.wait(session.traced, "the connection never attached")
            lost.kill()
        session.wait(lambda: not session.traced(), "the process was not released")
        blocked()
        (root / "loading").unlink()
    with session:
        row = session.connect_once(worker, "restarted")
        assert row["ok"] and row["result"]["heroReady"] and not marker.exists(), row


def journey(session, binary, report, reads):
    """First connection, reconnect from the same and a new worker, and a lost reply."""
    root, marker, line = session.root, session.marker, session.line
    worker = None

    def request(command, name, **kwargs):
        return session.request(worker, command, name, **kwargs)

    def check_speed(state, *, sampled):
        speed = state["features"]["gameSpeed"]
        assert speed["desired"] == 2.5, speed
        assert speed["actual"] == (2.5 if sampled else None), speed
        assert speed["active"] is (True if sampled else None), speed

    def observe(command, name):
        row, duration = request(command, name)
        assert row["ok"] and row["targetScope"]["pid"] == session.peer.pid, row
        status = row["result"]
        assert status["heroReady"] and status["scene"] == "house" and status["health"] == 50, status
        check_speed(status, sampled=True)
        assert status["features"]["gameSpeed"]["errorPresentation"] is None
        if command == "diagnostics":
            report = assert_diagnostic_report(row)
            speed = next(check for check in report["checks"] if check["id"] == "speed")
            assert speed["ok"] and speed["detailArguments"] == ["2.5", "2.5"], speed
            assert speed["detailPresentation"] == {"key": "hades.diagnostics.detail.speedObservedPercent",
                "arguments": [{"kind": "factor", "number": 2.5}, {"kind": "factor", "number": 2.5}]}, speed
        assert not marker.exists()
        return status["target"]["heroId"], duration

    with session.start(binary) as worker:
        assert request("hello", "hello")[0]["ok"]
        saved, _ = request("set_feature", "intent", params={"feature": "gameSpeed", "value": 2.5})
        check_speed(saved["result"], sampled=False)
        hero, report["cold_ms"] = observe("connect", "first")
        state, nanoseconds, _ = line().split()
        assert state == "connected" and line() == "delivered 1"
        report["paused_ms"] = round(int(nanoseconds) / 1e6, 3)
        session.assert_running()
        assert observe("connect", "first")[0] == hero
        check_speed(request("observe_status", "passive")[0]["result"], sampled=False)
        check_speed(request("disconnect", "bye")[0]["result"], sampled=False)
        assert line() == "delivered 2"  # Journaled resident reset, then native speed reset.
        # The mailbox stays in the process. Reconnecting never attaches again.
        (root / "refuse").touch()
        same, report["rejoin_ms"] = observe("connect", "again")
        assert same == hero and line() == "delivered 3"
        assert request("disconnect", "close")[0]["ok"]
        assert line() == "delivered 4"
    with session.start(binary) as worker:
        assert request("hello", "hello")[0]["ok"]
        same, report["worker_rejoin_ms"] = observe("connect", "warm")
        assert same == hero and line() == "delivered 5"
        for i in range(reads):
            current, duration = observe("status", str(i))
            assert current == hero and line() == f"delivered {i + 6}"
            report["read_ms"].append(duration)
        for i, (mode, code) in enumerate((("generation", -1000), ("stack", -1001))):
            (root / mode).touch()
            failed, _ = request("status", mode)
            assert line() == f"declined {code}"
            if mode == "generation":
                assert line() == f"declined {code}"  # Only one renewal, even if Lua changes again.
            assert failed["error"]["code"] == "runtime_not_ready" and not marker.exists(), failed
            (root / mode).unlink()
            assert observe("connect", "resume-" + mode)[0] == hero
            assert line() == f"delivered {reads + 6 + i}"
        (root / "stale").touch()
        stale, _ = request("status", "stale")
        assert stale["error"]["code"] == "restart_required" and not marker.exists(), stale
        assert line() == f"delivered {reads + 8}"
        (root / "stale").unlink()
        assert observe("connect", "matching")[0] == hero and line() == f"delivered {reads + 9}"
        for i, (mode, code) in enumerate((("clock-wait", "runtime_not_ready"),
                                          ("clock-invalid", "debugger_protocol"),
                                          ("clock-code", "debugger_protocol"))):
            (root / mode).touch()
            failure, _ = request("status", mode)
            assert failure["error"]["code"] == code and not marker.exists(), failure
            assert line() == f"delivered {reads + 10 + 2 * i}"
            check_speed(failure["state"], sampled=False)
            (root / mode).unlink()
            assert observe("connect", "recover-" + mode)[0] == hero
            assert line() == f"delivered {reads + 11 + 2 * i}"
        assert observe("diagnostics", "clock")[0] == hero and line() == f"delivered {reads + 16}"
        (root / "clock-verify").touch()
        warning, _ = request("diagnostics", "clock-warning")
        assert line() == f"delivered {reads + 17}" and warning["ok"] and not marker.exists(), warning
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
        assert observe("status", "clock-recovered")[0] == hero and line() == f"delivered {reads + 18}"
        (root / "lose").touch()
        lost, _ = request("status", "lost")
        assert lost["error"]["code"] == "outcome_unknown", lost
        check_speed(lost["state"], sampled=False)
        assert line() == f"delivered {reads + 19}"
        pending = marker.read_bytes()
        document = json.loads(pending)
        assert document["schemaVersion"] == 5 and len(document["requests"]) == 1
        assert document["requests"][0]["outcome"] == "unknown"
    refused = session.connect_once(binary, "retry")
    assert refused["error"]["code"] == "outcome_unknown" and refused["error"]["earlierAction"], refused
    assert marker.read_bytes() == pending
    (root / "done").touch()
    assert line() == f"clock {reads + 15}"
    assert line() == f"done {reads + 19}" and session.peer.wait(5) == 0
    for name in ("refuse", "lose", "done"):
        (root / name).unlink()


def live_changes(session, binary, *, loading=False):
    """Exercise the standard worker against the real resident with synthetic game state."""
    with session.start(binary) as worker:
        def send(command, **params):
            nonlocal seq
            seq += 1
            row, _ = session.request(worker, command, f"live-{seq}", params=params)
            assert row["ok"] and not session.marker.exists(), row
            return row["result"]

        seq = 0
        first = send("connect")
        resource_owner = first["resourceOwnerToken"]
        if loading:
            assert not first["heroReady"] and first["resourcesReady"]
            assert send("set_feature", feature="gameSpeed", value=2)["features"]["gameSpeed"]["actual"] == 2
            assert send("lock_resource", resource="MetaPoints", locked=True, expectedResourceOwner=resource_owner)["resourceLocks"]["MetaPoints"] == 5
            assert send("set_resource", resource="MetaPoints", value=310, expectedResourceOwner=resource_owner)["resources"]["MetaPoints"] == 310
            assert send("set_feature", feature="invincibility", value=True)["features"]["invincibility"]
            assert not send("disable_all")["features"]["invincibility"]
            send("disconnect")
            assert send("connect")["features"]["gameSpeed"]["desired"] == 1
            send("disconnect")
            session.assert_running()
            return
        target = dict(first["target"], metricOwner=first["metricOwner"])
        # The real Worker must reject a Hero-only raw target before enqueueing
        # either an edit or a lock. The native observation remains usable.
        for index, (command, params) in enumerate((
            ("set_value", {"field": "money", "value": 999}),
            ("lock_resource", {"resource": "Money", "locked": True}),
            ("lock_vital", {"vital": "health", "locked": True}),
            ("lock_rerolls", {"locked": True}),
        )):
            refusal, _ = session.request(worker, command, f"unscoped-{index}",
                                         params=dict(params, target=first["target"]))
            assert refusal["error"]["code"] == "stale_target" and not session.marker.exists(), refusal
        unchanged = send("status")
        assert unchanged["money"] == first["money"]
        assert not any(unchanged[key] for key in ("moneyLocked", "healthLocked", "rerollsLocked"))
        # Swap only the loaded save while the game and resident Hero survive.
        # The Worker still knows the old owner; the native preflight must refuse.
        replacement = session.root / "replace-save"
        replacement.touch()
        session.wait(lambda: not replacement.exists(), "native save replacement")
        refusal, _ = session.request(worker, "set_resource", "stale-save-edit", params={
            "resource": "MetaPoints", "value": 999, "expectedResourceOwner": resource_owner})
        assert refusal["error"]["code"] == "runtime_not_ready" and not session.marker.exists(), refusal
        fresh = send("connect")
        assert fresh["target"] == first["target"] and fresh["resources"]["MetaPoints"] == 900
        assert fresh["resourceOwnerToken"] != resource_owner
        resource_owner = fresh["resourceOwnerToken"]
        target = dict(fresh["target"], metricOwner=fresh["metricOwner"])
        assert send("set_feature", feature="invincibility", value=True)["features"]["invincibility"]
        send("save_profile", name="Direct")
        assert send("set_value", target=target, field="money", value=556)["money"] == 556
        assert send("lock_resource", target=target, resource="Money", locked=True)["moneyLocked"]
        assert send("set_value", target=target, field="money", value=555)["moneyLock"] == 555
        assert not send("lock_resource", target=target, resource="Money", locked=False)["moneyLocked"]
        assert send("lock_vital", target=target, vital="health", locked=True)["healthLocked"]
        assert send("lock_rerolls", target=target, locked=True)["rerollsLocked"]
        assert send("set_resource", resource="MetaPoints", value=310, expectedResourceOwner=resource_owner)["resources"]["MetaPoints"] == 310
        assert send("lock_resource", resource="MetaPoints", locked=True, expectedResourceOwner=resource_owner)["resourceLocks"]["MetaPoints"] == 310
        assert "MetaPoints" not in send("lock_resource", resource="MetaPoints", locked=False, expectedResourceOwner=resource_owner)["resourceLocks"]
        assert send("set_feature", feature="gameSpeed", value=2.25)["features"]["gameSpeed"]["actual"] == 2.25
        send("set_boon_rarity", target="Epic", forceLegendary=True, forceDuo=False)
        assert send("set_fishing_chance", chance=0)["fishingChance"] == 0
        assert send("set_chaos_gate_chance", chance=None)["chaosGateChance"] is None
        assert not send("disable_all")["features"]["invincibility"]
        loaded = send("load_profile", name="Direct")
        assert loaded["features"]["invincibility"] and loaded["loadedProfile"] == "Direct"
        send("set_feature", feature="damageMultiplier", value=2)
        send("lock_vital", target=target, vital="health", locked=True)
        send("lock_resource", target=target, resource="Money", locked=True)
        send("lock_rerolls", target=target, locked=True)
        send("lock_resource", resource="MetaPoints", locked=True, expectedResourceOwner=resource_owner)
        preferences = session.root / "Library/Application Support/MacGamingTrainer/hades/preferences.json"
        kept = preferences.read_bytes()
        send("disconnect")
        assert preferences.read_bytes() == kept
        resumed = send("connect")
        assert resumed["features"]["gameSpeed"]["actual"] == 2.5
        assert resumed["features"]["invincibility"] and resumed["features"]["damageMultiplier"] == 2
        assert resumed["healthLocked"] and resumed["moneyLocked"] and resumed["rerollsLocked"]
        assert resumed["resourceLocks"]["MetaPoints"] == 310
        send("disable_all")
        send("disconnect")
        session.assert_running()


def reload_world(session, binary):
    """A save load replaces Lua without restarting the process or the native mailbox."""
    setup = session.root / "setup.lua"
    house = setup.read_text()
    setup.write_text(house + "\nCurrentRun=nil; CurrentDeathAreaRoom=nil; GameState=nil\n")
    with session.start(binary) as worker:
        sequence = 0

        def send(command, **params):
            nonlocal sequence
            sequence += 1
            row, _ = session.request(worker, command, f"reload-{sequence}", params=params)
            assert row["ok"] and not session.marker.exists(), (command, row.get("error"))
            return row["result"]

        def reload(*expected):
            (session.root / "reload").touch()
            events = [row for row in iter(session.line, "reloaded") if not row.startswith("delivered ")]
            assert events == list(expected), events

        menu = send("connect")
        assert session.line().startswith("connected ")
        assert menu["connected"] and not menu["heroReady"], menu
        send("set_feature", feature="invincibility", value=True)
        (session.root / "refuse").touch()  # A second native bootstrap would fail.
        setup.write_text(house)
        reload()
        ready = send("status")
        assert session.line() == "declined -1000"
        assert ready["connected"] and ready["heroReady"] and ready["scene"] == "house", ready
        assert ready["features"]["invincibility"] and ready["invincible"]
        assert send("status")["target"] == ready["target"]
        send("set_value", target=dict(ready["target"], metricOwner=ready["metricOwner"]), field="money", value=555)
        send("disconnect")
        reload()
        rejoined = send("connect")
        assert rejoined["heroReady"] and rejoined["target"] != ready["target"]
        assert rejoined["invincible"] and rejoined["money"] != 555
        reload()
        refused, _ = session.request(worker, "set_value", "old-hero", params={
            "target": dict(rejoined["target"], metricOwner=rejoined["metricOwner"]), "field": "money", "value": 777,
        })
        assert refused["error"]["code"] == "runtime_not_ready" and not session.marker.exists(), refused
        assert session.line() == "declined -1000"
        assert send("connect")["money"] == rejoined["money"]
        send("disconnect")
        (session.root / "stale").touch()
        refused, _ = session.request(worker, "connect", "stale-rejoin")
        assert refused["error"]["code"] == "restart_required" and not session.marker.exists(), refused
        (session.root / "stale").unlink()
        assert send("connect")["invincible"]
        # A save load keeps the clock but ends the lease that set it. The new
        # lease writes the same speed once, so the game can still tell whose
        # exit resets it. Later reads on that lease write nothing.
        assert send("set_feature", feature="gameSpeed", value=2.5)["features"]["gameSpeed"]["actual"] == 2.5
        (session.root / "clock-writes").touch()
        reload()
        for _ in range(2):
            assert send("status")["features"]["gameSpeed"]["actual"] == 2.5
        reload("declined -1000", "speed 2.5")
        (session.root / "clock-writes").unlink()
        send("status")
        send("disable_all")
        send("disconnect")
        (session.root / "refuse").unlink()


def lost_worker(session, binary):
    """A new worker settles a killed worker's reward from the receipt the game kept, and sends nothing again."""
    root, marker, line = session.root, session.marker, session.line
    setup = root / "setup.lua"
    world = setup.read_text()
    setup.write_text(world + "\nfunction GiveLoot() end\n")
    with session:
        with session.start(binary) as lost:
            row, _ = session.request(lost, "connect", "before")
            assert row["ok"] and line().startswith("connected ") and line() == "delivered 1", row
            (root / "hold").touch()
            session.send(lost, "spawn_reward", "reward", params={"target": row["result"]["target"],
                                                                 "reward": "ZeusUpgrade"})
            assert line() == "delivered 2" and line() == "holding"
            lost.kill()
        (root / "hold").unlink()
        pending = marker.read_bytes()
        document = json.loads(pending)
        assert document["schemaVersion"] == 5 and len(document["requests"]) == 1
        record = document["requests"][0]
        assert (record["method"], record["requestId"], record["outcome"]) == ("spawn_reward", "reward", "unknown"), record

        def recover(worker, name, ask="recover-"):
            row, _ = session.request(worker, "core.runtime.recover_outcome", ask + name, params={"requestId": name})
            assert row["ok"] and row["result"]["requestId"] == name, row
            return row["result"]["settled"]

        with session.start(binary) as worker:
            assert not recover(worker, "other") and marker.read_bytes() == pending
            assert recover(worker, "reward")
            history = settled_mailbox_record(marker, session.peer.pid, "reward")
            assert history["ownedMailbox"] == record["ownedMailbox"]
            # An additional lost recovery reply can be proved without a repeat ACK.
            assert recover(worker, "reward", ask="again-")
            row, _ = session.request(worker, "connect", "after")
            assert row["ok"] and row["result"]["heroReady"] and line() == "delivered 3", row
            session.send(worker, "spawn_reward", "after-ack", params={"target": row["result"]["target"],
                                                                       "reward": "ZeusUpgrade"})
            assert line() == "delivered 4"
            lose_settled_reply(worker, marker, session.peer.pid, "after-ack")
        with session.start(binary) as replacement:
            assert not recover(replacement, "reward")
            assert recover(replacement, "after-ack")
            row, _ = session.request(replacement, "connect", "again")
            assert row["ok"] and row["result"]["heroReady"] and line() == "delivered 5", row
        session.assert_running()
    setup.write_text(world)


def refused_rewards(session, binary):
    """The resident's own assertion refuses a reward on a route that stays usable. Any other Lua error does not."""
    root, marker, line = session.root, session.marker, session.line
    setup = root / "setup.lua"
    world = setup.read_text()
    setup.write_text(world + '\nConsumableData = {}\nfunction GiveLoot() error("native loot failed") end\n')
    with session:
        with session.start(binary) as worker:
            row, _ = session.request(worker, "connect", "refusal-connect")
            assert row["ok"] and line().startswith("connected ") and line() == "delivered 1", row
            gem = {"target": row["result"]["target"], "reward": "GemDrop"}
            refused, _ = session.request(worker, "spawn_reward", "refused", params=gem)
            assert line() == "delivered 2"
            assert (refused["error"]["code"], refused["error"]["presentation"]) == (
                "runtime_not_ready", "hades.error.worldUnavailable"), refused
            assert refused["state"]["connected"] and not refused["state"]["heroReady"], refused
            settled_mailbox_record(marker, session.peer.pid, "refused", outcome="settledRefusal")
            row, _ = session.request(worker, "status", "refusal-status")
            assert row["ok"] and row["result"]["heroReady"] and line() == "delivered 3", row
            (root / "hold").touch()
            session.send(worker, "spawn_reward", "held", params=gem)
            assert line() == "delivered 4" and line() == "holding"
            worker.kill()
        (root / "hold").unlink()
        with session.start(binary) as worker:
            # A later worker finds the refusal in the game's kept receipt. It releases the game without claiming an effect.
            row, _ = session.request(worker, "core.runtime.recover_outcome", "recover-held", params={"requestId": "held"})
            assert row["ok"] and not row["result"]["settled"] and row["result"]["releasedUnconfirmed"], row
            row, _ = session.request(worker, "connect", "refusal-reconnect")
            assert row["ok"] and row["result"]["heroReady"] and line() == "delivered 5", row
            failed, _ = session.request(worker, "spawn_reward", "failed", params=dict(gem, reward="ZeusUpgrade"))
            assert line() == "delivered 6"
            assert failed["error"]["code"] == "outcome_unknown" and failed["error"]["completedUnconfirmed"], failed
            assert not failed["state"]["connected"], failed
        session.assert_running()
    setup.write_text(world)


def alternative_plan(session, worker):
    """Try alternate bootstrap and the real clock guard after a competing reservation."""
    root, marker = session.root, session.marker
    trigger = root / "clock-journal-race"
    witness = marker.with_suffix(".json.fixture-before")
    with session:
        with session.start(worker) as variant:
            # Leave the clean connection at 1x so shutdown has no pending
            # reset and the clock-read count has one unambiguous baseline.
            row, _ = session.request(variant, "set_feature", "neutral", params={"feature": "gameSpeed", "value": 1})
            assert row["ok"], row
            row, _ = session.request(variant, "connect", "variant")
            assert row["ok"] and row["result"]["heroReady"] and not marker.exists(), row
            assert row["result"]["features"]["gameSpeed"]["actual"] == 1, row
            assert session.line().split()[0] == "connected"
            assert session.line() == "delivered 1"
            trigger.touch()
            try:
                refused, _ = session.request(variant, "status", "clock-race")
            finally:
                trigger.unlink()
            assert not refused["ok"] and refused["error"]["code"] == "outcome_unknown", refused
            assert refused["error"]["earlierAction"] and not refused["state"]["connected"], refused
            assert session.line() == "delivered 2"
            assert marker.read_bytes() == witness.read_bytes()
            pending = json.loads(marker.read_bytes())
            assert pending["pid"] == session.peer.pid and pending["schemaVersion"] == 5 and len(pending["requests"]) == 1
            assert pending["requests"][0]["method"] == "fixture_clock_race", pending
            retry, _ = session.request(variant, "connect", "blocked")
            assert not retry["ok"] and retry["error"]["code"] == "outcome_unknown", retry
            assert retry["error"]["earlierAction"] and marker.read_bytes() == witness.read_bytes(), retry
        session.assert_running()
        (root / "done").touch()
        try:
            # The racing Status may still sample the clock: it is a pure
            # read, not a second gameplay mutation. Its competing unresolved
            # reservation must nevertheless remain intact, and the preceding
            # reply checks forbid a stale connected projection.
            clock_line = session.line()
            assert clock_line == "clock 2", clock_line
            assert session.line() == "done 2" and session.peer.wait(5) == 0
        finally:
            (root / "done").unlink()
            witness.unlink()


def run(root, target, worker, unavailable, reads=4, variant=None):
    report = {"read_ms": []}
    session = Session(root.resolve(), target)
    with session:
        refusals(session, worker, unavailable)
        unapproved(session, unavailable)
    with session:
        journey(session, worker, report, reads)
    with session:
        live_changes(session, worker)
    with session:
        reload_world(session, worker)
    lost_worker(session, worker)
    refused_rewards(session, worker)
    if variant:
        alternative_plan(session, variant)
    signalled(session, worker)
    unknown(session, worker)
    setup = root / "setup.lua"
    setup.write_text(setup.read_text() + "\nCurrentRun.Hero=nil; CurrentDeathAreaRoom=nil\n")
    with session:
        live_changes(session, worker, loading=True)
    return report
