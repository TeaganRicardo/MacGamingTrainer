"""Direct resident commands own their lease independently of the debugger."""

import os
import sys
from pathlib import Path
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError
from core.mailbox_rendezvous import MGT_RDV_OK, RendezvousMismatchError, RendezvousPing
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
    rendezvous.ping.return_value = None if cold else RendezvousPing(pid, ready=True, tainted=False, flags=1)
    rendezvous.install_slot.return_value = (MGT_RDV_OK, "")
    calls = Mock()
    calls.attach_mock(rendezvous, "rendezvous")

    with (
        patch.object(transport, "_rendezvous_client", return_value=rendezvous),
        patch.object(transport, "_call", return_value=True) as rpc,
        patch.object(transport_client, "Hades2CommandMailbox", return_value=lease),
    ):
        calls.attach_mock(rpc, "worker")
        transport.attach(pid)
        assert transport.alive()
        assert transport.last_attach_profile["coldBootstrap" if cold else "warmRendezvous"]
        methods = [call[0] for call in calls.mock_calls]
        expected = ["rendezvous.ping", "rendezvous.install_slot"]
        if cold:
            expected.insert(1, "worker")
            rpc.assert_called_once_with("transport.bootstrap_mailbox", {"pid": pid, "socketPath": str(path)})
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

print("hades2_direct_mailbox_transport_ok")
