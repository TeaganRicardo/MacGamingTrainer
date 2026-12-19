"""Independent contract for the Reference worker’s exposed Save commands and controls."""

from pathlib import Path
from unittest import TestCase

from command_metadata import load_command_rows
from reference_module_project import MODULE_ID


def check_reference_editor_budgets(project: Path) -> None:
    rows = load_command_rows(project / "Modules" / MODULE_ID / "module.json")
    required = {
        f"save_editor_{name}" for name in (
            "inventory", "open", "target", "query", "detail", "stage", "unstage", "review", "cancel", "apply", "close"
        )
    }

    def audit(commands):
        metadata = {row["name"]: row for row in commands}
        assert required <= metadata.keys(), sorted(required - metadata.keys())
        for name in required:
            row = metadata[name]
            assert row["timeoutSeconds"] == {"save_editor_open": 35, "save_editor_close": 10}.get(name, 30), name
            assert row["requiresTrustedTarget"] is False and row["requiresTargetOwnership"] is False, name

    audit(rows)
    with TestCase().assertRaisesRegex(AssertionError, "save_editor_close"):
        audit([row for row in rows if row["name"] != "save_editor_close"])

    controls = {
        row["name"]: [(item["id"], item["kind"], item["valueParam"], item["default"], item["bounds"], item["shortcutId"])
                      for item in row["controls"]]
        for row in rows if "controls" in row
    }
    assert controls == {
        "set_enabled": [("sampleFeature", "toggle", "value", False, None, "toggleFeature")],
        "set_sample_scale": [("sampleScale", "value", "value", 1.0, [0.0, 100.0], None)],
        "set_sample_chance": [("sampleChance", "value", "value", 25.0, [0.0, 100.0], None)],
        "set_gold": [("gold", "value", "value", 0, [0, 9999], None)],
    }
