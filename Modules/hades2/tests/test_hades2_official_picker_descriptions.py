
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.hades2 import catalog, localization


def write(game, language, content, family="TraitText"):
    path = game / "Contents/Resources/Content/Game/Text" / language / f"{family}.{language}.sjson"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


with tempfile.TemporaryDirectory() as directory:
    game = Path(directory) / "Hades II.app"
    game.mkdir()
    assert not localization.official_descriptions({"CardExample"}, "en", game)
    write(game, "en", r'''
{ Id = "FixtureAttack" DisplayName = "Attacks" }
{ Id = "CardExample" DisplayName = "The Example"
  Description = "Your {$Keywords.FixtureAttack} deal {#UpgradeFormat}{$TooltipData.StatDisplay1}%{#Prev} more damage.\n\n{!Icons.Omega_NoTooltip} attacks deal 5 more damage." }
{ Id = "CardAlias" InheritFrom = "CardExample" }
{ Id = "CardOverride" InheritFrom = "CardExample" Description = "Native override: \"ready\"." }
{ Id = "NoEffect" InheritFrom = "CardExample" Description = "" }
{ Id = "Omega" DisplayName = "{!Icons.Omega} moves" }
{ Id = "FormatExample" Description = "{$Keywords.Omega} deal {$TooltipData.Value:P} more damage." }
{ Id = "CycleA" InheritFrom = "CycleB" }
{ Id = "CycleB" InheritFrom = "CycleA" }
{ Id = "SpellDrop" Description = "A character entry must not win." }
{ Id = "SpellDrop_Store" Description = "Receive a Hex." }
{ Id = "VariantImplementation" Description = "Never substitute a different leaf text for a missing locale." }
{ Id = "CharacterOwner" Description = "Character prose is not the boon." }
''')
    write(game, "zh-CN", r'''
{ Id = "FixtureAttack" DisplayName = "攻击" }
{ Id = "CardExample" DisplayName = "示例"
  Description = "你的{$Keywords.FixtureAttack}增伤{#UpgradeFormat}{$TooltipData.StatDisplay1}%{#Prev}。\n\n{!Icons.Omega_NoTooltip}攻击额外造成5点伤害。" }
{ Id = "CardAlias" InheritFrom = "CardExample" }
{ Id = "VariantImplementation" Description = "不使用另一个选择的说明。" }
''')
    write(game, "en", r'''
{ Id = "WellShop" Description = "Purchase official stock." }
{ Id = "MetaCurrency" DisplayName = "Bones" Description = "Mostly used to trade for more-valuable resources." }
{ Id = "GemPoints" DisplayName = "Gemstones" Description = "Mostly used to gain {!Icons.CosmeticsPointsIcon} {$ResourceData.CosmeticsPoints.Name} from the {$Keywords.Broker}." }
{ Id = "CosmeticsPoints" DisplayName = "Kudos" Description = "Mostly used for manifesting decorations." }
{ Id = "CosmeticsPointsIcon" InheritFrom = "CosmeticsPoints" DisplayName = "{!Icons.CosmeticsPoints} Kudos" }
{ Id = "Broker" DisplayName = "Broker" }
{ Id = "Grasp" DisplayName = "Grasp" }
{ Id = "MemPointsCommon" Description = "Mostly used to raise {!Icons.ManaCrystal}{#MemFormatBold}Grasp{#Prev}, to activate more Arcana Cards." }
{ Id = "PlantFNightshadeSeed" DisplayName = "Nightshade Seeds" Description = "In {$GardenData.Seeds.PlantFNightshadeSeed.GrowTimeMax}{!Icons.Clock}, grow into poisonous plants." }
{ Id = "MysteryResource" DisplayName = "Mystery Resource" }
''', "HelpText")
    write(game, "zh-CN", r'''
{ Id = "WellShop" Description = "购买官方库存。" }
{ Id = "MetaCurrency" DisplayName = "骨骸" Description = "主要用于换取更为珍贵的资源。" }
{ Id = "GemPoints" DisplayName = "宝石" Description = "主要用于在{$Keywords.Broker}处换取 {!Icons.CosmeticsPointsIcon} {$ResourceData.CosmeticsPoints.Name}。" }
{ Id = "CosmeticsPoints" DisplayName = "声望" Description = "主要用于召现装饰品。" }
{ Id = "CosmeticsPointsIcon" InheritFrom = "CosmeticsPoints" DisplayName = "{!Icons.CosmeticsPoints} 声望" }
{ Id = "Broker" DisplayName = "商人" }
{ Id = "Grasp" DisplayName = "阿卡那悟性" }
{ Id = "MemPointsCommon" Description = "主要用于提升{!Icons.ManaCrystal}{#MemFormatBold}阿卡那悟性{#Prev}，令你可以激活更多阿卡那牌。" }
{ Id = "PlantFNightshadeSeed" DisplayName = "颠茄种子" Description = "在 {$GardenData.Seeds.PlantFNightshadeSeed.GrowTimeMax}{!Icons.Clock} 后长成剧毒的花卉。" }
{ Id = "MysteryResource" DisplayName = "神秘资源" }
''', "HelpText")
    write(game, "en", '{ Id = "Unrelated" Description = "Lore, not a help description." }'
          '{ Id = "UnrelatedAlias" InheritFrom = "CardExample" }', "CodexText")
    garden = game / "Contents/Resources/Content/Scripts/GardenData.lua"
    garden.parent.mkdir(parents=True, exist_ok=True)
    garden.write_text(
        "GardenData =\n{\n\tSeeds =\n\t{\n"
        "\t\tPlantFNightshadeSeed =\n\t\t{\n"
        "\t\t\tGrowTimeMin = 5,\n\t\t\tGrowTimeMax = 5,\n"
        "\t\t},\n\t\tSeedMystery =\n\t\t{\n"
        "\t\t\tGrowTimeMin = 11,\n\t\t\tGrowTimeMax = 11,\n"
        "\t\t},\n\t},\n}\n",
        encoding="utf-8",
    )
    en = localization.official_descriptions(
        {"CardAlias", "CardOverride", "CycleA", "NoEffect", "Unrelated", "UnrelatedAlias", "FormatExample"}, "en", game,
    )
    assert set(en) == {"CardAlias", "CardOverride", "FormatExample"}, en
    assert en["FormatExample"]["text"] == "Ω moves deal …% more damage."
    assert en["CardAlias"] == {
        "text": "Your Attacks deal …% more damage.\n\nΩ attacks deal 5 more damage.",
        "unavailableValues": True,
        "textId": "CardExample",
    }, en
    assert en["CardOverride"] == {
        "text": 'Native override: "ready".',
        "unavailableValues": False,
        "textId": "CardOverride",
    }, en

    resource_payload = catalog.localize_catalog({
        "resources": [
            {"id": "MetaCurrency", "displayId": "MetaCurrency"},
            {"id": "GemPoints", "displayId": "GemPoints"},
            {"id": "MemPointsCommon", "displayId": "MemPointsCommon"},
            {"id": "PlantFNightshadeSeed", "displayId": "PlantFNightshadeSeed"},
            {"id": "MysteryResource", "displayId": "MysteryResource"},
        ]
    }, game)
    resources = {row["id"]: row for row in resource_payload["resources"]}
    assert resources["MetaCurrency"]["officialDescription"]["en"]["text"] == "Mostly used to trade for more-valuable resources."
    assert resources["MetaCurrency"]["officialDescription"]["zh-CN"]["text"] == "主要用于换取更为珍贵的资源。"
    assert resources["GemPoints"]["officialDescription"]["en"]["text"] == "Mostly used to gain Kudos from the Broker."
    assert resources["GemPoints"]["officialDescription"]["zh-CN"]["text"] == "主要用于在商人处换取声望。"
    assert resources["GemPoints"]["officialDescription"]["en"]["unavailableValues"] is False
    assert resources["MemPointsCommon"]["officialDescription"]["en"]["text"] == "Mostly used to raise Grasp, to activate more Arcana Cards."
    assert resources["PlantFNightshadeSeed"]["officialDescription"]["en"]["text"] == "In 5◷, grow into poisonous plants."
    assert resources["PlantFNightshadeSeed"]["officialDescription"]["zh-CN"]["text"] == "在 5◷ 后长成剧毒的花卉。"
    assert resources["PlantFNightshadeSeed"]["officialDescription"]["en"]["unavailableValues"] is False
    assert "officialDescription" not in resources["MysteryResource"]

    payload = catalog.localize_catalog({
        "rewards": [
            {"id": "arcana:CardAlias", "trait": "CardExample", "kind": "trait", "group": "exact",
             "family": "arcana", "acquisitionMode": "arcana", "sourceId": "CardAlias"},
            {"id": "SpellDrop"},
            {"id": "variant", "trait": "VariantImplementation", "kind": "trait", "displayId": "CardOverride"},
            {"id": "no-official-description", "sourceId": "CharacterOwner"},
        ],
        "currentRunTraits": [{"id": "ephemeral-id", "name": "CardExample", "family": "arcana",
                              "sourceId": "CardAlias"}],
    }, game)
    arcana, spell, variant, unresolved = payload["rewards"]
    assert (arcana["name"], arcana["englishName"]) == ("示例", "The Example")
    assert arcana["officialDescription"]["zh-CN"]["text"] == "你的攻击增伤…%。\n\nΩ攻击额外造成5点伤害。"
    assert payload["currentRunTraits"][0]["officialDescription"] == arcana["officialDescription"]
    assert spell["officialDescription"]["en"]["text"] == "Receive a Hex."
    assert set(variant["officialDescription"]) == {"en"}
    assert "officialDescription" not in unresolved
    with patch.object(
        catalog, "load_hades2_terminology", side_effect=AssertionError("facility replies do not use catalog groups")
    ), patch.object(localization, "official_text", wraps=localization.official_text) as official:
        facilities = catalog.localize_catalog(
            {"facilityChoices": [{"id": "well"}, {"id": "gift"}], "facilityOptions": [{"id": "well"}]}, game
        )
    well, gift = facilities["facilityChoices"]
    assert facilities["facilityOptions"][0]["officialDescription"] == well["officialDescription"]
    assert well["officialDescription"]["en"]["text"] == "Purchase official stock."
    assert well["officialDescription"]["zh-CN"]["text"] == "购买官方库存。"
    assert "officialDescription" not in gift
    assert len(official.call_args_list) == 2
    assert all(not call.args[0] for call in official.call_args_list), "facility replies requested catalog names"

    write(game, "en", '{ Id = "CardExample" DisplayName = "The Example" Description = "Updated official text." }')
    assert localization.official_descriptions({"CardExample"}, "en", game)["CardExample"]["text"] == "Updated official text."
    garden.write_text(garden.read_text(encoding="utf-8").replace("GrowTimeMax = 5", "GrowTimeMax = 6"), encoding="utf-8")
    assert localization.official_descriptions({"PlantFNightshadeSeed"}, "en", game)["PlantFNightshadeSeed"]["text"] == "In 6◷, grow into poisonous plants."
    relocated = game.with_name("Moved Hades II.app")
    game.rename(relocated)
    assert localization.official_descriptions({"CardExample"}, "en", game) == {}
    assert localization.official_descriptions({"CardExample"}, "en", relocated)["CardExample"]["text"] == "Updated official text."

print("hades2_official_picker_descriptions_ok")
