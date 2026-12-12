"""Start a Dead Cells game with a local HashLink gameplay overlay and exchange receipts."""

from __future__ import annotations

import base64
import hashlib
import json
import logging
import math
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from struct import Struct
from typing import Any

from core.adapter import AdapterError, GameAdapterContext
from core.target_probe import target_process_running

from .fields import (
    ADD_AFFIX,
    APPLY_PREFERENCES,
    AREA_KILLS,
    BLUEPRINT_CHANCE_SHIFT,
    CELL_DROP_BONUS_SHIFT,
    ADD_MUTATION,
    ADD_SCROLL,
    CLEAR_ROOM,
    COLLECTOR_COMPLETE,
    DECIMAL_SCALE,
    DISABLE_EFFECTS,
    DROP_CHANCE_BITS,
    LOOT_CHANCES,
    DISCOVERABLE_BLUEPRINTS,
    DISCOVER_BLUEPRINT,
    EDITABLE,
    EQUIPMENT_SLOTS,
    FIELDS,
    IMMUNE_MALAISE,
    HEAD,
    MAKE_LEGENDARY,
    OUTFIT,
    GEAR_LEVEL_MAX,
    GEAR_LEVEL_MIN,
    GRANT_RUNE,
    PERMANENT_RUNES,
    PREFERENCE_FLAGS,
    PREFERENCE_MULTIPLIERS,
    PREFERENCE_MULTIPLIER_BITS,
    RUNE_STATUS_KEYS,
    REFILL_FLASKS,
    REFORGE_AFFIXES,
    REFRESH_SHOP,
    RESTOCK_SHOP,
    REMOVE_AFFIX,
    REMOVE_MUTATION,
    REPLACEABLE_SLOTS,
    REPLACE_EQUIPMENT,
    REPLY_SECONDS,
    REQUEST_HEADER,
    RESET_MUTATIONS,
    REVEAL_MAP,
    SESSION_PLACEHOLDER,
    SET_AMMO,
    SET_GEAR_LEVEL,
    SET_GEAR_QUALITY,
    SPAWN_ENEMY,
    SPAWN_EQUIPMENT,
    STATE_REPLY_SECONDS,
    TAKE_EXIT,
    RUNE_STATE,
)

_INT32 = Struct("<i")
_LOG = logging.getLogger(__name__)
_LIVE_BOOT_RECIPE = Path(__file__).with_name("live_boot_patch.json")
_ATTEMPT_ERRORS = {
    "stale_item": "staleItem",
    "stale_profile": "staleProfile",
    "stale_scene": "staleScene",
    "blocked": "actionUnavailable",
    "exit_unavailable": "exitUnavailable",
    "scroll_unavailable": "scrollUnavailable",
    "shop_unavailable": "shopUnavailable",
    "shop_restock_unavailable": "shopRestockUnavailable",
    "outfit_unavailable": "outfitUnavailable",
    "head_unavailable": "headUnavailable",
    "outcome_unknown": "unknownOutcome",
}


def _error(code, key, detail=None):
    return AdapterError(code, "deadcells.live." + key, diagnostic=detail)


class LiveTargetChanged(AdapterError):
    """The game refused the old target and confirmed a current observation."""

    def __init__(self, state, code, key):
        super().__init__(code, "deadcells.live." + key)
        self.state = state


class LiveValueMismatch(AdapterError):
    """A same-run receipt reported a different or unavailable value."""

    def __init__(self, state, identifier, expected, actual, outcome):
        self.state = state
        diagnostic = f"live_set field={identifier} expected={expected!r} observed={actual!r} outcome={outcome}"
        if outcome == "unavailable" and identifier == "heroInfection":
            super().__init__("malaise_unavailable", "deadcells.live.malaiseUnavailable", diagnostic=diagnostic)
        elif outcome == "different":
            super().__init__(
                "value_adjusted", "deadcells.live.valueAdjusted", diagnostic=diagnostic, arguments=(expected, actual)
            )
        else:
            super().__init__("action_unavailable", "deadcells.live.actionUnavailable", diagnostic=diagnostic)


def _observed_value(state, field):
    return next((row["value"] for row in state["rows"] if row["id"] == field), None)


def _confirm_value(state, identifier, expected, before, *, decimal=False):
    actual = _observed_value(state, identifier)

    def matches(value, target):
        if value is None:
            return False
        if decimal:
            return round(value * DECIMAL_SCALE) == round(target * DECIMAL_SCALE)
        return type(value) is type(target) and value == target

    if matches(actual, expected):
        _LOG.info("live_set field=%s expected=%r observed=%r outcome=applied", identifier, expected, actual)
        return state
    outcome = "unavailable" if actual is None else "unchanged" if matches(before, actual) else "different"
    raise LiveValueMismatch(state, identifier, expected, actual, outcome)


def _identifiers(raw: str) -> list[str]:
    return [value for value in raw.split(",") if value and value != "-"]


def _observation(numbers: list[str]) -> tuple[dict[str, Any], str, str]:
    rows = []
    rune_values: dict[str, bool | int | float] = {}
    for field, raw in zip(FIELDS, numbers[2:]):
        if field.name == "heroInfection" and raw == "-":
            continue
        value: bool | int | float
        if field.kind == "boolean":
            value = {"true": True, "false": False}[raw]
        elif field.kind == "number":
            value = float(raw)
            if not math.isfinite(value):
                raise ValueError("Non-finite observation")
        else:
            value = int(raw)
        if field in RUNE_STATE:
            rune_values[field.name] = value
        else:
            rows.append({**field.row(field.name, value), "editable": field.name in EDITABLE})

    (
        item,
        level,
        outcome,
        detail,
        biome,
        scene,
        remaining,
        total,
        revealed,
        dlc,
        mutations,
        *equipment,
        shop,
        collector,
        wardrobe,
    ) = numbers[2 + len(FIELDS) :]
    wardrobe_witness = None
    if wardrobe != "-":
        kind, native_menu, outfit, head = wardrobe.split(",")
        menu_id = int(native_menu)
        if kind not in ("outfit", "head") or not 0 < menu_id < 2**31 or not outfit or not head:
            raise ValueError("Invalid wardrobe observation.")
        wardrobe_witness = {"kind": kind, "menuID": menu_id, "outfitID": outfit, "headID": head}
    collector_selection = None
    if collector != "-":
        menu, blueprint, cost, invested, unlocked, available = collector.split(",")
        collector_selection = {
            "menuID": int(menu),
            "id": blueprint,
            "cost": int(cost),
            "investedCells": int(invested),
            "unlocked": {"true": True, "false": False}[unlocked],
            "available": {"true": True, "false": False}[available],
        }
    remaining_enemies = None if remaining == "-" else int(remaining)
    total_enemies = None if total == "-" else int(total)
    if remaining_enemies is not None and total_enemies is not None and 0 <= remaining_enemies <= total_enemies:
        rows.append({**AREA_KILLS.row(AREA_KILLS.name, total_enemies - remaining_enemies), "editable": False})
    loadout, ammunition = [], {}
    for slot, raw in zip(EQUIPMENT_SLOTS, equipment):
        if raw == "-":
            continue
        token, identifier, gear_level, active, inactive, ammo, *compatibility = raw.split(":")
        if ammo != "-":
            current, capacity = map(int, ammo.split(","))
            ammunition[slot] = {"current": current, "capacity": capacity, "token": int(token)}
        loadout.append(
            {
                "slot": slot,
                "token": int(token),
                "itemId": identifier,
                "level": int(gear_level),
                "affixes": _identifiers(active),
                "inactiveAffixes": _identifiers(inactive),
                "compatibleAffixes": _identifiers(compatibility[0]) if compatibility else [],
            }
        )
    return (
        {
            "runId": int(numbers[1]),
            "rows": rows,
            "permanentRunes": {
                "profileGeneration": rune_values["runeProfileGeneration"],
                "grants": [
                    {"id": rune, **{key: rune_values[f"{rune}.{key}"] for key in RUNE_STATUS_KEYS}}
                    for rune in PERMANENT_RUNES
                ],
            },
            "loadout": loadout,
            "collectorSelection": collector_selection,
            "wardrobeWitness": wardrobe_witness,
            "ammunition": ammunition,
            "mutations": _identifiers(mutations),
            "ownedDlc": _identifiers(dlc),
            "encounter": {
                "sceneId": int(scene),
                "levelId": biome,
                "remainingEnemies": remaining_enemies,
                "totalEnemies": total_enemies,
                "mapRevealed": {"true": True, "false": False}[revealed],
                "shopRerollAvailable": {"true": True, "false": False}[shop],
            },
            "spawnedItem": None if item == "-" else item,
            "spawnedLevel": int(level) if item != "-" else None,
        },
        outcome,
        detail,
    )


def assemble_live_asset(original: bytes, patch: dict[str, Any], session: Path) -> bytes:
    if hashlib.sha256(original).hexdigest() != patch["sourceSHA256"]:
        raise _error("unsupported_build", "unsupportedBuild")
    marker = SESSION_PLACEHOLDER.encode()
    session_path = os.fsencode(session)
    if len(session_path) != len(marker):
        raise ValueError("Live session path has the wrong encoded length.")
    result = bytearray()
    cursor = 0
    for start, end, encoded in patch["patches"]:
        if not cursor <= start <= end <= len(original):
            raise ValueError("Live asset patch range is invalid.")
        payload = base64.b64decode(encoded, validate=True)
        result.extend(original[cursor:start])
        result.extend(payload.replace(marker, session_path))
        cursor = end
    result.extend(original[cursor:])
    return bytes(result)


class DeadCellsLiveSession:
    def __init__(self, context: GameAdapterContext, game_directory: Path) -> None:
        self.context = context
        self.game_directory = game_directory
        self.process: subprocess.Popen | None = None
        self.directory: Path | None = None
        self.sequence = 0
        self.run_id: int | None = None
        self.uncertain = False
        self.observed: dict[str, Any] = {}

    def _installation(self):
        executable = self.game_directory / self.context.process_name
        boot = self.game_directory / "hlboot.dat"
        try:
            manifest = json.loads((self.context.module_dir / "module.json").read_bytes())
            supported = manifest["supportedBuild"]
            if hashlib.sha256(executable.read_bytes()).hexdigest() != supported["originalExecutableSHA256"]:
                raise _error("unsupported_build", "unsupportedBuild")
            patch = json.loads(_LIVE_BOOT_RECIPE.read_bytes())
            original = boot.read_bytes()
        except FileNotFoundError as error:
            raise _error("live_install_missing", "installMissing", str(error)) from error
        return executable, manifest, patch, original

    def build_check(self):
        try:
            _, manifest, patch, original = self._installation()
            if hashlib.sha256(original).hexdigest() != patch["sourceSHA256"]:
                raise _error("unsupported_build", "unsupportedBuild")
        except AdapterError as error:
            return False, error.presentation, []
        except OSError:
            return False, "deadcells.live.ioError", []
        return True, "deadcells.diagnostics.buildID", [manifest["supportedBuild"]["steamBuildID"]]

    def launch(self):
        if sys.platform != "darwin":
            raise _error("unsupported_platform", "unsupportedPlatform")
        if target_process_running(
            self.context.process_name, self.context.executable_path_suffix, self.context.bundle_identifier
        ):
            raise _error("game_running", "alreadyRunning")
        self.close()
        executable, manifest, patch, original = self._installation()
        supported = manifest["supportedBuild"]

        directory = Path(tempfile.mkdtemp(prefix="mgt-dc-", dir="/private/tmp"))
        try:
            asset = directory / "DeadCellsTrainer.hl"
            asset.write_bytes(assemble_live_asset(original, patch, directory))
            app_id = manifest["steamAppId"]
            self.process = subprocess.Popen(
                ["/usr/bin/arch", "-" + supported["architecture"], str(executable), str(asset)],
                cwd=self.game_directory,
                env={**os.environ, "SteamAppId": app_id, "SteamGameId": app_id},
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except BaseException:
            shutil.rmtree(directory)
            raise
        self.directory = directory
        self.sequence = 0
        self.run_id = None
        self.uncertain = False
        self.observed = {}
        recipe_id = hashlib.sha256(json.dumps(patch, sort_keys=True).encode("ascii")).hexdigest()[:12]
        logging.info(
            "DeadCellsLaunch pid=%s steam_build=%s overlay=%s",
            self.process.pid,
            supported["steamBuildID"],
            recipe_id,
        )
        return self._waiting()

    def state(self):
        if self.process is None or self.process.poll() is not None:
            self.close()
            return {"phase": "stopped", "rows": []}
        return self._request(0, 0)

    def _waiting(self):
        return {"phase": "waiting", "pid": self.process.pid, "rows": []}

    def change(self, identifier, value):
        if not isinstance(identifier, str) or identifier not in EDITABLE:
            raise ValueError("Unknown Dead Cells live control.")
        index, field = EDITABLE[identifier]
        field.validate(value)
        self._require_ready()
        before = _observed_value(self.observed, identifier)
        decimal = field.kind == "number"
        argument = round(value * DECIMAL_SCALE) if decimal else int(value)
        expected = argument / DECIMAL_SCALE if decimal else value
        result = self._request(index, argument)
        return _confirm_value(result, identifier, expected, before, decimal=decimal)

    def set_ammunition(self, run_id, slot, token, value):
        observed = self.require_observed_run(run_id)
        magazine = observed["ammunition"].get(slot)
        if not magazine or type(token) is not int or magazine["token"] != token:
            raise _error("stale_item", "staleItem")
        if type(value) is not int or not 0 <= value <= magazine["capacity"]:
            raise ValueError("Ammunition exceeds the current magazine.")
        state, _ = self._attempt(SET_AMMO[slot], value, b"", token)
        actual = state["ammunition"].get(slot)
        if not actual or actual["token"] != token:
            raise LiveTargetChanged(state, "stale_item", "staleItem")
        if actual["current"] != value:
            raise LiveTargetChanged(state, "blocked", "actionUnavailable")
        return state

    def apply_preferences(self, fields):
        self._require_ready()
        mask = sum(1 << bit for bit, name in enumerate(PREFERENCE_FLAGS) if fields[name])
        chance = fields["blueprintDropChance"]
        cell_drops = fields["cellsMultiplier"]
        packed = mask | ((chance + 1) << BLUEPRINT_CHANCE_SHIFT) | ((cell_drops - 1) << CELL_DROP_BONUS_SHIFT)
        multipliers = {name: round(fields[name] * DECIMAL_SCALE) for name in PREFERENCE_MULTIPLIERS}
        packed_multipliers = sum(
            value << (slot * PREFERENCE_MULTIPLIER_BITS) for slot, value in enumerate(multipliers.values())
        )
        loot = sum((fields[name] + 1) << (slot * DROP_CHANCE_BITS) for slot, name in enumerate(LOOT_CHANCES))
        state, _ = self._attempt(APPLY_PREFERENCES, packed, _INT32.pack(loot), packed_multipliers)
        actual = {row["id"]: row["value"] for row in state["rows"]}
        if (
            actual["blueprintDropChance"] != chance
            or actual["cellsMultiplier"] != cell_drops
            or any(actual[name] != fields[name] for name in LOOT_CHANCES)
            or any(round(actual[name] * DECIMAL_SCALE) != value for name, value in multipliers.items())
            or any(actual[name] is not fields[name] for name in PREFERENCE_FLAGS)
        ):
            self._unknown_outcome()
        return state

    def spawn(self, item_id: str, level: int) -> dict[str, Any]:
        if type(level) is not int or not 1 <= level <= 50:
            raise ValueError("Dead Cells equipment level must be between 1 and 50.")
        self._require_ready()
        receipt = self._request(SPAWN_EQUIPMENT, level, item_id.encode("ascii"))
        if receipt.get("spawnedItem") != item_id:
            raise _error("spawn_unavailable", "spawnUnavailable")
        return receipt

    def grant_rune(self, run_id: int, profile_generation: int, rune_id: str) -> dict[str, Any]:
        ordinal = PERMANENT_RUNES.index(rune_id)
        profile = self.require_observed_run(run_id)["permanentRunes"]
        if type(profile_generation) is not int or profile_generation != profile["profileGeneration"]:
            raise _error("stale_profile", "staleProfile")
        if not profile["grants"][ordinal]["available"]:
            raise _error("blocked", "actionUnavailable")
        state, _ = self._attempt(GRANT_RUNE, ordinal, b"", profile_generation)
        observed = state["permanentRunes"]
        rune = observed["grants"][ordinal]
        if not (observed["profileGeneration"] == profile_generation and rune["owned"] and rune["active"]):
            self._unknown_outcome()
        return state

    def discover_blueprint(self, run_id: int, profile_generation: int, identifier: str | None = None):
        observed = self.require_observed_run(run_id)
        if type(profile_generation) is not int or profile_generation != observed["permanentRunes"]["profileGeneration"]:
            raise _error("stale_profile", "staleProfile")
        options = observed.get("blueprintDiscovery", {}).get("choiceIDs", ())
        if identifier is None:
            ordinal = -1
        else:
            if identifier not in options:
                raise _error("blocked", "actionUnavailable")
            ordinal = DISCOVERABLE_BLUEPRINTS.index(identifier)
        state, detail = self._attempt(DISCOVER_BLUEPRINT, ordinal, b"", profile_generation)
        if identifier is None:
            choices = _identifiers(detail)
            if any(key not in DISCOVERABLE_BLUEPRINTS for key in choices):
                raise _error("runtime_unavailable", "waitingForRun")
        else:
            if detail != identifier or state["permanentRunes"]["profileGeneration"] != profile_generation:
                self._unknown_outcome()
            choices = [key for key in options if key != identifier]
        discovery = {"choiceIDs": choices}
        self.observed["blueprintDiscovery"] = state["blueprintDiscovery"] = discovery
        return state

    def complete_collector_blueprint(self, run_id: int, profile_generation: int, menu_id: int, identifier: str):
        observed = self.require_observed_run(run_id)
        if type(profile_generation) is not int or profile_generation != observed["permanentRunes"]["profileGeneration"]:
            raise _error("stale_profile", "staleProfile")
        selection = observed["collectorSelection"]
        if (
            selection is None
            or type(menu_id) is not int
            or menu_id != selection["menuID"]
            or identifier != selection["id"]
        ):
            raise _error("stale_scene", "staleScene")
        if not selection["available"]:
            raise _error("blocked", "actionUnavailable")
        state, detail = self._attempt(COLLECTOR_COMPLETE, profile_generation, identifier.encode("ascii"), menu_id)
        after = state["collectorSelection"]
        if (
            after is None
            or after["id"] != identifier
            or after["menuID"] != menu_id
            or not after["unlocked"]
            or after["investedCells"] != 0
            or detail != identifier
            or state["permanentRunes"]["profileGeneration"] != profile_generation
        ):
            self._unknown_outcome()
        return state

    def replace_equipment(self, slot: str, token: int, item_id: str, level: int, *, quality: int = 0) -> dict[str, Any]:
        self._require_ready()
        if type(level) is not int or not 1 <= level <= 50:
            raise ValueError("Dead Cells equipment level must be between 1 and 50.")
        if type(quality) is not int or quality not in range(4):
            raise ValueError("Invalid ordinary Dead Cells equipment quality.")
        if slot not in REPLACEABLE_SLOTS:
            raise _error("blocked", "actionUnavailable")
        if not any(item["slot"] == slot and item["token"] == token for item in self.observed["loadout"]):
            raise _error("stale_item", "staleItem")
        payload = _INT32.pack(level) + _INT32.pack(quality) + item_id.encode("ascii")
        state, _ = self._attempt(REPLACE_EQUIPMENT, EQUIPMENT_SLOTS.index(slot), payload, token)
        if not any(
            item["slot"] == slot
            and item["token"] == self.sequence
            and item["itemId"] == item_id
            and item["level"] == level
            and item["affixes"].count("QualityUp") == quality
            and "Legendary" not in item["affixes"]
            for item in state["loadout"]
        ):
            self._unknown_outcome()
        return state

    def disable_effects(self):
        self._require_ready()
        return self._request(DISABLE_EFFECTS, 0)

    def require_observed_run(self, run_id):
        self._require_ready()
        if type(run_id) is not int or self.run_id != run_id:
            raise _error("stale_run", "staleRun")
        return self.observed

    def set_immune_malaise(self, enabled):
        if type(enabled) is not bool:
            raise ValueError("Dead Cells Malaise immunity requires a boolean value.")
        self._require_ready()
        before = _observed_value(self.observed, "noMalaise")
        state, _ = self._attempt(IMMUNE_MALAISE, int(enabled), b"")
        return _confirm_value(state, "noMalaise", enabled, before)

    def add_scroll(self):
        self._require_ready()
        state, _ = self._attempt(ADD_SCROLL, 0, b"")
        return state

    def refill_flasks(self):
        self._require_ready()
        state, _ = self._attempt(REFILL_FLASKS, 0, b"")
        return state

    def refresh_shop(self, scene_id):
        self._require_ready()
        state, detail = self._attempt(REFRESH_SHOP, 0, b"", scene_id)
        previous, remaining = map(int, detail.split(","))
        state["shopReroll"] = {"previousUses": previous, "remainingUses": remaining}
        return state

    def restock_shop(self, scene_id):
        self._require_ready()
        state, detail = self._attempt(RESTOCK_SHOP, 0, b"", scene_id)
        if detail not in {"1", "2", "3"}:
            self._unknown_outcome()
        state["shopRestock"] = {"stocked": int(detail)}
        return state

    def reset_mutations(self):
        self._require_ready()
        try:
            result, _ = self._attempt(RESET_MUTATIONS, 0, b"")
        except AdapterError as error:
            if error.code == "blocked":
                raise _error("mutation_reset_unavailable", "mutationResetUnavailable") from error
            raise
        return result

    def mutation(self, action, identifier):
        self._require_ready()
        operation = {"add": ADD_MUTATION, "remove": REMOVE_MUTATION}[action]
        state, _ = self._attempt(operation, 0, identifier.encode("ascii"))
        if (identifier in state["mutations"]) != (action == "add"):
            raise _error("action_unavailable", "actionUnavailable")
        return state

    def set_gear_level(self, slot, token, level):
        if type(level) is not int or not GEAR_LEVEL_MIN <= level <= GEAR_LEVEL_MAX:
            raise ValueError("Dead Cells equipment level must be between 1 and 50.")
        self._require_ready()
        slot_index = EQUIPMENT_SLOTS.index(slot)
        state, _ = self._attempt(SET_GEAR_LEVEL, slot_index, _INT32.pack(level), token)
        return state

    def set_gear_quality(self, slot, token, quality):
        self._require_ready()
        if (
            type(quality) is not int
            or quality not in range(4)
            or not isinstance(slot, str)
            or slot not in REPLACEABLE_SLOTS
        ):
            raise ValueError("Invalid Dead Cells equipment quality or slot.")
        if type(token) is not int or not any(
            item["slot"] == slot and item["token"] == token for item in self.observed["loadout"]
        ):
            raise _error("stale_item", "staleItem")
        state, _ = self._attempt(SET_GEAR_QUALITY, EQUIPMENT_SLOTS.index(slot), _INT32.pack(quality), token)
        return state

    def reforge(self, slot, token):
        self._require_ready()
        if not isinstance(slot, str) or slot not in REPLACEABLE_SLOTS or type(token) is not int:
            raise ValueError("Invalid occupied Dead Cells forge slot.")
        if not any(item["slot"] == slot and item["token"] == token for item in self.observed["loadout"]):
            raise _error("stale_item", "staleItem")
        result, _ = self._attempt(REFORGE_AFFIXES, EQUIPMENT_SLOTS.index(slot), b"", token)
        return result

    def make_legendary(self, slot, token):
        self._require_ready()
        if not isinstance(slot, str) or slot not in REPLACEABLE_SLOTS or type(token) is not int:
            raise ValueError("Invalid occupied Dead Cells gear slot.")
        before = self.observed["loadout"]
        target = next((item for item in before if item["slot"] == slot and item["token"] == token), None)
        if target is None:
            raise _error("stale_item", "staleItem")
        state, _ = self._attempt(MAKE_LEGENDARY, EQUIPMENT_SLOTS.index(slot), b"", token)
        converted = next((item for item in state["loadout"] if item["slot"] == slot), None)

        def other_bindings(loadout):
            return [
                (item["slot"], item["token"], item["itemId"], item["level"]) for item in loadout if item["slot"] != slot
            ]

        if (
            converted is None
            or converted["itemId"] != target["itemId"]
            or converted["token"] != token
            or converted["level"] != target["level"]
            or not {"Legendary", "Colorless"}.issubset(converted["affixes"])
            or "QualityUp" in converted["affixes"]
            or other_bindings(state["loadout"]) != other_bindings(before)
        ):
            self._unknown_outcome()
        return state

    def affix(self, action, slot, token, identifier):
        self._require_ready()
        slot_index = EQUIPMENT_SLOTS.index(slot)
        operation = {"add": ADD_AFFIX, "remove": REMOVE_AFFIX}[action]
        previous = next(
            (item for item in self.observed["loadout"] if item["slot"] == slot and item["token"] == token), None
        )
        if previous is None:
            raise _error("stale_item", "staleItem")
        previous_count = (previous["affixes"] + previous["inactiveAffixes"]).count(identifier)
        state, _ = self._attempt(operation, slot_index, identifier.encode("ascii"), token)
        observed = next((item for item in state["loadout"] if item["slot"] == slot and item["token"] == token), None)
        if observed is None or observed["itemId"] != previous["itemId"]:
            raise LiveTargetChanged(state, "stale_item", "staleItem")
        count = (observed["affixes"] + observed["inactiveAffixes"]).count(identifier)
        if (action == "add" and count <= previous_count) or (action == "remove" and count >= previous_count):
            raise _error("action_unavailable", "actionUnavailable")
        return state

    def encounter(self, action, scene, identifier=None, elite=False):
        self._require_ready()
        operation = {"reveal": REVEAL_MAP, "spawn": SPAWN_ENEMY, "clear": CLEAR_ROOM, "exit": TAKE_EXIT}[action]
        state, detail = self._attempt(operation, int(elite), identifier.encode("ascii") if identifier else b"", scene)
        if action == "spawn":
            enemy, observed_elite = detail.split(",")
            state["spawnedEnemy"] = {"id": enemy, "elite": observed_elite == "true"}
        elif action == "exit":
            state["exitReached"] = detail
        elif action == "clear":
            state["clearedEnemies"] = int(detail)
        elif not state["encounter"]["mapRevealed"]:
            raise _error("action_unavailable", "actionUnavailable")
        return state

    def wardrobe(self, identifier=None, menu_id=0, *, head=False):
        self._require_ready()
        options = identifier is None
        operation = HEAD if head else OUTFIT
        state, detail = self._attempt(
            operation, int(not options), b"" if options else identifier.encode("ascii"), menu_id
        )
        menu, _, rest = detail.partition(",")
        current, _, choices = rest.partition(",")
        if options:
            if not menu.isdecimal() or not 0 < int(menu) < 2**31 or not current:
                raise _error("runtime_unavailable", "waitingForRun")
        elif menu != "0" or current != identifier or choices:
            self._unknown_outcome()
        state["headSelection" if head else "outfitSelection"] = {
            "menuID": int(menu) if options else None,
            "currentID": current,
            "choiceIDs": _identifiers(choices),
        }
        return state

    def _attempt(self, operation, value, payload, target=0):
        reply = self._request(operation, value, payload, target, include_result=True)
        outcome, detail = reply.pop("result")
        if outcome == "outcome_unknown":
            self._unknown_outcome()
        if outcome in ("stale_scene", "stale_item", "outfit_unavailable", "head_unavailable"):
            raise LiveTargetChanged(reply, outcome, _ATTEMPT_ERRORS[outcome])
        if outcome != "ok":
            raise _error(outcome, _ATTEMPT_ERRORS[outcome])
        return reply, detail

    def _require_ready(self):
        if self.uncertain:
            raise _error("outcome_unknown", "unknownOutcome")
        if self.process is None or self.process.poll() is not None or self.run_id is None:
            raise _error("runtime_unavailable", "waitingForRun")

    def _request(
        self, operation: int, value: int, payload: bytes = b"", target: int = 0, include_result: bool = False
    ) -> dict[str, Any]:
        if self.directory is None or self.process is None:
            raise _error("runtime_unavailable", "waitingForRun")
        self.sequence += 1
        request = self.directory / "request"
        pending = self.directory / "pending"
        issued_run = self.run_id
        pending.write_bytes(REQUEST_HEADER.pack(self.sequence, operation, value, issued_run or 0, target) + payload)
        os.replace(pending, request)
        response = self.directory / "response"
        query = operation in (OUTFIT, HEAD) and value == 0 or operation == DISCOVER_BLUEPRINT and value == -1
        changes_game = operation != 0 and not query
        deadline = time.monotonic() + (REPLY_SECONDS if operation else STATE_REPLY_SECONDS)
        while time.monotonic() < deadline and self.process.poll() is None:
            try:
                numbers = response.read_text(encoding="ascii").split()
                if len(numbers) == 2 + len(FIELDS) + 14 + len(EQUIPMENT_SLOTS) and int(numbers[0]) == self.sequence:
                    observation, outcome, detail = _observation(numbers)
                    run_changed = operation != 0 and issued_run != observation["runId"]
                    if include_result:
                        if outcome == "outcome_unknown":
                            self._unknown_outcome()
                        # The native handler lowers an old-run action to a
                        # status request; only this mismatch permits "-" here.
                        if outcome not in _ATTEMPT_ERRORS and outcome != "ok" and not (run_changed and outcome == "-"):
                            raise ValueError("Unrecognized action receipt")
                    if not operation or run_changed:
                        observation["blueprintDiscovery"] = {"choiceIDs": _identifiers(detail)}
                    elif (
                        self.observed
                        and self.observed["permanentRunes"]["profileGeneration"]
                        == observation["permanentRunes"]["profileGeneration"]
                        and "blueprintDiscovery" in self.observed
                    ):
                        observation["blueprintDiscovery"] = self.observed["blueprintDiscovery"]
                    self.run_id = observation["runId"]
                    self.observed = observation
                    reply = {"phase": "ready", "pid": self.process.pid, **observation}
                    if run_changed:
                        raise LiveTargetChanged(reply, "stale_run", "staleRun")
                    if include_result:
                        reply["result"] = (outcome, detail)
                    return reply
            except (FileNotFoundError, UnicodeError, ValueError, KeyError):
                pass
            except OSError:
                if not changes_game:
                    raise
                break
            time.sleep(0.025)
        if query:
            raise _error("runtime_unavailable", "waitingForRun")
        if changes_game:
            self._unknown_outcome()
        if self.process.poll() is not None:
            self.close()
            return {"phase": "stopped", "rows": []}
        if self.run_id is not None:
            # A read miss provides no evidence of a new run or disabled effects.
            return {"phase": "stale", "pid": self.process.pid, "runId": self.run_id, "rows": []}
        return self._waiting()

    def _unknown_outcome(self):
        # The last confirmed observation remains useful for read-only status.
        # All mutations still pass _require_ready, which checks this latch first.
        self.uncertain = True
        raise _error("outcome_unknown", "unknownOutcome")

    def close(self):
        if self.directory is not None and (self.process is None or self.process.poll() is not None):
            shutil.rmtree(self.directory, ignore_errors=True)
        self.directory = None
        self.process = None
        self.run_id = None
        self.observed = {}
