"""Official tooltip text from the installed CastleDB item and locale assets."""

import re
from pathlib import Path

from . import _read_database, _sheet_rows
from .archive import Pak
from .live_catalog import _localization


# Decorated tokens use the generated item's level/rarity, mutation stats, or
# a context-specific display formatter. A static catalog cannot supply them.
_VALUE = re.compile(r"::([+$*]?)(\w+)::([%％])?")
_STYLE = re.compile(r"\{([^{}@]+)@([^{}]+)\}")


def _plain_description(text: str, props: dict) -> str:
    def parameter(match: re.Match) -> str:
        formatter, key, suffix = match.groups()
        value = props.get(key)
        if formatter or type(value) not in (int, float) or key + "IncPerTier" in props:
            return "…" + (suffix or "")
        return f"{value * (100 if suffix else 1):g}" + (suffix or "")

    text = _VALUE.sub(parameter, text)
    text = _STYLE.sub(lambda match: "" if match[2] == "img" else match[1], text)
    return "\n".join(line.rstrip() for line in text.strip().splitlines())


def read_item_descriptions(path: Path) -> dict[str, dict[str, str]]:
    pak = Pak(path)
    catalogs = _localization(pak)
    rows = _sheet_rows(_read_database(path))
    descriptions: dict[str, dict[str, str]] = {}
    for row in rows.get("item", []):
        # Equipable gear (including amulets), runes, mutations, outfits, heads.
        if row.get("group") not in (0, 1, 2, 3, 4, 5, 6, 7, 9, 12, 13, 14):
            continue
        props = {**(row.get("commonProps") or {}), **(row.get("props") or {})}
        keys = [(row.get(field) or "").strip() for field in ("gameplayDesc", "ambiantDesc")]
        localized = {}
        for language, messages in catalogs.items():
            # CastleDB may have trailing whitespace; gettext uses the trimmed
            # key. No other-language fallback or invented description.
            for key in keys:
                if key and (source := messages.get(key)):
                    rendered = _plain_description(source, props)
                    if rendered:
                        localized[language] = rendered
                        break
        if localized:
            descriptions[row["id"]] = localized
    return descriptions
