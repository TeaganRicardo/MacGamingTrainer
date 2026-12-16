"""Explicit comparisons against the retained Python adapters."""

from __future__ import annotations

from contextlib import closing
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BACKEND = ROOT / "Backend"
if str(BACKEND) not in sys.path:
    sys.path.insert(0, str(BACKEND))

from core.registry import create_adapter, discover_manifests  # noqa: E402
from core.structured_save_edit import SaveEditorWorkspaceRegistry  # noqa: E402


def check_legacy_adapter_resolution(game_id: str, *, root: Path = ROOT) -> None:
    module = root / "Modules" / game_id
    manifest_path = module / "module.json"
    discovered = discover_manifests(root / "Modules")
    assert game_id in discovered and discovered[game_id].source_path == manifest_path

    adapter_pkg = __import__(f"games.{game_id}.adapter", fromlist=["adapter"])
    assert Path(adapter_pkg.__file__).resolve().parent == module / "backend"
    assert adapter_pkg.__package__ == f"games.{game_id}"
    with tempfile.TemporaryDirectory(prefix=f"mgt-{game_id}-adapter-") as home:
        instance = create_adapter(game_id, root / "Modules", home=Path(home))
        try:
            assert instance.metadata()["id"] == game_id
            assert instance.context.module_dir == module
            assert type(instance).__module__ == adapter_pkg.__name__
        finally:
            instance.close()


def check_command_budget_audit(game_id: str, *, root: Path = ROOT) -> None:
    with tempfile.TemporaryDirectory(prefix=f"mgt-{game_id}-commands-") as home:
        with closing(create_adapter(game_id, root / "Modules", home=Path(home))) as adapter:
            has_editor = adapter.save_workspaces is not None

    cmd_contract = __import__(f"games.{game_id}.command_contract", fromlist=["command_budget_audit"])
    rows = cmd_contract.command_budget_audit()
    assert rows, game_id
    if has_editor:
        # Codegen and the budget table can agree even when both omit a route.
        required = {name for name in SaveEditorWorkspaceRegistry.STANDARD_COMMANDS if name.startswith("save_editor_")}
        metadata = {row["name"]: row for row in cmd_contract.command_metadata()}
        budgets = {row["name"]: row["timeoutSeconds"] for row in rows}
        assert required <= metadata.keys(), (game_id, sorted(required - metadata.keys()))
        for name in required:
            command = metadata[name]
            assert command["requiresTrustedTarget"] is False, (game_id, name)
            assert command["requiresTargetOwnership"] is False, (game_id, name)
            assert command["timeoutSeconds"] == budgets.get(name), (game_id, name)
    for row in rows:
        outer = float(row["timeoutSeconds"])
        inner = float(row["worstCaseInnerSeconds"])
        assert outer > inner, f"{game_id}.{row['name']}: outer {outer}s <= worst-case inner {inner}s"
