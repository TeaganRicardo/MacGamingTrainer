# mgt-test: macos
"""Resolve real Hades I Swift Save decoding errors in the Host's two locales."""


import json
from pathlib import Path
import shutil
import sys
import tempfile

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]
LOCALIZATION = MODULE / "frontend/Presentation/Localization"
LANGUAGES = ("en", "zh-CN")
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "tests"), str(MODULE / "tests/fixtures")]
from build_inputs import source_tree_entries
from hades_save import build_save, container, lua
from macos_fixture_policy import launch_fixture
from swiftpm_offline_fixture import build_offline_fixture
from swift_fixture_layout import SWIFT_CORE_MODULE, SwiftModule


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
        core = [path for path in source_tree_entries(ROOT, ROOT / "Sources/Core") if path.suffix == ".swift"]
        build_offline_fixture("hades_save_error_presentation",
            modules=[SwiftModule(SWIFT_CORE_MODULE, core)],
            harness_sources=[
                ROOT / "Sources/Backend/Save/SaveFiles.swift",
                MODULE / "worker/HadesSaveDocument.swift",
                MODULE / "frontend/Presentation/HadesPresentation.swift",
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                harness,
            ],
            output=binary,
        )
        resources = directory / "Modules/hades"
        resources.mkdir(parents=True)
        for language in LANGUAGES:
            filename = f"hades.{language}.json"
            shutil.copy2(LOCALIZATION / filename, resources / filename)
        launch_fixture([binary, directory], journey="hades.save_error_presentation", provisional=True, check=True)
    print("hades_save_error_presentation_ok (checksum, version, format; en and zh-CN)")
