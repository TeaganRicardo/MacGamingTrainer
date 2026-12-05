import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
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
{ Id = "WellShop" Description = "Purchase official stock." }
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
    write(game, "en", '{ Id = "Unrelated" Description = "Lore, not a help description." }'
          '{ Id = "UnrelatedAlias" InheritFrom = "CardExample" }', "CodexText")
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
    facilities = catalog.localize_catalog({"facilityChoices": [{"id": "well"}, {"id": "gift"}]}, game)
    assert facilities["facilityChoices"][0]["officialDescription"]["en"]["text"] == "Purchase official stock."
    assert "officialDescription" not in facilities["facilityChoices"][1]

    write(game, "en", '{ Id = "CardExample" DisplayName = "The Example" Description = "Updated official text." }')
    assert localization.official_descriptions({"CardExample"}, "en", game)["CardExample"]["text"] == "Updated official text."
    relocated = game.with_name("Moved Hades II.app")
    game.rename(relocated)
    assert localization.official_descriptions({"CardExample"}, "en", game) == {}
    assert localization.official_descriptions({"CardExample"}, "en", relocated)["CardExample"]["text"] == "Updated official text."

print("hades2_official_picker_descriptions_ok")
