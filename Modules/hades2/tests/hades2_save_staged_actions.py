"""Hades II requested actions, linked owners and recovery through the Swift Save protocol."""
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase


CACHES = {"linked:arcanaCache:" + name for name in (
    "MetaUpgradeUnlockedCountCache", "MetaUpgradeMaxLevelCountCache",
    "MetaUpgradeCostCache", "MaxMetaUpgradeCostCache", "MetaUpgradeCardLayout",
)}
UNLOCK = "card:ChanneledCast:Unlocked"
LEVEL = "card:ChanneledCast:Level"
EQUIP = "linked:card:ChanneledCast:Equipped"
INTERACT = "interaction:NPC_Hecate_01"
ASHES = "resource:MetaCurrency"


def baseline():
    return {
        "Resources": {"MetaCurrency": 10, "GiftPoints": 2},
        "GameplayTime": 100, "TotalTime": 200, "TotalRequiredEnemyKills": 3,
        "UnknownFutureField": {"Keep": True},
        "NPCInteractions": {"NPC_Hecate_01": 1}, "SpecialInteractRecord": {},
        "GiftRecord": {}, "GiftResourceRecord": {},
        "MetaUpgradeState": {"ChanneledCast": {"Unlocked": True, "Equipped": True, "Level": 2}},
        "ObjectivesCompleted": {}, "CompletedObjectiveSets": {},
        "WeaponsUnlocked": {}, "WorldUpgrades": {}, "WorldUpgradesAdded": {},
        "LastWeaponUpgradeName": {}, "FamiliarsUnlocked": {"HoundFamiliar": True},
        "EquippedFamiliar": "HoundFamiliar",
    }


class StagedActions(SwiftSaveCase):
    def setUp(self):
        self.start()
        self.sibling = self.path.with_name("Profile2.sav")
        self.original_sibling = self.sibling.read_bytes()
        self.install(baseline())

    def tearDown(self):
        self.assertEqual(self.sibling.read_bytes(), self.original_sibling)

    def install(self, state):
        if self.own:
            self.call("close")
            self.own = {}
        self.path.write_bytes(save_bytes([{"GameState": state, "CurrentRun": {}}]))
        self.reopen()

    def counts(self, review, actions, effects):
        self.assertEqual(review["actionCount"], len(actions))
        self.assertEqual(review["effectCount"], effects)
        self.assertEqual(review["physicalChangeCount"], len(actions) + effects)
        self.assertEqual([row["entryId"] for row in review["actions"]], actions)
        self.assertEqual(len({row["id"] for row in review["changes"]}), len(actions) + effects)
        return review

    def test_revise_remove_cancel_and_apply_once(self):
        original = self.path.read_bytes()
        self.stage(UNLOCK, "set", False)
        self.stage(INTERACT, "set", 4)
        review = self.counts(self.stage(ASHES, "set", 50), [UNLOCK, INTERACT, ASHES], 7)
        card = review["actions"][0]
        assert card["entityId"] == "arcana:ChanneledCast" and card["name"] and card["valueType"] == "boolean"
        assert {row["id"] for row in card["effects"]} == CACHES | {EQUIP, "linked:" + LEVEL}
        zh = {row["id"]: row["name"] for row in self.call("review", language="zh-CN")["actions"][0]["effects"]}
        assert zh[EQUIP].endswith("已装备") and zh["linked:" + LEVEL].endswith("等级")
        self.counts(self.unstage(INTERACT), [UNLOCK, ASHES], 7)
        self.call("query", domain="entities", scope="resources", search="")
        revised = self.counts(self.stage(ASHES, "set", 75), [UNLOCK, ASHES], 7)
        assert revised["actions"][1]["after"] == 75
        assert {row["id"] for row in revised["changes"]} == CACHES | {UNLOCK, ASHES, EQUIP, "linked:" + LEVEL}
        self.counts(self.cancel(), [], 0)
        rows = self.call("query", domain="resources", limit=200)["items"]
        assert self.path.read_bytes() == original and next(row["value"] for row in rows if row["id"] == ASHES) == 10
        self.stage(UNLOCK, "set", False)
        assert self.stage(ASHES, "set", 75) == revised
        receipt = self.apply()
        assert receipt["changeCount"] == 2
        self.counts(self.review(), [], 0)
        snapshots = self.path.parents[1] / "data/saves/snapshots"
        assert [d.name for d in snapshots.iterdir() if d.is_dir()] == [receipt["previousSnapshotId"]]
        assert (snapshots / receipt["previousSnapshotId"] / "files/main/Profile1.sav").read_bytes() == original
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved["Resources"]["MetaCurrency"] == 75 and saved["NPCInteractions"]["NPC_Hecate_01"] == 1
        card = saved["MetaUpgradeState"]["ChanneledCast"]
        assert card.get("Unlocked") is None and card.get("Equipped") is None and card["Level"] == 1
        assert saved["UnknownFutureField"]["Keep"] is True

    def test_direct_and_linked_owners(self):
        original = self.path.read_bytes()
        self.stage(UNLOCK, "set", False)
        both = self.counts(self.stage(LEVEL, "set", 1), [UNLOCK, LEVEL], 6)
        assert {row["id"] for row in both["changes"]} == CACHES | {UNLOCK, LEVEL, EQUIP}
        single = self.counts(self.unstage(LEVEL), [UNLOCK], 7)
        assert {row["id"] for row in single["changes"]} == CACHES | {UNLOCK, "linked:" + LEVEL, EQUIP}
        self.cancel()
        pet = "familiar:HoundFamiliar"
        first = self.counts(self.stage(pet, "set", False), [pet], 1)
        effect, = first["actions"][0]["effects"]
        assert (effect["id"], effect["name"], effect["afterDisplay"]) == (
            "linked:familiarSelection", "Equipped Familiar", "None")
        zh, = self.call("review", language="zh-CN")["actions"][0]["effects"]
        assert (zh["name"], zh["afterDisplay"]) == ("当前魔宠", "不携带")
        both = self.counts(self.stage("familiarSelection", "setEnum", ""), [pet, "familiarSelection"], 0)
        assert both["actions"][1]["choiceNames"][""] == "None"
        assert self.call("review", language="zh-CN")["actions"][1]["choiceNames"][""] == "不携带"
        assert self.unstage("familiarSelection") == first
        assert self.path.read_bytes() == original

    def test_gift_quantity_is_not_the_numeric_history(self):
        state = baseline()
        state["GiftRecord"] = {"Hecate": [(1, "GiftPoints"), ("GiftPoints", 1)]}
        state["GiftResourceRecord"] = {"GiftPoints": 1}
        self.install(state)
        rows = self.call("query", domain="relationships", search="Hecate", limit=200)["items"]
        gift = next(row for row in rows if row["id"] == "gift:Hecate:GiftPoints")
        assert gift["editable"] and gift["warning"]
        result = self.counts(self.stage(gift["id"], "set", 0), [gift["id"]], 1)
        linked, = result["actions"][0]["effects"]
        assert linked["before"] == 1 and linked["after"] == 0
        assert self.apply()["changeCount"] == 1
        saved = read_save(self.path).roots[0]["GameState"]
        assert saved["GiftRecord"]["Hecate"]["GiftPoints"] == saved["GiftResourceRecord"]["GiftPoints"] == 0
        assert saved["GiftRecord"]["Hecate"][1] == "GiftPoints"

    def test_localized_conflict_keeps_survivors(self):
        weapon, aspect = "weapon:WeaponDagger", "aspect:DaggerBlockAspect"
        select, raven, tool = "familiarSelection", "familiar:RavenFamiliar", "tool:ToolFishingRod"
        state = baseline()
        owned = dict.fromkeys(("WeaponDagger", "DaggerBlockAspect", "DaggerBlockAspect2"), True)
        state.update(WeaponsUnlocked=owned, WorldUpgrades=owned, WorldUpgradesAdded=owned,
                     LastWeaponUpgradeName={"WeaponDagger": "DaggerBlockAspect"},
                     FamiliarsUnlocked={"CatFamiliar": True, "RavenFamiliar": True}, EquippedFamiliar="CatFamiliar")
        self.install(state)
        original = self.path.read_bytes()
        def reject(identity, op, value, lang):
            with self.assertRaises(Refused) as caught:
                self.call("stage", entryId=identity, operation=op, value=value, language=lang)
            error = caught.exception.error
            assert error["code"] == "invalid_request" and len(error["arguments"]) == 1, error
            return error
        messages = {
            "Save Editor equipment changes conflict.": "equipmentChangesConflict",
            "Save Editor locked weapon has acquired aspects.": "lockedWeaponHasAspects",
            "Save Editor unlocked weapon lacks default aspect.": "unlockedWeaponNeedsDefaultAspect",
            "Save Editor selected aspect is not purchased.": "selectedAspectNotPurchased",
        }
        for lang in ("en", "zh-CN"):
            names = {row["id"]: row["name"] for row in self.call("query", domain="weapons", limit=200, language=lang)["items"]}
            self.stage(weapon, "set", False)
            previous = self.review()
            error = reject(aspect, "set", 4, lang)
            assert error["presentation"] == "hades2.saveEditor.error." + messages[error["diagnostic"]], error
            assert all(names[i] in error["arguments"][0] for i in (weapon, aspect)), error
            assert previous == self.review() and previous["actionCount"] == 1
            self.cancel()
            results = []
            for first, last in (((select, "setEnum", "RavenFamiliar"), (raven, "set", False)),
                                ((raven, "set", False), (select, "setEnum", "RavenFamiliar"))):
                self.stage(tool, "set", 2)
                self.stage(*first)
                prev = self.review()
                error = reject(*last, lang)
                assert error["presentation"] == "hades2.saveEditor.error.equippedFamiliarMustBeUnlocked", error
                assert error["diagnostic"] == "Save Editor equipped familiar must be unlocked."
                labels = error["arguments"][0]
                assert all(names[i] in labels for i in (select, raven)) and names[tool] not in labels, error
                assert self.review() == prev and prev["actionCount"] == 2
                results.append((error["presentation"], labels))
                self.cancel()
            assert results[0] == results[1]
        assert self.path.read_bytes() == original

    def test_changed_or_ambiguous_owner_retains_recoverable_intent(self):
        # The Swift document is immutable; external disk changes cannot mutate its pinned owners.
        identity = "playerStat:GameplayTime"
        before = self.path.read_bytes()
        previous = self.stage(identity, "set", 333)
        state = [*baseline().items(), ("GameplayTime", 999)]
        ambiguous = save_bytes([{"GameState": state, "CurrentRun": {}}])
        self.path.write_bytes(ambiguous)
        assert self.review() == previous
        self.counts(self.unstage(identity), [], 0)
        assert self.path.read_bytes() == ambiguous
        # A still-open immutable source can be applied intentionally, preserving the newer target in its backup.
        self.stage(identity, "set", 333)
        applied = self.apply()
        backups = self.path.parents[1] / "data/saves/snapshots"
        assert (backups / applied["previousSnapshotId"] / "files/main/Profile1.sav").read_bytes() == ambiguous
        assert read_save(self.path).roots[0]["GameState"]["GameplayTime"] == 333
        self.install(state)
        with self.assertRaises(Refused):
            self.stage(identity, "set", 333)
        self.counts(self.review(), [], 0)
        assert self.path.read_bytes() == ambiguous
        # A refusal after transaction staging keeps the same editable projection for a retry.
        # hades2_save_edit_transactions.py separately forces post-install verification failure and rollback.
        self.install(baseline())
        self.stage(ASHES, "set", 42)
        previous = self.review()
        base = self.path.parents[1]
        (base / ".launch-after-staging").touch()
        with self.assertRaises(Refused) as caught:
            self.apply()
        assert caught.exception.error["code"] == "save_target_running" and self.review() == previous
        assert self.path.read_bytes() == before
        (base / ".target-running").unlink()
        receipt = self.apply()
        assert receipt["changeCount"] == 1 and self.review()["count"] == 0
        assert read_save(self.path).roots[0]["GameState"]["Resources"]["MetaCurrency"] == 42


def exercise(worker):
    StagedActions.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(StagedActions))
    assert result.wasSuccessful()
    print("hades2_native_staged_actions_and_linked_owners_ok", flush=True)
