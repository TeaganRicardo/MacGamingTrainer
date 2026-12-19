import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from fixtures.reroll_base import HARNESS
from fixtures.reroll_doors import DOOR_CASES, DOOR_STUBS
from fixtures.reroll_nemesis import NEMESIS_CASES
from fixtures.reroll_selene import SELENE_CASES
from fixtures.reroll_store_panels import STORE_CASES, STORE_STUBS

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_lua_runtime_support import RESIDENT_DISPATCH_CONTRACT
from lua_runtime_support import require_lua52

ROOT = Path(__file__).resolve().parents[3]
LUA = require_lua52("Force Enable Rerolls behavior")


def harnesses():
    yield "upgrade_choice", HARNESS
    # Stubs must run before the runtime loads. Checks share the harness's Lua locals.
    load = "dofile(assert(arg[1])); dofile(assert(arg[2]))"
    done = "print('hades2_force_enable_rerolls_ok')"
    setup, body = HARNESS.split(load)
    checks, tail = body.removesuffix("\n").split(done)

    def variant(cases, stubs=""):
        return setup + stubs + load + checks + cases + "\n" + done + tail

    yield "doors", variant(DOOR_CASES, DOOR_STUBS + "\n")
    yield "store_panels", variant(STORE_CASES, STORE_STUBS + "\n")
    yield "selene", variant(SELENE_CASES)
    for scenario in ("postSpendStale", "closeFailure", "initialFailure", "redrawFailure"):
        yield f"nemesis_{scenario}", variant(f"MGT_NEMESIS_TERMINAL_SCENARIO = '{scenario}'\n" + NEMESIS_CASES)


class ForceEnableRerolls(unittest.TestCase):
    def test_reroll_owners(self):
        for name, source in harnesses():
            with self.subTest(owner=name), tempfile.TemporaryDirectory(prefix="mgt-force-enable-rerolls-") as temporary:
                harness = Path(temporary) / f"{name}.lua"
                harness.write_text(source)
                result = subprocess.run(
                    [LUA, str(harness), str(ROOT / "Modules/hades2/runtime/hades.lua"), str(RESIDENT_DISPATCH_CONTRACT)],
                    cwd=ROOT, text=True, capture_output=True, timeout=30,
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("hades2_force_enable_rerolls_ok", result.stdout)
                print(f"hades2_force_enable_rerolls_{name}_runtime_ok")


if __name__ == "__main__":
    unittest.main()
