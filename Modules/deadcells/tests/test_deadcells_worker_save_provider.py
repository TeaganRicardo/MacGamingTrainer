"""Replay independent Dead Cells codec and provider cases with one offline Swift build."""

import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/deadcells"
sys.path.insert(0, str(ROOT / "tests"))
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402


def check_save_numeric_inventory(metadata):
    expected = {
        ("assist", "trapDamage"): ("number", 0.2, 1),
        ("assist", "enemyHealth"): ("number", 0.2, 1),
        ("assist", "enemyDamage"): ("number", 0.2, 1),
        ("assist", "gameContinue"): ("integer", 0, 6),
        ("custom", "numMaxPotions"): ("integer", 0, 20),
        ("custom", "cursedChestNumCurse"): ("integer", 0, 99),
        ("custom", "numBossCells"): ("integer", 0, 5),
        ("custom", "startingMoney"): ("integer", 0, 9999999),
        ("custom", "mutationLimit"): ("integer", 0, 20),
        ("custom", "fixedSeed"): ("integer", -1, 2147483647),
    }
    actual, seen = {}, set()
    for section, rows in metadata.items():
        for row in rows:
            name, kind = row["name"], row["kind"]
            key = section, name
            label = f"deadcells Save {section}.{name}"
            assert key not in seen, f"{label}: duplicate field"
            seen.add(key)
            assert kind in ("number", "integer", "boolean"), f"{label}: unknown numeric classification {kind!r}"
            if kind != "boolean":
                actual[key] = kind, row["minimum"], row["maximum"]
    for section, name in sorted(expected.keys() | actual.keys()):
        key = section, name
        want, found = expected.get(key), actual.get(key)
        assert want == found, f"deadcells Save {section}.{name}: type/range coverage; expected {want!r}, got {found!r}"
    assert ("custom", "curseHitOnePercent") in seen and ("custom", "curseHitOnePercent") not in actual, (
        "deadcells Save custom.curseHitOnePercent: expected an ordinary Boolean with no numeric unit"
    )


class DeadCellsOfflineSaveTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mgt-deadcells-save-probe-")
        cls.addClassCleanup(scratch.cleanup)
        cls.binary = Path(scratch.name) / "save-probe"
        worker = MODULE / "worker"
        linux = sys.platform == "linux"
        compile_swift_test(
            modules=[],
            flags=("-I", ROOT / "Native/LinuxWorker") if linux else (),
            output=cls.binary,
            harness_sources=[
                ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
                ROOT / "Sources/Backend/State/BackendFiles.swift",
                *([ROOT / "Sources/Backend/State/LinuxSHA256.swift"] if linux else []),
                ROOT / "Sources/Core/Save/TrainerSaveRequest.swift",
                *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
                *sorted((worker / "Save").glob("*.swift")),
                worker / "DeadCellsJSON.swift",
                worker / "DeadCellsSaveProvider.swift",
                Path(__file__).with_name("fixtures") / "OfflineSaveProbe.swift",
            ],
        )

    def test_codec(self):
        driver = Path(__file__).with_name("deadcells_save_vectors.py")
        fields = MODULE / "data/editor/settings_fields.json"
        layouts = MODULE / "data/editor/binary/enum_layouts.json"
        launch_fixture([sys.executable, "-I", "-S", driver, self.binary, layouts, fields],
                       journey="deadcells_swift_slot", provisional=True, check=True)

    def test_provider(self):
        fields = MODULE / "data/editor/settings_fields.json"
        metadata = json.loads(fields.read_text(encoding="utf-8"))
        check_save_numeric_inventory(metadata)
        with self.assertRaisesRegex(AssertionError, r"deadcells Save assist.extraScale: type/range coverage"):
            check_save_numeric_inventory({
                **metadata,
                "assist": [*metadata["assist"], {"name": "extraScale", "kind": "number", "minimum": 0.2, "maximum": 1}],
            })
        with tempfile.TemporaryDirectory(prefix="mgt-deadcells-member-") as temporary:
            isolated = Path(temporary)
            for resource in ("module.json", "data/editor/labels.json", "data/editor/settings_fields.json",
                             "data/editor/binary/enum_layouts.json"):
                (isolated / resource).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(MODULE / resource, isolated / resource)
            driver = shutil.copy2(Path(__file__).with_name("deadcells_editor_vectors.py"), isolated)
            shutil.copy2(Path(__file__).with_name("deadcells_save_vectors.py"), isolated)
            launch_fixture([sys.executable, "-I", "-S", driver, self.binary, isolated],
                           journey="deadcells_worker_save_provider", provisional=True, check=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
