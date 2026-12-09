"""Native clock dispatch failures use the owning game's recovery semantics."""

from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

import mailbox_rendezvous_control_fixture
from games.hades.direct_mailbox import _HadesRendezvousTimeWarp


class GameControlPublicationTest(mailbox_rendezvous_control_fixture.ControlPublicationTest):
    not_sent_code = "not_connected"
    wrong_peer_code = "incompatible"

    @staticmethod
    def controller(transport):
        return _HadesRendezvousTimeWarp(transport)


if __name__ == "__main__":
    unittest.main()
