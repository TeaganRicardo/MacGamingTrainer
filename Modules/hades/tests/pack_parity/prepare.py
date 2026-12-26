"""Prepare isolated native-shaped saves for the mounted Hades I Pack."""
from pathlib import Path
import os
import sys


def prepare(home: Path, module: Path, pack: Path) -> None:
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades_save import build_save, sized
        saves = home / "Library/Application Support/Supergiant Games/Hades"
        saves.mkdir(parents=True, exist_ok=True)
        (saves / "Profile1.sav").write_bytes(build_save(12))
        (saves / "Profile2.sav").write_bytes(build_save(49, "mounted-target"))
        (saves / "Profile1_Temp.sav").write_bytes(build_save(33, "mounted checkpoint"))
        damaged = bytearray(build_save(21))
        damaged[4] ^= 0x40
        (saves / "Profile3.sav").write_bytes(damaged)
        (saves / "activeProfile").write_bytes(b"SGB1" + sized("Profile1"))
        (saves / "Profile1.v.sav").write_bytes(b"validation")
        os.utime(saves / "Profile1.sav", (1700000000, 1700000000))
        os.utime(saves / "Profile1.v.sav", (1700000001, 1700000001))
    finally:
        sys.path.pop(0)


def verify(home: Path, module: Path, pack: Path) -> None:
    """Independently decode the actual mounted Save receipt's installed bytes."""
    sys.path.insert(0, str(module / "tests" / "fixtures"))
    try:
        from hades_save import build_save, check_edited_save, root_state, roots, sized
        from hades_save_evidence import verified_checkpoint
        saves = home / "Library/Application Support/Supergiant Games/Hades"
        assert (saves / "Profile1.sav").read_bytes() == build_save(12)
        check_edited_save(saves / "Profile2.sav", roots(root_state(123)))
        assert (saves / "Profile3.sav").read_bytes() == build_save(12)
        assert (saves / "Profile1_Temp.sav").read_bytes() == build_save(33, "mounted checkpoint")
        snapshots = home / "Library/Application Support/MacGamingTrainer/hades/saves/snapshots"
        recovery_id = (home / "hades-pack-recovery-id").read_text()
        checkpoint = verified_checkpoint(snapshots, recovery_id) / "main"
        damaged = bytearray(build_save(21))
        damaged[4] ^= 0x40
        assert {p.name: p.read_bytes() for p in checkpoint.iterdir()} == {
            "Profile1.sav": build_save(12),
            "Profile2.sav": build_save(49, "mounted-target"),
            "Profile3.sav": bytes(damaged),
            "Profile1_Temp.sav": build_save(33, "mounted checkpoint"),
            "activeProfile": b"SGB1" + sized("Profile3"),
        }
    finally:
        sys.path.pop(0)
