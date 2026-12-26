"""Stage isolated real Hades II save data for the Core-only mounted pack."""
from pathlib import Path
import sys


def prepare(home: Path, module: Path, pack: Path) -> None:
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades2_save import document
        root = home / "Library/Application Support/Supergiant Games/Hades II"
        root.mkdir(parents=True, exist_ok=True)
        (root / "Profile1.sav").write_bytes(document(12, "mounted-source"))
        (root / "Profile2.sav").write_bytes(document(49, "mounted-target"))
        # The game's own marker. Without it no save opens by itself.
        (root / "activeProfile").write_bytes(b"SGB1\x08\0\0\0Profile1")
    finally:
        sys.path.pop(0)


def verify(home: Path, module: Path, pack: Path) -> None:
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades2_save import document
        from hades2_journey_reader import read_save
        root = home / "Library/Application Support/Supergiant Games/Hades II"
        assert (root / "Profile1.sav").read_bytes() == document(12, "mounted-source")
        target = read_save(root / "Profile2.sav").roots[0]
        game = target["GameState"]
        assert game["Resources"]["MetaCurrency"] == 123
        assert game["UnknownFutureField"]["Marker"] == "mounted-source"
        members = game["AdvancedFixture"]["Members"]
        assert members[True] == "boolean key"
        assert members[1.0] == "numeric key"
        assert members["1"] == "string key"
        assert members["\udcff"] == "binary key"
        assert members["mounted-append"] == 7
    finally:
        sys.path.pop(0)
