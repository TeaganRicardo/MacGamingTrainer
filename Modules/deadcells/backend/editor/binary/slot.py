"""Edit source-proven scalar leaves without reserializing the HXS graph."""

from __future__ import annotations

import json
import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path
from typing import Any

from ..settings import Field, JsonScalar
from . import hxbit
from .save_container import SaveContainer, SaveFormatError, read_file

_SLOT = re.compile(r'user_[0-9]+\.dat')
_USER, _GAME, _RUN = 1, 2, 4
_BOSS = tuple(f'BossRune{number}' for number in range(1, 6))
_BOSS_UNLOCKED = 'progression.unlockedBossCells'
_BOSS_ACTIVE = 'progression.bossRuneActivated'
_LIFE, _MAX_LIFE = 'checkpoint.life', 'checkpoint.maxLife'
_GAME_PREFIX = (('data', hxbit.Property(hxbit.SERIALIZABLE, 'tool.GameData')),)


def _integer(name: str, maximum: int, minimum: int = 0) -> Field:
    return Field(name, 'integer', minimum, maximum)


_USER_FIELDS = (
    _integer('deathMoney', 99_999_999),
    _integer('deathCells', 99_999),
)
_CHECKPOINT_FIELDS = (
    _integer('life', 99_999_999, 1),
    _integer('maxLife', 99_999_999, 1),
    _integer('money', 99_999_999),
    _integer('cells', 99_999),
)


@dataclass(frozen=True)
class SlotEntry:
    field: Field
    path: tuple[str, ...]
    value: int
    binary: tuple[tuple[int, hxbit.Value], ...] = ()


@dataclass(frozen=True)
class SlotDocument:
    filename: str
    container: SaveContainer
    entries: dict[str, SlotEntry]
    permanent_items: hxbit.Value | None = None
    draft: dict[str, JsonScalar] = field(default_factory=dict, compare=False, repr=False)

    def stage(self, changes: Mapping[str, JsonScalar]) -> SlotDocument:
        if not changes:
            return self
        for key, value in changes.items():
            if key not in self.entries:
                raise SaveFormatError(f'Unknown Dead Cells binary slot field: {key}.')
            self.entries[key].field.validate(value)
        if changes.keys() & {_BOSS_UNLOCKED, _BOSS_ACTIVE}:
            self._ordered_pair(changes, _BOSS_ACTIVE, _BOSS_UNLOCKED, 'Active Boss Stem Cells cannot exceed absorbed.')
        if changes.keys() & {_LIFE, _MAX_LIFE}:
            self._ordered_pair(changes, _LIFE, _MAX_LIFE, 'Current health cannot exceed maximum.')

        by_chunk: dict[int, list[tuple[hxbit.Value, bytes]]] = {}
        for key, value in changes.items():
            for bit, node in self.entries[key].binary:
                by_chunk.setdefault(bit, []).append((node, hxbit.encode_leaf(node, value)))
        if (permanent := self.permanent_items) is not None and _BOSS_UNLOCKED in changes:
            items = [value.data for value in permanent.data or () if value.data not in _BOSS]
            items.extend(_BOSS[: int(changes[_BOSS_UNLOCKED])])
            encoding = hxbit.encode_int(len(items) + 1) + b''.join(hxbit.encode_string(item) for item in items)
            by_chunk.setdefault(_USER, []).append((permanent, encoding))
        edited = self.container.encode(
            {bit: hxbit.patch(self.container.chunks[bit], patches) for bit, patches in by_chunk.items()}
        )
        candidate = SlotCodec(self.filename).decode(edited)
        for key, value in changes.items():
            if (
                (entry := candidate.entries.get(key)) is None
                or entry.value != value
                or any(node.data != value for _, node in entry.binary)
            ):
                raise SaveFormatError(f'Dead Cells slot field did not round-trip: {key}.')
        return candidate

    def _ordered_pair(self, changes: Mapping[str, JsonScalar], low: str, high: str, message: str) -> None:
        if low in self.entries and high in self.entries:
            if changes.get(low, self.entries[low].value) > changes.get(high, self.entries[high].value):
                raise SaveFormatError(message)


@lru_cache(maxsize=1)
def _enum_layouts() -> dict[str, list[list[dict[str, Any]]]]:
    return json.loads(Path(__file__).with_name('enum_layouts.json').read_text(encoding='utf-8'))


def supports_slot(relative_path: str) -> bool:
    return _SLOT.fullmatch(Path(relative_path).name) is not None


def _object(instance: hxbit.Instance, name: str) -> hxbit.Instance | None:
    node = instance.fields.get(name)
    return node.data if node is not None and isinstance(node.data, hxbit.Instance) else None


def _fields(domain: str, specs: Sequence[Field], copies: Sequence[tuple[int, hxbit.Instance]]) -> dict[str, SlotEntry]:
    collected: dict[str, SlotEntry] = {}
    for spec in specs:
        nodes = []
        for bit, root in copies:
            node = root.fields.get(spec.name)
            if node is None or node.kind not in (hxbit.INT, hxbit.INT64) or type(node.data) is not int:
                break
            nodes.append((bit, node))
        else:
            if nodes:
                key = f'{domain}.{spec.name}'
                collected[key] = SlotEntry(spec, (domain, spec.name), nodes[0][1].data, tuple(nodes))
    return collected


def _checkpoints(container: SaveContainer) -> dict[str, SlotEntry]:
    try:
        copies: list[tuple[int, hxbit.Instance]] = []
        if _GAME in container.chunks:
            # GameData precedes the opaque scene graph; leave that suffix alone.
            active = hxbit.Document(
                container.chunks[_GAME], ('pr.Game',), _enum_layouts(), root_prefix=_GAME_PREFIX
            ).roots[0]
            data = _object(active, 'data')
            if data is None:
                return {}
            copies.append((_GAME, data))
        if _RUN in container.chunks:
            _, entered = hxbit.Document(container.chunks[_RUN], ('User', 'tool.GameData'), _enum_layouts()).roots
            copies.append((_RUN, entered))
        return _fields('checkpoint', _CHECKPOINT_FIELDS, copies)
    except SaveFormatError:
        # Missing or unknown checkpoint fields stay out of the catalog; the
        # separately decoded profile document remains available.
        return {}


class SlotCodec:
    def __init__(self, filename: str) -> None:
        if not supports_slot(filename):
            raise SaveFormatError('Expected a Dead Cells user slot.')
        self.filename = Path(filename).name

    def decode(self, payload: bytes) -> SlotDocument:
        container = SaveContainer.decode(payload)
        user = hxbit.Document(container.chunks[_USER], ('User',), _enum_layouts()).roots[0]
        entries = _fields('progression', _USER_FIELDS, ((_USER, user),))
        permanent = None
        if (meta := _object(user, 'itemMeta')) is not None:
            candidate = meta.fields.get('permanentItems')
            if (
                candidate is not None
                and candidate.kind == hxbit.ARRAY
                and all(node.kind == hxbit.STRING and isinstance(node.data, str) for node in candidate.data or ())
            ):
                owned = {node.data for node in candidate.data or ()}
                absorbed = [key for key in _BOSS if key in owned]
                if absorbed == list(_BOSS[: len(absorbed)]):
                    permanent = candidate
                    entries[_BOSS_UNLOCKED] = SlotEntry(
                        _integer('unlockedBossCells', 5),
                        ('progression', 'unlockedBossCells'),
                        len(absorbed),
                    )
                    entries.update(_fields('progression', (_integer('bossRuneActivated', 5),), ((_USER, user),)))
        entries.update(_checkpoints(container))
        if not entries:
            raise SaveFormatError('No recognized fields in this Dead Cells slot.')
        return SlotDocument(self.filename, container, entries, permanent)

    def encode(self, document: SlotDocument) -> bytes:
        if not isinstance(document, SlotDocument) or document.filename != self.filename:
            raise SaveFormatError('Candidate does not match the selected Dead Cells slot.')
        return document.container.original

    def load(self, path: Path) -> SlotDocument:
        return self.decode(read_file(path))
