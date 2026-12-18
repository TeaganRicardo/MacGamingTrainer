"""Arcana grids, linked purchases and equipment receipts through the real Hades II Save worker."""
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase


def baseline():
    return {"GameState": {"Resources": {}, "Flags": {}, "MetaUpgradeState": {
        "ChanneledCast": {"Level": 1}, "FutureCard": {"Level": 19, "Unknown": "preserve"}},
        "FutureProgression": {"owner": "unchanged"}}, "CurrentRun": {"Sentinel": "unchanged"}}


class ArcanaEquipment(SwiftSaveCase):
    def setUp(self):
        self.start()
        self.sibling = self.path.with_name("Profile2.sav")
        self.untouched = self.sibling.read_bytes()
        text = self.path.parents[1] / "native-game/Contents/Resources/Content/Game/Text"
        for lang, display in (("en", "Fixture frog"), ("zh-CN", "合成青蛙")):
            directory = text / lang
            directory.mkdir(exist_ok=True)
            (directory / f"HelpText.{lang}.sjson").write_text(
                '{ Id = "DaggerBlockAspect" Description = "A fixture aspect description." }\n'
                f'{{ Id = "FrogFamiliar" DisplayName = "{display}" }}')
        self.install(baseline())

    def tearDown(self):
        assert self.sibling.read_bytes() == self.untouched

    def reopen(self):
        if self.own:
            self.call("close")
            self.own = {}
        super().reopen()

    def install(self, root):
        self.path.write_bytes(save_bytes([root], timestamp=1))
        self.reopen()

    def reset(self, cards, layout=None):
        root = baseline()
        state = root["GameState"]
        state["MetaUpgradeState"] = cards
        if layout is not None:
            state["MetaUpgradeCardLayout"] = {i: dict(enumerate(row, 1)) for i, row in enumerate(layout, 1)}
        self.install(root)

    def query(self, **params):
        return self.call("query", **params)

    def review(self, language="en"):
        return self.call("review", language=language)

    def saved(self):
        return read_save(self.path).roots[0]

    def test_board_cache_and_automatic_recalculation(self):
        rows = {row["id"]: row for row in self.query(domain="progression", language="en", limit=200)["items"]}
        assert rows["card:ChanneledCast:Equipped"]["editable"], "reliable native equipment Boolean is read-only"
        original = self.path.read_bytes()
        self.stage("card:ChanneledCast:Equipped", "set", True)
        assert self.path.read_bytes() == original
        review = self.review(language="en")
        assert "linked:card:ChanneledCast:Unlocked" in {row["id"] for row in review["changes"]}
        layout_effect = next((row for row in review["changes"]
                              if row["id"] == "linked:arcanaCache:MetaUpgradeCardLayout"), None)
        assert layout_effect is not None, "review hides the newly created native Arcana layout"
        assert layout_effect["before"] is None
        assert layout_effect["after"]["luaType"] == "table"
        assert len(layout_effect["after"]["entries"]) == 5
        assert layout_effect["name"] == "Arcana card layout"
        self.apply()
        saved = self.saved()
        assert saved["GameState"]["MetaUpgradeState"]["ChanneledCast"]["Unlocked"] is True
        assert saved["GameState"]["MetaUpgradeState"]["ChanneledCast"]["Equipped"] is True
        assert saved["GameState"]["MetaUpgradeCostCache"] == 1
        assert saved["GameState"]["FutureProgression"]["owner"] == "unchanged"
        assert saved["GameState"]["MetaUpgradeState"]["FutureCard"]["Unknown"] == "preserve"
        assert saved["CurrentRun"]["Sentinel"] == "unchanged"

        # Enabling the native five-cost automatic card supplies the smallest
        # deterministic set of manual prerequisites and enough purchased Grasp.
        self.reopen()
        self.stage("card:MaxHealthPerRoom:Equipped", "set", True)
        effects = {row["id"]: row for row in self.review(language="en")["changes"]}
        for name in ("LowManaDamageBonus", "CastCount", "LastStand", "ManaOverTime"):
            assert effects["linked:card:" + name + ":Equipped"]["after"] is True
            assert effects["linked:card:" + name + ":Unlocked"]["after"] is True
        assert effects["linked:arcanaCache:MetaUpgradeLimitLevel"]["after"] == 3
        assert effects["linked:arcanaCache:MaxMetaUpgradeCostCache"]["after"] == 16
        self.apply()
        saved = self.saved()["GameState"]
        assert saved["MetaUpgradeState"]["MaxHealthPerRoom"]["Equipped"] is True
        assert saved["MetaUpgradeCostCache"] == 15
        self.reopen()
        self.stage("card:MaxHealthPerRoom:Equipped", "set", False)
        effects = {row["id"]: row for row in self.review()["changes"]}
        assert effects["linked:card:ManaOverTime:Equipped"]["after"] is False
        self.apply()
        saved = self.saved()["GameState"]
        assert saved["MetaUpgradeState"]["MaxHealthPerRoom"].get("Equipped") is None
        assert saved["MetaUpgradeState"]["ManaOverTime"]["Unlocked"] is True
        assert saved["MetaUpgradeLimitLevel"] == 3, "automatic teardown revoked purchased capacity"

    def test_localized_equipment_changes_and_owned_selectors(self):
        equipment = {row["id"]: row for row in self.query(domain="weapons", language="en", limit=200)["items"]}
        assert equipment["weapon:WeaponStaffSwing"]["editable"], "starter ownership is arbitrarily read-only"
        assert equipment["familiarUpgrade:FrogHealthBonus"]["editable"], "missing native owner cannot be created"
        assert "aspectSelection:WeaponDagger" in equipment, "missing parent hides legal selection intent"
        self.stage("aspectSelection:WeaponDagger", "setEnum", "DaggerBlockAspect")
        self.stage("familiarSelected:FrogFamiliar", "set", True)
        self.stage("tool:ToolPickaxe", "set", 2)
        self.stage("weapon:WeaponStaffSwing", "set", True)
        equipment_review = self.review(language="en")
        aspect_review = next(row for row in equipment_review["actions"] if row["id"] == "aspectSelection:WeaponDagger")
        descriptions = equipment["aspectSelection:WeaponDagger"]["choiceDescriptions"]
        assert descriptions["DaggerBlockAspect"]["en"]["text"] == "A fixture aspect description."
        assert aspect_review["choiceDescriptions"] == descriptions
        effects = {row["id"]: row for row in equipment_review["changes"]}
        assert effects["linked:familiar:FrogFamiliar"]["name"] == "Fixture frog · Unlocked"
        chinese = self.review(language="zh-CN")
        physical = next(e for e in chinese["changes"] if e["id"] == "linked:familiar:FrogFamiliar")
        shown = next(e for a in chinese["actions"] for e in a["effects"] if e["id"] == physical["id"])
        assert physical["name"] == "Fixture frog · Unlocked" and shown["name"] == "合成青蛙 · 已解锁"
        assert {"linked:weapon:WeaponDagger", "linked:aspect:DaggerBlockAspect",
                "linked:familiar:FrogFamiliar"}.issubset(effects)
        self.apply()
        saved = self.saved()["GameState"]
        assert saved["LastWeaponUpgradeName"]["WeaponDagger"] == "DaggerBlockAspect"
        assert saved["WeaponsUnlocked"]["DaggerBlockAspect"] is True
        assert saved["EquippedFamiliar"] == "FrogFamiliar"
        assert saved["FamiliarsUnlocked"]["FrogFamiliar"] is True
        self.reopen()
        self.stage("aspect:DaggerBackstabAspect", "set", 0)
        self.stage("weapon:WeaponStaffSwing", "set", False)
        assert "linked:weapon:WeaponDagger" in {row["id"] for row in self.review()["changes"]}
        self.apply()
        saved = self.saved()["GameState"]
        assert saved["WeaponsUnlocked"].get("WeaponStaffSwing") is None
        assert saved["WeaponsUnlocked"].get("WeaponDagger") is None
        assert saved["LastWeaponUpgradeName"].get("WeaponDagger") is None
        assert saved["WorldUpgradesAdded"]["WeaponDagger"] is True

    def test_automatic_rules_grid_order_and_explicit_locks(self):
        # Worked current-build requirements fix every automatic rule and the
        # deterministic tie-break independently of table iteration order.
        for automatic, selected in (
            ("SorceryRegenUpgrade", {"MagicCrit"}),
            ("BonusRarity", {"ChanneledCast"}),
            ("CardDraw", {"ChanneledCast"}),
            ("TradeOff", {"DoorReroll", "StartingGold", "ScreenReroll"}),
            ("EpicRarityBoost", {"CastBuff", "BonusHealth", "BonusDodge", "ManaOverTime", "MagicCrit"}),
        ):
            self.reset({})
            self.stage("card:" + automatic + ":Equipped", "set", True)
            self.apply()
            saved = self.saved()["GameState"]
            actual = {name for name, card in saved["MetaUpgradeState"].pairs
                      if card.get("Equipped") is True}
            assert actual == selected | {automatic}, (automatic, actual)

        # An automatic neighbor enables a full row on the second snapshot pass.
        self.reset({
            **{name: {"Unlocked": True, "Level": 1, "Equipped": True}
               for name in ("ChanneledCast", "HealthRegen", "LowManaDamageBonus")},
            "SorceryRegenUpgrade": {"Unlocked": True, "Level": 1},
            "EpicRarityBoost": {"Unlocked": True, "Level": 1},
        })
        self.stage("card:CastCount:Equipped", "set", True)
        effects = {row["id"] for row in self.review()["changes"]}
        assert {"linked:card:SorceryRegenUpgrade:Equipped", "linked:card:EpicRarityBoost:Equipped"}.issubset(effects)
        self.apply()
        saved = self.saved()["GameState"]
        assert saved["MetaUpgradeState"]["EpicRarityBoost"]["Equipped"] is True

        # Moving the neighbor card changes which prerequisite is cheapest.
        layout = [
            ["ChanneledCast", "HealthRegen", "LowManaDamageBonus", "CastCount", "MaxHealthPerRoom"],
            ["CastBuff", "BonusHealth", "BonusDodge", "ManaOverTime", "MagicCrit"],
            ["SprintShield", "LastStand", "SorceryRegenUpgrade", "StatusVulnerability", "ChanneledBlock"],
            ["DoorReroll", "StartingGold", "MetaToRunUpgrade", "RarityBoost", "BonusRarity"],
            ["TradeOff", "ScreenReroll", "LowHealthBonus", "EpicRarityBoost", "CardDraw"],
        ]
        self.reset({}, layout)
        self.stage("card:SorceryRegenUpgrade:Equipped", "set", True)
        self.apply()
        saved = self.saved()["GameState"]
        assert saved["MetaUpgradeState"]["BonusDodge"]["Equipped"] is True
        assert saved["MetaUpgradeCardLayout"][3][3] == "SorceryRegenUpgrade"

        self.reset({name: {"Unlocked": True, "Level": 1, "Equipped": True}
                    for name in ("ManaOverTime", "StatusVulnerability", "StartingGold", "RarityBoost")})
        for name in ("ManaOverTime", "StatusVulnerability", "StartingGold", "RarityBoost"):
            self.stage("card:" + name + ":Equipped", "set", False)
        with self.assertRaises(Refused):
            self.stage("card:MaxHealthPerRoom:Equipped", "set", True)
        assert self.review()["actionCount"] == 4, "conflict replaced explicit choices or lost the basket"

        self.reset({"MagicCrit": {"Unlocked": True, "Level": 1, "Equipped": True}})
        self.stage("card:MagicCrit:Equipped", "set", False)
        self.stage("card:SorceryRegenUpgrade:Equipped", "set", True)
        self.apply()
        state = self.saved()["GameState"]
        assert state["MetaUpgradeState"]["MagicCrit"].get("Equipped") is None
        assert state["MetaUpgradeState"]["CastCount"]["Equipped"] is True

        # Equal selection counts prefer existing unlocks before spending additional
        # progression, even when the already unlocked alternative has a higher cost.
        self.reset({"ManaOverTime": {"Unlocked": True, "Level": 1}})
        self.stage("card:SorceryRegenUpgrade:Equipped", "set", True)
        self.apply()
        state = self.saved()["GameState"]
        assert state["MetaUpgradeState"]["ManaOverTime"]["Equipped"] is True
        assert "MagicCrit" not in state["MetaUpgradeState"]

    def test_equipment_repairs_tier_gaps_and_preserves_ever_owned(self):
        # Desired ranks repair native tier gaps/mirrors instead of making a reliable
        # membership owner read-only. Existing historical and future data survive.
        fixture = baseline()
        state = fixture["GameState"]
        state["WeaponsUnlocked"] = {"DaggerBlockAspect": True, "DaggerBlockAspect4": True,
                                    "ToolPickaxe2": True, "FutureWeapon": True}
        state["WorldUpgrades"] = {"FrogHealthBonus2": True, "FutureUpgrade": True}
        state["WorldUpgradesAdded"] = {"FutureUpgrade": True}
        state["LastWeaponUpgradeName"] = {"WeaponDagger": "FutureAspect"}
        state["FamiliarsUnlocked"] = {"FutureFamiliar": True}
        state["EquippedFamiliar"] = "FutureFamiliar"
        state["FamiliarUpgrades"] = {"FrogHealthBonus3": True, "FutureFamiliarUpgrade": True}
        self.install(fixture)
        self.stage("aspectSelection:WeaponDagger", "setEnum", "DaggerBlockAspect")
        self.stage("tool:ToolPickaxe", "set", 1)
        self.stage("familiarUpgrade:FrogHealthBonus", "set", 2)
        self.stage("familiarSelected:FrogFamiliar", "set", True)
        self.apply()
        state = self.saved()["GameState"]
        for key in ("DaggerBlockAspect", "DaggerBlockAspect2", "WeaponDagger", "ToolPickaxe"):
            assert state["WeaponsUnlocked"][key] is True
            assert state["WorldUpgrades"][key] is True
        assert state["WeaponsUnlocked"].get("DaggerBlockAspect4") is None
        assert state["WeaponsUnlocked"].get("ToolPickaxe2") is None
        assert state["WorldUpgradesAdded"]["DaggerBlockAspect4"] is True
        assert state["WorldUpgradesAdded"]["ToolPickaxe2"] is True
        assert state["WorldUpgradesAdded"]["FrogHealthBonus3"] is True
        assert state["FamiliarUpgrades"].get("FrogHealthBonus3") is None
        for key in ("FrogHealthBonus", "FrogHealthBonus2"):
            assert state["FamiliarUpgrades"][key] is True
            assert state["WorldUpgrades"][key] is True
            assert state["WorldUpgradesAdded"][key] is True
        assert state["WeaponsUnlocked"]["FutureWeapon"] is True
        assert state["FamiliarsUnlocked"]["FutureFamiliar"] is True
        assert state["FamiliarUpgrades"]["FutureFamiliarUpgrade"] is True

    def test_card_specific_ownership_and_raw_unknown_fields(self):
        # A purchased level has no native grid dependency when its card is already
        # unlocked. Do not make an unrelated unreadable layout block that edit.
        fixture = baseline()
        state = fixture["GameState"]
        state["MetaUpgradeState"]["ChanneledCast"]["Unlocked"] = True
        state["MetaUpgradeCardLayout"] = True
        self.install(fixture)
        self.stage("card:ChanneledCast:Level", "set", 3)
        self.stage("card:FutureCard:Level", "set", 20)
        self.apply()
        state = self.saved()["GameState"]
        assert state["MetaUpgradeCardLayout"] is True
        assert state["MetaUpgradeState"]["FutureCard"]["Level"] == 20
        assert state["MetaUpgradeState"]["FutureCard"]["Unknown"] == "preserve"

        fixture = baseline()
        fixture["GameState"]["MetaUpgradeState"]["ChanneledCast"]["AdjacencyBonuses"] = {
            "CustomMultiplier": 2, "UnknownBonus": "preserve"}
        self.install(fixture)
        self.stage("card:ChanneledCast:Equipped", "set", True)
        adjacency = next(row for row in self.review(language="en")["changes"]
                         if row["id"] == "linked:arcanaCache:AdjacencyBonuses:ChanneledCast")
        assert adjacency["before"] == 2 and adjacency["after"] is None
        assert "Adjacency multiplier" in adjacency["name"]
        self.apply()
        bonuses = self.saved()["GameState"]["MetaUpgradeState"]["ChanneledCast"]["AdjacencyBonuses"]
        assert bonuses.get("CustomMultiplier") is None and bonuses["UnknownBonus"] == "preserve"

        fixture = baseline()
        fixture["GameState"].pop("MetaUpgradeState", None)
        self.install(fixture)
        missing = self.query(domain="entities", scope="growth", search="BonusHealth", language="en")
        assert any(group["id"] == "arcana:BonusHealth" for group in missing["entities"])
        self.stage("card:BonusHealth:Level", "set", 2)
        self.apply()
        state = self.saved()["GameState"]
        assert state["MetaUpgradeState"]["BonusHealth"]["Level"] == 2
        assert state["MetaUpgradeState"]["BonusHealth"]["Unlocked"] is True

        fixture = baseline()
        fixture["GameState"]["MetaUpgradeState"]["ChanneledCast"]["Level"] = {"bad": "shape"}
        fixture["GameState"]["MetaUpgradeUnlockedCountCache"] = {"invalid": "projection"}
        self.install(fixture)
        known = next(row for row in self.query(domain="progression", limit=200)["items"]
                     if row["id"] == "card:ChanneledCast:Level")
        assert known["editable"] and known["value"] is None
        self.stage("card:ChanneledCast:Level", "set", 2)
        effect = next(row for row in self.review()["changes"]
                      if row["id"] == "linked:arcanaCache:MetaUpgradeUnlockedCountCache")
        assert effect["before"]["luaType"] == "table" and effect["beforeDisplay"]
        self.apply()
        assert self.saved()["GameState"]["MetaUpgradeState"]["ChanneledCast"]["Level"] == 2

        fixture = baseline()
        state = fixture["GameState"]
        state["MetaUpgradeState"]["FutureCard"] = {"Level": "opaque-v1", "Unlocked": 2.5,
                                                "Unknown": "preserve"}
        self.install(fixture)
        unknown = {row["id"]: row for row in self.query(domain="progression", language="en", limit=200)["items"]}
        assert "card:FutureCard:Equipped" not in unknown, "unknown metadata invented an absent field"
        assert unknown["card:FutureCard:Level"]["valueType"] == "string"
        assert unknown["card:FutureCard:Unlocked"]["valueType"] == "number"
        assert unknown["card:FutureCard:Level"]["warning"], "unknown impact warning missing"
        self.stage("card:FutureCard:Level", "set", "opaque-v2")
        self.stage("card:FutureCard:Unlocked", "set", -1.25)
        self.apply()
        state = self.saved()["GameState"]
        assert state["MetaUpgradeState"]["FutureCard"]["Level"] == "opaque-v2"
        assert state["MetaUpgradeState"]["FutureCard"]["Unlocked"] == -1.25
        assert state["MetaUpgradeState"]["FutureCard"].get("Equipped") is None
        assert state.get("MetaUpgradeCostCache") is None, "unknown metadata invented derived state"

    def test_familiar_lua_truth_is_not_weapon_key_membership(self):
        # Familiar purchases use Lua truth, unlike weapon upgrade key counting.
        # A stored false membership must not hide an explicit first-rank purchase.
        for membership, before, desired in ((False, 0, 1), (0, 1, 2), ("", 1, 2)):
            fixture = baseline()
            fixture["GameState"]["FamiliarsUnlocked"] = {"FrogFamiliar": True}
            fixture["GameState"]["FamiliarUpgrades"] = {
                "FrogHealthBonus": membership, "FutureFamiliarUpgrade": "preserve"}
            self.install(fixture)
            row = next(row for row in self.query(domain="weapons", limit=200)["items"]
                       if row["id"] == "familiarUpgrade:FrogHealthBonus")
            assert row["value"] == before, (membership, row["value"])
            assert self.stage(row["id"], "set", desired)["actionCount"] == 1
            self.apply()
            saved = self.saved()
            assert saved["GameState"]["FamiliarUpgrades"]["FrogHealthBonus"] is True
            assert saved["GameState"]["FamiliarUpgrades"]["FutureFamiliarUpgrade"] == "preserve"
            assert saved["CurrentRun"]["Sentinel"] == "unchanged"
            self.reopen()
            row = next(row for row in self.query(domain="weapons", limit=200)["items"]
                       if row["id"] == "familiarUpgrade:FrogHealthBonus")
            assert row["value"] == desired


def exercise(worker):
    ArcanaEquipment.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(ArcanaEquipment))
    assert result.wasSuccessful()
    print("hades2_native_arcana_automatic_grid_and_equipment_ok", flush=True)
