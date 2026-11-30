"""Dead Cells live, save and Workshop commands."""

from __future__ import annotations

from pathlib import Path

from core.adapter import AdapterError, GameAdapter
from core.errors import PresentableError
from core.structured_save_edit import SaveEditorWorkspaceRegistry

from . import workshop
from .command_contract import COMMAND_TIMEOUTS
from .live import DeadCellsLiveSession
from .save_workspace import inventory, open_workspace, present_save_error

_SAVE_PREFIX = "save_editor_"
_SAVE_KEYS = {
    "stage": frozenset({"workspaceId", "baselineGeneration", "entryId", "operation", "value"}),
    "target": frozenset({"workspaceId", "baselineGeneration", "target"}),
    "cancel": frozenset({"workspaceId", "baselineGeneration"}),
    "apply": frozenset({"workspaceId", "baselineGeneration"}),
    "close": frozenset({"workspaceId"}),
}


class DeadCellsAdapter(GameAdapter):
    def __init__(self, context):
        super().__init__(context)
        self.live = DeadCellsLiveSession(context, self.default_archive.parent)
        self.save_workspaces = SaveEditorWorkspaceRegistry(
            lambda: self.save_service,
            inventory=inventory,
            open_workspace=open_workspace,
            not_open_error=lambda _: AdapterError("workspace_closed", "deadcells.error.workspaceClosed"),
            stale_baseline_error=lambda: AdapterError("stale_baseline", "deadcells.error.workspaceClosed"),
        )

    @property
    def default_archive(self) -> Path:
        return self.context.home / "Library/Application Support/Steam/steamapps/common/Dead Cells/res.pak"

    def _archive(self, path: object) -> Path:
        if path is None:
            return self.default_archive
        if not isinstance(path, str) or not Path(path).is_absolute() or Path(path).name != "res.pak":
            raise ValueError("Choose the installed game's res.pak.")
        return Path(path)

    def _save_command(self, command: str, params: dict) -> dict:
        name = command[len(_SAVE_PREFIX):]
        if name == "inventory":
            valid = params.keys() <= {"snapshotId"}
        elif name == "open":
            valid = {"source"} <= params.keys() <= {"source", "snapshotId"}
        else:
            valid = params.keys() == _SAVE_KEYS[name]
        if not valid:
            raise ValueError("Unexpected Dead Cells Save Editor parameters.")
        if name == "stage" and not isinstance(params["entryId"], str):
            raise ValueError("Dead Cells field must be named.")
        return self.dispatch_save_editor(command, params)

    def _live_command(self, command: str, params: dict) -> dict:
        if command == "live_set" and params.keys() == {"field", "value"}:
            return self.live.change(params["field"], params["value"])
        if command == "live_spawn" and params.keys() == {"itemId", "level"}:
            item_id = params["itemId"]
            if not isinstance(item_id, str) or item_id not in workshop.equipment_ids(self.default_archive):
                raise ValueError("Choose an item from the Dead Cells equipment catalog.")
            return self.live.spawn(item_id, params["level"])
        if command == "live_launch" and not params:
            return self.live.launch()
        if command == "live_state" and not params:
            return self.live.state()
        if command == "live_disable_effects" and not params:
            return self.live.disable_effects()
        raise ValueError("Unexpected Dead Cells live parameters.")

    def dispatch(self, command, params, request_id):
        if command not in COMMAND_TIMEOUTS:
            raise ValueError("Unknown Dead Cells command.")
        if command.startswith("live_"):
            try:
                return self._live_command(command, params)
            except OSError as error:
                raise AdapterError("live_io_error", "deadcells.live.ioError", diagnostic=str(error)) from error
        if command.startswith(_SAVE_PREFIX):
            try:
                return self._save_command(command, params)
            except PresentableError:
                raise
            except ValueError as error:
                raise present_save_error(error) from error
        if command == "status":
            if params:
                raise ValueError("Status does not accept parameters.")
            archive_present = self.default_archive.is_file()
            build_ok, build_detail, build_arguments = self.live.build_check()
            return {
                "archiveAvailable": archive_present,
                "checks": [
                    {"name": "deadcells.diagnostics.archive", "ok": archive_present,
                     "detail": "deadcells.diagnostics.archiveOK" if archive_present else "deadcells.error.archiveMissing"},
                    {"name": "deadcells.diagnostics.build", "ok": build_ok,
                     "detail": build_detail, "detailArguments": build_arguments},
                ],
            }
        try:
            archive = self._archive(params.get("sourcePath"))
            if command == "workshop_catalog" and params.keys() <= {"sourcePath"}:
                return workshop.catalog(archive)
            if command == "workshop_export" and {"destination", "changes"} <= params.keys() <= {
                "sourcePath", "destination", "changes",
            }:
                destination = params["destination"]
                changes = params["changes"]
                if not isinstance(destination, str) or not isinstance(changes, dict):
                    raise ValueError("The Workshop export needs a folder and change values.")
                return workshop.export(archive, Path(destination), changes)
            raise ValueError("Unexpected Dead Cells Workshop parameters.")
        except FileNotFoundError as error:
            raise AdapterError("archive_missing", "deadcells.error.archiveMissing", diagnostic=str(error)) from error
        except (OSError, ValueError, TypeError) as error:
            raise AdapterError("workshop_failed", "deadcells.error.workshop", diagnostic=str(error)) from error

    def close(self):
        self.save_workspaces.clear()
        self.live.close()
