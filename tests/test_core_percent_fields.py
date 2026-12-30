#!/usr/bin/env python3
"""Check Reference numeric meaning against an independent portable oracle."""

from copy import deepcopy
import json
from pathlib import Path
import sys
import shutil
import tempfile
from unittest import TestCase


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from command_metadata import load_command_rows  # noqa: E402
from native_build_tool import native_run  # noqa: E402

def check_reference_numeric_contract():
    manifest_path = ROOT / "ContractFixtures/reference_module/module.json"
    rows = load_command_rows(manifest_path)
    keys = ("meaning", "basis", "unit", "storageUnit", "step", "neutral",
            "clear", "toggleId", "precision", "rounding", "lock")
    expected = {
        ("set_gold", "gold"): (
            int, 0, [0, 9999], ("count", "ownedGold", "count", "count", 1, None,
                                 "reject", None, "integer", "reject", "unsupported"),
        ),
        ("set_sample_scale", "sampleScale"): (
            float, 1.0, [0.0, 100.0], ("relativeScale", "sampleBase", "factor", "factor", None, 100,
                                       "neutral", None, "roundTrip", "reject", "unsupported"),
        ),
        ("set_sample_chance", "sampleChance"): (
            float, 25.0, [0.0, 100.0], ("absoluteProbability", "oneRoll", "percentage", "percentage", None, None,
                                        "reject", None, "roundTrip", "reject", "unsupported"),
        ),
    }

    def audit(commands):
        controls = {
            (row["name"], item["id"]): item
            for row in commands for item in row.get("controls", ()) if item["kind"] == "value"
        }
        for command, identity in sorted(controls.keys() | expected.keys()):
            key = command, identity
            label = f"reference_fixture {identity} ({command})"
            assert (key in controls) == (key in expected), (
                f"{label}: editable value inventory; expected {key in expected}, got {key in controls}."
            )
            control = controls[key]
            encoded_type, default, bounds, numeric = expected[key]
            for field, want, found in (
                ("encoded type", encoded_type, type(control["default"])),
                ("encoded default", default, control["default"]),
                ("encoded bounds", bounds, control["bounds"]),
                *[(field, value, control["numeric"].get(field)) for field, value in zip(keys, numeric)],
            ):
                assert want == found, f"{label}: {field}; expected {want!r}, got {found!r}."

    audit(rows)
    # Regeneration agrees with self-consistent metadata even when the meaning
    # changes. The independent expected values must reject those edits.
    for identity, changed, rule in (
        ("sampleScale", {"unit": "percentage", "storageUnit": "percentage"}, "unit"),
        ("sampleChance", {"basis": "eligibleEnemyHealth"}, "basis"),
        ("sampleScale", {"clear": "reject"}, "clear"),
    ):
        modified = deepcopy(rows)
        control = next(item for row in modified for item in row.get("controls", ()) if item["id"] == identity)
        control["numeric"].update(changed)
        with tempfile.TemporaryDirectory(prefix="mgt-reference-numeric-") as directory:
            module = Path(directory) / "reference"
            shutil.copytree(manifest_path.parent, module)
            (module / "commands.json").write_text(json.dumps(modified))
            native_run(ROOT, "prepare-worker-inputs", ROOT, "--module-dir", module, Path(directory) / "binding.swift")
        with TestCase().assertRaisesRegex(AssertionError, rf"reference_fixture {identity} .*: {rule}; expected .* got"):
            audit(modified)


if __name__ == "__main__":
    check_reference_numeric_contract()
