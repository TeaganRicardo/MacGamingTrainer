"""Shared CastleDB input parsing for the retained Python readers."""

from __future__ import annotations

import json
from pathlib import Path

from .archive import Pak, WorkshopError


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


def _read_database(path: Path) -> dict:
    try:
        raw = Pak(path).read("data.cdb")
        data = json.loads(raw)
    except (UnicodeError, json.JSONDecodeError) as error:
        raise WorkshopError("Invalid Dead Cells CastleDB JSON.") from error
    if not isinstance(data, dict):
        raise WorkshopError("Dead Cells CastleDB must be an object.")
    return data
