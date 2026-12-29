# mgt-test: macos
"""Exercise the Apple codec, source authority and single-slot recovery in isolated Save trees."""

from hades2_test_resources import localization_files
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import sys
import tempfile
import traceback
import zlib

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
sys.path.insert(0, str(ROOT / "tests"))
from hades2_raw_corpus import header, original  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from hades2_save_fixture_build import compile_save_fixture  # noqa: E402
from test_hades2_installed_source_hashes import exercise as source_evidence  # noqa: E402

FIXTURES = Path(__file__).with_name("fixtures")


def checked(body):
    return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body


def replay(binary):
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-replay-") as temporary:
        root = Path(temporary)
        corpus = shutil.copy2(Path(__file__).with_name("hades2_raw_corpus.py"), root / "raw_corpus.py")
        launch_fixture([sys.executable, "-I", "-S", corpus, binary, root / "cases"],
                       journey="hades2.save_document_worker", provisional=True, check=True)


def selection(binary):
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-selection-") as temporary:
        base = Path(temporary)
        manifest = json.loads((MODULE / "module.json").read_bytes())
        manifest["saveManagement"]["roots"][0]["path"] = str(base / "saves")
        (base / "module.json").write_text(json.dumps(manifest))
        saves = base / "saves"
        saves.mkdir()
        valid = original(18)
        past_header = 8 + len(header(18))
        files = {
            "Profile1.sav": valid,
            "Profile1_Temp.sav": original(17),
            "Profile1.v.sav": b"marker",
            "Profile2.sav": valid[:-1] + bytes((valid[-1] ^ 1,)),
            "Profile3.sav": checked(struct.pack("<H", 19) + valid[10:]),
            "Profile4.sav": checked(valid[8:past_header] + struct.pack("<I", 1) + b"broken"),
            "activeProfile": b"SGB1\x08\0\0\0Profile2",
        }
        for name, data in files.items():
            (saves / name).write_bytes(data)
            stamp = 1_725_000_000_000_000_000 + (1 if name == "Profile1.v.sav" else 0)
            os.utime(saves / name, ns=(stamp, stamp))
        launch_fixture(
            [binary, base / "module.json", hashlib.sha256(valid).hexdigest(),
             hashlib.sha256(files["Profile2.sav"]).hexdigest(), "--selection"],
            journey="hades2.save_source_classification", provisional=True,
            env=dict(os.environ, HOME=str(base), MGT_WORKER_LOCALIZATION_FILES=json.dumps(
                [str(p) for p in localization_files(MODULE)])), check=True,
        )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-probes-") as temporary:
        root = Path(temporary)
        main = shutil.copy2(FIXTURES / "Hades2WorkerSaveSelection.swift", root / "main.swift")
        binary = root / "save-probe"
        compile_save_fixture(binary, [main, FIXTURES / "Hades2SaveDocumentProbe.swift",
                                      FIXTURES / "InstalledSourceHashesProbe.swift"])
        # Keep separate watchdogs and run the remaining cases after any failure.
        failures = []
        for name, check in (("replay", replay), ("source evidence", source_evidence), ("selection", selection)):
            try:
                check(binary)
            except (Exception, SystemExit):
                print(f"FAILED Hades II Save {name}", file=sys.stderr, flush=True)
                traceback.print_exc()
                failures.append(name)
        if failures:
            raise SystemExit("Failed Hades II Save probes: " + ", ".join(failures))
