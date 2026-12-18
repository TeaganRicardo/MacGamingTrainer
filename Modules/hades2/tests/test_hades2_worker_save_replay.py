"""Exercise the native Apple Compression path against the Hades II save corpus."""

from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from hades2_worker_save_document import exercise as document
from swift_test_compiler import compile_swift_test


def main():
    worker = ROOT / "Modules/hades2/worker"
    fixtures = Path(__file__).with_name("fixtures")
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-replay-") as temporary:
        root = Path(temporary)
        harness, binary = root / "main.swift", root / "save-replay"
        harness.write_text("try saveDocument()\n")
        compile_swift_test(modules=[], flags=(), output=binary, harness_sources=[
            ROOT / "Sources/Backend/Save/SaveFiles.swift",
            worker / "Hades2SaveHeader.swift", worker / "Hades2SaveDocument.swift",
            fixtures / "SaveDocumentProbe.swift",
            harness,
        ])
        document(binary)


if __name__ == "__main__":
    main()
