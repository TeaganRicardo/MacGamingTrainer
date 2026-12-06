"""The picker-description coverage record is evidence for the supported Hades II build."""

import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Tools"))

from supported_build import supported_reference_directory

snapshot = supported_reference_directory("hades2")
report = json.loads((snapshot / "resource_picker_coverage.json").read_text(encoding="utf-8"))
target = json.loads((snapshot / "ui_terminology.json").read_text(encoding="utf-8"))["target"]
assert (report["gameVersion"], report["steamBuild"]) == (target["gameVersion"], target["steamBuild"])

selectors = {row["id"]: row for row in report["selectors"]}
assert {key: row["count"] for key, row in selectors.items()} == {
    "InventoryScreen_ResourcesTab": 32,
    "InventoryScreen_GardenTab": 27,
    "InventoryScreen_GiftsTab": 11,
    "InventoryScreen_FishTab": 27,
}
assert {key: row["officialDescriptionBilingualCount"] for key, row in selectors.items()} == {
    "InventoryScreen_ResourcesTab": 31,
    "InventoryScreen_GardenTab": 27,
    "InventoryScreen_GiftsTab": 11,
    "InventoryScreen_FishTab": 27,
}
assert all(not row["missingBothLanguages"] for key, row in selectors.items()
           if key != "InventoryScreen_ResourcesTab")
all_ids = [item for row in report["selectors"] for item in row["items"]]
assert len(all_ids) == 97
assert len(set(all_ids)) == 97
assert report["totals"] == {
    "selectorEntries": 97,
    "uniqueResourceIDs": 97,
    "officialBilingualDescriptions": 96,
    "missingBothLanguages": ["MysteryResource"],
    "missingLocale": [],
    "unresolvedContextValues": [],
}
assert selectors["InventoryScreen_ResourcesTab"]["missingBothLanguages"] == ["MysteryResource"]
assert report["sourceHashesSHA256"] == {
    "ResourceData.lua": "94b2dc9edc22c34b213ab78dea42f2dc76c80cbcfde14104cbe772b254a29b03",
    "GardenData.lua": "d7b1789c4064ee2f0fe42852abf7c847bca34ba2084d2b7d915e19953d2fee12",
    "HelpText.en.sjson": "955a0e05b1072d7d60eadd6240f59133191406078b153805c32ed76900f21e8b",
    "HelpText.zh-CN.sjson": "688bb11c9abd68514e94805ee93ca05473c5b998521670e2eb32930c56415283",
    "LootData.lua": "64d50a847e193c2f6602493acb956820c7b3ee44de8d074043e03c25320000a2",
    "TraitData.lua": "51336d163de106816eef1f8fafa1359a320638e18d5f92c5263de1ef25677dab",
    "SpellData.lua": "a9a0e586c8dd665d8d14c39757a70dc3fca4da1a7dd852fdbaa88fdd00e41ed4",
    "FamiliarData.lua": "5a8e079c729ddf2d4f756fd4a5f1938466265174a33968c3a9d80f7f512d37b3",
    "WeaponData.lua": "93682cbadaa362648a5961ef3776670e48166a7af8b9d54277d46dade0ad3b72",
}
assert report["seedGrowTimeUnit"] == "TimeTicks"
assert "not seconds" in report["tokenPolicies"]["!Icons.Clock"]
assert report["seedGrowTimeMax"] == {
    "SeedMystery": 11,
    "PlantFNightshadeSeed": 5,
    "PlantGCattailSeed": 9,
    "PlantHWheatSeed": 13,
    "PlantIPoppySeed": 41,
    "PlantNGarlicSeed": 5,
    "PlantOMandrakeSeed": 19,
    "PlantPOliveSeed": 53,
    "PlantQSnakereedSeed": 77,
    "PlantChaosThalamusSeed": 7,
}
assert len(report["otherSelectors"]["arcanaCards"]["mountedTraitIDs"]) == 25
assert len(set(report["otherSelectors"]["arcanaCards"]["mountedTraitIDs"])) == 25
assert len(report["otherSelectors"]["weaponAspects"]["ids"]) == 24
assert len(report["otherSelectors"]["familiarPrimaryTraits"]["ids"]) == 5
assert len(report["otherSelectors"]["chamberFacilities"]["ids"]) == 6
for selector in report["otherSelectors"].values():
    assert selector["officialDescriptions"] == {"en": selector["count"], "zh-CN": selector["count"]}
assert set(report["dynamicSelectors"]) == {
    "exactAcquisition", "currentRunEffects", "nestedCurrentExitRewards"
}
for selector in report["dynamicSelectors"].values():
    assert selector["inventory"].startswith("runtime-dynamic")
    assert selector.get("english") or selector.get("resolution")
    assert selector.get("simplifiedChinese") or selector.get("resolution")
assert report["dynamicSelectors"]["exactAcquisition"]["staticCatalogInventory"]["curatedRewardDefinitionCount"] == 101
assert len(report["dynamicSelectors"]["exactAcquisition"]["staticCatalogInventory"]["curatedRewardDefinitionIDs"]) == 101
assert report["dynamicSelectors"]["exactAcquisition"]["staticCatalogInventory"]["olympianSourceCount"] == 10
assert report["dynamicSelectors"]["exactAcquisition"]["staticCatalogInventory"]["specialSourceCount"] == 10
assert report["dynamicSelectors"]["exactAcquisition"]["staticCatalogInventory"]["rewardStoreSourceNameCount"] == 38
assert len(report["dynamicSelectors"]["exactAcquisition"]["staticCatalogInventory"]["rewardStoreSourceNameIDs"]) == 38
assert report["dynamicSelectors"]["currentRunEffects"]["sourceTraitDataFiles"] == 37
assert report["dynamicSelectors"]["currentRunEffects"]["identityFields"] == ["name", "sourceId", "displayId", "family"]
assert len(report["sourceHashesSHA256"]) == 9

print("hades2_resource_picker_coverage_ok")
