"""Time Warp distinguishes unreachable rendezvous from an uncertain write."""

from pathlib import Path
from types import SimpleNamespace
import sys
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError
from core.mailbox_rendezvous import MailboxRendezvousClient
from games.hades.direct_mailbox import _HadesRendezvousTimeWarp
from games.hades2.transport_client import RemoteProcessTimeWarpController


class ControlPublicationTest(unittest.TestCase):
    def test_connection_and_peer_lookup_failures_do_not_poison_either_game(self):
        for game, controller, error_code in (
            ("hades", _HadesRendezvousTimeWarp, "not_connected"),
            ("hades2", self.hades2_controller, "disconnected"),
        ):
            for socket_method in ("connect", "getsockopt"):
                with self.subTest(game=game, socket_method=socket_method):
                    transport = self.transport()
                    sock = self.socket_for(transport)
                    getattr(sock, socket_method).side_effect = ConnectionRefusedError("fixture pre-send failure")
                    with patch("core.mailbox_rendezvous.socket.socket", return_value=sock):
                        with self.assertRaises(AdapterError) as error:
                            controller(transport).set_speed(2.0)
                    self.assertEqual(error.exception.code, error_code)
                    self.assertFalse(transport.tainted)
                    sock.sendall.assert_not_called()
                    sock.recv.assert_not_called()
                    sock.close.assert_called_once()

    def test_wrong_peer_pid_is_refused_before_sending(self):
        for controller, error_code in (
            (_HadesRendezvousTimeWarp, "incompatible"),
            (self.hades2_controller, "disconnected"),
        ):
            with self.subTest(error_code=error_code):
                transport = self.transport()
                sock = self.socket_for(transport)
                sock.getsockopt.return_value = transport.pid + 1
                with patch("core.mailbox_rendezvous.socket.socket", return_value=sock):
                    with self.assertRaises(AdapterError) as error:
                        controller(transport).set_speed(2.0)
                self.assertEqual(error.exception.code, error_code)
                self.assertFalse(transport.tainted)
                sock.sendall.assert_not_called()
                sock.close.assert_called_once()

    def test_send_and_receive_failures_poison_both_games_after_publication_begins(self):
        for game, controller in (
            ("hades", _HadesRendezvousTimeWarp),
            ("hades2", self.hades2_controller),
        ):
            for socket_method, error in (
                ("sendall", TimeoutError("fixture send failure")),
                ("recv", TimeoutError("fixture lost reply")),
                ("recv", None),
            ):
                with self.subTest(game=game, socket_method=socket_method, lost_with=error):
                    transport = self.transport()
                    speed = controller(transport)
                    sock = self.socket_for(transport)
                    if error is None:
                        sock.recv.return_value = b""
                    else:
                        getattr(sock, socket_method).side_effect = error
                    with patch("core.mailbox_rendezvous.socket.socket", return_value=sock) as open_socket:
                        with self.assertRaises(AdapterError) as error:
                            speed.set_speed(2.0)
                        self.assertEqual(error.exception.code, "outcome_unknown")
                        self.assertTrue(transport.tainted)
                        with self.assertRaises(AdapterError) as error:
                            speed.set_speed(2.0)
                        self.assertEqual(error.exception.code, "restart_required")
                    open_socket.assert_called_once()
                    sock.sendall.assert_called_once()
                    if socket_method == "recv":
                        sock.recv.assert_called_once()
                    sock.close.assert_called_once()

    @staticmethod
    def transport():
        pid = 42
        client = MailboxRendezvousClient(
            Path("/fixture/hades.sock"), pid, dylib_uuid_bytes=bytes(16), game_uuid_bytes=bytes(16)
        )
        lease = SimpleNamespace(installed=True, generation_hi=1, generation_lo=2)
        return SimpleNamespace(
            pid=pid,
            alive=lambda: True,
            tainted=False,
            _client=client,
            _mailbox=lease,
            _direct_client=client,
            _direct_mailbox=lease,
        )

    @staticmethod
    def socket_for(transport):
        sock = Mock()
        sock.getsockopt.return_value = transport.pid
        return sock

    @staticmethod
    def hades2_controller(transport):
        speed = RemoteProcessTimeWarpController(transport, helper_path="/fixture/helper.dylib", image_names=[])
        speed._helper_uuid_cache = bytes(16)
        return speed


if __name__ == "__main__":
    unittest.main()
