"""Exercise the native Apple Compression path against the Hades II save corpus."""

from pathlib import Path
import shutil
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import launch_fixture
from swiftpm_offline_fixture import build_offline_fixture
from test_hades2_installed_source_hashes import exercise as source_evidence, native_sources


def main():
    fixtures = Path(__file__).with_name("fixtures")
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-replay-") as temporary:
        root = Path(temporary)
        harness, binary = root / "main.swift", root / "save-replay"
        harness.write_text("""
if CommandLine.arguments.count == 2 { try saveDocument() }
else { try installedSourceHashes() }
""")
        build_offline_fixture("hades2_worker_save_replay", modules=[], flags=["-D", "NATIVE_SAVE_PROJECTION"], output=binary, harness_sources=[
            *native_sources(True), fixtures / "SaveDocumentProbe.swift", harness,
        ])
        corpus = shutil.copy2(Path(__file__).with_name("hades2_raw_corpus.py"), root / "raw_corpus.py")
        launch_fixture([sys.executable, "-I", "-S", corpus, binary, root / "cases"],
                       journey="hades2.save_document_worker", provisional=True, check=True)
        source_evidence(binary)


if __name__ == "__main__":
    main()
