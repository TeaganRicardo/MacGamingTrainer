# mgt-test: macos
"""Resolve real Hades I Swift Save decoding errors in the Host's two locales."""


import json
from pathlib import Path
import shutil
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
LOCALIZATION = MODULE / "presentation/Localization"
LANGUAGES = ("en", "zh-CN")
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(MODULE / "tests/fixtures")]
from hades_save import build_save, container, lua
from hades_pack_fixture import seal_hades_pack
from macos_fixture_policy import launch_fixture
from swift_build import build_probe


def check_catalogs():
    prefix = "hades.saveEditor.error"
    keys = {}
    for language in LANGUAGES:
        path = LOCALIZATION / f"hades.{language}.json"
        entries = json.loads(path.read_text(encoding="utf-8"))["entries"]
        assert prefix not in entries, f"{language}: generic raw-error wrapper returned"
        keys[language] = {key for key in entries if key.startswith(prefix + ".")}
        for key in keys[language]:
            assert entries[key].strip() and entries[key] != key, (language, key)
    assert keys["en"] == keys["zh-CN"], keys["en"] ^ keys["zh-CN"]


if __name__ == "__main__":
    check_catalogs()
    with tempfile.TemporaryDirectory(prefix="mgt-hades-save-error-") as folder:
        directory = Path(folder)
        valid = build_save(state={})
        (directory / "valid").write_bytes(valid)
        (directory / "checksum").write_bytes(valid[:4] + bytes([valid[4] ^ 1]) + valid[5:])
        (directory / "version").write_bytes(container(b"\x01" + lua({}), version=17))
        (directory / "format").write_bytes(b"BAD!" + valid[4:])
        harness = MODULE / "tests/fixtures/HadesSaveErrorPresentation.swift"
        binary = directory / "save-error-presentation"
        build_probe("hades_save_error_presentation",
            core=True,
            harness_sources=[
                ROOT / "Sources/Backend/Save/SaveFiles.swift",
                MODULE / "worker/HadesSaveHeader.swift",
                MODULE / "worker/HadesSaveDocument.swift",
                MODULE / "worker/HadesSaveValue.swift",
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                harness,
            ],
            output=binary,
        )
        seal_hades_pack(MODULE, directory / "Hades.pack")
        launch_fixture([binary, directory], journey="hades.save_error_presentation", provisional=True, check=True)
    print("hades_save_error_presentation_ok (checksum, version, format; en and zh-CN)")
