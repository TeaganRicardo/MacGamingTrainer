"""Replay independent Dead Cells codec and provider cases with one offline Swift build."""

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
