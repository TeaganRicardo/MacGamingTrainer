"""Compile only storage and validation sources beside the portable numeric harness."""

from __future__ import annotations

import csv
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from generate_module_commands import render_commands  # noqa: E402


def worker_preference_sources(module: str, name: str, directory: Path) -> list[Path]:
    binding = directory / "SelectedCommand.swift"
    binding.write_text(render_commands(module, worker=True) + f"\ntypealias SelectedWorkerCommand = {name}Command\n")
    core = ROOT / "Sources/Core/Runtime"
    backend = ROOT / "Sources/Backend"
    return [
        binding, core / "BackendWire.swift", core / "TrainerJSON.swift",
        backend / "State/BackendFiles.swift", backend / "WorkerAdapter.swift",
        ROOT / "Modules" / module / "worker" / f"{name}Preferences.swift",
    ]


def swift_enum_cases(source: Path, enum: str) -> set[str]:
    body = source.read_text(encoding="utf-8").split(f"enum {enum}:", 1)[1].split("\n    var ", 1)[0]
    return {key.strip() for group in re.findall(r"^\s*case ([\w, ]+)$", body, re.M)
            for key in group.split(",")}


def verify_readback_inventory(module: Path, *, values: set[str], resources: set[str] | None = None) -> None:
    # Each game supplies its own expectations. The helper has no dependencies on
    # any particular game, and only checks shape before filtering the shared TSV.
    inventory = ROOT / "docs/development/workbench-numeric-readback.tsv"
    with inventory.open(encoding="utf-8") as stream:
        rows = list(csv.DictReader(stream, delimiter="\t"))
    keys = [(row["module"], row["area"], row["field"]) for row in rows]
    assert len(keys) == len(set(keys)) and all(all(row.values()) for row in rows)
    actual = {(area, field) for game, area, field in keys if game == module.name}
    expected = {("values", field) for field in values} | {("common", "gameSpeed")}
    expected |= {("resources", field) for field in resources or ()}
    assert actual == expected, f"{module.name}: readback missing {expected - actual}; extra {actual - expected}"
