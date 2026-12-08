"""Hades II lifetime/no-replay recovery contract over the resident Lua boundary."""

import json
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from core.adapter import AdapterError  # noqa: E402
from games.hades2.adapter import Hades2Adapter  # noqa: E402
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context  # noqa: E402
from lua_recovery_contract_helper import FixtureBoundary, RecoveryContractMixin, ready_observation  # noqa: E402


class Hades2Transport(FixtureBoundary):
    last_duration = 0.001
    last_expression_duration = 0.0
    last_attach_profile = {}
    tainted = False

    def __init__(self, game):
        super().__init__(game)
        self.live = True
        self.speed = FakeTimeWarpController()

    def alive(self):
        return self.live

    def attach(self, pid):
        self.pid = pid
        self.live = True

    def detach(self):
        self.live = False
        self.pid = None

    def close(self):
        self.detach()

    def create_time_warp_controller(self, *args):
        return self.speed

    def execute(self, source, **options):
        calls = re.findall(r'__MacGamingTrainerV1\.observe\("([^"]+)",', source)
        if calls:
            method = calls[-1]
        elif "__MacGamingTrainerV1.observeBatch(" in source:
            method = "replay_preferences"
        else:
            raise AssertionError("fixture received an unrecognized resident operation")
        identifier = re.search(r'\["requestId"\]="([^"]+)"', source)
        self.cross(method, identifier.group(1) if identifier else None)
        return json.dumps(ready_observation())

    def acknowledge_result(self):
        pass

    def unknown_error(self):
        self.tainted = True
        return AdapterError("outcome_unknown", "hades2.error.outcomeUnknownGeneric")


class Hades2Backend:
    def __init__(self, game):
        self.game = game
        self.boundary = Hades2Transport(game)
        self.adapter = Hades2Adapter(
            context=game.context,
            transport=self.boundary,
            identity=lambda pid: game.identity,
        )

    def open(self):
        return self.adapter.observe_runtime()

    def status(self):
        return self.adapter.observe_runtime()

    def action(self, request_id):
        return self.adapter.execute("spawn_reward", {"reward": "RoomMoneyDrop", "requestId": request_id})


class Hades2RecoveryFixture:
    game_id = "hades2"

    def __init__(self, directory):
        self.pid = 4242
        self.identity = "birth-A"
        self.calls = []
        self.context = hades2_adapter_context(Path(directory) / "home")
        self.journal_path = self.context.data_dir / "runtime-recovery.json"

    def backend(self):
        return Hades2Backend(self)

    def pending_bytes(self):
        return self.journal_path.read_bytes() if self.journal_path.exists() else None

    def actions(self):
        return [call for call in self.calls if call.method == "spawn_reward"]


class Hades2RuntimeRecoveryContract(RecoveryContractMixin, unittest.TestCase):
    fixture_cls = Hades2RecoveryFixture


if __name__ == "__main__":
    unittest.main()
