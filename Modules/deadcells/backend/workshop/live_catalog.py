"""Installed CastleDB exit routes, independent of player sessions."""

import re
import struct
from pathlib import Path

from . import _read_database, _sheet_rows
from .archive import Pak, WorkshopError


def _translation_table(data: bytes) -> dict[str, str]:
    # The game writes UTF-8 MO records without requiring a Content-Type header.
    if data[:4] == bytes.fromhex("DE 12 04 95"):
        order = "<"
    elif data[:4] == bytes.fromhex("95 04 12 DE"):
        order = ">"
    else:
        raise WorkshopError("Invalid game localization catalog.")
    if len(data) < 28:
        raise WorkshopError("Truncated game localization catalog.")
    version, count, sources, translations = struct.unpack_from(order + "4I", data, 4)
    if version != 0 or max(sources, translations) + count * 8 > len(data):
        raise WorkshopError("Invalid game localization offset table.")

    def record(table, index):
        size, offset = struct.unpack_from(order + "II", data, table + index * 8)
        if offset + size > len(data):
            raise WorkshopError("Invalid game localization record.")
        return data[offset : offset + size].decode("utf-8")

    return {record(sources, index): record(translations, index) for index in range(count)}


def _localization(pak: Pak) -> dict[str, dict[str, str]]:
    catalogs = {}
    for language, locale in (("en", "en"), ("zh-CN", "zh")):
        asset = f"lang/main.{locale}.mo"
        if asset in pak.entries:
            catalogs[language] = _translation_table(pak.read(asset))
    return catalogs


def _render_name(name: str) -> str:
    return re.sub(r"\{([^{}@]+)@[^{}]+\}", r"\1", name)


def read_levels(path: Path) -> dict:
    names = _localization(Pak(path))
    levels = {}
    for row in _sheet_rows(_read_database(path)).get("level", ()):
        identifier, label = row.get("id"), row.get("name")
        if not isinstance(identifier, str) or not isinstance(label, str) or not label:
            continue
        localized = {language: _render_name(table[label]) for language, table in names.items() if label in table}
        localized.setdefault("en", _render_name(label))
        levels[identifier] = {
            "id": identifier,
            "title": localized["en"],
            "names": localized,
            "dlc": row.get("dlc"),
            "exits": tuple(link["level"] for link in row.get("nextLevels", ())),
        }
    return levels


def exit_choices(levels: dict, level_id: str, owned_dlc: list[str]) -> list[dict]:
    level = levels.get(level_id, {})
    choices = []
    for identifier in dict.fromkeys(level.get("exits", ())):
        exit_level = levels.get(identifier)
        if exit_level and (not exit_level["dlc"] or exit_level["dlc"] in owned_dlc):
            choices.append({k: exit_level[k] for k in ("id", "title", "names")})
    return choices
