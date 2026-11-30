"""Project game-owned fields from a slot or native settings file."""

from __future__ import annotations

import json
import math
from dataclasses import dataclass, field, replace
from functools import lru_cache
from pathlib import Path
from typing import Any

from . import hxbit
from .save_container import SaveContainer, SaveFormatError, read_file, read_json_object
from .save_fields import (
    ASSIST_FIELDS, BOSS_CELLS, CUSTOM_FIELDS, FORGE_CELLS, GEAR_AMMO, GEAR_LEVEL, INVESTED, IS_NEW,
    OPTION_FIELDS, RUNE, RUN_FIELDS, UNLOCKED, USER_FIELDS, Field,
)

_USER, _GAME, _RUN = 1, 2, 4
_RUNES = (
    "LadderKey", "TeleportKey", "BreakableGroundKey", "WallJumpKey", "HomKey",
    "CustomKey", "ScoringKey", "ExploKey", "BackPackKey",
)
_BOSS_IDS = tuple(f"BossRune{number}" for number in range(1, 6))
_BOSS_UNLOCK = "user.unlockedBossCells"
_BOSS_ACTIVE = "user.bossRuneActivated"
_TYPES = {
    hxbit.INT: "integer", hxbit.INT64: "integer", hxbit.BOOL: "boolean",
    hxbit.FLOAT: "number", hxbit.STRING: "text",
}
_GAME_PREFIX = (("data", hxbit.Property(hxbit.SERIALIZABLE, "tool.GameData")),)


@lru_cache(maxsize=1)
def _enum_layouts() -> dict:
    return read_json_object(Path(__file__).with_name("enum_layouts.json").read_bytes())


@dataclass(frozen=True)
class Entry:
    field: Field
    value: Any
    native_name: str | None = None
    binary: tuple[tuple[int, hxbit.Value], ...] = ()
    path: tuple[str, ...] = ()


@dataclass
class SaveDocument:
    raw: bytes
    entries: dict[str, Entry] = field(default_factory=dict)
    container: SaveContainer | None = None
    json_object: dict | None = None
    warnings: tuple[str, ...] = ()
    permanent_items: hxbit.Value | None = None

    def rows(self, changes: dict[str, Any]) -> list[dict]:
        return [
            {
                **entry.field.row(identifier, changes.get(identifier, entry.value), name=entry.native_name),
                "original": entry.value,
                "staged": identifier in changes,
            }
            for identifier, entry in self.entries.items()
        ]

    def changed(self, changes: dict[str, Any]) -> bytes:
        if not changes:
            return self.raw
        if changes.keys() & {"run.life", "run.maxLife"}:
            current = self.entries.get("run.life")
            maximum = self.entries.get("run.maxLife")
            if current and maximum and changes.get("run.life", current.value) > changes.get("run.maxLife", maximum.value):
                raise SaveFormatError("Current health cannot exceed maximum health.")
        if changes.keys() & {_BOSS_UNLOCK, _BOSS_ACTIVE}:
            unlocked = self.entries.get(_BOSS_UNLOCK)
            active = self.entries.get(_BOSS_ACTIVE)
            if active and (
                unlocked is None or changes.get(_BOSS_ACTIVE, active.value) > changes.get(_BOSS_UNLOCK, unlocked.value)
            ):
                raise SaveFormatError("Active Boss Stem Cells cannot exceed the absorbed count.")
        if self.container is not None:
            return self._changed_binary(changes)
        if self.json_object is None:
            raise SaveFormatError("Missing settings document.")
        modified = read_json_object(self.raw)
        for identifier, value in changes.items():
            entry = self.entries[identifier]
            record = modified
            for part in entry.path[:-1]:
                record = record[part]
            record[entry.path[-1]] = value
        return (json.dumps(modified, indent=2, ensure_ascii=False, allow_nan=False) + "\n").encode()

    def _changed_binary(self, changes: dict[str, Any]) -> bytes:
        if self.container is None:
            raise SaveFormatError("Missing binary save.")
        by_chunk: dict[int, list[tuple[hxbit.Value, bytes]]] = {}
        for identifier, value in changes.items():
            for bit, node in self.entries[identifier].binary:
                by_chunk.setdefault(bit, []).append((node, hxbit.encode_leaf(node, value)))
        if self.permanent_items and any(key == _BOSS_UNLOCK or key.startswith("rune.") for key in changes):
            identifiers = [value.data for value in self.permanent_items.data or ()]
            for key, enabled in changes.items():
                if key.startswith("rune."):
                    identifier = key.removeprefix("rune.")
                    if enabled and identifier not in identifiers:
                        identifiers.append(identifier)
                    elif not enabled:
                        identifiers = [owned for owned in identifiers if owned != identifier]
            if _BOSS_UNLOCK in changes:
                identifiers = [owned for owned in identifiers if owned not in _BOSS_IDS]
                identifiers.extend(_BOSS_IDS[:changes[_BOSS_UNLOCK]])
            encoded = hxbit.encode_int(len(identifiers) + 1) + b"".join(hxbit.encode_string(item) for item in identifiers)
            by_chunk.setdefault(_USER, []).append((self.permanent_items, encoded))
        return self.container.encode(
            {bit: hxbit.patch(self.container.chunks[bit], patches) for bit, patches in by_chunk.items()}
        )


def _get_object(instance: hxbit.Instance, name: str) -> hxbit.Instance | None:
    node = instance.fields.get(name)
    return node.data if node and isinstance(node.data, hxbit.Instance) else None


def _add_fields(
    entries: dict[str, Entry],
    prefix: str,
    fields: tuple[Field, ...],
    copies: tuple[tuple[int, hxbit.Instance], ...],
    *,
    name: str | None = None,
) -> None:
    for spec in fields:
        nodes = tuple((bit, obj.fields.get(spec.name)) for bit, obj in copies)
        if not nodes or any(node is None or _TYPES.get(node.kind) != spec.kind for _, node in nodes):
            continue
        value = nodes[0][1].data
        if value is None or (type(value) is float and not math.isfinite(value)):
            continue
        entries[f"{prefix}.{spec.name}"] = Entry(spec, value, name, binary=nodes)


def _items(entries: dict[str, Entry], meta: hxbit.Instance) -> None:
    items = meta.fields.get("itemProgress")
    if items is None or items.kind != hxbit.ARRAY:
        return
    seen: set[int] = set()
    for index, value in enumerate(items.data or ()):
        item = value.data
        if not isinstance(item, hxbit.Instance) or id(item) in seen:
            continue
        seen.add(id(item))
        name = item.fields.get("itemId")
        if name is not None and name.kind == hxbit.STRING and name.data:
            _add_fields(entries, f"item.{index}", (UNLOCKED, INVESTED, IS_NEW), ((_USER, item),), name=name.data)


def _inventory_items(run: hxbit.Instance) -> dict[str, tuple[str, hxbit.Instance]]:
    inventory = _get_object(run, "inventory")
    collection = inventory.fields.get("items") if inventory else None
    if collection is None or collection.kind != hxbit.ARRAY:
        return {}
    result = {}
    duplicates = set()
    for slot, row in enumerate(collection.data or ()):
        node = row.data.get("i") if row.kind == hxbit.OBJECT and isinstance(row.data, dict) else row
        item = node.data if node is not None else None
        if not isinstance(item, hxbit.Instance) or item.class_name != "tool.InventItem":
            continue
        identity = item.fields.get("permanentId")
        kind = item.fields.get("kind")
        if identity is None or identity.kind != hxbit.INT:
            continue
        if (
            kind is None or kind.kind != hxbit.ENUM or not kind.data
            or kind.data[0].kind != hxbit.STRING or not kind.data[0].data
        ):
            continue
        # Native starting gear can share permanentId = -1.
        if identity.data == -1:
            key = f"slot-{slot}"
        elif identity.data > 0:
            key = str(identity.data)
        else:
            continue
        if key in result:
            duplicates.add(key)
        result[key] = kind.data[0].data, item
    return {identifier: item for identifier, item in result.items() if identifier not in duplicates}


def _gear(entries: dict[str, Entry], copies: tuple[tuple[int, hxbit.Instance], ...]) -> None:
    inventories = [(bit, _inventory_items(run)) for bit, run in copies]
    for identifier, (name, item) in inventories[0][1].items():
        records = tuple(
            (bit, record[1]) for bit, inventory in inventories
            if (record := inventory.get(identifier)) is not None and record[0] == name
        )
        fields = tuple(
            spec for spec in (GEAR_LEVEL, GEAR_AMMO)
            if (node := item.fields.get(spec.name)) is not None and node.kind == hxbit.INT
            and node.data >= spec.minimum
        )
        _add_fields(entries, f"gear.{identifier}", fields, records, name=name)


def _progression(document: SaveDocument, user: hxbit.Instance) -> None:
    _add_fields(document.entries, "user", USER_FIELDS, ((_USER, user),))
    meta = _get_object(user, "itemMeta")
    if meta is None:
        document.entries.pop(_BOSS_ACTIVE, None)
        return
    _items(document.entries, meta)
    forge = meta.fields.get("forgeInvestedCells")
    if forge is not None and forge.kind == hxbit.MAP:
        for tier, cells in forge.data:
            if tier.kind == hxbit.INT and tier.data in (0, 1, 2) and cells.kind == hxbit.INT:
                document.entries[f"forge.{tier.data}"] = Entry(
                    FORGE_CELLS, cells.data, ("+", "++", "S")[tier.data], ((_USER, cells),)
                )
    permanent = meta.fields.get("permanentItems")
    if permanent is None or permanent.kind != hxbit.ARRAY or any(
        node.kind != hxbit.STRING for node in permanent.data or ()
    ):
        document.entries.pop(_BOSS_ACTIVE, None)
        return
    document.permanent_items = permanent
    owned = {node.data for node in permanent.data or ()}
    for rune in _RUNES:
        document.entries[f"rune.{rune}"] = Entry(RUNE, rune in owned, rune)
    owned_boss = [identifier for identifier in _BOSS_IDS if identifier in owned]
    if owned_boss == list(_BOSS_IDS[:len(owned_boss)]):
        document.entries[_BOSS_UNLOCK] = Entry(BOSS_CELLS, len(owned_boss))
    else:
        document.entries.pop(_BOSS_ACTIVE, None)


def _decode_slot(raw: bytes) -> SaveDocument:
    container = SaveContainer.decode(raw)
    enums = _enum_layouts()
    user = hxbit.Document(container.chunks[_USER], ("User",), enums).roots[0]
    document = SaveDocument(raw, container=container)
    _progression(document, user)

    if _RUN not in container.chunks:
        document.warnings = ("deadcells.save.noCheckpoint",)
        return document

    try:
        _, run = hxbit.Document(container.chunks[_RUN], ("User", "tool.GameData"), enums).roots
        copies = [(_RUN, run)]
        if _GAME in container.chunks:
            # GameData precedes the scene graph, which contains game-specific entity payloads.
            game = hxbit.Document(container.chunks[_GAME], ("pr.Game",), enums, root_prefix=_GAME_PREFIX).roots[0]
            embedded = _get_object(game, "data")
            if embedded is None:
                raise SaveFormatError("The active Dead Cells checkpoint has no GameData.")
            copies.insert(0, (_GAME, embedded))
    except SaveFormatError:
        document.warnings = ("deadcells.save.checkpointUnsupported",)
        return document

    # A run snapshot and the profile retain separate user records. Their
    # acquisition and restart data belongs to the game and is left intact.
    _add_fields(document.entries, "run", RUN_FIELDS, tuple(copies))
    _gear(document.entries, tuple(copies))
    custom = [(bit, node) for bit, obj in copies if (node := _get_object(obj, "cgData")) is not None]
    if custom:
        _add_fields(document.entries, "runCustom", CUSTOM_FIELDS, tuple(custom))
    if not any(key.startswith("run.") for key in document.entries):
        document.warnings = ("deadcells.save.checkpointUnsupported",)
    return document


def _json_fields(
    document: SaveDocument,
    record: dict,
    prefix: str,
    path: tuple[str, ...],
    specs: tuple[Field, ...],
) -> None:
    for spec in specs:
        value = record.get(spec.name)
        value_type = type(value)
        matches = {
            "integer": value_type is int,
            "boolean": value_type is bool,
            "number": value_type in (int, float),
            "text": value_type is str,
        }
        if matches[spec.kind] and (value_type is not float or math.isfinite(value)):
            document.entries[f"{prefix}.{spec.name}"] = Entry(spec, value, path=(*path, spec.name))


class SlotCodec:
    def __init__(self, name: str) -> None:
        self.name = name

    def decode(self, raw: bytes) -> SaveDocument:
        if self.name.endswith(".dat"):
            return _decode_slot(raw)
        settings = read_json_object(raw)
        document = SaveDocument(raw, json_object=settings)
        if self.name == "dc_options.json":
            saved = settings.get("savedAssistMode")
            current = settings.get("assistMode")
            if isinstance(saved, dict):
                _json_fields(document, saved, "assist", ("savedAssistMode",), ASSIST_FIELDS)
            if isinstance(current, dict):
                if document.entries:
                    current_specs = tuple(replace(spec, domain="assistCurrent") for spec in ASSIST_FIELDS)
                    _json_fields(document, current, "assistCurrent", ("assistMode",), current_specs)
                else:
                    _json_fields(document, current, "assist", ("assistMode",), ASSIST_FIELDS)
            _json_fields(document, settings, "options", (), OPTION_FIELDS)
        else:
            _json_fields(document, settings, "custom", (), CUSTOM_FIELDS)
        if not document.entries:
            raise SaveFormatError("No supported fields in this settings file.")
        return document

    def encode(self, document: SaveDocument) -> bytes:
        return document.raw

    def load(self, path: Path) -> SaveDocument:
        return self.decode(read_file(path))
