"""Admit the current source declarations, including packs without any released archive."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from build_support_fixture import compile_build_tool

ROOT = Path(__file__).resolve().parents[1]


class CurrentPackDeclarations(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="mgt-admission-")
        self.addCleanup(scratch.cleanup)
        self.build_tool = compile_build_tool(Path(scratch.name) / "mgt-build-tool")

    def test_starter_numeric_worker(self) -> None:
        starter = ROOT / "ContractFixtures/reference_pack"
        contract = json.loads((starter / "module.json").read_bytes())["commandContract"]
        self.assertEqual(contract["portableNumericTest"], "test_reference_pack_numeric.py")
        subprocess.run([sys.executable, starter / "tests" / contract["portableNumericTest"]], cwd=ROOT, check=True)

    def test_current_pack_declarations_without_artifacts(self) -> None:
        subprocess.run([self.build_tool, "validate-pack-declarations", "--all"], cwd=ROOT, check=True)

        # Prove the source gate reads actual current resources with the same
        # runtime contract. There is no Worker, archive or emitted pack.json
        # to accidentally satisfy it using the previous released declaration.
        with tempfile.TemporaryDirectory(prefix="mgt-declarations-") as temporary:
            root = Path(temporary)
            module = root / "Modules/reference_pack"
            shutil.copytree(ROOT / "ContractFixtures/reference_pack", module)
            for name in ("Info.plist", "app.json"):
                shutil.copy2(ROOT / name, root / name)

            def check():
                return subprocess.run([str(self.build_tool), "validate-pack-declarations", "--all"],
                                      cwd=root, env=dict(os.environ, MGT_BUILD_ROOT=str(root)),
                                      capture_output=True, text=True)

            result = check()
            self.assertEqual(result.returncode, 0, result.stderr)
            workbench = module / "workbench.json"
            original = workbench.read_bytes()
            plan = json.loads(original)
            # Built packs may keep the released shortcut order. A source may not declare it again.
            plan["shortcuts"] = {"slots": ["enabled", "addGold", "decreaseGameSpeed", "increaseGameSpeed", "disableAll"],
                                 "storageVersion": 1}
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("reference_pack: remove shortcuts.slots, storageVersion and actionPrefix.", result.stderr)
            plan = json.loads(original)
            plan["sections"][0]["groups"][0]["metrics"][0]["title"] = "referencePack.missing"
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("referencePack.missing", result.stderr)
            self.assertFalse(list(root.rglob("pack.json")))
            self.assertFalse(list(root.rglob("*.zip")))

if __name__ == "__main__":
    unittest.main(verbosity=2)
