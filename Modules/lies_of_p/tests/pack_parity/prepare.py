"""Minimal exact GVAS witness for the actual mounted independently installed pack."""
import json
from pathlib import Path
import sys

ROOT = "Library/Application Support/Neowiz/LiesofP/Saved/SaveGames/10001"
SOURCE = "SaveData-1_Character_1.sav"
SIBLING = "SaveData-1_Character_2.sav"


def members(module: Path, *, edited: bool):
    # Reuse the independently authored fixture writer; never read real saves
    # or derive the expected bytes from the product codec.
    fixtures = module / "tests" / "fixtures"
    if str(fixtures) not in sys.path:
        sys.path.insert(0, str(fixtures))
    from lies_of_p_save import character
    return {
        SOURCE: character(count=2 if edited else 1, blade=0, default_items=True),
        SIBLING: character(copy=2, count=8),
        "Account_1.sav": b"opaque synthetic account",
        "OptionSlot.sav": b"opaque synthetic options",
    }


def prepare(*, home: Path, module: Path, pack: Path) -> None:
    manifest = json.loads((pack / "pack.json").read_bytes())
    assert manifest["capabilities"]["workbench"] == "workbench.json"
    for name in ("item_names.json", "save_rules.json"):
        assert name in manifest["resources"], name
        assert (pack / name).read_bytes() == (module / "data" / name).read_bytes(), name
    saves = home / ROOT
    saves.mkdir(parents=True)
    for name, content in members(module, edited=False).items():
        (saves / name).write_bytes(content)


def verify(*, home: Path, module: Path, pack: Path) -> None:
    saves = home / ROOT
    expected = members(module, edited=True)
    assert {p.name for p in saves.iterdir()} == set(expected), "physical member inventory changed"
    for name, content in expected.items():
        assert (saves / name).read_bytes() == content, f"unexpected mounted Save bytes: {name}"
