"""Exercise discovery, prewarm and Connect with no real debugger or game."""

from contextlib import contextmanager, nullcontext
from queue import SimpleQueue
import subprocess
import sys
import tempfile
import time
import types
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from core.adapter import AdapterError
from core.sidecar import JsonLineSidecarClient
from core.target_probe import LocatedTarget
from games.hades2 import adapter as adapter_module, transport_client
from games.hades2.adapter import Hades2Adapter
from games.hades2.transport_client import Hades2LuaTransport, _LLDBWorkerClient
from hades2_adapter_fixture import hades2_adapter_context

fake_lldb = types.SimpleNamespace(eStateInvalid=0, eStateStopped=5, eStateRunning=6, eStateExited=10, eStateDetached=9)
with patch.dict(sys.modules, {"lldb": fake_lldb}):
    from games.hades2 import transport as worker_transport

PID = 4242
BUNDLE = Path("/Games/Hades II.app")
EXECUTABLE = BUNDLE / "Contents/MacOS/Hades II"
fake_lldb.SBError = lambda: types.SimpleNamespace(Fail=lambda: False)


def test_worker_parses_before_attach():
    calls = []

    class Process:
        state = fake_lldb.eStateStopped

        def GetState(self):
            return self.state

        def IsValid(self):
            return True

        def Detach(self):
            self.state = fake_lldb.eStateDetached
            return types.SimpleNamespace(Success=lambda: True, Fail=lambda: False)

    process = Process()
    attached_target = types.SimpleNamespace(
        AttachToProcessWithID=lambda listener, pid, error: process,
        GetModuleAtIndex=lambda index: types.SimpleNamespace(GetUUIDString=lambda: "other-build"),
        GetTriple=lambda: "arm64-apple-macosx",
        DeleteAllBreakpoints=lambda: None,
    )

    def create_target(*args):
        calls.append(args)
        if args == ("",):
            return attached_target
        return types.SimpleNamespace(IsValid=lambda: True, GetNumModules=lambda: 514)

    worker = worker_transport.Hades2LuaTransport.__new__(worker_transport.Hades2LuaTransport)
    worker.debugger = types.SimpleNamespace(CreateTarget=create_target)
    worker.last_prewarm_profile = {}
    worker.listener = None
    worker.target = None
    worker.process = None
    worker.pid = None
    worker.addresses = {}
    worker.tainted = False
    worker._mailbox = None
    worker.mailbox_mode = "lldb"
    worker.native_runtime_installer = None
    worker.native_mailbox_library = None
    worker.runtime_uuid = None
    worker.known_uuid = "supported-build"
    worker.symbols = {}
    worker.last_attach_profile = {}
    worker.focus_original = None
    worker.stop = lambda deadline, **observation: None
    worker.restore_focus = lambda: None
    worker.drain = lambda: None

    assert worker.prewarm(EXECUTABLE) is True
    assert worker.prewarm(EXECUTABLE) is False
    assert len(calls) == 1 and calls[0][:-1] == (str(EXECUTABLE), "arm64-apple-macosx", None, True)
    with patch("os.kill"):
        try:
            worker.attach(PID)
        except worker_transport.TransportError as error:
            assert error.presentation == "hades2.error.unsupportedBuild", error.presentation
        else:
            raise AssertionError("the fake build passed the supported-build check")
    assert calls[1:] == [("",)]
    assert worker.last_attach_profile["prewarmModules"] == 514
    assert worker.last_attach_profile["prewarmSeconds"] >= 0


# The backend uses real JSONL pipes and process termination. The child only
# records protocol methods and can withhold a particular reply.
SIDECAR = r"""
import json, sys, threading
from pathlib import Path

log = Path(sys.argv[1])
stall = sys.argv[2]
pid = None
for raw in sys.stdin:
    request = json.loads(raw)
    method = request["method"]
    with log.open("a") as output:
        output.write(method + "\n")
    if method == stall:
        threading.Event().wait(45)
    if method == "transport.attach" and stall == "drop-attach":
        break
    if method == "hello":
        result = {"protocolVersion": 1}
    else:
        result = True
        if method == "transport.attach":
            pid = request["params"]["pid"]
        if method in ("transport.detach", "transport.close"):
            pid = None
    print(json.dumps({"id": request["id"], "result": result, "state": {
        "pid": pid, "tainted": False, "cleanupPending": False, "pendingResumePid": None,
    }}), flush=True)
"""


def wait_until(condition):
    deadline = time.monotonic() + 5
    while not condition() and time.monotonic() < deadline:
        time.sleep(0.005)
    assert condition()


class TestTargetExit:
    def __init__(self, _pid):
        self.events = SimpleQueue()
        self.stopped = False

    def wait(self):
        return self.events.get()

    def stop(self):
        self.stopped = True
        self.events.put(False)


@contextmanager
def app_fixture(*, stall="", native_mailbox=False, pid=PID, target_exit=TestTargetExit):
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-prewarm-") as directory:
        root = Path(directory)
        warm_log = root / "warm.jsonl"
        cold_log = root / "cold.jsonl"
        socket_path = root / "mgt-r-h2-4242.sock"
        if native_mailbox:
            socket_path.touch()
        processes = {}

        def make_sidecar(*, process_factory=subprocess.Popen):
            speculative = process_factory is not subprocess.Popen

            def start(*args, **kwargs):
                process = process_factory(*args, **kwargs)
                processes["warm" if speculative else "cold"] = process
                return process

            return JsonLineSidecarClient(
                [sys.executable, "-u", "-c", SIDECAR, str(warm_log if speculative else cold_log),
                 stall if speculative and stall else "none"],
                reply_timeout_seconds=30,
                process_factory=start,
                child_owns_cleanup=True,
                child_cleanup_pending=False,
            )

        watcher = patch.object(transport_client, "_PrewarmTargetExit", side_effect=target_exit) if target_exit else nullcontext()
        with (
            watcher,
            patch.object(_LLDBWorkerClient, "_make_sidecar", side_effect=make_sidecar),
            patch.object(transport_client, "rendezvous_socket_path", return_value=socket_path),
            patch.object(adapter_module, "locate_target", return_value=LocatedTarget(pid, EXECUTABLE, BUNDLE)),
            patch.object(adapter_module.preparation, "compatibility", return_value={"version": "1.0", "steam_build": "test"}),
        ):
            transport = Hades2LuaTransport()
            adapter = Hades2Adapter(context=hades2_adapter_context(root / "home"), transport=transport, identity=lambda pid: "birth")
            try:
                yield adapter, transport, warm_log, cold_log, processes
            finally:
                adapter.close()
                for process in processes.copy().values():
                    process.wait(timeout=5)


def methods(log):
    return log.read_text().splitlines() if log.exists() else []


def discover(adapter, pid=PID):
    started = time.monotonic()
    state = adapter.dispatch("scan", {}, "app-discovery")
    assert time.monotonic() - started < 4, "discovery waited for the LLDB worker"
    assert state["pid"] == pid and state["connected"] is False


def connect(adapter):
    # Stop at attachment so the fixture does not need a Lua runtime.
    state = adapter.dispatch("connect", {"probeRuntime": False, "recoverLostAttach": True}, "app-connect")
    assert state["pid"] == PID and state["connected"] is True


test_worker_parses_before_attach()

# App startup and detached refresh use scan. Connect must take the candidate
# that parsed the image before the user sent the Connect command.
with app_fixture() as (adapter, transport, warm_log, cold_log, processes):
    adapter.dispatch("observe_status", {}, "app-recovery-refresh")
    assert transport._prewarm is None and not processes
    discover(adapter)
    wait_until(lambda: transport._prewarm._ready_worker is not None)
    adapter.dispatch("scan", {}, "app-refresh")
    assert methods(warm_log) == ["hello", "transport.prewarm"]
    assert not methods(cold_log) and transport.pid is None
    watched = transport._prewarm._target_exit
    connect(adapter)
    assert watched.stopped and processes["warm"].poll() is None
    assert methods(warm_log) == ["hello", "transport.prewarm", "transport.attach"]
    assert not methods(cold_log)

# Neither a blocked hello nor a blocked parse reply may hold up either
# discovery or a later recovery observation. Connect takes the independent
# cold path and retires the child that has never received an attachment.
for blocked in ("hello", "transport.prewarm"):
    with app_fixture(stall=blocked) as (adapter, transport, warm_log, cold_log, processes):
        discover(adapter)
        wait_until(lambda: blocked in methods(warm_log))
        started = time.monotonic()
        observation = adapter.dispatch("observe_status", {}, "app-recovery-refresh")
        assert observation["pid"] == PID and observation["connected"] is False
        connect(adapter)
        assert time.monotonic() - started < 4, "recovery or Connect waited for the stalled worker"
        assert methods(cold_log) == ["hello", "transport.attach"]
        assert "transport.attach" not in methods(warm_log)
        assert processes["warm"].wait(timeout=5) != 0

with app_fixture(stall="drop-attach") as (adapter, transport, warm_log, cold_log, processes):
    discover(adapter)
    wait_until(lambda: transport._prewarm._ready_worker is not None)
    try:
        connect(adapter)
    except AdapterError as error:
        assert error.code == "restart_required"
    else:
        raise AssertionError("Connect accepted an unacknowledged attachment")
    assert methods(warm_log) == ["hello", "transport.prewarm", "transport.attach"]
    assert not methods(cold_log), "Connect replayed the attach request after losing the reply"

with app_fixture(stall="transport.prewarm") as (adapter, transport, warm_log, cold_log, processes):
    discover(adapter)
    wait_until(lambda: "transport.prewarm" in methods(warm_log))
    adapter.close()
    assert processes["warm"].wait(timeout=5) != 0
    assert methods(warm_log) == ["hello", "transport.prewarm"] and not methods(cold_log)

# Exit is independent of the Host session, including disconnected games that
# never sent Connect or another scan. Exercise both an idle and a parsing child.
for stall in ("", "transport.prewarm"):
    with app_fixture(stall=stall) as (adapter, transport, warm_log, cold_log, processes):
        discover(adapter)
        if stall:
            wait_until(lambda: stall in methods(warm_log))
        else:
            wait_until(lambda: transport._prewarm._ready_worker is not None)
        transport._prewarm._target_exit.events.put(True)
        assert processes["warm"].wait(timeout=5) != 0
        assert methods(warm_log) == ["hello", "transport.prewarm"] and not methods(cold_log)
        assert transport._prewarm._ready_worker is None

with app_fixture() as (adapter, transport, warm_log, cold_log, processes):
    discover(adapter)
    wait_until(lambda: transport._prewarm._ready_worker is not None)
    old_child = processes["warm"]
    with patch.object(adapter_module, "locate_target", return_value=LocatedTarget(PID + 1, EXECUTABLE, BUNDLE)):
        discover(adapter, PID + 1)
        assert old_child.wait(timeout=5) != 0
        wait_until(lambda: transport._prewarm._ready_worker is not None)
        assert transport._prewarm.pid == PID + 1 and processes["warm"] is not old_child


def vanished_before_registration(_pid):
    raise ProcessLookupError("game exited before registering the watcher")


with app_fixture(target_exit=vanished_before_registration) as (adapter, transport, warm_log, cold_log, processes):
    discover(adapter)
    assert transport._prewarm is None and not processes
    connect(adapter)
    assert not methods(warm_log) and methods(cold_log) == ["hello", "transport.attach"]

# Use the actual Darwin exit notification on an owned non-game process.
if sys.platform == "darwin":
    with subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()"], stdin=subprocess.PIPE) as target:
        try:
            with app_fixture(pid=target.pid, target_exit=None) as (adapter, transport, warm_log, cold_log, processes):
                discover(adapter, target.pid)
                wait_until(lambda: transport._prewarm._ready_worker is not None)
                target.stdin.close()
                assert target.wait(timeout=5) == 0
                assert processes["warm"].wait(timeout=5) != 0
                assert not methods(cold_log)
        finally:
            if target.poll() is None:
                target.kill()

# Discovery can skip a process that already carries a native rendezvous socket.
with app_fixture(native_mailbox=True) as (adapter, transport, warm_log, cold_log, processes):
    discover(adapter)
    assert transport._prewarm is None and not processes

print("hades2 LLDB prewarm: ok")
