"""Native clock dispatch failures use the owning game's recovery semantics."""

from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

import mailbox_rendezvous_control_fixture
from games.hades2.transport_client import RemoteProcessTimeWarpController


class GameControlPublicationTest(mailbox_rendezvous_control_fixture.ControlPublicationTest):
    not_sent_code = "disconnected"
    wrong_peer_code = "disconnected"

    @staticmethod
    def controller(transport):
        controller = RemoteProcessTimeWarpController(transport, helper_path="/fixture/helper.dylib", image_names=[])
        controller._helper_uuid_cache = bytes(16)
        return controller


if __name__ == "__main__":
    unittest.main()
