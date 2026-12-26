# mgt-test: macos
"""Exercise Hades II source failures and single-slot recovery without a game or App."""

from hades2_test_resources import localization_files
import hashlib
import json
import os
from pathlib import Path
import struct
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "Modules/hades2"
sys.path.insert(0, str(ROOT / "tests"))
from hades2_raw_corpus import header, original  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from hades2_save_fixture_build import compile_save_fixture  # noqa: E402

HARNESS = (Path(__file__).parent / "fixtures/Hades2WorkerSaveSelection.swift").read_text(encoding="utf-8")


def checked(body):
    return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body


if __name__ == "__main__":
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
        main, binary = base / "main.swift", base / "save-selection"
        main.write_text(HARNESS)
        compile_save_fixture(binary, [main])
        launch_fixture(
            [binary, base, hashlib.sha256(valid).hexdigest(), hashlib.sha256(files["Profile2.sav"]).hexdigest()],
            journey="hades2.save_source_classification", provisional=True,
            env=dict(os.environ, HOME=str(base), MGT_WORKER_LOCALIZATION_FILES=json.dumps(
                [str(p) for p in localization_files(MODULE)])), check=True,
        )
