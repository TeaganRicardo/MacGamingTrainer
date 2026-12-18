"""Passive Reference command checks called by the retained packaging contract."""

from contextlib import closing
import json
from pathlib import Path
import sys
import tempfile
from unittest import TestCase
from unittest.mock import patch

from reference_module_project import MODULE_ID, ROOT

sys.path.insert(0, str(ROOT / "Backend"))

from command_metadata import load_command_rows  # noqa: E402
from core.command_contract import command_metadata, command_spec  # noqa: E402
from core.module_location import ModuleLocation, use_module_location  # noqa: E402
from core.registry import create_adapter  # noqa: E402
from core.save_editor import CatalogSaveWorkspace  # noqa: E402
from core.structured_save_edit import SaveEditorWorkspaceRegistry  # noqa: E402


def check_reference_editor_budgets(project: Path) -> None:
    module = project / "Modules" / MODULE_ID
    rows = load_command_rows(module / "module.json")
    with use_module_location(ModuleLocation(project / "Modules", "source")):
        from games.reference_fixture import cheats

    def audit(commands):
        with tempfile.TemporaryDirectory(prefix="mgt-reference-command-budgets-") as home:
            with closing(create_adapter(MODULE_ID, project / "Modules", home=Path(home))) as adapter:
                if adapter.save_workspaces is None:
                    return
        required = {name for name in SaveEditorWorkspaceRegistry.STANDARD_COMMANDS if name.startswith("save_editor_")}
        metadata = {row["name"]: row for row in commands}
        assert required <= metadata.keys(), sorted(required - metadata.keys())
        for name in required:
            row = metadata[name]
            assert row["timeoutSeconds"] == {"save_editor_open": 35, "save_editor_close": 10}.get(name, 30), name
            assert row["requiresTrustedTarget"] is False and row["requiresTargetOwnership"] is False, name

    audit(rows)
    # Matching generated files alone wouldn't catch a missing workspace operation.
    with TestCase().assertRaisesRegex(AssertionError, "save_editor_close"):
        audit([row for row in rows if row["name"] != "save_editor_close"])
    with patch.object(CatalogSaveWorkspace, "registry", return_value=None):
        audit([row for row in rows if not row["name"].startswith("save_editor_")])

    # Compare the passive controls to the independent synthetic Python catalog.
    observed_controls = {row["name"]: row["controls"] for row in rows if "controls" in row}
    expected_rows = command_metadata(
        [command_spec(name, timeout=6) for name in observed_controls],
        standard_controls=cheats.REFERENCE_FIXTURE_CHEAT_CATALOG,
    )
    expected_controls = {row["name"]: row["controls"] for row in expected_rows if "controls" in row}
    assert observed_controls == json.loads(json.dumps(expected_controls))
    assert set(cheats._command_names()) == {row["name"] for row in rows}

    resource = module / "commands.json"
    original = resource.read_bytes()
    try:
        resource.unlink()
        with TestCase().assertRaises(FileNotFoundError):
            cheats._command_names()
        resource.write_text('{"name":"not-an-array"}')
        with TestCase().assertRaisesRegex(ValueError, "expected a nonempty list of named commands"):
            cheats._command_names()
        resource.write_text(json.dumps([row for row in rows if row["name"] != next(iter(observed_controls))]))
        with TestCase().assertRaisesRegex(ValueError, "Cheat catalog references unknown commands"):
            cheats.REFERENCE_FIXTURE_CHEAT_CATALOG.validate_commands(cheats._command_names())
    finally:
        resource.write_bytes(original)
