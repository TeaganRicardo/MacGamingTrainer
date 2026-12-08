"""Hades I lifetime/no-replay recovery contract over the sidecar boundary."""

from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
sys.path.insert(0, str(ROOT / "tests"))

from core.sidecar import SidecarTerminalError  # noqa: E402
from games.hades.client import HadesRuntimeClient  # noqa: E402
from games.hades.recovery import HadesRecoveryJournal  # noqa: E402
from lua_recovery_contract_helper import FixtureBoundary, RecoveryContractMixin  # noqa: E402


class HadesSidecar(FixtureBoundary):
    started = True
    terminal = False

    def request(self, method, params, **options):
        self.cross(method, params.get("requestId"))
        return {"result": {"connected": method != "disconnect", "pid": self.pid}}

    def unknown_error(self):
        self.terminal = True
        return SidecarTerminalError("fixture reply lost after dispatch", outcome_unknown=True)

    def close(self):
        self.started = False


class HadesBackend:
    def __init__(self, game):
        self.game = game
        self.boundary = HadesSidecar(game)
        self.client = HadesRuntimeClient(
            self.boundary,
            recovery=HadesRecoveryJournal(game.journal_path),
            identity=lambda pid: game.identity,
        )

    def open(self):
        return self.client.connect(self.game.pid, "/fixture/Hades/Game.macOS")

    def status(self):
        return self.client.status()

    def action(self, request_id):
        return self.client.command(
            "spawn_reward",
            {"reward": "RoomMoneyDrop", "requestId": request_id, "target": {"heroId": "fixture-hero"}},
        )


class HadesRecoveryFixture:
    game_id = "hades"

    def __init__(self, directory):
        self.pid = 4242
        self.identity = "birth-A"
        self.calls = []
        self.journal_path = Path(directory) / "runtime-recovery.json"

    def backend(self):
        return HadesBackend(self)

    def pending_bytes(self):
        return self.journal_path.read_bytes() if self.journal_path.exists() else None

    def actions(self):
        return [call for call in self.calls if call.method == "spawn_reward"]


class HadesRuntimeRecoveryContract(RecoveryContractMixin, unittest.TestCase):
    fixture_cls = HadesRecoveryFixture


if __name__ == "__main__":
    unittest.main()
