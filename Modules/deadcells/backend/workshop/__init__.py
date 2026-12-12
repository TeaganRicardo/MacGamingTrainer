"""Create a gameplay Workshop mod from the player's installed CastleDB."""

from __future__ import annotations

import json
import shutil
import tempfile
from dataclasses import dataclass
from pathlib import Path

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


RULES = (
    Rule("health", "combat", "hero", ("props", "heroLife"), "scale", 0.25, 20),
    Rule("weaponDamage", "combat", "weapon", ("strikeChain", "power"), "scale", 0.1, 20),
    Rule("criticalDamage", "combat", "weapon", ("strikeChain", "critMul"), "scale", 0.1, 8),
    Rule("weaponAnimation", "combat", "weapon", ("strikeChain", "animSpd"), "scale", 0.25, 4),
    Rule("attackRecovery", "combat", "weapon", ("strikeChain", "coolDown"), "scale", 0.1, 4),
    Rule("skillCooldown", "combat", "item", ("castCD",), "scale", 0.05, 4),
    Rule("enemyLife", "combat", "mob", ("life",), "scale", 0.05, 10),
    Rule("enemyAttack", "combat", "mob", ("skill", "power"), "scale", 0.05, 4, additional_path=("newSkill", "power")),
    Rule(
        "enemyAttackCooldown",
        "combat",
        "mob",
        ("skill", "coolDown"),
        "scale",
        0.25,
        5,
        additional_path=("newSkill", "cooldown"),
    ),
    Rule("enemySpeed", "combat", "mob", ("props", "moveSpeedMul"), "scale", 0.1, 3),
    Rule("rally", "combat", "hero", ("props", "rallyPerHit"), "chance", 0, 8),
    Rule("hitProtection", "combat", "hero", ("props", "onHitGlobalShield"), "scale", 1, 20),
    Rule(
        "flaskHealing",
        "combat",
        "hero",
        ("skills", "props", "power"),
        "chance",
        0.1,
        3,
        hero_skills=("HealFlask", "CollectorFlask"),
    ),
    Rule("runSpeed", "movement", "hero", ("props", "runSpd"), "scale", 0.5, 2.5),
    Rule(
        "rollCooldown",
        "movement",
        "hero",
        ("skills", "cooldown"),
        "scale",
        0.1,
        3,
        hero_skills=("DodgeRoll", "RichterDodge"),
    ),
    Rule(
        "jumpStrength",
        "movement",
        "hero",
        ("skills", "props", "power"),
        "scale",
        0.5,
        2,
        hero_skills=("JumpBeheaded", "JumpCastlevania"),
    ),
    Rule("gravity", "movement", "hero", ("props", "gravityFactor"), "scale", 0.5, 1.5),
    Rule("gold", "resources", "difficulty", ("goldRatio",), "scale", 1, 10),
    Rule("cells", "resources", "difficulty", ("cellDropMultiplier",), "scale", 1, 10),
    Rule("shopPrices", "resources", "item", ("moneyCost",), "discount", 0, 5),
    Rule("blueprintPrices", "resources", "item", ("cellCost",), "discount", 0.01, 5),
    Rule("blueprintDrops", "resources", "blueprintDrop", ("chance",), "chance", 0, 100),
    Rule("startingLootLevel", "equipment", "level", ("baseLootLevel",), "add", 0, 12),
    Rule("ammo", "equipment", "item", ("commonProps", "ammo"), "scale", 1, 10),
    Rule(
        "ammoRecovery",
        "equipment",
        "item",
        ("commonProps", "ammoRecoveryTick"),
        "scale",
        0.1,
        4,
        additional_path=("commonProps", "ammoRecoveryStart"),
    ),
    Rule("normalScrolls", "world", "level", ("tripleUps",), "add", 0, 5),
    Rule("dualScrolls", "world", "level", ("doubleUps",), "add", 0, 5),
    Rule("mobDensity", "world", "level", ("mobDensity",), "scale", 0.25, 2),
    Rule("eliteRoomChance", "world", "level", ("eliteRoomChance",), "chance", 0, 5),
    Rule("timedDoors", "world", "level", ("props", "timedDoor"), "scale", 1, 20),
    Rule("trapFrequency", "world", "level", ("props", "levelTrapFrequency"), "scale", 0.15, 3),
    Rule("runeGates", "world", "level", ("nextLevels", "gates"), "runeGates"),
    Rule("bossGates", "world", "level", ("nextLevels", "gates"), "bossGates"),
    Rule("openFountains", "world", "difficulty", ("fountainLockLevel",), "clear"),
    Rule("openDifficultyExits", "world", "difficulty", ("exitsLocked",), "clear"),
    Rule("removeCarriedMalaise", "world", "difficulty", ("carriedInfection",), "clear"),
)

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
    folder = Path(tempfile.mkdtemp(prefix="Dead Cells Trainer ", dir=destination))
    try:
        target = folder / "res.pak"
        target.write_bytes(workshop_pak("data.cdb", output))
        (folder / "settings.json").write_bytes(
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
    except BaseException:
        shutil.rmtree(folder)
        raise
    return {"folder": str(folder), "changed": modified, "sourcePath": str(path)}
