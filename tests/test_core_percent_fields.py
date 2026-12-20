#!/usr/bin/env python3
"""Portable Core percent fields and control presentation contracts."""

from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest import TestCase

MGT_PLATFORM = "both"

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from command_metadata import load_command_rows, parse_command_contract  # noqa: E402
from generate_module_commands import render_contract  # noqa: E402

def check_reference_numeric_contract():
    manifest_path = ROOT / "ContractFixtures/reference_module/module.json"
    spec = parse_command_contract(json.loads(manifest_path.read_text(encoding="utf-8")))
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
        render_contract(spec, modified)
        render_contract(spec, modified, worker=True)
        with TestCase().assertRaisesRegex(AssertionError, rf"reference_fixture {identity} .*: {rule}; expected .* got"):
            audit(modified)


def check_numeric_editor_declarations(root: Path):
    """Type-check actual TrainerNumberField use in a different module."""
    fixture = ROOT / "tests/fixtures/numeric_editor_contract"
    core = ROOT / "Sources/Core"
    flags = ["swiftc", "-package-name", "Trainer", "-I", str(root)]
    subprocess.run(
        [*flags, "-emit-module", "-module-name", "SwiftUI", "-emit-module-path", str(root / "SwiftUI.swiftmodule"),
         str(fixture / "SwiftUI.swift")],
        check=True,
    )
    subprocess.run(
        [*flags, "-emit-module", "-module-name", "TrainerCore", "-emit-module-path", str(root / "TrainerCore.swiftmodule"),
         str(fixture / "CoreDependencies.swift"), str(core / "Input/TrainerPercentField.swift"),
         str(core / "UI/Primitives/TrainerField.swift")],
        check=True,
    )
    command = [*flags, "-typecheck", "-module-name", "NumericFixture", str(fixture / "NumberFieldCalls.swift")]
    subprocess.run(command, check=True)
    for flag in ("OMIT_DIRECT_DECLARATION", "OMIT_QUALIFIED_DECLARATION"):
        result = subprocess.run([*command, "-D", flag], capture_output=True, text=True)
        assert result.returncode == 1 and "missing argument for parameter 'numeric'" in result.stderr, result.stderr
    print("compiled declared numeric editors and rejected both undeclared calls with Swift regex literals")


def main():
    check_reference_numeric_contract()
    with tempfile.TemporaryDirectory() as temp:
        check_numeric_editor_declarations(Path(temp))


if __name__ == "__main__":
    main()
