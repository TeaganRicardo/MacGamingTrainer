"""A running, unattached game lets the LLDB worker parse its images before Connect stops it.

Fakes stand in for LLDB, the worker process and the game; nothing attaches to a game.
"""

import sys
import tempfile
import threading
import types
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from core.adapter import AdapterError
from core.sidecar import SidecarTerminalError
from core.target_probe import LocatedTarget
from games.hades2 import transport_client
from games.hades2.adapter import Hades2Adapter
from games.hades2.transport_client import Hades2LuaTransport, _LLDBWorkerClient
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

fake_lldb = types.SimpleNamespace(eStateInvalid=0, eStateStopped=5, eStateRunning=6, eStateExited=10, eStateDetached=9)
with patch.dict(sys.modules, {"lldb": fake_lldb}):
    from games.hades2 import transport as worker_transport

EXECUTABLE = "/Games/Hades II.app/Contents/MacOS/Hades II"
fake_lldb.SBError = lambda: types.SimpleNamespace(Fail=lambda: False)

# 1) The worker parses the game image and its dependents once, off the request thread,
#    and attach waits for that parse before it stops the game.
release = threading.Event()
calls = []
attach_saw_parse_done = []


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
        attach_saw_parse_done.append(prewarm_done.is_set())
        return attached_target
    release.wait(5)
    prewarm_done.set()
    return types.SimpleNamespace(IsValid=lambda: True, GetNumModules=lambda: 514)


prewarm_done = threading.Event()
worker = worker_transport.Hades2LuaTransport.__new__(worker_transport.Hades2LuaTransport)
worker.debugger = types.SimpleNamespace(CreateTarget=create_target)
worker._prewarm = None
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
assert worker.prewarm(EXECUTABLE) is False, "a second request started another parse"
assert calls == [] or calls[0][0] == EXECUTABLE
threading.Timer(0.05, release.set).start()
with patch("os.kill"):
    try:
        worker.attach(4242)
    except worker_transport.TransportError as error:
        assert error.presentation == "hades2.error.unsupportedBuild", error.presentation
    else:
        raise AssertionError("the fake build passed the supported-build check")
assert calls[0] == (EXECUTABLE, "arm64-apple-macosx", None, True, calls[0][4])
assert calls[1] == ("",)
assert attach_saw_parse_done == [True], "attach stopped the game before the parse finished"
assert worker.last_attach_profile["prewarmModules"] == 514
assert worker.last_attach_profile["prewarmWait"] >= 0.0
assert worker.prewarm(EXECUTABLE) is False, "a worker parses the game image only once"

# A blocked parser keeps exclusive use of its debugger, even at timeout and shutdown.
release.clear()
prewarm_done.clear()
worker._prewarm = None
assert worker.prewarm(EXECUTABLE) is True
# Use the same module as the worker after the temporary sys.modules patch is restored.
with patch.object(worker_transport, "LLDB_PREWARM_WAIT_SECONDS", 0):
    assert worker.wait_for_prewarm() is False
    try:
        worker.attach(4242)
    except worker_transport.TransportError as error:
        assert error.code == "debugger_unavailable", error.code
    else:
        raise AssertionError("attach entered a debugger still prewarming")
assert calls.count(("",)) == 1, calls
destroyed = []


def destroy(debugger):
    destroyed.append((debugger, prewarm_done.is_set()))


fake_lldb.SBDebugger = types.SimpleNamespace(Destroy=destroy)
old_debugger = worker.debugger
closing = threading.Thread(target=worker.close)
closing.start()
try:
    closing.join(0.05)
    assert closing.is_alive(), "close returned before the parse thread was released"
    assert destroyed == [], destroyed
finally:
    release.set()
    closing.join(2)
assert not closing.is_alive()
assert destroyed == [(old_debugger, True)] and worker.debugger is None


# 2) The Host-side transport starts the worker for one prewarm per worker lifetime.
class FakeSidecar:
    def __init__(self, responses):
        self.responses = list(responses)
        self.calls = []
        self.started = False
        self.terminal = False

    def request(self, method, params=None, *, outcome_unknown_on_loss=False, allow_start=True):
        self.calls.append((method, dict(params or {})))
        response = self.responses.pop(0)
        if isinstance(response, BaseException):
            self.started = False
            self.terminal = True
            raise response
        self.started = True
        return response

    def close(self):
        self.started = False


RELEASED = {"pid": None, "tainted": False, "cleanupPending": False, "pendingResumePid": None}


def hello():
    return {"id": "hello", "result": {"protocolVersion": 1}}


def ok(result=True, **state):
    return {"id": "reply", "result": result, "state": dict(RELEASED, **state)}


def make_transport(*sidecars):
    queue = list(sidecars)
    with patch.object(_LLDBWorkerClient, "_make_sidecar", side_effect=lambda: queue.pop(0)):
        transport = Hades2LuaTransport()
    return transport, queue


with tempfile.TemporaryDirectory(prefix="mgt-hades2-prewarm-") as home:
    socket_path = Path(home) / "mgt-r-h2-4242.sock"
    with patch.object(transport_client, "rendezvous_socket_path", return_value=socket_path):
        sidecar = FakeSidecar([hello(), ok(), ok(), ok(pid=4242)])
        transport, _ = make_transport(sidecar)
        transport.prewarm(4242, EXECUTABLE)
        transport.prewarm(4242, EXECUTABLE)
        assert sidecar.calls == [("hello", {}), ("transport.prewarm", {"executable": EXECUTABLE})]
        transport.attach(4242)
        assert sidecar.calls[-2:] == [("transport.wait_for_prewarm", {}), ("transport.attach", {"pid": 4242})]

        # Timeout or reply loss on the read-only wait retires the worker before attach.
        for response in (ok(False), SidecarTerminalError("worker exited during wait")):
            blocked = FakeSidecar([hello(), ok(), response])
            fresh = FakeSidecar([hello(), ok(pid=4242)])
            with patch.object(_LLDBWorkerClient, "_make_sidecar", side_effect=[blocked, fresh]):
                transport = Hades2LuaTransport()
                transport.prewarm(4242, EXECUTABLE)
                transport.attach(4242)
            assert not blocked.started
            assert blocked.calls[-1] == ("transport.wait_for_prewarm", {})
            assert transport.pid == 4242
            assert fresh.calls == [("hello", {}), ("transport.attach", {"pid": 4242})]

        # Quit can retire a worker that has received no attach request without waiting on LLDB.
        closing_sidecar = FakeSidecar([hello(), ok()])
        transport, _ = make_transport(closing_sidecar)
        transport.prewarm(4242, EXECUTABLE)
        transport.close()
        assert not closing_sidecar.started
        assert closing_sidecar.calls == [("hello", {}), ("transport.prewarm", {"executable": EXECUTABLE})]

        # A game that already carries the native mailbox connects without LLDB.
        socket_path.touch()
        idle = FakeSidecar([])
        transport, _ = make_transport(idle)
        transport.prewarm(4242, EXECUTABLE)
        assert idle.calls == []
        socket_path.unlink()

        # A lost prewarm reply attached nothing, so Connect still gets a fresh worker.
        lost = FakeSidecar([hello(), SidecarTerminalError("worker exited")])
        fresh = FakeSidecar([hello(), ok(pid=4242)])
        with patch.object(_LLDBWorkerClient, "_make_sidecar", side_effect=[lost, fresh]):
            transport = Hades2LuaTransport()
            try:
                transport.prewarm(4242, EXECUTABLE)
            except AdapterError as error:
                assert error.code == "restart_required", error.code
            else:
                raise AssertionError("the lost prewarm reply was not reported")
            transport.attach(4242)
        assert transport.pid == 4242
        assert fresh.calls == [("hello", {}), ("transport.attach", {"pid": 4242})]


# 3) The status probe asks for a prewarm only while the game runs unattached, and
#    a debugger failure never fails the probe.
class FixtureTransport:
    def __init__(self, pid=None, failure=None):
        self.pid = pid
        self.tainted = False
        self.last_duration = 0.0
        self.last_attach_profile = {}
        self.prewarms = []
        self.failure = failure

    def alive(self):
        return self.pid is not None

    def prewarm(self, pid, executable):
        self.prewarms.append((pid, executable))
        if self.failure is not None:
            raise self.failure

    def close(self):
        self.pid = None

    def create_time_warp_controller(self, *args):
        return FakeTimeWarpController()


with tempfile.TemporaryDirectory(prefix="mgt-hades2-prewarm-") as home:
    context = hades2_adapter_context(home)
    target = LocatedTarget(4242, Path(EXECUTABLE), Path("/Games/Hades II.app"))
    with patch("games.hades2.adapter.locate_target", return_value=target):
        unattached = FixtureTransport()
        Hades2Adapter(context=context, transport=unattached).dispatch("observe_status", {}, "running")
        assert unattached.prewarms == [(4242, Path(EXECUTABLE))]

        attached = FixtureTransport(pid=4242)
        Hades2Adapter(context=context, transport=attached).dispatch("observe_status", {}, "attached")
        assert attached.prewarms == []

        failing = FixtureTransport(failure=AdapterError("debugger_unavailable", "hades2.error.debuggerUnavailable"))
        state = Hades2Adapter(context=context, transport=failing).dispatch("observe_status", {}, "failing")
        assert failing.prewarms and state["pid"] == 4242

    with patch("games.hades2.adapter.locate_target", return_value=None):
        absent = FixtureTransport()
        Hades2Adapter(context=context, transport=absent).dispatch("observe_status", {}, "absent")
        assert absent.prewarms == []

print("hades2 LLDB prewarm: ok")
