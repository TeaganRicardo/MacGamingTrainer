"""Installed CastleDB exit routes, independent of player sessions."""

import re
import struct
from pathlib import Path

from . import _read_database, _sheet_rows
from .archive import Pak, WorkshopError
from ..runtime.fields import DISCOVERABLE_BLUEPRINTS, DISCOVERABLE_GEAR_BLUEPRINTS, DISCOVERABLE_OUTFIT_BLUEPRINTS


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


def _render_name(name: str, props: dict) -> str:
    def parameter(match):
        raw = props.get(match[1].lstrip("+"))
        suffix = match[2] or ""
        scale = 100 if suffix else 1
        values = raw if isinstance(raw, list) else [raw]
        if values and all(type(value) in (int, float) for value in values):
            return "–".join(f"{value * scale:g}" for value in values) + suffix
        return (raw if isinstance(raw, str) else "…") + suffix

    text = re.sub(r"::([+*\w]+)::([%％])?", parameter, name)
    return " ".join(re.sub(r"\{([^{}@]+)@[^{}]+\}", r"\1", text).split())


def _choice(identifier, label, names, category=None, props=None):
    values = props or {}
    localized = {language: _render_name(table[label], values) for language, table in names.items() if label in table}
    localized.setdefault("en", _render_name(label, values))
    return {"id": identifier, "title": localized["en"], "names": localized, "category": category}


def discoverable_blueprint_ids(rows: dict) -> set[str]:
    """Current CastleDB witnesses for the pinned ordinary gear and outfit subsets."""
    rarity_chances = {row["id"]: row["chance"] for row in rows.get("blueprintDrop", ())}
    sources = {
        drop["item"]
        for mob in rows.get("mob", ())
        if mob.get("active") is True and mob.get("group") in range(4) and not mob.get("dlc")
        for drop in mob.get("blueprints", ())
        if drop.get("minDifficulty") == 0 and 0 < rarity_chances.get(drop.get("rarity"), 0) < 1
    }
    body_skins = {row.get("item") for row in rows.get("skin", ())}
    # skin.head marks a body outfit's built-in head graphics; wearable heads
    # separately use item group 14 and the customHead sheet.
    excluded = {
        "AutoUnlocked",
        "Deprecated",
        "DualWeaponBase",
        "DualWeaponOffhand",
        "FlawlessBlueprint",
        "NeedManualUnlock",
        "UnlockInPublicEvent",
    }
    return {
        item["id"]
        for item in rows.get("item", ())
        if item.get("id") in DISCOVERABLE_BLUEPRINTS
        and item["id"] in sources
        and (
            item["id"] in DISCOVERABLE_GEAR_BLUEPRINTS
            and item.get("group") in (4, 5, 6)
            or item["id"] in DISCOVERABLE_OUTFIT_BLUEPRINTS
            and item.get("group") == 13
            and item["id"] in body_skins
        )
        and item.get("droppable") is True
        and not item.get("dlc")
        and item.get("cellCost", 0) > 0
        and not excluded.intersection(tag.get("tag") for tag in item.get("tags", ()))
        and not any(key.startswith("req") or key == "item" for key in item.get("commonProps", {}))
    }


def read_live_catalog(path: Path) -> dict:
    names = _localization(Pak(path))
    rows = _sheet_rows(_read_database(path))
    levels = {}
    for row in rows.get("level", ()):
        identifier, label = row.get("id"), row.get("name")
        if not isinstance(identifier, str) or not isinstance(label, str) or not label:
            continue
        levels[identifier] = {
            **_choice(identifier, label, names),
            "dlc": row.get("dlc"),
            "exits": tuple(link["level"] for link in row.get("nextLevels", ())),
        }
    items, mutations, equipment, legendary_candidates = {}, {}, {}, set()
    ranged_weapons = set()
    for row in rows.get("item", ()):
        identifier, label = row.get("id"), row.get("name")
        if not isinstance(identifier, str) or not isinstance(label, str) or not label:
            continue
        items[identifier] = _choice(identifier, label, names)
        group = row.get("group")
        tags = {tag.get("tag") for tag in row.get("tags", ())}
        if group == 5 and "Ranged" in tags:
            ranged_weapons.add(identifier)
        if (
            group in range(7)
            and row.get("droppable") is True
            and not tags.intersection({"DualWeaponBase", "DualWeaponOffhand"})
        ):
            category = "weapon" if group in (4, 5, 6) else "skill"
            equipment[identifier] = {**_choice(identifier, label, names, category), "dlc": row.get("dlc")}
        if (
            group in range(7)
            and not (row.get("commonProps") or {}).get("legendaryForm")
            and not tags.intersection({"DualWeaponBase", "DualWeaponOffhand", "NoAffix", "RustyItem"})
        ):
            legendary_candidates.add(identifier)
        if group == 12:
            mutations[identifier] = {
                **_choice(identifier, label, names, (row.get("tier1") or "General").lower()),
                "canAdd": not identifier.endswith("Depleted")
                and not any(tag.get("tag") == "Deprecated" for tag in row.get("tags", ())),
            }
    affixes = {}
    groups = ("stats", "traits", "common", "rare", "legendary")
    for row in rows.get("affix", ()):
        identifier, label, group = row.get("id"), row.get("desc"), row.get("group")
        if isinstance(identifier, str) and isinstance(label, str) and group in range(len(groups)):
            affixes[identifier] = _choice(identifier, label, names, groups[group], row.get("props"))
    cosmetics = {
        row["id"]: {**items[row["id"]], "dlc": row.get("dlc"), "group": row["group"]}
        for row in rows.get("item", ())
        if row.get("group") in (13, 14)
        and row.get("id") in items
        and not any(tag.get("tag") == "Deprecated" for tag in row.get("tags", ()))
    }
    outfits = {
        row["item"]: {
            **cosmetics[row["item"]],
            "head": row["head"],
            "onlyDefaultHead": row["onlyDefaultHead"],
            "incompatibleHeads": {item["head"] for item in row["incompatibleHeads"]},
        }
        for row in rows.get("skin", ())
        if row.get("group") == 1 and cosmetics.get(row.get("item"), {}).get("group") == 13
    }
    heads = {
        row["item"]: cosmetics[row["item"]]
        for row in rows.get("customHead", ())
        if cosmetics.get(row.get("item"), {}).get("group") == 14
    }
    discovery = discoverable_blueprint_ids(rows)
    return {
        "discoverableBlueprints": {
            key: {**items[key], "category": "outfit" if key in DISCOVERABLE_OUTFIT_BLUEPRINTS else "gear"}
            for key in DISCOVERABLE_BLUEPRINTS
            if key in discovery and key in items
        },
        "levels": levels,
        "items": items,
        "mutations": mutations,
        "affixes": affixes,
        "equipment": equipment,
        "heads": heads,
        "outfits": outfits,
        "legendaryCandidates": legendary_candidates,
        "rangedWeapons": ranged_weapons,
    }


def exit_choices(levels: dict, level_id: str, owned_dlc: list[str]) -> list[dict]:
    level = levels.get(level_id, {})
    choices = []
    for identifier in dict.fromkeys(level.get("exits", ())):
        exit_level = levels.get(identifier)
        if exit_level and (not exit_level["dlc"] or exit_level["dlc"] in owned_dlc):
            choices.append({k: exit_level[k] for k in ("id", "title", "names")})
    return choices


def wardrobe_choices(catalog: dict, state: dict, *, head: bool) -> dict | None:
    """Both selectors use the active graphics pair, never profile unlocks."""
    witness = state.get("wardrobeWitness")
    if not witness:
        return None
    outfit = catalog.get("outfits", {}).get(witness["outfitID"])
    if not outfit or (head and not outfit["head"]):
        return None
    current = witness["headID" if head else "outfitID"]
    choices = []
    for item in catalog["heads" if head else "outfits"].values():
        if item["dlc"] and item["dlc"] not in state["ownedDlc"]:
            continue
        body, flame = (outfit, item["id"]) if head else (item, witness["headID"])
        if flame in body["incompatibleHeads"] or (body["onlyDefaultHead"] and flame != "BaseFlame"):
            continue
        choices.append({key: item[key] for key in ("id", "title", "names")})
    return {
        "generation": witness["generation"],
        "currentID": current,
        "current": catalog["items"].get(current),
        "choices": choices,
    }
