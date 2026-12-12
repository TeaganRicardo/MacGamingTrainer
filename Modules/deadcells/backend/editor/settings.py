"""Round-trip the native settings fields already witnessed on the Steam build.

The field paths and ranges come from the previous Dead Cells module. Work on
bytes and typed candidates only; Core Save owns snapshots and installation.
"""

from __future__ import annotations

import json
import math
import re
from collections.abc import Mapping
from dataclasses import dataclass, field as dataclass_field
from pathlib import Path
from typing import Any, Union, cast

_OPTIONS = 'dc_options.json'
_CUSTOM = re.compile(r'customGameData_[0-9]+(?:_customPreset_[0-9]+)?\.json')
JsonScalar = Union[bool, int, float]


class SettingsFormatError(ValueError):
    """The selected Dead Cells settings document or staged values are invalid."""


@dataclass(frozen=True)
class Field:
    name: str
    kind: str = 'boolean'
    minimum: float = 0
    maximum: float = 1

    def matches(self, value: object) -> bool:
        if self.kind == 'boolean':
            return type(value) is bool
        if self.kind == 'integer':
            return type(value) is int
        return type(value) in (int, float)

    def validate(self, value: JsonScalar) -> None:
        if not self.matches(value):
            raise SettingsFormatError(f'{self.name} requires a {self.kind}.')
        if self.kind != 'boolean' and not self.minimum <= value <= self.maximum:
            raise SettingsFormatError(f'{self.name} must be between {self.minimum} and {self.maximum}.')


_ASSIST = (
    Field('enabled'),
    Field('continueEnabled'),
    Field('gameContinue', 'integer', 0, 6),
    Field('easyParry'),
    Field('easyTrap'),
    Field('revealMap'),
    Field('trapDamage', 'number', 0.2, 1),
    Field('enemyHealth', 'number', 0.2, 1),
    Field('enemyDamage', 'number', 0.2, 1),
    Field('lockMimicSpawn'),
    Field('modeAuto'),
    Field('autoBreakDoors'),
    Field('slowerMobs'),
)
_OPTION_FIELDS = (Field('showModsUI'),)
_CUSTOM_FIELDS = (
    Field('numMaxPotions', 'integer', 0, 20),
    Field('cursedChestNumCurse', 'integer', 0, 99),
    Field('numBossCells', 'integer', 0, 5),
    Field('startingMoney', 'integer', 0, 9_999_999),
    Field('mutationLimit', 'integer', 0, 20),
    *(
        Field(name)
        for name in (
            'colorless',
            'legendary',
            'unlimitedAmmo',
            'legendariesDisabled',
            'forgeUndergroundDisabled',
            'perkDisabled',
            'chargedObjectDisabled',
            'freeObjectDisabled',
            'affixesDisabled',
            'authorizeDoublons',
            'unlockFountain',
            'oldShopCategories',
            'curseHitOnePercent',
            'hasInfection',
            'randomSkin',
            'randomSkinEveryLevel',
            'randomHead',
            'randomHeadEveryLevel',
        )
    ),
    Field('fixedSeed', 'integer', -1, 2**31 - 1),
)


def supports_settings(relative_path: str) -> bool:
    name = Path(relative_path).name
    return name == _OPTIONS or _CUSTOM.fullmatch(name) is not None


def _unique_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result = dict(pairs)
    if len(result) != len(pairs):
        raise SettingsFormatError('Dead Cells settings contain duplicate fields.')
    return result


def _finite_number(text: str) -> float:
    value = float(text)
    if not math.isfinite(value):
        raise SettingsFormatError('Dead Cells settings contain a non-finite number.')
    return value


def _parse(payload: bytes) -> dict[str, Any]:
    try:
        value = json.loads(
            payload, object_pairs_hook=_unique_object, parse_float=_finite_number, parse_constant=_finite_number
        )
    except (UnicodeError, json.JSONDecodeError, RecursionError) as error:
        raise SettingsFormatError('Invalid Dead Cells settings JSON.') from error
    if not isinstance(value, dict):
        raise SettingsFormatError('Dead Cells settings must contain an object.')
    return value


@dataclass(frozen=True)
class Entry:
    field: Field
    path: tuple[str, ...]
    value: JsonScalar


@dataclass(frozen=True)
class SettingsDocument:
    filename: str
    raw: bytes
    entries: dict[str, Entry]
    draft: dict[str, JsonScalar] = dataclass_field(default_factory=dict, compare=False, repr=False)

    def stage(self, changes: Mapping[str, JsonScalar]) -> SettingsDocument:
        """Return a re-decoded candidate with all requested changes read back."""
        if not changes:
            return self
        settings = _parse(self.raw)
        for identifier, value in changes.items():
            entry = self.entries.get(identifier)
            if entry is None:
                raise SettingsFormatError(f'Unknown Dead Cells settings field: {identifier}.')
            entry.field.validate(value)
            record = settings
            for part in entry.path[:-1]:
                record = record[part]
            record[entry.path[-1]] = value
        payload = (json.dumps(settings, indent=2, ensure_ascii=False, allow_nan=False) + '\n').encode()
        candidate = SettingsCodec(self.filename).decode(payload)
        for identifier, value in changes.items():
            if candidate.entries[identifier].value != value:
                raise SettingsFormatError(f'Dead Cells settings field did not round-trip: {identifier}.')
        return candidate


def _read_fields(
    entries: dict[str, Entry], record: Any, prefix: str, path: tuple[str, ...], fields: tuple[Field, ...]
) -> None:
    if not isinstance(record, dict):
        return
    for field in fields:
        value = record.get(field.name)
        if field.matches(value):
            entries[f'{prefix}.{field.name}'] = Entry(field, (*path, field.name), cast(JsonScalar, value))


class SettingsCodec:
    """A Core StructuredSaveCodec for either native options or a custom preset."""

    def __init__(self, relative_path: str) -> None:
        if not supports_settings(relative_path):
            raise SettingsFormatError('Unsupported Dead Cells settings filename.')
        self.filename = Path(relative_path).name

    def decode(self, payload: bytes) -> SettingsDocument:
        settings = _parse(payload)
        entries: dict[str, Entry] = {}
        if self.filename == _OPTIONS:
            _read_fields(entries, settings.get('savedAssistMode'), 'assist', ('savedAssistMode',), _ASSIST)
            _read_fields(entries, settings.get('assistMode'), 'assistCurrent', ('assistMode',), _ASSIST)
            _read_fields(entries, settings, 'options', (), _OPTION_FIELDS)
        else:
            _read_fields(entries, settings, 'custom', (), _CUSTOM_FIELDS)
        if not entries:
            raise SettingsFormatError('No recognized fields in this Dead Cells settings document.')
        return SettingsDocument(self.filename, payload, entries)

    def encode(self, document: SettingsDocument) -> bytes:
        if not isinstance(document, SettingsDocument) or document.filename != self.filename:
            raise SettingsFormatError('Candidate does not match the selected Dead Cells settings file.')
        return document.raw

    def load(self, path: Path) -> SettingsDocument:
        return self.decode(path.read_bytes())
