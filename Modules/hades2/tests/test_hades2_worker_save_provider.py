"""Check Hades II Swift profile selection and snapshot labels against fixed SGB1 fixtures."""

import json
import os
from pathlib import Path
import struct
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test


def saves():
    def text(value):
        data = value.encode()
        return struct.pack("<I", len(data)) + data

    def checked(body):
        return b"SGB1" + struct.pack("<I", zlib.adler32(body)) + body

    def make(version, where, current_map, stats=(15, 30, 16), *, header_only=False):
        # The provider consumes only the header; a real codec must not be needed to read it.
        opaque = b"opaque-metadata-only"
        night, grasp, fear = stats
        return checked(
            struct.pack("<HHQ", version, 7, 2**64 - 1) + text(where)
            + struct.pack("<IIII", night, 5, fear, grasp) + (struct.pack("<I", 100) if version == 18 else b"")
            + b"\x01\x00" + struct.pack("<I", 2) + text("Test") + text("试验🌙")
            + text(current_map) + text("End") + (b"" if header_only else struct.pack("<I", len(opaque)) + opaque)
        )

    def case(name, files, source=None, places=None, *, delta=0, roots=("main",), stats=(15, 30, 16)):
        selection = {"rootId": "main", "relativePath": source} if source else None
        snapshot = {"defaultName": None, "nameDetails": []}
        if places:
            en, cn = places
            night, grasp, fear = stats
            en_details = [f"Night {night}", en, f"Grasp {grasp}", f"Fear {fear}"]
            cn_details = [f"第{night}夜", cn, f"悟性 {grasp}", f"恐惧 {fear}"]
            en_name = f"2026-12-13 01:25 · Night {night} · {en}"
            snapshot = {
                "defaultName": en_name, "nameDetails": en_details,
                "localizedPresentation": {
                    "en": {"name": en_name, "details": en_details},
                    "zh-CN": {"name": f"2026-12-13 01:25 · 第{night}夜 · {cn}", "details": cn_details},
                },
            }
        return name, files, delta, roots, {"source": selection, "snapshot": snapshot}

    main_name = "Profile1.sav"
    temp_name = "Profile1_Temp.sav"
    crossroads = ("The Crossroads", "三岔路口")
    main = make(17, "Home", "Hub_Main")
    temp = make(18, "Away", "暂存")
    valid = {"activeProfile": b"SGB1\x08\0\0\0Profile1", main_name: main}
    both = {**valid, temp_name: temp, "Profile1.v.sav": b""}
    yield case("valid", valid, main_name, crossroads)
    yield case("ambiguous-roots", valid, places=crossroads, roots=("main", "peer"))
    yield case("temp-without-marker", {**valid, temp_name: temp}, main_name, crossroads)
    yield case("older-marker", both, main_name, crossroads, delta=-1)
    yield case("same-time-marker", both, main_name, crossroads)
    yield case("newer-marker", both, temp_name, ("暂存", "暂存"), delta=1)
    for name, invalid in (
        ("empty-marker", b""), ("malformed-marker", b"broken"),
        ("marker-length", b"SGB1\x0a\0\0\0Profile1"), ("unknown-profile", b"SGB1\x08\0\0\0ProfileX"),
    ):
        yield case(name, {**valid, "activeProfile": invalid})
    yield case("temp-without-main", {"activeProfile": valid["activeProfile"], temp_name: temp})
    yield case("location-fallback", {**valid, main_name: make(18, "Away", "")}, main_name, ("Away", "Away"))
    stats = (11, 29, 19)
    encounter = make(18, "Location_BiomeF", "F_Combat20", stats, header_only=True)
    yield case("localized-recovery", {**both, temp_name: encounter}, temp_name, ("Erebus", "厄瑞玻斯"),
               delta=1, stats=stats)
    stats = (11, 30, 7)
    hub = make(18, "Location_Home", "Hub_Main", stats, header_only=True)
    yield case("localized-hub-retakes-precedence", {**both, main_name: hub, temp_name: encounter},
               main_name, crossroads, delta=-1, stats=stats)
    stats = (12, 30, 7)
    unknown = make(18, "Location_Unknown", "F_Combat99", stats, header_only=True)
    yield case("unknown-biome-uses-map", {**both, temp_name: unknown}, temp_name, ("F_Combat99", "F_Combat99"),
               delta=1, stats=stats)
    for name, document in (
        ("truncated-block", main[:-2]), ("truncated-header", checked(main[8:30])),
        ("unsupported-version", checked(b"\x13\0" + main[10:])),
        ("invalid-location-length", checked(main[8:20] + b"\xff" * 4 + main[24:])),
        ("invalid-location-utf8", checked(main[8:24] + b"\xff" + main[25:])),
    ):
        # The path can still be selected, but an invalid header cannot supply snapshot metadata.
        yield case(name, {**valid, main_name: document}, main_name)


def exercise(binary):
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-slots-") as directory:
        cases = Path(directory) / "cases"
        created = "2026-12-13T01:25:13Z"
        expected = []
        for index, (name, data, delta, roots, result) in enumerate(saves()):
            for key in roots:
                root = cases / f"{index:02}-{name}" / key
                root.mkdir(parents=True)
                for filename, contents in data.items():
                    path = root / filename
                    path.write_bytes(contents)
                    stamp = 1_725_000_000_000_000_000 + (delta if filename == "Profile1.v.sav" else 0)
                    os.utime(path, ns=(stamp, stamp))
            expected.append((name, result))
        result = launch_fixture([binary, cases, created], journey="hades2_worker_save_provider",
                                provisional=True, check=True, capture_output=True)
        actual = json.loads(result.stdout)
        assert len(actual) == len(expected)
        for left, (name, right) in zip(actual, expected):
            assert left == right, (name, left, right)
        print(f"Hades II Swift Save: {len(actual)} active-source and snapshot label cases passed; "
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
