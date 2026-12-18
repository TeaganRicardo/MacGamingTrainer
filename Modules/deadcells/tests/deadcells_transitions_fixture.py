"""Generated Dead Cells baseline. Only the fixture binding knows about the legacy files."""

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from deadcells_live_fixture import EDITABLE, ROOT, GameFixture, live
from core.adapter import GameAdapterContext
from core.module_manifest import GameModuleManifest
from core.protocol import JsonlRequestRouter
from games.deadcells.adapter import DeadCellsAdapter


class TransitionGame(GameFixture):
    """Shared semantic inputs for the portable adapter and the macOS Host journey."""

    exited = False
    lose_ack = False

    def __init__(self, directory):
        super().__init__(directory)
        self.apply_money = True
        self.catalog = {"discoverableBlueprints": {
            key: {"id": key, "title": key} for key in self.discoverable_ids
        }}

    def advance(self, step):
        if step == "discovery":
            self.held_blueprints.add("Whip")
        elif step == "slot":
            self.token = 8
            self.gear[0] = ["IceShield", self.token, 4]
        elif step == "profile":
            self.profile_generation += 1
            self.held_blueprints = {"IceShield"}
        elif step == "run":
            self.run_id += 1
            self.money = 11
            self.gear.pop(5)
            self.held_blueprints.clear()
        elif step == "exit":
            self.exited = True
        else:
            raise AssertionError(step)

    def poll(self):
        return 0 if self.exited else super().poll()

    def exchange(self, packet):
        reply = super().exchange(packet)
        # Drop the acknowledgement only after applying the edit.
        return None if self.lose_ack else reply


def projection(reply):
    """Compare Host-visible identities and observations, not transport sequence numbers."""
    assert reply["ok"], reply
    state = reply["result"]["live"]
    assert reply["result"]["connected"] and state["phase"] == "ready"
    assert reply["targetScope"] == {"kind": "process", "pid": state["pid"]}
    return (
        (state["pid"], state["runId"], state["permanentRunes"]["profileGeneration"]),
        next(row["value"] for row in state["rows"] if row["id"] == "money"),
        [(item["slot"], item["token"], item["itemId"]) for item in state["equipment"]],
        [choice["id"] for choice in state["blueprintDiscovery"]["choices"]],
    )


class TransitionTests(unittest.TestCase):
    def fixture(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        home = Path(scratch.name)
        manifest = GameModuleManifest.load(ROOT / "Modules/deadcells/module.json", layout="source")
        adapter = DeadCellsAdapter(GameAdapterContext.from_manifest(manifest, home=home))
        directory = home / "session"
        directory.mkdir()
        game = TransitionGame(directory)
        adapter.live.process = game
        adapter.live.directory = directory
        adapter._live_catalog = game.catalog
        return game, JsonlRequestRouter(adapter, save_data_root=home, target_running_probe=lambda: False)

    def test_generated_transitions(self):
        game, router = self.fixture()

        def read(step):
            if step != "initial":
                game.advance(step)
            return router.handle({"id": step, "command": "live_state", "params": {}})

        original = ("weapon1", 2, "QuickSword")
        replacement = ("weapon1", 8, "IceShield")
        pack = ("backpack", 3, "BeginnerBow")
        both = ["IceShield", "Whip"]
        owner = (1234, 12, 41)
        self.assertEqual(projection(read("initial")), (owner, 7, [original, pack], both))
        self.assertEqual(projection(read("discovery")), (owner, 7, [original, pack], ["IceShield"]))
        self.assertEqual(projection(read("slot")), (owner, 7, [replacement, pack], ["IceShield"]))
        edited = router.handle({"id": "edit", "command": "live_set", "params": {"field": "money", "value": 73}})
        self.assertEqual(projection(edited), (owner, 73, [replacement, pack], ["IceShield"]))
        self.assertEqual(projection(read("profile")), ((1234, 12, 42), 73, [replacement, pack], ["Whip"]))
        self.assertEqual(projection(read("run")), ((1234, 13, 42), 11, [replacement], both))
        exited = read("exit")
        self.assertEqual(exited["result"]["live"], {"phase": "stopped", "rows": []})
        self.assertFalse(exited["result"]["connected"])
        self.assertEqual(exited["targetScope"], {"kind": "observation"})
        self.assertEqual([op for op in game.operations if op[0]], [(EDITABLE["money"][0], 73)])

    def test_lost_and_explicit_unknown_acknowledgements(self):
        operation = EDITABLE["money"][0]
        for loss in ("missing", "unknown"):
            with self.subTest(loss=loss):
                game, router = self.fixture()
                initial = projection(router.handle({"id": "start", "command": "live_state", "params": {}}))
                if loss == "missing":
                    game.lose_ack = True
                else:
                    game.receipt_overrides[operation] = ("outcome_unknown", "-")
                request = {"id": "write", "command": "live_set", "params": {"field": "money", "value": 73}}
                with patch.object(live, "REPLY_SECONDS", 0.1), self.assertLogs(level="ERROR"):
                    reply = router.handle(request)
                self.assertEqual(reply["error"]["code"], "outcome_unknown")
                self.assertEqual(game.money, 73)
                game.lose_ack = False
                game.receipt_overrides.clear()
                read = router.handle({"id": "read", "command": "live_state", "params": {"readOnly": True}})
                self.assertEqual(projection(read), (initial[0], 73, *initial[2:]))
                self.assertEqual(router.handle(request), reply)
                with self.assertLogs(level="ERROR"):
                    refused = router.handle({**request, "id": "retry"})
                self.assertEqual(refused["error"]["code"], "outcome_unknown")
                self.assertEqual(game.operations, [(0, 0), (operation, 73), (0, 0)])


if __name__ == "__main__":
    unittest.main()
