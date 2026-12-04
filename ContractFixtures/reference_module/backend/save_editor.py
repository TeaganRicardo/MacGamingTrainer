"""Minimal module-owned save format; Core owns all disk transactions."""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
import json
from pathlib import Path
import re
from typing import Any

from core.save_editor import SaveDomainSpec, SaveEditorRequestError, SaveEditorSpec, SaveFieldCatalog, SaveFieldSpec
from core.save_resolution import ResolvedSaveFile
from core.structured_save_edit import StructuredSaveEligibility

_SCHEMA_VERSION = 1
_SLOT = "Slot1.json"
_SPACE = re.compile(r"[ \r\n\t]*")
_DECODER = json.JSONDecoder()


@dataclass
class FixtureSave:
    text: str
    gold_span: tuple[int, int]
    original_gold: int
    gold: int


def _skip_space(text: str, offset: int) -> int:
    match = _SPACE.match(text, offset)
    assert match is not None
    return match.end()


class FixtureSaveCodec:
    def decode(self, payload: bytes) -> FixtureSave:
        text = payload.decode("utf-8")
        values = _DECODER.decode(text)
        if not isinstance(values, dict) or type(values.get("formatVersion")) is not int:
            raise ValueError("Reference save must be a versioned JSON object.")
        if values["formatVersion"] != _SCHEMA_VERSION or type(values.get("gold")) is not int:
            raise ValueError("Unsupported reference save schema or missing integer gold.")

        # The JSON was parsed above. Read top-level token spans so an edit can
        # replace just the gold value, leaving every opaque byte intact.
        cursor = _skip_space(text, _skip_space(text, 0) + 1)
        spans = {}
        while text[cursor] != "}":
            key, end = _DECODER.raw_decode(text, cursor)
            start = _skip_space(text, _skip_space(text, end) + 1)
            _, end = _DECODER.raw_decode(text, start)
            if key in spans:
                raise ValueError("Duplicate reference save key.")
            spans[key] = (start, end)
            cursor = _skip_space(text, end)
            if text[cursor] == "}":
                break
            cursor = _skip_space(text, cursor + 1)
        return FixtureSave(text, spans["gold"], values["gold"], values["gold"])

    def encode(self, document: FixtureSave) -> bytes:
        start, end = document.gold_span
        if document.gold == document.original_gold:
            return document.text.encode("utf-8")
        return (document.text[:start] + str(document.gold) + document.text[end:]).encode("utf-8")

    def load(self, path: Path) -> FixtureSave:
        return self.decode(path.read_bytes())


def _files(files: Sequence[ResolvedSaveFile]) -> list[dict[str, str]]:
    return [
        {"rootId": file.root_id, "relativePath": file.relative_path, "label": file.relative_path}
        for file in files
        if file.relative_path == _SLOT
    ]


def _default_source(files: Sequence[ResolvedSaveFile]) -> dict[str, str] | None:
    return next(
        ({"rootId": file.root_id, "relativePath": file.relative_path} for file in files if file.relative_path == _SLOT),
        None,
    )


def _read_gold(document: FixtureSave) -> tuple[bool, int]:
    return True, document.gold


def _write_gold(document: FixtureSave, value: Any) -> None:
    document.gold = value


def _validate_candidate(document: FixtureSave) -> None:
    if document.gold < 0:
        raise SaveEditorRequestError(
            "invalid_request",
            "referenceFixture.saveEditor.negativeGold",
            "Gold must not be negative.",
        )


SAVE_EDITOR_SPEC = SaveEditorSpec(
    codec=FixtureSaveCodec(),
    eligibility=StructuredSaveEligibility(
        editor_files=_files,
        is_source=lambda relative_path: relative_path == _SLOT,
        default_source=_default_source,
    ),
    catalog=SaveFieldCatalog(
        domains=(SaveDomainSpec("inventory", {"en": "Inventory", "zh-CN": "物品栏"}, icon="bag"),),
        fields=(
            SaveFieldSpec(
                id="gold",
                domain="inventory",
                path=("gold",),
                names={"en": "Gold", "zh-CN": "金币"},
                group_id="currency",
                group_names={"en": "Currency", "zh-CN": "货币"},
                owner_id="player",
                owner_names={"en": "Player", "zh-CN": "角色"},
                value_type="integer",
                read=_read_gold,
                write=_write_gold,
            ),
        ),
    ),
    default_target=True,
    validate_candidate=_validate_candidate,
)
