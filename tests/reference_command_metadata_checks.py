"""Independent contract for the Reference worker’s offline Save command admission."""

from pathlib import Path
from unittest import TestCase

from command_metadata import load_command_rows
from reference_module_project import MODULE_ID


def check_reference_editor_admission(project: Path) -> None:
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
            assert row["requiresTrustedTarget"] is False and row["requiresTargetOwnership"] is False, name

    audit(rows)
    with TestCase().assertRaisesRegex(AssertionError, "save_editor_close"):
        audit([row for row in rows if row["name"] != "save_editor_close"])
