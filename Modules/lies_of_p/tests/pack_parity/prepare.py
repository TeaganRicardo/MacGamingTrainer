"""Minimal exact GVAS witness for the actual mounted independently installed pack."""
import json
import plistlib
import subprocess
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

    # Test-only transport replaces the game, not the Worker or Core view.
    # Match the existing single-Worker integration fixture; share its build
    # across the single-pack and all-pack scenarios in one Stage 5 run.
    from test_lies_of_p_workbench import build
    fixture = home.parents[1] / "scripted-lies-of-p"
    if not (fixture / "pack/worker/lies_of_p-worker").is_file():
        fixture.mkdir()
        scripted = build(fixture)
        # This build already has the deterministic transport required by
        # the native Save chain. Keep its files separate from the mount.
        signed = subprocess.run(["codesign", "--display", "--entitlements", "-", "--xml",
                                 scripted / "worker/lies_of_p-worker"], check=True, capture_output=True)
        assert plistlib.loads(signed.stdout) == {"com.apple.security.cs.debugger": True}
        from lies_of_p_save_worker import exercise
        exercise(scripted, module, fixture / "save-chain")
        print("lies_of_p_signed_save_chain_ok", flush=True)
    data = home / "Library/Application Support/MacGamingTrainer/lies_of_p"
    data.mkdir(parents=True, exist_ok=True)
    (data / "worker-fixture-scenario.txt").write_text("acq-ordinary-mounted")


def verify(*, home: Path, module: Path, pack: Path) -> None:
    saves = home / ROOT
    expected = members(module, edited=True)
    assert {p.name for p in saves.iterdir()} == set(expected), "physical member inventory changed"
    for name, content in expected.items():
        assert (saves / name).read_bytes() == content, f"unexpected mounted Save bytes: {name}"
