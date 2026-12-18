"""Passive expectations for the existing Hades catalog queries, not a search implementation."""

import json


# Ordered results frozen for the representative catalog and effect-name
# searches already covered by the retired Python lookup.
SEARCH_IDS = {
    "  ZEUS\tLightning Strike": [
        "AmmoBoltTrait",
        "PerfectDashBoltTrait",
        "ShieldLoadAmmo_ZeusRangedTrait",
        "ZeusBonusBoltTrait",
        "ZeusChargedBoltTrait",
        "ZeusRushTrait",
        "ZeusSecondaryTrait",
        "ZeusShoutTrait",
        "ZeusWeaponTrait",
    ],
    "普特洛克勒斯 patroclus": [
        "TemporaryDoorHealTrait_Patroclus",
        "TemporaryImprovedWeaponTrait_Patroclus",
        "UpgradedTemporaryLastStandHealTrait",
    ],
    "AmmoBoltTrait": ["AmmoBoltTrait"],
    "not-in-the-catalog": [],
    "宙斯 闪电攻击": ["ZeusWeaponTrait"],
    "Zeus 闪电": [
        "AmmoBoltTrait",
        "ImpactBoltTrait",
        "LightningCloudTrait",
        "ReboundingAthenaCastTrait",
        "ShieldLoadAmmo_ZeusRangedTrait",
        "ZeusBonusBoltTrait",
        "ZeusBonusBounceTrait",
        "ZeusChargedBoltTrait",
        "ZeusRangedTrait",
        "ZeusRushTrait",
        "ZeusSecondaryTrait",
        "ZeusShoutTrait",
        "ZeusWeaponTrait",
    ],
    "九头蛇轻饮·金典": ["TemporaryDoorHealTrait_Patroclus"],
    "HydraLite Gold": ["TemporaryDoorHealTrait_Patroclus"],
    "库克罗普斯肉干精选": ["TemporaryImprovedWeaponTrait_Patroclus"],
    "Cyclops Jerky Select": ["TemporaryImprovedWeaponTrait_Patroclus"],
    "冥河之抚·黑金": ["UpgradedTemporaryLastStandHealTrait"],
    "Touch of Styx Dark": ["UpgradedTemporaryLastStandHealTrait"],
}


def _read(directory, filename):
    return json.loads((directory / filename).read_text(encoding="utf-8"))


def ordered_catalog_labels(directory, language):
    rows = {
        "catalog": _read(directory, "catalog.json")["entries"],
        "resourceCatalog": _read(directory, "resource_catalog.json"),
    }
    return {key: [[item["id"], item["names"][language]] for item in entries] for key, entries in rows.items()}


class HadesCatalogContract:
    def __init__(self, directory):
        data = _read(directory, "catalog.json")
        world = _read(directory, "world_catalog.json")
        self.entries = data["entries"]
        self.by_id = {item["id"]: item for item in self.entries}
        self.resources = _read(directory, "resource_catalog.json")
        self.common = {
            "traitNames": data["traitNames"],
            "traitDescriptions": data["traitDescriptions"],
            "worldRewards": [world["rewards"][key] for key in world["rewardOrder"]],
            "worldTerms": world["terms"],
            "worldDescriptions": world["descriptions"],
        }

    def result(self, params):
        language = params.get("language", "zh-CN")
        kind = params.get("kind", "all")
        query = params.get("query", "")
        if query:
            rows = [self.by_id[key] for key in SEARCH_IDS[query]]
        elif kind != "all":
            rows = [row for row in self.entries if row["kind"] == kind]
        else:
            rows = self.entries

        def display(row):
            fields = {"name": row["names"][language], "description": row["descriptions"][language]}
            if "sourceNames" in row:
                fields["sourceName"] = row["sourceNames"][language]
            return {**row, **fields}

        return {**self.common, "catalog": [display(row) for row in rows],
                "resourceCatalog": [display(row) for row in self.resources]}
