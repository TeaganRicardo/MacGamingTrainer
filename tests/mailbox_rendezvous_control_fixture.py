"""Portable mock-socket checks for a game-owned native control implementation."""

from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from core.adapter import AdapterError
from core.mailbox_rendezvous import MailboxRendezvousClient


class ControlPublicationTest(unittest.TestCase):
    def test_connection_and_peer_lookup_failures_do_not_poison(self):
        for socket_method in ("socket", "connect", "getsockopt"):
            with self.subTest(socket_method=socket_method):
                transport = self.transport()
                sock = self.socket_for(transport)
                failure = ConnectionRefusedError("fixture pre-send failure")
                options = {"return_value": sock}
                if socket_method == "socket":
                    options["side_effect"] = failure
                else:
                    getattr(sock, socket_method).side_effect = failure
                with patch("core.mailbox_rendezvous.socket.socket", **options):
                    with self.assertRaises(AdapterError) as error:
                        self.controller(transport).set_speed(2.0)
                self.assertEqual(error.exception.code, self.not_sent_code)
                self.assertFalse(transport.tainted)
                sock.sendall.assert_not_called()
                sock.recv.assert_not_called()
                if socket_method == "socket":
                    sock.close.assert_not_called()
                else:
                    sock.close.assert_called_once()

    def test_wrong_peer_pid_is_refused_before_sending(self):
        transport = self.transport()
        sock = self.socket_for(transport)
        sock.getsockopt.return_value = transport.pid + 1
        with patch("core.mailbox_rendezvous.socket.socket", return_value=sock):
            with self.assertRaises(AdapterError) as error:
                self.controller(transport).set_speed(2.0)
        self.assertEqual(error.exception.code, self.wrong_peer_code)
        self.assertFalse(transport.tainted)
        sock.sendall.assert_not_called()
        sock.close.assert_called_once()

    def test_send_and_receive_failures_poison_after_publication_begins(self):
        for socket_method, lost_with in (
            ("sendall", TimeoutError("fixture send failure")),
            ("recv", TimeoutError("fixture lost reply")),
            ("recv", None),
        ):
            with self.subTest(socket_method=socket_method, lost_with=lost_with):
                transport = self.transport()
                speed = self.controller(transport)
                sock = self.socket_for(transport)
                if lost_with is None:
                    sock.recv.return_value = b""
                else:
                    getattr(sock, socket_method).side_effect = lost_with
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
            Path("/fixture/mailbox.sock"), pid, dylib_uuid_bytes=bytes(16), game_uuid_bytes=bytes(16)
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
