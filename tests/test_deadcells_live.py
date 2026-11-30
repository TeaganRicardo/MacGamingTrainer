"""Check live observations and timeouts with disposable request files."""

from __future__ import annotations

import base64
import hashlib
import itertools
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError  # noqa: E402
from games.deadcells import live  # noqa: E402
from games.deadcells.live_fields import EDITABLE, FIELDS, SESSION_PLACEHOLDER  # noqa: E402


class GameFixture:
    def __init__(self, directory):
        self.directory = directory
        self.accepting = True
        self.sequence = 0
        self.operations = []
        self.malaise = "-"

    def poll(self):
        path = self.directory / "request"
        if self.accepting and path.is_file():
            sequence, operation, value = struct.unpack("<iii", path.read_bytes())
            if sequence > self.sequence:
                self.sequence = sequence
                self.operations.append((operation, value))
                observations = [
                    self.malaise if field.name == "heroInfection" else ("false" if field.kind == "boolean" else "7")
                    for field in FIELDS
                ]
                (self.directory / "response").write_text(" ".join([str(sequence), *observations, "-", "0"]), encoding="ascii")
        return None


class DeadCellsLiveTests(unittest.TestCase):
    def test_live_asset_uses_the_declared_base_and_session(self):
        original = b"fixture"
        overlay = {
            "sourceSHA256": hashlib.sha256(original).hexdigest(),
            "patches": [[1, 2, base64.b64encode(SESSION_PLACEHOLDER.encode()).decode()]],
        }
        session = Path("/private/tmp/mgt-dc-fixture1")
        assert live.assemble_live_asset(original, overlay, session) == b"f" + str(session).encode() + b"xture"
        with self.assertRaises(AdapterError):
            live.assemble_live_asset(b"unknown", overlay, session)

    def test_the_live_panel_receives_the_games_value_and_blocks_changes_after_a_lost_reply(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            test = live.DeadCellsLiveSession(None, root)
            test.directory = root
            game = GameFixture(root)
            test.process = game
            assert test.state()["phase"] == "ready"
            after = test.change("money", 50)
            assert game.operations == [(0, 0), (EDITABLE["money"][0], 50)]
            assert after["rows"][0]["value"] == 7

            game.accepting = False
            ticks = itertools.count(step=1.0)
            with patch.object(live.time, "monotonic", side_effect=lambda: next(ticks)), patch.object(live.time, "sleep"):
                with self.assertRaises(AdapterError) as failed:
                    test.change("money", 99)
            assert failed.exception.code == "unknown_outcome"
            previous = (root / "request").read_bytes()
            with self.assertRaises(AdapterError):
                test.change("money", 123)
            assert (root / "request").read_bytes() == previous

    def test_malaise_is_editable_only_when_the_game_reports_it(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            test = live.DeadCellsLiveSession(None, root)
            test.directory = root
            game = GameFixture(root)
            test.process = game

            assert all(row["id"] != "heroInfection" for row in test.state()["rows"])
            with self.assertRaises(AdapterError) as unavailable:
                test.change("heroInfection", 126.75)
            assert unavailable.exception.code == "malaise_unavailable"

            game.malaise = "126.75"
            receipt = test.change("heroInfection", 142.25)
            assert game.operations[-1] == (EDITABLE["heroInfection"][0], 14225)
            observed = next(row for row in receipt["rows"] if row["id"] == "heroInfection")
            assert observed["value"] == 126.75
            assert observed["editable"] is True


if __name__ == "__main__":
    unittest.main()
