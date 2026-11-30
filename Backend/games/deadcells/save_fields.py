"""Trainer-facing controls for native user, checkpoint and configuration fields."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any
import math

from .save_container import SaveFormatError


@dataclass(frozen=True)
class Field:
    domain: str
    name: str
    kind: str
    minimum: int | float | None = None
    maximum: int | float | None = None
    title: str | None = None

    @property
    def key(self) -> str:
        return f"deadcells.field.{self.title or self.name}"

    def row(self, identifier: str, value: Any, *, name: str | None = None) -> dict:
        return {
            "id": identifier,
            "category": self.domain,
            "titleKey": self.key,
            "nativeName": name,
            "kind": self.kind,
            "minimum": self.minimum,
            "maximum": self.maximum,
            "value": value,
        }

    def validate(self, value: Any) -> None:
        exact_type = {"boolean": bool, "integer": int, "text": str}.get(self.kind)
        if exact_type is not None and type(value) is not exact_type:
            raise SaveFormatError(f"{self.name} requires a {self.kind} value.")
        if self.kind in ("integer", "number"):
            if type(value) not in (int, float) or not self.minimum <= value <= self.maximum:
                raise SaveFormatError(f"{self.name} must be between {self.minimum} and {self.maximum}.")
            if type(value) is float and not math.isfinite(value):
                raise SaveFormatError(f"{self.name} must be finite.")
        if self.kind == "text" and (len(value.encode("utf-8")) > 512 or "\0" in value):
            raise SaveFormatError(f"{self.name} is too long or contains NUL.")


def integer(domain: str, name: str, maximum: int, minimum: int = 0) -> Field:
    return Field(domain, name, "integer", minimum, maximum)


USER_FIELDS = (
    integer("progression", "deathMoney", 99_999_999),
    integer("progression", "deathCells", 99_999),
    integer("progression", "bossRuneActivated", 5),
)

RUN_FIELDS = (
    integer("combat", "life", 99_999_999, 1),
    integer("combat", "maxLife", 99_999_999, 1),
    integer("combat", "healings", 99),
    integer("combat", "tacticTier", 75, 1),
    integer("combat", "brutalityTier", 75, 1),
    integer("combat", "survivalTier", 75, 1),
    integer("resources", "money", 99_999_999),
    integer("resources", "cells", 99_999),
    integer("resources", "debt", 99_999_999),
    integer("world", "curseCounter", 99_999),
    Field("world", "heroInfection", "number", 0, 500),
    Field("world", "gameTimeS", "number", 0, 604_800),
    Field("world", "stopGameTime", "boolean"),
)

ASSIST_FIELDS = (
    Field("assist", "enabled", "boolean", title="assistEnabled"),
    Field("assist", "continueEnabled", "boolean"),
    integer("assist", "gameContinue", 6),
    Field("assist", "easyParry", "boolean"),
    Field("assist", "easyTrap", "boolean"),
    Field("assist", "revealMap", "boolean"),
    Field("assist", "trapDamage", "number", 0.2, 1),
    Field("assist", "enemyHealth", "number", 0.2, 1),
    Field("assist", "enemyDamage", "number", 0.2, 1),
    Field("assist", "lockMimicSpawn", "boolean"),
    Field("assist", "modeAuto", "boolean"),
    Field("assist", "autoBreakDoors", "boolean"),
    Field("assist", "slowerMobs", "boolean"),
)

OPTION_FIELDS = (Field("world", "showModsUI", "boolean"),)

CUSTOM_FIELDS = (
    integer("custom", "numMaxPotions", 20),
    integer("custom", "cursedChestNumCurse", 99),
    integer("custom", "numBossCells", 5),
    integer("custom", "startingMoney", 9_999_999),
    integer("custom", "mutationLimit", 20),
    Field("custom", "colorless", "boolean"),
    Field("custom", "legendary", "boolean"),
    Field("custom", "unlimitedAmmo", "boolean"),
    Field("custom", "legendariesDisabled", "boolean"),
    Field("custom", "forgeUndergroundDisabled", "boolean"),
    Field("custom", "perkDisabled", "boolean"),
    Field("custom", "chargedObjectDisabled", "boolean"),
    Field("custom", "freeObjectDisabled", "boolean"),
    Field("custom", "affixesDisabled", "boolean"),
    Field("custom", "authorizeDoublons", "boolean"),
    Field("custom", "unlockFountain", "boolean"),
    Field("custom", "oldShopCategories", "boolean"),
    Field("custom", "curseHitOnePercent", "boolean"),
    Field("custom", "hasInfection", "boolean"),
    Field("custom", "randomSkin", "boolean"),
    Field("custom", "randomSkinEveryLevel", "boolean"),
    Field("custom", "randomHead", "boolean"),
    Field("custom", "randomHeadEveryLevel", "boolean"),
    integer("custom", "fixedSeed", 2**31 - 1, -1),
)

UNLOCKED = Field("equipment", "unlocked", "boolean")
INVESTED = integer("equipment", "investedCells", 99_999, -2)
IS_NEW = Field("equipment", "isNew", "boolean")

RUNE = Field("progression", "rune", "boolean")
BOSS_CELLS = integer("progression", "unlockedBossCells", 5)
FORGE_CELLS = integer("progression", "forgeCells", 99_999)
GEAR_LEVEL = Field("equipment", "_itemLevel", "integer", 1, 50, title="itemLevel")
GEAR_AMMO = Field("equipment", "ammo", "integer", 0, 1000, title="itemAmmo")
