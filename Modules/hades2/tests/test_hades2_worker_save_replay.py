"""Compile one hades2 offline Swift Save probe and run each corpus in isolation."""

from pathlib import Path
import shutil
import sys
import tempfile
import traceback

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from hades2_worker_save_document import exercise as document
from hades2_worker_save_provider import exercise as provider
from swift_test_compiler import compile_swift_test


def main():
    worker = ROOT / "Modules/hades2/worker"
    fixtures = Path(__file__).with_name("fixtures")
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-replay-") as temporary:
        root = Path(temporary)
        harness, binary = root / "main.swift", root / "save-replay"
        shutil.copyfile(fixtures / "SaveReplayMain.swift", harness)
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            ROOT / "Sources/Backend/Save/SaveFiles.swift",
            worker / "Hades2SaveHeader.swift", worker / "Hades2SaveDocument.swift",
            worker / "Hades2SaveProvider.swift",
            worker / "Hades2SaveEntityPage.swift",
            worker / "Hades2SaveRelationshipLabels.swift", worker / "Hades2SaveRelationships.generated.swift",
            worker / "Hades2TextIndex.swift", worker / "Hades2TextRendering.swift",
            fixtures / "SaveDocumentProbe.swift",
            fixtures / "SaveProviderProbe.swift",
            harness,
        ])
        failures = []
        for case in (document, provider):
            try:
                case(binary)
            except Exception:
                traceback.print_exc()
                failures.append(case.__module__)
        if failures:
            raise SystemExit("Offline Save replay failed: " + ", ".join(failures))


if __name__ == "__main__":
    main()
