"""Prepare isolated native-shaped saves for the mounted Hades I Pack."""
from pathlib import Path
import sys


def prepare(home: Path, module: Path, pack: Path) -> None:
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades_save import build_save
        saves = home / "Library/Application Support/Supergiant Games/Hades"
        saves.mkdir(parents=True, exist_ok=True)
        (saves / "Profile1.sav").write_bytes(build_save(12))
        (saves / "Profile2.sav").write_bytes(build_save(49, "mounted-target"))
    finally:
        sys.path.pop(0)


def verify(home: Path, module: Path, pack: Path) -> None:
    """Independently decode the actual mounted Save receipt's installed bytes."""
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades_save import build_save, check_edited_save, root_state, roots
        saves = home / "Library/Application Support/Supergiant Games/Hades"
        assert (saves / "Profile1.sav").read_bytes() == build_save(12)
        check_edited_save(saves / "Profile2.sav", roots(root_state(123)))
    finally:
        sys.path.pop(0)
