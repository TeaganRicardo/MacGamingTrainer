"""Synthetic real-format Save witnesses for the existing mounted signed pack journey."""
from pathlib import Path

ROOT = "Library/Application Support/Steam/userdata/10001/3444020/remote"
SOURCE = b'{"Version":9,"AccountGameData":{"currency":{"cashTokenCount":9,"lowTokenCount":25,"premiumTokenCount":17}},"Opaque":"do not rewrite sibling"}'
SIBLING = SOURCE.replace(b'"lowTokenCount":25', b'"lowTokenCount":900')


def prepare(*, home: Path, module: Path, pack: Path) -> None:
    root = home / ROOT
    root.mkdir(parents=True)
    (root / "Slot0.json").write_bytes(SOURCE)
    (root / "Slot1.json").write_bytes(SIBLING)


def verify(*, home: Path, module: Path, pack: Path) -> None:
    root = home / ROOT
    assert {path.name for path in root.iterdir()} == {"Slot0.json", "Slot1.json"}
    assert (root / "Slot0.json").read_bytes() == SOURCE.replace(b'"lowTokenCount":25', b'"lowTokenCount":503')
    assert (root / "Slot1.json").read_bytes() == SIBLING
