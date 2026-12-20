"""Exercise all five room-generation families, with a fresh Lua VM for every case."""

from importlib import import_module
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from lua_runtime_support import require_lua52  # noqa: E402

FAMILIES = {
    "chamber_challenge_generation": "chamber_challenge_ok",
    "chamber_facility_generation": "chamber_facility_ok",
    "chaos_gate_generation": "direct_chaos_ok",
    "gathering_generation": "gathering_generation_ok",
    "gift_of_night_generation": "gift_of_night_ok",
}


class RoomGeneration(unittest.TestCase):
    def test_room_generation(self):
        lua = require_lua52("Hades II room-generation scenarios")
        runtime = ROOT / "Modules/hades2/runtime/hades.lua"
        with tempfile.TemporaryDirectory(prefix="mgt-room-generation-") as temporary:
            for family, marker in FAMILIES.items():
                with self.subTest(family=family):
                    scenarios = import_module("room_" + family).SCENARIOS
                    self.assertTrue(scenarios)
                    for index, source in enumerate(scenarios, start=1):
                        with self.subTest(case=index):
                            harness = Path(temporary) / f"{family}-{index}.lua"
                            harness.write_text(source)
                            run = subprocess.run(
                                [lua, str(harness), str(runtime), str(RESIDENT_DISPATCH_CONTRACT)],
                                capture_output=True, text=True, timeout=30,
                            )
                            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
                            self.assertIn(marker, run.stdout)


if __name__ == "__main__":
    unittest.main()
