"""Independent Hades II workspace receipts and exact save-slot effects."""
from hashlib import sha256
import os
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase


def state(**updates):
    return {
        "Resources": {"MetaCurrency": 123},
        "GameplayTime": 123.5, "TotalTime": 456.25, "TotalRequiredEnemyKills": 789,
        "UnknownFutureField": {"KeepMe": "yes"},
    } | updates


def image(game, run=None, *, timestamp=100, version=18):
    return save_bytes([{"GameState": game, "CurrentRun": run or {}}],
                      timestamp=timestamp, version=version, progress=(12, 34, 5, 20, 7))


class Workspace(SwiftSaveCase):
    def setUp(self):
        self.start(kind="record")
        self.base = self.path.parents[1]
        self.sibling = self.path.with_name("Profile2.sav")
        self.untouched = self.sibling.read_bytes()

    def tearDown(self):
        assert self.sibling.read_bytes() == self.untouched

    def open(self, **params):
        if self.own:
            self.call("close")
            self.own = {}
        opened = self.call("open", **params)
        self.own = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}
        return opened

    def install(self, game, run=None, **params):
        self.path.write_bytes(image(game, run, **params))
        return self.open()

    def query(self, domain, **params):
        return self.call("query", domain=domain, **({"limit": 200} | params))

    def saved(self):
        return read_save(self.path).roots[0]["GameState"]

    def test_live_inventory_rotation_and_nanosecond_selection(self):
        def selection(name):
            return {"rootId": "main", "relativePath": name}
        def selected(name):
            inventory = self.call("inventory")
            assert inventory["defaultSource"] == selection(name)
            opened = self.open()
            assert opened["profile"] == "Profile1" and opened["relativePath"] == name
            assert opened["target"] == selection(name)
            assert opened["sourceSHA256"] == sha256(self.path.with_name(name).read_bytes()).hexdigest()
        self.path.write_bytes(image(state()))
        temp = self.path.with_name("Profile1_Temp.sav")
        marker = self.path.with_name("Profile1.v.sav")
        selected(self.path.name)
        temp.write_bytes(image(state(), timestamp=200))
        selected(self.path.name)
        marker.write_bytes(b"validation-marker")
        now = 1_700_000_000_000_000_000
        os.utime(self.path, ns=(now, now))
        for offset, choice in ((-1, self.path.name), (0, self.path.name), (1, temp.name)):
            os.utime(marker, ns=(now + offset, now + offset))
            selected(choice)
        marker.unlink()
        # The ordinary slot remains readable when the other published candidate rotates.
        temp.write_bytes(b"incomplete slot")
        inventory = self.call("inventory")
        assert {row["relativePath"] for row in inventory["sources"]} == {self.path.name, self.sibling.name}
        assert inventory["defaultSource"] == selection(self.path.name)
        assert [issue["relativePath"] for issue in inventory["sourceIssues"]] == [temp.name]
        issue = inventory["sourceIssues"][0]
        with self.assertRaises(Refused) as incomplete:
            self.open(source=selection(temp.name))
        assert incomplete.exception.error["presentation"] == issue["presentation"]
        temp.unlink()
        with self.assertRaises(Refused) as gone:
            self.open(source=selection(temp.name))
        assert gone.exception.error["code"] == "save_not_found"
        assert self.open(source=selection(self.path.name))["relativePath"] == self.path.name

    def test_paging_typed_actions_and_sparse_ownership(self):
        extras = {f"Item{n:04d}": n for n in range(1500)}
        self.install(state(Resources={"MetaCurrency": 123, "GiftPoints": 9, "CardUpgradePoints": 7, "UnmodeledCurrency": 6},
                           UnknownFutureField=extras))
        original = self.path.read_bytes()
        resources = self.query("resources", search="Points", limit=2)
        assert resources["domain"] == "resources" and resources["total"] >= 2 and len(resources["items"]) == 2
        bounded = {"min": 0, "max": 9_007_199_254_740_991, "integer": True}
        for row in resources["items"]:
            assert row["editable"] and row["mutationKinds"] == ["set"] and row["valueType"] == "integer"
            assert row["constraints"] == bounded
        regular = {row["rawId"]: row for row in self.query("resources")["items"]}
        assert regular["CardUpgradePoints"]["value"] == 7 and regular["GiftPoints"]["value"] == 9
        assert "Money" not in regular and "resource:UnmodeledCurrency" not in {row["id"] for row in regular.values()}
        resource_search = self.query("entities", scope="resources", search="UnmodeledCurrency")
        assert resource_search["total"] == 1
        resource, = resource_search["entities"]
        unknown_resource, = resource["items"]
        path = ["GameState", "Resources", "UnmodeledCurrency"]
        discovery = self.query("discover", search="UnmodeledCurrency")["items"]
        unknown_discovery = next(row for row in discovery if row.get("path") == path)
        for unknown in (unknown_resource, unknown_discovery):
            assert unknown["path"] == path
            assert unknown["domain"] == "advanced" and unknown["editable"] and unknown["warning"]
        stats = {row["rawId"]: row for row in self.query("playerStats")["items"]}
        assert set(stats) == {"GameplayTime", "TotalTime", "TotalRequiredEnemyKills"}
        assert (stats["GameplayTime"]["value"], stats["TotalTime"]["value"], stats["TotalRequiredEnemyKills"]["value"]) == (123.5, 456.25, 789)
        assert stats["GameplayTime"]["valueType"] == "number" and stats["GameplayTime"]["constraints"] == {"min": 0, "integer": False}
        assert stats["TotalRequiredEnemyKills"]["valueType"] == "integer" and stats["TotalRequiredEnemyKills"]["constraints"] == bounded
        assert all(row["editable"] and row["mutationKinds"] == ["set"] for row in stats.values())
        page = self.query("advanced", path=["GameState", "UnknownFutureField"], offset=100, limit=25)
        assert page["total"] == 1500 and [row["rawId"] for row in page["items"]] == [f"Item{n:04d}" for n in range(100, 125)]
        assert all(row["editable"] and row["mutationKinds"] == ["set", "unset"] and
                   row["path"][:2] == ["GameState", "UnknownFutureField"] for row in page["items"])

        ordered = [("resource:MetaCurrency", "resources", "MetaCurrency", 123, 500),
                   ("resource:GiftPoints", "resources", "GiftPoints", 9, 20),
                   ("playerStat:GameplayTime", "playerStats", "GameplayTime", 123.5, 900.5)]
        for identity, _, _, _, value in ordered:
            self.stage(identity, "set", value)
        assert self.path.read_bytes() == original
        changes = self.review()["changes"]
        assert [(r["id"], r["domain"], r["rawId"], r["before"], r["after"]) for r in changes] == ordered
        assert all(row["operation"] == "set" for row in changes)
        self.cancel()
        assert self.review()["actionCount"] == 0
        for identity, op, value in (
            ("resource:Money", "set", 123), ("resource:UnmodeledCurrency", "set", 500),
            ("resource:MetaCurrency", "set", -1), ("resource:MetaCurrency", "set", 2**53),
            ("resource:MetaCurrency", "set", 1.5), ("resource:MetaCurrency", "unset", None),
            ("playerStat:GameplayTime", "set", -1), ("playerStat:TotalRequiredEnemyKills", "set", 1.5),
            ("playerStat:TotalRequiredEnemyKills", "set", 2**53), ("playerStat:GameplayTime", "unset", None),
            ("playerStat:UnknownCounter", "set", 1), ("advanced:GameState/UnknownFutureField/Item0000", "set", 9),
        ):
            with self.assertRaises(Refused, msg=identity):
                self.stage(identity, op, value)
        # Infinity is not a JSON number, and does not produce a worker reply.
        with self.assertRaisesRegex(RuntimeError, "Out of range float values"):
            self.stage("playerStat:GameplayTime", "set", float("inf"))
        assert self.review()["count"] == 0 and self.path.read_bytes() == original
        self.install(state(Resources={"MetaCurrency": 1, "UnmodeledCurrency": 11}))
        dream, = [row for row in self.query("resources")["items"] if row["id"] == "resource:DreamPoints"]
        assert dream["value"] == 0 and dream["editable"]
        assert self.stage(dream["id"], "set", 7)["changes"][0]["before"] == 0
        self.apply()
        assert self.saved()["Resources"]["DreamPoints"] == 7 and self.saved()["Resources"]["UnmodeledCurrency"] == 11

    def test_pinned_layout_independent_snapshot_and_explicit_target(self):
        original = state(Resources={"MetaCurrency": 123, "GiftPoints": 9}, UnknownFutureField={"KeepMe": "A"})
        pinned = image(original, version=17)
        opened = self.install(original, version=17)
        assert opened["sourceSHA256"] == sha256(pinned).hexdigest()
        self.stage("resource:MetaCurrency", "set", 500)
        self.stage("playerStat:GameplayTime", "set", 900.5)
        external = image(state(Resources={"MetaCurrency": 777, "GiftPoints": 88}, GameplayTime=3333,
                               UnknownFutureField={"KeepMe": "B"}), timestamp=300)
        self.path.write_bytes(external)
        (self.base / ".target-running").touch()
        receipt = self.apply()
        assert receipt["hot"] and receipt["applied"] and not receipt["runtimeReloaded"] and receipt["changeCount"] == 2
        assert self.review()["actionCount"] == 0
        installed = read_save(self.path)
        saved = installed.roots[0]["GameState"]
        assert installed.header["game_version"] == 17 and installed.timestamp == 100
        assert (saved["Resources"]["MetaCurrency"], saved["Resources"]["GiftPoints"], saved["GameplayTime"],
                saved["UnknownFutureField"]["KeepMe"]) == (500, 9, 900.5, "A")
        backup = self.base / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main/Profile1.sav"
        assert backup.read_bytes() == external
        # Selecting the backed-up source must never default its write target or change the backing snapshot.
        latest = self.path.read_bytes()
        key = {"rootId": "main", "relativePath": self.path.name}
        snapshot = self.open(source=key, snapshotId=receipt["previousSnapshotId"])
        assert snapshot["source"]["kind"] == "managedBackup" and snapshot["target"] is None
        assert snapshot["sourceSHA256"] == sha256(external).hexdigest()
        old = next(row for row in self.query("resources")["items"] if row["id"] == "resource:MetaCurrency")
        assert old["value"] == 777
        self.stage("resource:MetaCurrency", "set", 888)
        with self.assertRaises(Refused):
            self.apply()
        assert self.review()["count"] == 1 and self.path.read_bytes() == latest and backup.read_bytes() == external
        self.call("target", target=key)
        assert self.apply()["verified"] and backup.read_bytes() == external
        installed = read_save(self.path)
        assert installed.header["game_version"] == 18 and installed.roots[0]["GameState"]["Resources"]["MetaCurrency"] == 888
        assert installed.roots[0]["GameState"]["UnknownFutureField"]["KeepMe"] == "B"


    def test_narrative_batch_with_six_independent_physical_owners(self):
        scene, quest = "HecatePostTrueEnding01", "QuestHelpOdysseus"
        game = state(Flags={"HasShuffledMusicPlayer": True, "UnsupportedHiddenFlag": True},
                     TextLinesRecord={scene: True, "GiftLine": True}, TextLinesChoiceRecord={scene: "ChoiceA"},
                     GiftTextLinesOrderRecord={"Hecate": [(1, "GiftLine")]},
                     QuestStatus={quest: "Unlocked", "QuestHelpDora": "CashedOut", "QuestA": "Unlocked"},
                     QuestsCompleted={"QuestHelpDora": True}, RunHistory={1: {"Keep": 99}})
        run = {"TextLinesRecord": {scene: True}, "HubTextLinesRecord": {scene: True},
               "TextLinesChoiceRecord": {scene: "ChoiceA"}, "CurrentRoom": {"TextLinesRecord": {scene: True}}}
        self.install(game, run)
        flag, = self.query("flags", search="HasPinnedAnyBoon")["items"]
        assert flag["value"] is None and flag["group"] == "Tutorial and presentation records"
        dialogue = self.query("dialogue", language="zh-CN")["items"]
        assert {r["rawId"] for r in dialogue} == {scene, "GiftLine"}
        assert next(r for r in dialogue if r["rawId"] == "GiftLine")["editable"]
        quests = {r["id"]: r for r in self.query("progression")["items"] if r["id"].startswith("quest:")}
        assert set(quests) == {"quest:" + quest, "quest:QuestHelpDora"}
        assert quests["quest:" + quest]["choices"] == ["Unrecorded", "Unlocked", "Complete", "CashedOut"]
        assert quests["quest:QuestHelpDora"]["editable"]
        for identity, op, value in (("dialogueReset:GiftLine", "set", False), ("quest:" + quest, "set", "Complete"),
                                    ("flag:HasPinnedAnyBoon", "set", 1)):
            with self.assertRaises(Refused):
                self.stage(identity, op, value)
        self.stage("flag:HasPinnedAnyBoon", "set", True)
        self.stage("flag:HasShuffledMusicPlayer", "set", False)
        self.stage("dialogueReset:" + scene, "set", False)
        review = self.stage("quest:" + quest, "setEnum", "Complete")
        assert review["actionCount"] == 4 and review["physicalChangeCount"] == 10
        ids = {"linked:quest:" + quest, "linked:dialogue:" + scene}
        ids.update("linked:dialogue:CurrentRun." + owner + ":" + scene for owner in (
            "TextLinesRecord", "HubTextLinesRecord", "TextLinesChoiceRecord", "CurrentRoom.TextLinesRecord"))
        assert {r["id"] for r in review["changes"] if r["id"].startswith("linked:")} == ids
        self.apply()
        root = read_save(self.path).roots[0]
        g, r = root["GameState"], root["CurrentRun"]
        assert g["Flags"]["HasPinnedAnyBoon"] is True and g["Flags"]["HasShuffledMusicPlayer"] is False
        assert g["Flags"]["UnsupportedHiddenFlag"] is True and g["TextLinesRecord"]["GiftLine"] is True
        for table in (g["TextLinesRecord"], g["TextLinesChoiceRecord"], r["TextLinesRecord"],
                      r["HubTextLinesRecord"], r["TextLinesChoiceRecord"], r["CurrentRoom"]["TextLinesRecord"]):
            assert scene not in table
        assert g["QuestStatus"][quest] == "Complete" and g["QuestsCompleted"][quest] is True
        assert g["QuestStatus"]["QuestHelpDora"] == "CashedOut" and g["QuestsCompleted"]["QuestHelpDora"] is True
        assert g["QuestStatus"]["QuestA"] == "Unlocked" and g["RunHistory"][1]["Keep"] == 99
        assert g["UnknownFutureField"]["KeepMe"] == "yes"
        undo = self.stage("quest:" + quest, "setEnum", "Unlocked")
        assert "linked:quest:" + quest in {r["id"] for r in undo["changes"]}
        self.apply()
        g = self.saved()
        assert g["QuestStatus"][quest] == "Unlocked" and quest not in g["QuestsCompleted"]
        assert g["QuestsCompleted"]["QuestHelpDora"] is True
        with self.assertRaises(Refused):
            self.stage("quest:QuestA", "setEnum", "Complete")

    def test_ambiguous_or_unverified_owners_never_replace_the_valid_basket(self):
        scene = "HecatePostTrueEnding01"
        game = state(TextLinesRecord={scene: True}, TextLinesChoiceRecord={scene: "ChoiceA"},
                     GiftTextLinesOrderRecord={"Hecate": {}})
        self.install(game)
        self.stage("resource:MetaCurrency", "set", 500)
        previous = self.stage("dialogueReset:" + scene, "set", False)
        original = self.path.read_bytes()
        evidence = self.base / "native-game/Contents/Resources/Content/Scripts/StoryResetData.lua"
        verified = evidence.read_bytes()
        evidence.write_bytes(b"StoryResetData={TextLines={}}")
        for action in (self.review, self.apply):
            with self.assertRaises(Refused):
                action()
        assert self.path.read_bytes() == original
        evidence.write_bytes(verified)
        assert self.review() == previous and previous["actionCount"] == 2
        for invalid in ({"TextLinesChoiceRecord": [(scene, "ChoiceA"), (scene, "ChoiceB")]},
                        {"GiftTextLinesOrderRecord": "invalid"}):
            self.install(game | invalid)
            original = self.path.read_bytes()
            surviving = self.stage("resource:MetaCurrency", "set", 500)
            if "TextLinesChoiceRecord" in invalid:
                duplicate, = [r for r in self.query("dialogue")["items"] if r["id"] == "dialogueChoice:" + scene]
                assert duplicate["editable"] is False
            with self.assertRaises(Refused):
                self.stage("dialogueReset:" + scene, "set", False)
            assert self.review() == surviving and self.path.read_bytes() == original
        self.install(state(QuestStatus={"QuestHelpOdysseus": "Unlocked"}, QuestsCompleted={"QuestHelpOdysseus": 3}))
        with self.assertRaises(Refused):
            self.stage("quest:QuestHelpOdysseus", "setEnum", "Complete")
        assert self.review()["actionCount"] == 0
        assert self.stage("resource:MetaCurrency", "set", 17)["count"] == 1
        assert self.cancel()["changes"] == []
        # A nested choice remains inspectable over JSONL; its existence does not authorize a reset.
        self.install(state(TextLinesRecord={"ChoiceScene": True}, TextLinesChoiceRecord={"ChoiceScene": {"ChoiceIndex": 2}},
                           GiftTextLinesOrderRecord={}, QuestStatus={"QuestC": "Unlocked"}))
        with self.assertRaises(Refused):
            self.stage("dialogueReset:ChoiceScene", "set", False)
        assert self.review()["count"] == 0 and self.query("dialogue")["items"]
        assert self.saved()["TextLinesChoiceRecord"]["ChoiceScene"]["ChoiceIndex"] == 2
        assert self.saved()["QuestStatus"]["QuestC"] == "Unlocked"
        game = state(Resources={"MetaCurrency": 5, "GiftPoints": 7})
        self.install([*game.items(), ("GameplayTime", 999)])
        original = self.path.read_bytes()
        survivor = self.stage("resource:MetaCurrency", "set", 50)
        with self.assertRaises(Refused):
            self.stage("playerStat:GameplayTime", "set", 300)
        assert self.path.read_bytes() == original and self.review() == survivor
        self.install(state(UnknownFutureField=[("KeepMe", "yes"), ("KeepMe", "other physical record")]))
        self.stage("resource:MetaCurrency", "set", 321)
        self.apply()
        g = self.saved()
        assert g["Resources"]["MetaCurrency"] == 321
        assert g["UnknownFutureField"].pairs == [("KeepMe", "yes"), ("KeepMe", "other physical record")]

    def test_progression_does_not_replay_event_history(self):
        gift = [(1, "GiftPoints"), (2, "MedeaPoints"), (3, "GiftPoints"), ("GiftPoints", 2), ("MedeaPoints", 1)]
        cards = {"ChanneledCast": {"Unlocked": True, "Equipped": True, "Level": 2},
                 "BonusHealth": {"Level": 1}, "UnknownHiddenCard": {"Unlocked": True, "Level": 17}}
        game = state(Flags={}, TextLinesRecord={}, QuestStatus={}, NPCInteractions={"NPC_Hecate_01": 2},
                     SpecialInteractRecord={"NPC_Hecate_01": 1}, GiftRecord={"Hecate": gift},
                     GiftResourceRecord={"GiftPoints": 5, "MedeaPoints": 1}, MetaUpgradeState=cards,
                     ObjectivesCompleted={"GiftPrompt": 2}, CompletedObjectiveSets={})
        self.install(game)
        rels = {r["id"]: r for r in self.query("relationships", search="Hecate")["items"]}
        assert all(rels[k]["editable"] for k in ("interaction:NPC_Hecate_01", "specialInteraction:NPC_Hecate_01",
                                                  "gift:Hecate:GiftPoints", "gift:Hecate:MedeaPoints"))
        progress = {r["id"]: r for r in self.query("progression")["items"]}
        assert all(k in progress for k in ("card:ChanneledCast:Unlocked", "card:ChanneledCast:Level",
                                           "card:BonusHealth:Unlocked", "card:BonusHealth:Level", "objective:GiftPrompt"))
        assert progress["card:UnknownHiddenCard:Level"]["editable"] and progress["card:UnknownHiddenCard:Level"]["warning"]
        for identity, value in (("card:ChanneledCast:Level", 4), ("card:BonusHealth:Unlocked", 1),
                                ("interaction:NPC_Hecate_01", True), ("objective:Unknown", 4)):
            with self.assertRaises(Refused):
                self.stage(identity, "set", value)
        self.stage("interaction:NPC_Hecate_01", "set", 5)
        self.stage("specialInteraction:NPC_Hecate_01", "set", 4)
        self.stage("card:ChanneledCast:Unlocked", "set", False)
        result = self.stage("objective:GiftPrompt", "set", 3)
        assert (result["actionCount"], result["count"]) == (4, 11)
        effects = {r["id"] for r in result["changes"] if r["id"].startswith("linked:")}
        assert effects == {"linked:card:ChanneledCast:Equipped", "linked:card:ChanneledCast:Level"} | {
            "linked:arcanaCache:" + k for k in ("MetaUpgradeUnlockedCountCache", "MetaUpgradeMaxLevelCountCache",
                                                "MetaUpgradeCostCache", "MaxMetaUpgradeCostCache", "MetaUpgradeCardLayout")}
        self.apply()
        g = self.saved()
        assert g["NPCInteractions"]["NPC_Hecate_01"] == 5 and g["SpecialInteractRecord"]["NPC_Hecate_01"] == 4
        assert g["GiftRecord"]["Hecate"].pairs == gift and g["GiftResourceRecord"]["GiftPoints"] == 5
        card = g["MetaUpgradeState"]["ChanneledCast"]
        assert "Unlocked" not in card and "Equipped" not in card and card["Level"] == 1
        assert g["ObjectivesCompleted"]["GiftPrompt"] == 3 and g["MetaUpgradeState"]["UnknownHiddenCard"]["Level"] == 17
        assert g["UnknownFutureField"]["KeepMe"] == "yes"
        before = self.path.read_bytes()
        result = self.stage("card:BonusHealth:Level", "set", 2)
        assert result["actionCount"] == 1 and "linked:card:BonusHealth:Unlocked" in {r["id"] for r in result["changes"]}
        assert self.path.read_bytes() == before
        self.stage("card:BonusHealth:Unlocked", "set", True)
        self.stage("card:BonusHealth:Level", "set", 2)
        self.apply()
        card = self.saved()["MetaUpgradeState"]["BonusHealth"]
        assert card["Unlocked"] is True and card["Level"] == 2
        self.install(game | {"MetaUpgradeState": {"ChanneledCast": {"Unlocked": 1, "Level": 2}},
                             "GiftRecord": {"Hecate": [(1, "GiftPoints"), (2, "MedeaPoints"), ("GiftPoints", 1)]}})
        assert next(r for r in self.query("relationships", search="Hecate")["items"] if r["id"] == "gift:Hecate:GiftPoints")["editable"]
        assert next(r for r in self.query("progression")["items"] if r["id"] == "card:ChanneledCast:Level")["editable"]
        self.stage("card:ChanneledCast:Unlocked", "set", False)
        self.apply()
        assert "Unlocked" not in self.saved()["MetaUpgradeState"]["ChanneledCast"]
        self.install(game | {"GiftRecord": {"Hecate": [(1, "SuperGiftPoints"), ("SuperGiftPoints", 2)]}})
        giftrow = next(r for r in self.query("relationships", search="Hecate")["items"] if r["id"] == "gift:Hecate:SuperGiftPoints")
        assert giftrow["value"] == 2 and giftrow["editable"]
        self.stage(giftrow["id"], "set", 3)
        self.apply()
        g = self.saved()
        assert g["GiftRecord"]["Hecate"].pairs == [(1, "SuperGiftPoints"), ("SuperGiftPoints", 3)]
        assert g["GiftResourceRecord"]["SuperGiftPoints"] == 3

    def test_equipment_current_ownership_purchase_history_and_default_forms(self):
        owned = dict.fromkeys(("WeaponDagger", "DaggerBlockAspect", "DaggerBlockAspect2", "ToolShovel"), True)
        game = state(WeaponsUnlocked=owned, WorldUpgrades=owned, WorldUpgradesAdded=owned,
                     LastWeaponUpgradeName={"WeaponDagger": "DaggerBlockAspect"},
                     FamiliarsUnlocked={"HoundFamiliar": True}, EquippedFamiliar="HoundFamiliar")
        self.install(game, {"MountedEffect": "leave me alone"})
        rows = {r["id"]: r for r in self.query("weapons", language="zh-CN")["items"]}
        expected = {"weapon:WeaponDagger": True, "aspect:DaggerBlockAspect": 2, "aspect:DaggerBackstabAspect": 1,
                    "aspect:StaffClearCastAspect": 0, "aspectSelection:WeaponDagger": "DaggerBlockAspect",
                    "tool:ToolShovel": 1, "familiar:HoundFamiliar": True, "familiarSelection": "HoundFamiliar"}
        assert all(rows[k]["value"] == v for k, v in expected.items())
        assert rows["aspect:DaggerBackstabAspect"]["editable"] and rows["aspect:BaseStaffAspect"]["editable"]
        assert "DaggerBackstabAspect" in rows["aspectSelection:WeaponDagger"]["choices"]
        assert rows["aspectSelection:WeaponDagger"]["choiceNames"][""] == "默认形态"
        assert "weapon:WeaponUnknown" not in rows and all(r["domain"] == "weapons" for r in rows.values())
        for identity, op, value in (("aspect:DaggerBlockAspect", "set", 6), ("aspect:DaggerBlockAspect", "set", 2.5),
                                    ("tool:ToolShovel", "set", 3), ("familiar:HoundFamiliar", "set", 1),
                                    ("familiarSelection", "setEnum", "UnknownFamiliar"),
                                    ("aspectSelection:WeaponDagger", "setEnum", "WrongAspect"),
                                    ("weapon:WeaponUnknown", "set", True)):
            with self.assertRaises(Refused):
                self.stage(identity, op, value)
        self.stage("aspect:DaggerBlockAspect", "set", 4)
        self.stage("tool:ToolShovel", "set", 2)
        self.stage("familiar:CatFamiliar", "set", True)
        assert self.stage("familiarSelection", "setEnum", "CatFamiliar")["count"] == 4
        self.apply()
        g = self.saved()
        for owner in ("WeaponsUnlocked", "WorldUpgrades", "WorldUpgradesAdded"):
            assert all(g[owner][k] is True for k in ("DaggerBlockAspect3", "DaggerBlockAspect4", "ToolShovel2"))
            assert "DaggerBlockAspect5" not in g[owner]
        assert g["LastWeaponUpgradeName"]["WeaponDagger"] == "DaggerBlockAspect" and g["FamiliarsUnlocked"]["CatFamiliar"] is True
        assert g["EquippedFamiliar"] == "CatFamiliar" and g["UnknownFutureField"]["KeepMe"] == "yes"
        self.stage("aspect:DaggerBlockAspect", "set", 0)
        result = self.stage("familiar:CatFamiliar", "set", False)
        assert {"linked:aspectSelection:WeaponDagger", "linked:familiarSelection"} <= {r["id"] for r in result["changes"]}
        self.apply()
        g = self.saved()
        assert "WeaponDagger" not in g["LastWeaponUpgradeName"] and "EquippedFamiliar" not in g and "CatFamiliar" not in g["FamiliarsUnlocked"]
        for key in ("DaggerBlockAspect", "DaggerBlockAspect2", "DaggerBlockAspect3", "DaggerBlockAspect4"):
            assert key not in g["WeaponsUnlocked"] and key not in g["WorldUpgrades"] and g["WorldUpgradesAdded"][key] is True
        previous = self.path.read_bytes()
        result = self.stage("aspectSelection:WeaponDagger", "setEnum", "DaggerBlockAspect")
        assert result["actionCount"] == 1 and "linked:aspect:DaggerBlockAspect" in {r["id"] for r in result["changes"]}
        assert self.path.read_bytes() == previous
        self.cancel()
        self.stage("aspect:DaggerBlockAspect", "set", 3)
        self.stage("aspectSelection:WeaponDagger", "setEnum", "DaggerBlockAspect")
        self.apply()
        root = read_save(self.path).roots[0]
        assert root["GameState"]["WeaponsUnlocked"]["DaggerBlockAspect3"] is True
        assert root["GameState"]["LastWeaponUpgradeName"]["WeaponDagger"] == "DaggerBlockAspect"
        assert root["CurrentRun"]["MountedEffect"] == "leave me alone"
        survivor = self.stage("weapon:WeaponDagger", "set", False)
        previous = self.path.read_bytes()
        with self.assertRaises(Refused):
            self.stage("aspect:DaggerBlockAspect", "set", 4)
        assert self.review() == survivor and self.path.read_bytes() == previous
        self.install(state(WeaponsUnlocked={"WeaponStaffSwing": True}, WorldUpgrades={}, WorldUpgradesAdded={}, LastWeaponUpgradeName={}))
        rows = {r["id"]: r for r in self.query("weapons")["items"]}
        assert rows["weapon:WeaponStaffSwing"]["value"] is True and rows["weapon:WeaponStaffSwing"]["editable"]
        assert rows["aspect:BaseStaffAspect"]["value"] == 1 and rows["aspect:StaffClearCastAspect"]["value"] == 0
        self.stage("aspect:StaffClearCastAspect", "set", 2)
        self.apply()
        g = self.saved()
        assert g["WeaponsUnlocked"]["WeaponStaffSwing"] is True
        assert g["WorldUpgrades"]["StaffClearCastAspect2"] is True and g["WeaponsUnlocked"]["StaffClearCastAspect2"] is True
        assert "WeaponStaffSwing" not in g["WorldUpgrades"]
        self.install(state(WeaponsUnlocked={"WeaponDagger": True, "DaggerBackstabAspect": True}, WorldUpgrades={"WeaponDagger": True},
                           WorldUpgradesAdded={"WeaponDagger": True}, LastWeaponUpgradeName={}))
        row = next(r for r in self.query("weapons")["items"] if r["id"] == "aspect:DaggerBackstabAspect")
        assert row["value"] == 1 and "WeaponDagger" in row["name"]
        self.stage("weapon:WeaponDagger", "set", False)
        self.apply()
        g = self.saved()
        assert "WeaponDagger" not in g["WeaponsUnlocked"] and "DaggerBackstabAspect" not in g["WeaponsUnlocked"]
        assert "WeaponDagger" not in g["WorldUpgrades"] and g["UnknownFutureField"]["KeepMe"] == "yes"

    def test_native_counter_identities_and_separate_objective_namespaces(self):
        self.install(state(QuestStatus={}, NPCInteractions={"NPC_Hecate_01": 3, "FutureUnit": 5},
                           SpecialInteractRecord={"NPC_Hecate_01": 1, "FutureUnit": 2},
                           ObjectivesCompleted={"WeaponCast": 2, "UnknownObjective": 4},
                           CompletedObjectiveSets={"FCastTutorial": True, "WeaponCast": True}))
        assert self.query("overview")["total"] >= 1
        rel = {r["id"]: r for r in self.query("relationships")["items"]}
        assert rel["interaction:NPC_Hecate_01"]["value"] == 3
        assert rel["interaction:NPC_Nemesis_01"]["value"] == 0 and rel["interaction:NPC_Nemesis_01"]["editable"]
        assert rel["interaction:FutureUnit"]["editable"] and rel["specialInteraction:FutureUnit"]["editable"]
        rows = {r["id"]: r for r in self.query("progression")["items"]}
        assert rows["objective:WeaponCast"]["value"] == 2 and rows["objective:WeaponCast"]["editable"]
        assert rows["objective:UnknownObjective"]["editable"] and rows["objective:UnknownObjective"]["warning"]
        self.stage("interaction:NPC_Nemesis_01", "set", 1)
        self.stage("objective:WeaponCast", "set", 3)
        self.apply()
        g = self.saved()
        assert g["NPCInteractions"]["NPC_Nemesis_01"] == 1 and g["NPCInteractions"]["FutureUnit"] == 5
        assert g["SpecialInteractRecord"]["FutureUnit"] == 2 and g["ObjectivesCompleted"]["UnknownObjective"] == 4
        assert g["ObjectivesCompleted"]["WeaponCast"] == 3
        assert g["CompletedObjectiveSets"].pairs == [("FCastTutorial", True), ("WeaponCast", True)]


def exercise(worker):
    Workspace.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(Workspace))
    assert result.wasSuccessful()
    print("hades2_native_workspace_and_independent_sources_ok", flush=True)
