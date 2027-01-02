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

            workbench = module / "workbench.json"
            plan = json.loads(workbench.read_bytes())
            speed = next(row for section in plan["sections"] for group in section["groups"]
                         for row in group.get("rows", []) if row["kind"] == "speed")
            power = next(metric for section in plan["sections"] for group in section["groups"]
                         for metric in group.get("metrics", []) if metric["id"] == "power")
            original = json.dumps(plan)
            result = check()
            self.assertEqual(result.returncode, 0, result.stderr)

            # Legacy archives remain admissible, but a newly authored source
            # cannot repeat a local title for these fixed Core controls.
            for locale, speed_label, reset_label in (
                ("en", "Game Speed", "Restore {0} to Default"),
                ("zh-CN", "游戏速度", "恢复{0}默认值"),
            ):
                path = module / f"presentation/Localization/reference_pack.{locale}.json"
                table = json.loads(path.read_bytes())
                table["entries"].update({"referencePack.speed": speed_label, "referencePack.resetPower": reset_label})
                path.write_text(json.dumps(table))
            speed["title"] = "referencePack.speed"
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("gameSpeed must use host.control.gameSpeed", result.stderr)
            speed["title"] = "host.control.gameSpeed"
            power["resetTitle"] = "referencePack.resetPower"
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("power.resetTitle must use host.control.reset", result.stderr)
            plan = json.loads(original)
            # Built packs may keep the released shortcut order. A source may not declare it again.
            plan["shortcuts"] = {"slots": ["enabled", "addGold", "decreaseGameSpeed", "increaseGameSpeed", "disableAll"],
                                 "storageVersion": 1}
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("reference_pack: remove shortcuts.slots, storageVersion and actionPrefix.", result.stderr)
            plan = json.loads(original)
            plan["sections"][0]["groups"][0]["columns"] = 4
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("reference_pack: remove columns from metrics groups.", result.stderr)
            # Built packs may keep cards that only show a number. A source may not declare one.
            for control, field in (("arrows", "edit"), ("health", "maximumEdit")):
                plan = json.loads(original)
                del next(metric for metric in plan["sections"][0]["groups"][0]["metrics"] if metric["id"] == control)[field]
                workbench.write_text(json.dumps(plan))
                result = check()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"reference_pack: {control} needs {field}.", result.stderr)
            plan = json.loads(original)
            del next(metric for metric in plan["sections"][0]["groups"][0]["metrics"] if metric["id"] == "health")["maximumEdit"]["title"]
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("reference_pack: maxHealth needs title.", result.stderr)
            plan = json.loads(original)
            next(metric for metric in plan["sections"][0]["groups"][0]["metrics"] if metric["id"] == "gifts")["title"] = "referencePack.gold"
            workbench.write_text(json.dumps(plan))
            result = check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('duplicate metric title "Gold" in en (gold, gifts).', result.stderr)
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
