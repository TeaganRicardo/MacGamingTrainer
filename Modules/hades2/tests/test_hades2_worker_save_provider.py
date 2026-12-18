"""Read the same synthetic Hades II profile trees and SGB1 headers in Swift and Python."""

import json
import os
from pathlib import Path
import struct
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from core.save_resolution import ResolvedSaveFile, SaveProviderContext
from games.hades2.save_document import Hades2SaveHeader, _encode_container
from games.hades2.save_provider import Hades2SaveProvider, editor_default_source
from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

def saves():
    def make(version, where, current_map):
        header = Hades2SaveHeader(version, 7, 2**64 - 1, where, 15, 5, 16, 30, 100 if version == 18 else None,
                                  1, 0, ("Test", "试验🌙"), current_map, "End")
        return _encode_container(header, b"opaque-metadata-only")

    def checked(body):
        return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body

    main = make(17, "Home", "Hub_Main")
    temp = make(18, "Away", "暂存")
    valid = {"activeProfile": b"SGB1\x08\0\0\0Profile1", "Profile1.sav": main}
    both = dict(valid, **{"Profile1_Temp.sav": temp, "Profile1.v.sav": b""})
    yield valid, 0, False
    yield valid, 0, True
    yield dict(valid, **{"Profile1_Temp.sav": temp}), 0, False
    for delta in (-1, 0, 1):
        yield both, delta, False
    for invalid in (b"", b"broken", b"SGB1\x0a\0\0\0Profile1", b"SGB1\x08\0\0\0ProfileX"):
        yield dict(valid, activeProfile=invalid), 0, False
    yield {"activeProfile": valid["activeProfile"], "Profile1_Temp.sav": temp}, 0, False
    for document in (make(18, "Away", ""), main[:-2], checked(main[8:30]), checked(b"\x13\0" + main[10:]),
                     checked(main[8:20] + b"\xff" * 4 + main[24:]), checked(main[8:24] + b"\xff" + main[25:])):
        yield dict(valid, **{"Profile1.sav": document}), 0, False


def exercise(binary):
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-slots-") as directory:
        base = Path(directory)
        cases = base / "cases"
        for language, title in {"en": "The Crossroads", "zh-CN": "三岔路口"}.items():
            text = base / "Game.app/Contents/Resources/Content/Game/Text" / language / "HelpText.sjson"
            text.parent.mkdir(parents=True)
            text.write_text(f'{{ Id = "Home" DisplayName = "{title}" }}')
        provider = Hades2SaveProvider(SaveProviderContext(ROOT / "Modules/hades2", game_path=base / "Game.app"))
        created = "2026-12-13T01:25:13Z"
        expected = []
        for index, (data, delta, duplicate) in enumerate(saves()):
            files = []
            for key in (["main", "peer"] if duplicate else ["main"]):
                root = cases / f"{index:02}" / key
                root.mkdir(parents=True)
                for name, contents in data.items():
                    path = root / name
                    path.write_bytes(contents)
                    stamp = 1_725_000_000_000_000_000 + (delta if name == "Profile1.v.sav" else 0)
                    os.utime(path, ns=(stamp, stamp))
                    files.append(ResolvedSaveFile(key, name, path))
            members = tuple(item for item in files if item.root_id == "main")
            snapshot = provider.describe_snapshot(members, created)
            # The shipped worker uses English for the unlocalized manifest fields.
            if "localizedPresentation" in snapshot:
                english = snapshot["localizedPresentation"]["en"]
                snapshot.update(defaultName=english["name"], nameDetails=english["details"])
            expected.append({"source": editor_default_source(files), "snapshot": snapshot})
        result = launch_fixture([binary, cases, created], journey="hades2_worker_save_provider",
                                provisional=True, check=True, capture_output=True)
        actual = json.loads(result.stdout)
        assert len(actual) == len(expected)
        for index, (left, right) in enumerate(zip(actual, expected)):
            assert left == right, (index, left, right)
        print(f"Hades II Swift Save: {len(actual)} active-source and snapshot label cases match; "
              "112-field owner pagination and bilingual relationship labels passed")

if __name__ == "__main__":
    worker = ROOT / "Modules/hades2/worker"
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-save-provider-") as temporary:
        root = Path(temporary)
        harness, binary = root / "main.swift", root / "save-provider"
        harness.write_text("try saveProvider()\n")
        sources = [
            ROOT / "Sources/Backend/Save/SaveFiles.swift",
            *(worker / name for name in (
                "Hades2SaveHeader.swift", "Hades2SaveProvider.swift", "Hades2SaveEntityPage.swift",
                "Hades2SaveRelationshipLabels.swift", "Hades2SaveRelationships.generated.swift",
                "Hades2TextIndex.swift", "Hades2TextRendering.swift",
            )),
            Path(__file__).with_name("fixtures") / "SaveProviderProbe.swift",
        ]
        flags = []
        if sys.platform == "linux":
            sources.append(ROOT / "Sources/Backend/State/LinuxSHA256.swift")
            flags = ["-I", ROOT / "Native/LinuxWorker", "-I", ROOT / "tests/fixtures/linux-headers"]
        compile_swift_test(modules=[], flags=flags, output=binary, harness_sources=[*sources, harness])
        exercise(binary)
