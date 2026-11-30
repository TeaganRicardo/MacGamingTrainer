"""Dead Cells live, save and Workshop commands."""

from __future__ import annotations

from pathlib import Path

from core.adapter import AdapterError, GameAdapter
from core.errors import PresentableError
from core.structured_save_edit import SaveEditorWorkspaceRegistry

from . import workshop
from .command_contract import COMMAND_TIMEOUTS
from .live import DeadCellsLiveSession
from .live_fields import EQUIPMENT_SLOTS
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
        if command == "live_spawn" and params.keys() == {"runId", "itemId", "level"}:
            observed = self.live.require_observed_run(params["runId"])
            item_id = params["itemId"]
            catalog = workshop.catalog(self.default_archive)
            if not isinstance(item_id, str) or item_id not in catalog["equipment"]:
                raise ValueError("Choose an item from the Dead Cells equipment catalog.")
            dlc = catalog["equipmentDlc"].get(item_id)
            if dlc and dlc not in observed["ownedDlc"]:
                raise AdapterError("spawn_unavailable", "deadcells.live.spawnUnavailable")
            return self.live.spawn(item_id, params["level"])
        if command == "live_launch" and not params:
            return self.live.launch()
        if command == "live_state" and not params:
            return self.live.state()
        if command == "live_disable_effects" and not params:
            return self.live.disable_effects()
        if command == "live_mutation" and params.keys() == {"runId", "action", "mutationId"}:
            self.live.require_observed_run(params["runId"])
            action, identifier = params["action"], params["mutationId"]
            catalog = workshop.catalog(self.default_archive)["mutations"]
            if action not in ("add", "remove") or not any(
                row["id"] == identifier and (action == "remove" or row["canAdd"]) for row in catalog
            ):
                raise ValueError("Choose a current Dead Cells mutation.")
            return self.live.mutation(action, identifier)
        if command == "live_affix":
            return self._affix_command(params)
        if command == "live_encounter":
            return self._encounter_command(params)
        raise ValueError("Unexpected Dead Cells live parameters.")

    def _affix_command(self, params: dict) -> dict:
        action = params.get("action")
        keys = {"runId", "action", "slot", "token"}
        if action in ("add", "remove"):
            keys.add("affixId")
        if action not in ("options", "add", "remove") or params.keys() != keys:
            raise ValueError("Unexpected Dead Cells affix parameters.")
        observed = self.live.require_observed_run(params["runId"])
        slot, token = params["slot"], params["token"]
        if slot not in EQUIPMENT_SLOTS or type(token) is not int:
            raise ValueError("Choose an observed Dead Cells equipment slot.")
        item = next((item for item in observed["loadout"] if item["slot"] == slot and item["token"] == token), None)
        if item is None:
            raise AdapterError("stale_item", "deadcells.live.staleItem")

        catalog = workshop.catalog(self.default_archive)
        current = item["affixes"] + item["inactiveAffixes"]
        legendary = catalog["legendaryAffixes"].get(item["itemId"], ()) if "Legendary" in item["affixes"] else ()
        choices = [
            row["id"] for row in catalog["affixes"]
            if row["category"] in ("common", "rare") or (row["category"] == "stats" and slot == "amulet")
            or (row["category"] == "legendary" and row["id"] in legendary)
        ]
        identifier = params.get("affixId")
        if action == "add" and identifier not in choices:
            raise AdapterError("affix_unavailable", "deadcells.live.affixUnavailable")
        if action == "remove" and (identifier not in current or not any(
            row["id"] == identifier and row["category"] != "traits" for row in catalog["affixes"]
        )):
            raise AdapterError("affix_unavailable", "deadcells.live.affixUnavailable")
        return self.live.affix(action, slot, token, identifier, choices)

    def _encounter_command(self, params: dict) -> dict:
        action = params.get("action")
        keys = {"runId", "action", "sceneId"}
        if action == "spawn":
            keys.update({"id", "elite"})
        elif action == "exit":
            keys.add("id")
        if action not in ("reveal", "spawn", "clear", "exit") or params.keys() != keys:
            raise ValueError("Unexpected Dead Cells encounter parameters.")
        observed = self.live.require_observed_run(params["runId"])
        scene = params["sceneId"]
        if type(scene) is not int or observed["encounter"]["sceneId"] != scene:
            raise AdapterError("stale_scene", "deadcells.live.staleScene")
        if action == "reveal":
            return self.live.encounter(action, scene)
        catalog = workshop.catalog(self.default_archive)
        owned = observed["ownedDlc"]
        levels = {row["id"]: row for row in catalog["levels"]}
        level = levels.get(observed["encounter"]["levelId"], {})
        if action == "clear":
            if not level.get("hasCombat"):
                raise AdapterError("action_unavailable", "deadcells.live.actionUnavailable")
            return self.live.encounter(action, scene)
        identifier = params["id"]
        if action == "exit":
            exit_level = levels.get(identifier, {}) if isinstance(identifier, str) else {}
            if identifier not in level.get("exits", ()) or not exit_level or (
                exit_level["dlc"] and exit_level["dlc"] not in owned
            ):
                raise AdapterError("exit_unavailable", "deadcells.live.exitUnavailable")
            return self.live.encounter(action, scene, identifier)
        elite = params["elite"]
        enemy = next((row for row in catalog["enemies"] if row["id"] == identifier), None)
        if type(elite) is not bool or not level.get("hasCombat") or not enemy or (
            elite and not enemy["elite"]
        ) or (enemy["dlc"] and enemy["dlc"] not in owned):
            raise AdapterError("enemy_unavailable", "deadcells.live.enemyUnavailable")
        return self.live.encounter(action, scene, identifier, elite)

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
