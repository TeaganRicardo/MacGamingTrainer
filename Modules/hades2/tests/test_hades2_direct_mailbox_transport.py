"""Direct resident commands own their lease independently of the debugger."""

import os
import sys
from pathlib import Path
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError
from core.sidecar import SidecarTerminalError
from core.mailbox_rendezvous import MGT_RDV_OK, RendezvousMismatchError, RendezvousPing, RendezvousProtocolError
from games.hades2 import transport_client

pid = os.getpid()
path = Path("/private/tmp/test-hades2-rendezvous.sock")


def assert_error(operation, code):
    try:
        operation()
    except AdapterError as error:
        assert error.code == code, error.code
    else:
        raise AssertionError(f"{code} was not raised")


for cold in (False, True):
    transport = transport_client.Hades2LuaTransport()
    lease = Mock(tainted=False, last_profile={"executionSeconds": 0.002})
    lease.execute.return_value = "receipt"
    rendezvous = Mock(socket_path=path)
    rendezvous.ping.return_value = None if cold else RendezvousPing(pid, ready=True, tainted=False)
    rendezvous.install_slot.return_value = (MGT_RDV_OK, "")
    calls = Mock()
    calls.attach_mock(rendezvous, "rendezvous")

    with (
        patch.object(transport, "_rendezvous_client", return_value=rendezvous),
        patch.object(transport, "_call", return_value=True) as rpc,
        patch.object(transport_client, "Hades2CommandMailbox", return_value=lease),
        patch.object(transport_client, "process_identity", return_value="birth"),
    ):
        calls.attach_mock(rpc, "worker")
        transport.attach(pid)
        assert transport.alive()
        assert transport.last_attach_profile["coldBootstrap" if cold else "warmRendezvous"]
        methods = [call[0] for call in calls.mock_calls]
        expected = ["rendezvous.ping", "rendezvous.install_slot"]
        if cold:
            expected.insert(1, "worker")
            rpc.assert_called_once_with("transport.bootstrap_mailbox", {"pid": pid, "processIdentity": "birth", "socketPath": str(path)})
        assert methods == expected, methods
        assert transport.execute("return 'receipt'") == "receipt"
        transport.acknowledge_result()
        lease.acknowledge.assert_called_once_with()
        lease.tainted = True
        assert_error(lambda: transport.execute("mutate"), "restart_required")
        lease.execute.assert_called_once()
        transport.detach()
        lease.close.assert_called_once_with()
        assert transport.pid is None
        assert rpc.call_count == int(cold)

mismatch = transport_client.Hades2LuaTransport()
forged = Mock()
forged.ping.side_effect = RendezvousMismatchError("different helper")
with patch.object(mismatch, "_rendezvous_client", return_value=forged), patch.object(mismatch, "_call") as rpc:
    assert_error(lambda: mismatch.attach(pid), "incompatible")
    forged.install_slot.assert_not_called()
    rpc.assert_not_called()

def test_pid_reuse_replaces_direct_mailbox():
    transport = transport_client.Hades2LuaTransport()
    old_lease, new_lease = Mock(tainted=False), Mock(tainted=False)
    socket_client = Mock(socket_path=path)
    socket_client.ping.return_value = RendezvousPing(pid, ready=True, tainted=False)
    socket_client.install_slot.return_value = (MGT_RDV_OK, "")
    with (
        patch.object(transport, "_rendezvous_client", return_value=socket_client),
        patch.object(transport_client, "process_identity", side_effect=["old", "old", None, "new"]),
        patch.object(transport_client, "Hades2CommandMailbox", side_effect=[old_lease, new_lease]),
    ):
        transport.attach(pid)
        transport.attach(pid)
        assert transport.last_attach_profile["reused"]
        socket_client.install_slot.assert_called_once_with(old_lease)
        assert_error(lambda: transport.attach(pid), "disconnected")
        old_lease.close.assert_not_called()
        transport.attach(pid)
        old_lease.close.assert_called_once_with()
        assert socket_client.install_slot.call_count == 2
        socket_client.install_slot.assert_called_with(new_lease)
        transport.detach()


def test_fallback_is_limited_to_read_only_probe():
    for error in (TimeoutError("ping timed out"), RendezvousProtocolError("protocol not established")):
        transport = transport_client.Hades2LuaTransport()
        socket_client = Mock()
        socket_client.ping.side_effect = error
        with (
            patch.object(transport, "_rendezvous_client", return_value=socket_client),
            patch.object(transport, "_call") as rpc,
        ):
            transport.attach(pid)
            rpc.assert_called_once_with("transport.attach", {"pid": pid})
            socket_client.install_slot.assert_not_called()

    transport = transport_client.Hades2LuaTransport()
    socket_client = Mock(socket_path=path)
    socket_client.ping.return_value = None
    socket_client.install_slot.side_effect = RendezvousProtocolError("slot reply lost")
    with (
        patch.object(transport, "_rendezvous_client", return_value=socket_client),
        patch.object(transport, "_call", return_value=True) as rpc,
        patch.object(transport_client, "Hades2CommandMailbox") as mailbox,
        patch.object(transport_client, "process_identity", return_value="birth"),
    ):
        assert_error(lambda: transport.attach(pid), "incompatible")
        rpc.assert_called_once_with("transport.bootstrap_mailbox", {"pid": pid, "processIdentity": "birth", "socketPath": str(path)})
        mailbox.return_value.close.assert_called_once_with()


def test_bootstrap_requires_explicit_untainted_release():
    released = {"pid": None, "cleanupPending": False, "pendingResumePid": None, "tainted": False}
    for state in (None, {**released, "tainted": True}, {**released, "pendingResumePid": pid}):
        sidecar = Mock(started=True, terminal=False)
        sidecar.request.side_effect = [{"result": {"protocolVersion": 1}}, {"result": True, "state": state}]
        sidecar.invalidate.side_effect = SidecarTerminalError("release not confirmed", outcome_unknown=True)
        worker = transport_client._LLDBWorkerClient(sidecar=sidecar)
        assert_error(lambda: worker.call("transport.bootstrap_mailbox"), "outcome_unknown")
        assert worker.terminal


def test_bootstrap_listener_failure_requires_verified_release_to_fall_back():
    released = {"pid": None, "cleanupPending": False, "pendingResumePid": None, "tainted": False}
    for state in (
        None, {**released, "pid": pid}, {**released, "tainted": True},
        {**released, "cleanupPending": True}, {**released, "pendingResumePid": pid},
    ):
        assert_bootstrap_refusal("rendezvous_unavailable", state, "outcome_unknown")
    assert_bootstrap_refusal("incompatible", released, "incompatible", "hades2.error.unsupportedBuild")


def assert_bootstrap_refusal(code, state, expected, presentation="hades2.error.commandConnectionUnavailable"):
    rendezvous = Mock(socket_path=path)
    rendezvous.ping.return_value = None
    sidecar = Mock(started=True, terminal=False)
    sidecar.request.side_effect = [
        {"result": {"protocolVersion": 1}},
        {"error": {"code": code, "presentation": presentation}, "state": state},
    ]
    sidecar.invalidate.side_effect = SidecarTerminalError("release not confirmed", outcome_unknown=True)
    with (
        patch.object(transport_client._LLDBWorkerClient, "_make_sidecar", return_value=sidecar),
        patch.object(transport_client.Hades2LuaTransport, "_rendezvous_client", return_value=rendezvous),
        patch.object(transport_client, "process_identity", return_value="birth"),
    ):
        transport = transport_client.Hades2LuaTransport()
        assert_error(lambda: transport.attach(pid), expected)
    assert [call.args[0] for call in sidecar.request.call_args_list] == ["hello", "transport.bootstrap_mailbox"]
    rendezvous.install_slot.assert_not_called()


test_pid_reuse_replaces_direct_mailbox()
test_fallback_is_limited_to_read_only_probe()
test_bootstrap_listener_failure_requires_verified_release_to_fall_back()
test_bootstrap_requires_explicit_untainted_release()

print("hades2_direct_mailbox_transport_ok")
