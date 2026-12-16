"""Transitional drift check while the old Python runtime contracts remain."""

from importlib import import_module
import json
from pathlib import Path
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend")]
from command_metadata import load_command_rows, parse_command_contract  # noqa: E402
from core.module_location import ModuleLocation, use_module_location  # noqa: E402


def check(manifest):
    spec = parse_command_contract(json.loads(manifest.read_text(encoding="utf-8")))
    assert spec is not None
    package, name = spec.metadata.split(":")
    with use_module_location(ModuleLocation(manifest.parents[1], "source")):
        rows = getattr(import_module(package), name)()
    # Python may return tuples; the matching build input has JSON arrays.
    assert load_command_rows(manifest) == json.loads(json.dumps(rows)), manifest


if __name__ == "__main__":
    for manifest in sorted((ROOT / "Modules").glob("*/module.json")):
        check(manifest)
    with tempfile.TemporaryDirectory(prefix="mgt-legacy-command-metadata-") as directory:
        module = Path(directory) / "Modules/reference_fixture"
        shutil.copytree(ROOT / "ContractFixtures/reference_module", module)
        check(module / "module.json")
    print("legacy and declarative command metadata match")
