"""Permanent Hades II progression uses independent fields, linked owners and physical Save writes."""
from copy import deepcopy
import unittest

from fixtures.hades2_journey_reader import Table, read_save
from fixtures.hades2_save import lua_roots, save_bytes
from hades2_raw_corpus import _check_lua_edit, literal_lz4, unpack_lz4
from fixtures.hades2_save_case import Refused, SwiftSaveCase


class PermanentProgression(SwiftSaveCase):
    def setUp(self):
        self.start()
        labels = {
            "en": {"FrogFamiliar": "Frinos", "FrogHealthBonus": "Life Bond",
                   "ToolPickaxe": "Crescent Pick", "ChanneledCast": "The Sorceress"},
            "zh-CN": {"FrogFamiliar": "弗利诺斯", "FrogHealthBonus": "生命纽带",
                      "ToolPickaxe": "月牙镐", "ChanneledCast": "女术士"},
        }
        text = self.path.parents[1] / "native-game/Contents/Resources/Content/Game/Text"
        for language, names in labels.items():
            (text / f"Journey.{language}.sjson").write_text("\n".join(
                f'{{ Id = "{key}" DisplayName = "{value}" }}' for key, value in names.items()))
        state = {
            "Resources": {"FamiliarPoints": 9}, "GameplayTime": 1.0, "TotalTime": 2.0, "TotalRequiredEnemyKills": 0,
            "WeaponsUnlocked": {"WeaponStaffSwing": True, "ToolPickaxe": True},
            "WorldUpgrades": {"ToolPickaxe": True, "FutureUpgrade": True},
            "WorldUpgradesAdded": {"ToolPickaxe": True, "FutureUpgrade": True}, "LastWeaponUpgradeName": {},
            "FamiliarsUnlocked": {"RavenFamiliar": True}, "EquippedFamiliar": "RavenFamiliar",
            "FamiliarUpgrades": {"FutureFamiliarUpgrade": True},
            "MetaUpgradeState": {"ChanneledCast": {"Unlocked": True, "Level": 2, "Equipped": True}},
            "MetaUpgradeUnlockedCountCache": 1, "MetaUpgradeMaxLevelCountCache": 0, "MetaUpgradeCostCache": 1,
        }
        current = {"UnchangedRuntimeOwner": {"Familiar": "RavenFamiliar"}}
        self.install({"GameState": state, "CurrentRun": current})

    def reopen(self):
        if self.own:
            self.call("close")
            self.own = {}
        super().reopen()

    def install(self, root):
        self.path.write_bytes(save_bytes([root], timestamp=1))
        self.reopen()

    def entity(self, identity, search):
        page = self.query(domain="entities", scope="growth", search=search, language="en", limit=200)
        return next(item for item in page["entities"] if item["id"] == identity)

    def query(self, **params):
        return self.call("query", **({"limit": 200} | params))

    def refuse_stage(self, entry, value, presentation="invalidMutation"):
        with self.assertRaises(Refused) as refusal:
            self.stage(entry, "set", value)
        error = refusal.exception.error
        assert (error["code"], error["presentation"]) == (
            "invalid_request", "hades2.saveEditor.error." + presentation), error

    def test_permanent_fields_and_linked_owners(self):
        original = self.path.read_bytes()
        sibling = self.path.with_name("Profile2.sav")
        untouched = sibling.read_bytes()
        frog = self.entity("familiar:FrogFamiliar", "Frinos")
        fields = {row["id"]: row for row in frog["items"]}
        assert "familiarUpgrade:FrogHealthBonus" in fields, "native Familiar upgrade rank is missing"
        assert fields["familiarUpgrade:FrogHealthBonus"]["value"] == 0
        assert fields["familiarUpgrade:FrogHealthBonus"]["constraints"] == {"min": 0, "max": 3, "integer": True}
        assert fields["familiarUpgrade:FrogHealthBonus"]["name"] == "Life Bond · Purchased rank"
        assert fields["familiarSelected:FrogFamiliar"]["value"] is False
        assert "familiarSelection" not in fields, "entity repeats the global selection action"
        chinese = self.query(domain="entities", scope="growth", search="生命纽带", language="zh-CN")
        assert chinese["entities"][0]["name"] == "弗利诺斯"
        tool = self.entity("tool:ToolPickaxe", "Crescent Pick")
        access = next(row for row in tool["items"] if row["id"] == "toolSelection:ToolPickaxe")
        assert access["value"] is True and access["editable"] is False
        assert access["blockReasonCode"] == "noIndependentToolSelection"
        card = self.entity("arcana:ChanneledCast", "The Sorceress")
        equipped = next(row for row in card["items"] if row["id"] == "card:ChanneledCast:Equipped")
        assert equipped["value"] is True and equipped["editable"] is True

        self.stage("familiarUpgrade:FrogHealthBonus", "set", 3)
        self.stage("familiarSelected:FrogFamiliar", "set", True)
        self.stage("tool:ToolPickaxe", "set", 2)
        self.stage("card:ChanneledCast:Level", "set", 3)
        assert self.path.read_bytes() == original, "staging wrote the pinned Save"
        review = self.review()
        assert "linked:familiar:FrogFamiliar" in {row["id"] for row in review["changes"]}
        assert "linked:familiarSelection" not in {row["id"] for row in review["changes"]}
        assert next(row for row in review["changes"]
                    if row["id"] == "linked:arcanaCache:MetaUpgradeMaxLevelCountCache")["after"] == 1
        first = self.apply()
        backup = self.path.parents[1] / "data/saves/snapshots" / first["previousSnapshotId"] / "files/main/Profile1.sav"
        assert backup.read_bytes() == original
        installed = read_save(self.path).roots[0]
        saved = installed["GameState"]
        for key in ("FrogHealthBonus", "FrogHealthBonus2", "FrogHealthBonus3"):
            for field in ("FamiliarUpgrades", "WorldUpgrades", "WorldUpgradesAdded"):
                assert saved[field][key] is True
        assert saved["FamiliarsUnlocked"]["FrogFamiliar"] is True
        assert saved["EquippedFamiliar"] == "FrogFamiliar"
        assert saved["WeaponsUnlocked"]["ToolPickaxe2"] is True
        assert saved["MetaUpgradeState"]["ChanneledCast"]["Level"] == 3
        assert saved["MetaUpgradeUnlockedCountCache"] == 1
        assert saved["MetaUpgradeMaxLevelCountCache"] == 1, "Arcana purchase left native progress cache stale"
        assert saved["MetaUpgradeCostCache"] == 1
        assert saved["FamiliarUpgrades"]["FutureFamiliarUpgrade"] is True
        assert installed["CurrentRun"]["UnchangedRuntimeOwner"]["Familiar"] == "RavenFamiliar"

        self.reopen()
        self.stage("familiarUpgrade:FrogHealthBonus", "set", 1)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved["FamiliarUpgrades"].get("FrogHealthBonus2") is None
        assert saved["WorldUpgrades"].get("FrogHealthBonus3") is None
        assert saved["WorldUpgradesAdded"]["FrogHealthBonus3"] is True, "downgrade erased purchase history"

        self.reopen()
        self.stage("familiar:FrogFamiliar", "set", False)
        effects = {row["id"] for row in self.review()["changes"]}
        assert "linked:familiarUpgrade:FrogHealthBonus" in effects
        assert "linked:familiarSelection" in effects
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved.get("EquippedFamiliar") is None
        assert saved["FamiliarUpgrades"].get("FrogHealthBonus") is None
        assert saved["WorldUpgradesAdded"]["FrogHealthBonus"] is True
        assert saved["FamiliarUpgrades"]["FutureFamiliarUpgrade"] is True

        self.reopen()
        self.refuse_stage("familiarUpgrade:FrogHealthBonus", 4)
        self.stage("familiarSelected:FrogFamiliar", "set", True)
        assert "linked:familiar:FrogFamiliar" in {row["id"] for row in self.review()["changes"]}
        self.cancel()
        self.refuse_stage("toolSelection:ToolPickaxe", False)
        self.stage("card:ChanneledCast:Equipped", "set", False)
        assert self.review()["actionCount"] == 1
        self.cancel()
        assert self.review()["actionCount"] == 0
        discovery = self.query(domain="discover", search="FutureFamiliarUpgrade", language="en")
        assert discovery["items"] and all(row["editable"] and "set" in row["mutationKinds"]
                                          for row in discovery["items"])
        future = next(row for row in discovery["items"]
                      if row["path"] == ["GameState", "FamiliarUpgrades", "FutureFamiliarUpgrade"])
        self.stage(future["id"], "set", False)
        self.apply()
        assert read_save(self.path).roots[0]["GameState"]["FamiliarUpgrades"]["FutureFamiliarUpgrade"] is False

        # Every variant below starts with this same independently decoded,
        # byte-verified Lua baseline. Only its deliberately modified fields differ.
        checkpoint = self.path.read_bytes()
        def editable(value):
            return {k: editable(v) for k, v in value.pairs} if isinstance(value, Table) else value
        baseline = editable(read_save(self.path).roots[0])
        lua = lua_roots([baseline])
        header = save_bytes([baseline], timestamp=1)[8:-(4 + len(literal_lz4(lua)))]
        _check_lua_edit(checkpoint, header, lua, decompress=unpack_lz4)

        # Manual revocation now owns the native automatic equipment recomputation.
        root = deepcopy(baseline)
        root["GameState"]["MetaUpgradeState"]["MaxHealthPerRoom"] = {
            "Unlocked": True, "Level": 1, "Equipped": True,
        }
        self.install(root)
        card_rows = {row["id"]: row for row in self.query(domain="progression")["items"]}
        assert all(card_rows[identity]["editable"] for identity in (
            "card:ChanneledCast:Unlocked", "card:MaxHealthPerRoom:Unlocked",
            "card:ChanneledCast:Equipped", "card:MaxHealthPerRoom:Equipped",
        ))
        self.stage("card:ChanneledCast:Unlocked", "set", False)
        effects = {row["id"]: row for row in self.review()["changes"]}
        assert effects["linked:card:MaxHealthPerRoom:Equipped"]["after"] is False

        # Native known-card caches are rebuilt; opaque card records are preserved.
        root = deepcopy(baseline)
        owner = root["GameState"]
        owner["MetaUpgradeState"]["FutureCard"] = {"Level": 19, "Equipped": True}
        owner["MetaUpgradeUnlockedCountCache"] = 7
        owner["MetaUpgradeMaxLevelCountCache"] = 9
        owner["MetaUpgradeCostCache"] = 11
        self.install(root)
        self.stage("card:ChanneledCast:Unlocked", "set", False)
        effects = {row["rawId"]: row for row in self.review()["changes"]
                   if row["id"].startswith("linked:arcanaCache:")}
        layout_effect = effects.pop("MetaUpgradeCardLayout")
        assert layout_effect["before"] is None
        layout = layout_effect["after"]
        assert layout["luaType"] == "table" and layout["arraySize"] == 5
        assert len(layout["entries"]) == 5
        assert all(len(entry["value"]["entries"]) == 5 for entry in layout["entries"])
        assert {key: row["after"] for key, row in effects.items()} == {
            "MetaUpgradeUnlockedCountCache": 0,
            "MetaUpgradeMaxLevelCountCache": 0,
            "MetaUpgradeCostCache": 0,
        }
        unchanged = read_save(self.path).roots[0]["GameState"]
        assert unchanged["MetaUpgradeState"]["FutureCard"]["Level"] == 19
        assert unchanged["MetaUpgradeMaxLevelCountCache"] == 9
        for cache in tuple(effects):
            owner.pop(cache, None)
        self.install(root)
        self.stage("card:ChanneledCast:Level", "set", 2)
        assert any(row["id"] == "linked:arcanaCache:MetaUpgradeMaxLevelCountCache"
                   and row["after"] == 0 for row in self.review()["changes"])

        for case in ("malformed", "duplicate", "underflow"):
            root = deepcopy(baseline)
            owner = root["GameState"]
            if case == "malformed":
                owner["MetaUpgradeMaxLevelCountCache"] = "one"
            elif case == "duplicate":
                root["GameState"] = [*owner.items(), ("MetaUpgradeMaxLevelCountCache", 2)]
            else:
                owner["MetaUpgradeMaxLevelCountCache"] = 0
            self.install(root)
            row = next(row for row in self.query(domain="progression")["items"]
                       if row["id"] == "card:ChanneledCast:Level")
            if case == "duplicate":
                assert row["editable"] is False
                assert row["blockReasonCode"] == "ambiguousOwner"
                self.refuse_stage("card:ChanneledCast:Level", 2)
            else:
                assert row["editable"] is True
                self.stage("card:ChanneledCast:Level", "set", 2)
                cache_effects = [effect for effect in self.review()["changes"]
                                 if effect["id"] == "linked:arcanaCache:MetaUpgradeMaxLevelCountCache"]
                assert cache_effects[0]["after"] == 0 if case == "malformed" else not cache_effects

        # Each linked owner must be uniquely typed, contiguous and consistent.
        # Unknown upgrades remain untouched while unsafe known records are inspectable.
        for case in ("missing", "malformed", "gap", "mirror", "duplicate"):
            root = deepcopy(baseline)
            owner = root["GameState"]
            owner["FamiliarsUnlocked"]["FrogFamiliar"] = True
            if case == "missing":
                owner.pop("FamiliarUpgrades", None)
            elif case == "malformed":
                owner["FamiliarUpgrades"] = True
            elif case == "gap":
                owner["FamiliarUpgrades"]["FrogHealthBonus2"] = True
                owner["WorldUpgrades"]["FrogHealthBonus2"] = True
            elif case == "mirror":
                owner["FamiliarUpgrades"]["FrogHealthBonus"] = True
            else:
                owner["FamiliarUpgrades"] = [
                    ("FrogHealthBonus", True), ("FrogHealthBonus", False),
                ]
            self.install(root)
            row = next(row for row in self.query(domain="weapons", language="en")["items"]
                       if row["id"] == "familiarUpgrade:FrogHealthBonus")
            if case in ("missing", "gap", "mirror"):
                assert row["editable"] is True, case
                self.stage("familiarUpgrade:FrogHealthBonus", "set", 3)
                assert self.review()["actionCount"] == 1
                if case == "missing":
                    discovered = next(row for row in self.query(
                        domain="discover", search="FrogHealthBonus", language="en"
                    )["items"] if row["id"] == "familiarUpgrade:FrogHealthBonus")
                    assert discovered["reasonCode"] == "editableAbsent"
            else:
                assert row["editable"] is False, case
                assert row["mutationKinds"] == []
                assert row["blockReasonCode"] == ("ambiguousOwner" if case == "duplicate"
                                                    else "familiarUpgradeOwnerUnsupported")
                self.refuse_stage("familiarUpgrade:FrogHealthBonus", 3)
                assert self.review()["actionCount"] == 0

        # A staged batch is a set of intents: rank acquisition and parent revocation
        # must report the same contradiction regardless of the click order.
        for actions in (
            (("familiarUpgrade:FrogHealthBonus", 3), ("familiar:FrogFamiliar", False)),
            (("familiar:FrogFamiliar", False), ("familiarUpgrade:FrogHealthBonus", 3)),
        ):
            root = deepcopy(baseline)
            root["GameState"]["FamiliarsUnlocked"]["FrogFamiliar"] = True
            self.install(root)
            self.stage(actions[0][0], "set", actions[0][1])
            self.refuse_stage(actions[1][0], actions[1][1], "equipmentChangesConflict")
            assert self.review()["actionCount"] == 1

        # Saved Familiar linkage can make a tool available without a purchased tool.
        root = deepcopy(baseline)
        root["GameState"]["WeaponsUnlocked"].pop("ToolPickaxe", None)
        root["GameState"]["WeaponsUnlocked"].pop("ToolPickaxe2", None)
        root["GameState"]["EquippedFamiliar"] = "RavenFamiliar"
        self.install(root)
        tool_rows = {row["id"]: row for row in self.entity("tool:ToolPickaxe", "Crescent Pick")["items"]}
        assert tool_rows["tool:ToolPickaxe"]["value"] == 0
        assert tool_rows["toolSelection:ToolPickaxe"]["value"] is True
        root["GameState"].pop("EquippedFamiliar", None)
        self.install(root)
        assert next(row for row in self.query(domain="weapons")["items"]
                    if row["id"] == "toolSelection:ToolPickaxe")["value"] is False

        self.path.write_bytes(checkpoint)
        # Removing current ownership cannot erase the native ever-purchased owner.
        # The shop uses that history to distinguish already purchased records.
        self.reopen()
        self.stage("tool:ToolPickaxe", "set", 1)
        change = next(row for row in self.review()["changes"] if row["id"] == "tool:ToolPickaxe")
        assert change["before"] == 2 and change["after"] == 1
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved["WeaponsUnlocked"].get("ToolPickaxe2") is None
        assert saved["WorldUpgrades"].get("ToolPickaxe2") is None
        assert saved["WorldUpgradesAdded"].get("ToolPickaxe2") is True, "tool downgrade erased purchase history"
        self.reopen()
        self.stage("tool:ToolPickaxe", "set", 0)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        for key in ("ToolPickaxe", "ToolPickaxe2"):
            assert saved["WeaponsUnlocked"].get(key) is None
            assert saved["WorldUpgrades"].get(key) is None
            assert saved["WorldUpgradesAdded"][key] is True

        # The same owner policy covers ordinary and free-aspect tiers, explicit
        # aspect revocation and parent weapon teardown, including review effects.
        self.reopen()
        self.stage("aspect:DaggerBlockAspect", "set", 5)
        assert "linked:weapon:WeaponDagger" in {row["id"] for row in self.review()["changes"]}
        self.apply()
        self.reopen()
        self.stage("aspectSelection:WeaponDagger", "setEnum", "DaggerBlockAspect")
        self.stage("aspect:DaggerBlockAspect", "set", 2)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        for key in ("DaggerBlockAspect3", "DaggerBlockAspect4", "DaggerBlockAspect5"):
            assert saved["WeaponsUnlocked"].get(key) is None
            assert saved["WorldUpgrades"].get(key) is None
            assert saved["WorldUpgradesAdded"][key] is True
        self.reopen()
        self.stage("aspect:DaggerBlockAspect", "set", 0)
        assert "linked:aspectSelection:WeaponDagger" in {row["id"] for row in self.review()["changes"]}
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved["LastWeaponUpgradeName"].get("WeaponDagger") is None
        assert saved["WorldUpgradesAdded"]["DaggerBlockAspect"] is True
        self.reopen()
        self.stage("aspect:DaggerBackstabAspect", "set", 5)
        self.apply()
        self.reopen()
        self.stage("weapon:WeaponDagger", "set", False)
        assert "linked:aspect:DaggerBackstabAspect" in {row["id"] for row in self.review()["changes"]}
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved["WeaponsUnlocked"].get("WeaponDagger") is None
        assert saved["WorldUpgrades"].get("WeaponDagger") is None
        assert saved["WorldUpgradesAdded"]["WeaponDagger"] is True
        for tier in range(2, 6):
            key = "DaggerBackstabAspect" + str(tier)
            assert saved["WeaponsUnlocked"].get(key) is None
            assert saved["WorldUpgrades"].get(key) is None
            assert saved["WorldUpgradesAdded"][key] is True
        for owner in ("WorldUpgrades", "WorldUpgradesAdded"):
            assert saved[owner]["FutureUpgrade"] is True

        # The safe manual-card revocation path updates all observed native caches
        # through Stage -> review -> Apply -> reopen, including its linked reset.
        self.reopen()
        self.stage("card:ChanneledCast:Unlocked", "set", False)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved["MetaUpgradeState"]["ChanneledCast"]["Level"] == 1
        assert saved["MetaUpgradeState"]["ChanneledCast"].get("Equipped") is None
        assert all(saved[cache] == 0 for cache in (
            "MetaUpgradeUnlockedCountCache", "MetaUpgradeMaxLevelCountCache", "MetaUpgradeCostCache",
        ))
        assert sibling.read_bytes() == untouched


def exercise(worker):
    PermanentProgression.worker = worker
    case = PermanentProgression("test_permanent_fields_and_linked_owners")
    result = unittest.TextTestRunner().run(unittest.TestSuite([case]))
    assert result.wasSuccessful()
    print("hades2_native_permanent_progression_linked_owners_ok", flush=True)
