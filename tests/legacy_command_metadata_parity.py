"""Transitional drift check while the old Python runtime contracts remain."""

from importlib import import_module
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend")]
from command_metadata import load_command_rows  # noqa: E402
from core.module_location import ModuleLocation, use_module_location  # noqa: E402


def check_legacy_command_metadata(manifest: Path) -> None:
    with use_module_location(ModuleLocation(manifest.parents[1], "source")):
        rows = import_module(f"games.{manifest.parent.name}.command_contract").command_metadata()
    # Python may return tuples; the matching build input has JSON arrays.
    assert load_command_rows(manifest) == json.loads(json.dumps(rows)), (
        f"{manifest.parent.name}: commands.json differs from the legacy command metadata"
    )
