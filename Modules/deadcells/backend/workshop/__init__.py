"""Create a gameplay Workshop mod from the player's installed CastleDB."""

from __future__ import annotations

import json
import os
import shutil
import tempfile
from dataclasses import dataclass
from pathlib import Path

from core.save_restore import _rename_retaining

from ..config import MODULE_MANIFEST
from .archive import Pak, WorkshopError, workshop_pak


@dataclass(frozen=True)
class Rule:
    name: str
    category: str
    sheet: str
    path: tuple[str, ...]
    operation: str
    minimum: int | float = 0
    maximum: int | float = 1
    additional_path: tuple[str, ...] = ()
    hero_skills: tuple[str, ...] = ()

    def row(self) -> dict:
        return {
            "id": self.name,
            "category": self.category,
            "titleKey": f"deadcells.mod.{self.name}",
            "kind": "boolean" if self.is_toggle else ("integer" if self.operation == "add" else "number"),
            "minimum": None if self.is_toggle else self.minimum,
            "maximum": None if self.is_toggle else self.maximum,
            "value": False if self.is_toggle else (0 if self.operation == "add" else 1),
        }

    @property
    def is_toggle(self) -> bool:
        return self.operation in {"clear", "runeGates", "bossGates"}


def _rule(fields: dict) -> Rule:
    for key in ("path", "additional_path", "hero_skills"):
        if key in fields:
            fields[key] = tuple(fields[key])
    return Rule(**fields)


_RULES_RESOURCE = MODULE_MANIFEST.module_resource_path("data/workshop/rules.json")
RULES = tuple(_rule(row) for row in json.loads(_RULES_RESOURCE.read_bytes()))
_BY_NAME = {rule.name: rule for rule in RULES}


def _sheet_rows(data: dict) -> dict[str, list[dict]]:
    sheets = data.get("sheets")
    if not isinstance(sheets, list):
        raise WorkshopError("Dead Cells CastleDB has no sheets.")
    results = {}
    for sheet in sheets:
        if (
            not isinstance(sheet, dict)
            or not isinstance(sheet.get("name"), str)
            or not isinstance(sheet.get("lines"), list)
        ):
            raise WorkshopError("Invalid Dead Cells CastleDB sheet.")
        name = sheet["name"]
        if name in results:
            raise WorkshopError(f"Duplicate CastleDB sheet {name}.")
        results[name] = sheet["lines"]
    return results


def _targets(value: object, path: tuple[str, ...]):
    if isinstance(value, list):
        for element in value:
            yield from _targets(element, path)
    elif isinstance(value, dict) and path[0] in value:
        if len(path) == 1:
            yield value, path[0]
        else:
            yield from _targets(value[path[0]], path[1:])


def _usable_row(row: dict, rule: Rule) -> bool:
    if rule.name in {"normalScrolls", "dualScrolls"}:
        return (row.get("tripleUps", 0) or row.get("doubleUps", 0)) > 0
    if rule.name == "skillCooldown":
        return row.get("group") in (0, 1, 2, 3)
    return True


def _placements(rows: dict[str, list[dict]], rule: Rule):
    for row in rows.get(rule.sheet, ()):
        if rule.hero_skills:
            for skill in row.get("skills") or ():
                if isinstance(skill, dict) and skill.get("skill") in rule.hero_skills:
                    yield from _targets(skill, rule.path[1:])
        elif _usable_row(row, rule):
            yield from _targets(row, rule.path)
            if rule.additional_path:
                yield from _targets(row, rule.additional_path)


def _modified(original, change, operation: str):
    if operation == "clear":
        return False if type(original) is bool else 0
    if operation == "runeGates" and type(original) is int:
        return original & ~0b1111
    if operation == "bossGates" and type(original) is int:
        return original & ~0b111110000
    if isinstance(original, list):
        return [_modified(value, change, operation) for value in original]
    if type(original) not in (int, float):
        raise WorkshopError("Workshop rule expected a numeric CastleDB value.")
    if operation == "add":
        return original + change
    if original <= 0:
        return original
    result = original * change
    if operation == "chance":
        return min(1.0, result)
    if type(original) is int:
        floor = 0 if operation == "discount" and change == 0 else 1
        return max(floor, round(result))
    return result


def _validate_change(rule: Rule, value):
    if rule.is_toggle:
        valid = type(value) is bool
    elif rule.operation == "add":
        valid = type(value) is int and rule.minimum <= value <= rule.maximum
    else:
        valid = type(value) in (int, float) and rule.minimum <= value <= rule.maximum
    if not valid:
        raise WorkshopError(f"Invalid value for Workshop rule {rule.name}.")


def _has_effect(rows: dict[str, list[dict]], rule: Rule) -> bool:
    samples = (True,) if rule.is_toggle else (rule.minimum, rule.maximum)
    return any(
        parent[field] != _modified(parent[field], sample, rule.operation)
        for parent, field in _placements(rows, rule)
        for sample in samples
    )


def apply_rules(data: dict, changes: dict) -> dict[str, int]:
    rows = _sheet_rows(data)
    modified = {}
    for name, value in changes.items():
        rule = _BY_NAME.get(name)
        if rule is None:
            raise WorkshopError(f"Unknown Workshop rule {name}.")
        _validate_change(rule, value)
        if value == rule.row()["value"]:
            continue
        count = 0
        for parent, field in _placements(rows, rule):
            before = parent[field]
            after = _modified(before, value, rule.operation)
            if before != after:
                parent[field] = after
                count += 1
        if not count:
            raise WorkshopError(f"Workshop rule {name} changes no values in this game database.")
        modified[name] = count
    if not modified:
        raise WorkshopError("The selected controls produce no changes for this game database.")
    return modified


def _json(data: dict) -> bytes:
    return (json.dumps(data, separators=(",", ":"), ensure_ascii=False, allow_nan=False) + "\n").encode()


def _read_database(path: Path) -> dict:
    try:
        raw = Pak(path).read("data.cdb")
        data = json.loads(raw)
    except (UnicodeError, json.JSONDecodeError) as error:
        raise WorkshopError("Invalid Dead Cells CastleDB JSON.") from error
    if not isinstance(data, dict):
        raise WorkshopError("Dead Cells CastleDB must be an object.")
    return data


def catalog(path: Path) -> dict:
    rows = _sheet_rows(_read_database(path))
    return {"sourcePath": str(path), "rules": [rule.row() for rule in RULES if _has_effect(rows, rule)]}


def export(path: Path, destination: Path, changes: dict) -> dict:
    if not destination.is_absolute() or not destination.is_dir():
        raise WorkshopError("Choose an existing folder for the exported mod.")
    if not changes:
        raise WorkshopError("Choose at least one Workshop effect.")
    data = _read_database(path)
    modified = apply_rules(data, changes)
    output = _json(data)
    stage = Path(tempfile.mkdtemp(prefix=".Dead Cells Trainer ", dir=destination))
    folder = destination / stage.name[1:]
    try:
        target = stage / "res.pak"
        target.write_bytes(workshop_pak("data.cdb", output))
        (stage / "settings.json").write_bytes(
            _json(
                {
                    "name": "Mac Gaming Trainer",
                    "category": "Gameplay",
                    "visibility": "Private",
                }
            )
        )
        if Pak(target).read("data.cdb") != output:
            raise WorkshopError("The exported Workshop archive failed verification.")
        # Commit the verified pair in one exclusive rename, even if an
        # empty directory with this export name already exists.
        directory = os.open(destination, os.O_RDONLY | os.O_DIRECTORY)
        try:
            _rename_retaining(stage.name, folder.name, directory)
        finally:
            os.close(directory)
    except BaseException:
        shutil.rmtree(stage)
        raise
    return {"folder": str(folder), "changed": modified, "sourcePath": str(path)}
