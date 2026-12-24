"""Explicit quest rewards, recorded effects and source authority on physical Swift Save transactions."""
from collections import Counter
import json
import unittest
from hashlib import sha256
from pathlib import Path

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import probe_environment
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase, node
from macos_fixture_policy import launch_fixture


class RewardCases(SwiftSaveCase):
    def setUp(self):
        self.start(trace_sources=True)
        self.saves = self.path.parent
        self.base = self.saves.parent
        self.scripts = self.base / "native-game/Contents/Resources/Content/Scripts"
        self.scripts.mkdir()
        self.state = {"Resources": {"GiftPoints": 20}, "Flags": {},
                      "GiftRecord": {"Hecate": {1: "GiftPoints", "GiftPoints": 7, "FutureGift": 2}, "Odysseus": {"GiftPoints": 3}},
                      "GiftResourceRecord": {"GiftPoints": 11, "FutureGift": 2},
                      "GiftTextLinesOrderRecord": {"Hecate": {1: "A", 2: "B"}}, "TextLinesRecord": {"A": True}, "KeepUnknown": "yes",
                      "QuestStatus": {"QuestHelpDora": "Complete", "QuestUnlockMoros": "Unlocked"},
                      "QuestsCompleted": {"QuestHelpDora": True}, "LifetimeResourcesGained": {"GiftPoints": 100}}
        self.current = {"GiftRecord": {"Hecate": {"GiftPoints": 1}}, "GiftResourceRecord": {"GiftPoints": 1},
                        "ResourcesGained": {"GiftPoints": 4}, "KeepRun": "unchanged"}
        self.quest_source = '''QuestData = {
          RewardParent = { RewardResourceName = "GiftPoints", RewardResourceAmount = 3 },
          QuestHelpDora = { InheritFrom = { "RewardParent" } },
          QuestUnlockMoros = { RewardResourceName = "GiftPoints", RewardResourceAmount = 5 },
          QuestCatchFish = { RewardResourceName = "MetaCurrency", RewardResourceAmount = 7 },
        }'''
        files = {"StoryResetData.lua": 'StoryResetData = { TextLines = {} }',
                 "QuestData.lua": self.quest_source,
                 "ResourceData.lua": '''ResourceData = {
                    BaseResource = {},
                    GiftPoints = { InheritFrom = { "BaseResource" }, OnAddedFunctionName = "OnGiftPointsAdded" },
                    MetaCurrency = { InheritFrom = { "BaseResource" }, IgnoreAsLastResourceGained = true },
                 }''', "ResourceLogic.lua": "-- verified reward mutation owner fixture\n",
                 "QuestLogLogic.lua": "-- verified claim owner fixture\n"}
        for filename, content in files.items():
            (self.scripts / filename).write_text(content)
        self.declare()
        self.write()
        self.reload()

    def declare(self):
        manifest = json.loads((self.base / "module.json").read_bytes())
        desc = next(r for r in manifest["appResources"] if r["source"] == "@supportedBuild/installed_source_hashes.json")
        def digests(*names):
            return {"files": {name: sha256((self.scripts / name).read_bytes()).hexdigest() for name in names}}
        (self.base / desc["destination"]).write_text(json.dumps({"owners": {
            "storyReset": digests("StoryResetData.lua"),
            "questRewardOwners": digests("ResourceLogic.lua", "QuestLogLogic.lua", "ResourceData.lua"),
        }}))

    def assert_snapshot(self, receipt, path, original):
        root = self.base / "data/saves/snapshots" / receipt["previousSnapshotId"]
        self.assertEqual((root / "files/main" / path.name).read_bytes(), original)
        manifest = json.loads((root / "manifest.json").read_bytes())
        member, = [row for row in manifest["files"] if row["rootId"] == "main" and row["relativePath"] == path.name]
        self.assertEqual((member["size"], member["sha256"]), (len(original), sha256(original).hexdigest()))

    def query(self, **params):
        return self.call("query", **params)

    def write(self):
        self.path.write_bytes(save_bytes([{"GameState": self.state, "CurrentRun": self.current}]))

    def reload(self):
        if self.own:
            self.call("close")
            self.own = {}
        self.reopen()

    def test_explicit_claim_grants_all_saved_native_effects_and_reopens(self):
        original = self.path.read_bytes()
        claim = next(row for row in self.query(domain="quests", search="QuestHelpDora", language="en")["items"]
                     if row["id"] == "questClaim:QuestHelpDora")
        self.assertIn("× 3", claim.get("warning", ""))
        self.assertIn("Active objective prompts are preserved", claim.get("warning", ""))
        self.assertIn("no game presentation", claim.get("warning", ""))
        staged = self.stage("questClaim:QuestHelpDora", "set", True)
        self.assertEqual(staged["actionCount"], 1)
        paths = {tuple(item["path"]) for item in staged["changes"] if item.get("path")}
        self.assertIn(("GameState", "LifetimeResourcesGained", "GiftPoints"), paths)
        self.assertIn(("CurrentRun", "ResourcesGained", "GiftPoints"), paths)
        self.assertEqual(self.path.read_bytes(), original)
        result = self.apply()
        saved = read_save(self.path).roots[0]
        self.assertEqual(saved["GameState"]["Resources"]["GiftPoints"], 23)
        self.assertEqual(saved["GameState"]["LifetimeResourcesGained"]["GiftPoints"], 103)
        self.assertEqual(saved["CurrentRun"]["ResourcesGained"]["GiftPoints"], 7)
        self.assertEqual(saved["GameState"]["UnviewedLastResourceGained"], "GiftPoints")
        self.assertEqual(saved["GameState"]["QuestStatus"]["QuestHelpDora"], "CashedOut")
        self.assertIs(saved["GameState"]["QuestsCompleted"]["QuestHelpDora"], True)
        self.assertEqual(saved["CurrentRun"]["KeepRun"], "unchanged")
        self.assert_snapshot(result, self.path, original)
        self.reload()
        self.assertEqual(self.stage("questClaim:QuestHelpDora", "set", True)["actionCount"], 0)


    def test_combined_rewards_revise_cancel_and_direct_status_do_not_grant(self):
        self.stage("questClaim:QuestHelpDora", "set", True)
        self.stage("questClaim:QuestUnlockMoros", "set", True)
        effects = self.review()["changes"]
        inventory = next(item for item in effects if item.get("path") == ["GameState", "Resources", "GiftPoints"])
        self.assertEqual(inventory["after"], 28)
        self.stage("questClaim:QuestHelpDora", "set", False)
        self.assertEqual(self.review()["actionCount"], 1)
        self.unstage("questClaim:QuestUnlockMoros")
        self.stage("quest:QuestHelpDora", "setEnum", "CashedOut")
        self.stage("questClaim:QuestCatchFish", "set", True)
        self.apply()
        saved = read_save(self.path).roots[0]
        self.assertEqual(saved["GameState"]["Resources"]["GiftPoints"], 20)
        self.assertEqual(saved["GameState"]["Resources"]["MetaCurrency"], 7)
        self.assertEqual(saved["CurrentRun"]["ResourcesGained"]["MetaCurrency"], 7)
        self.assertIsNone(saved["GameState"].get("UnviewedLastResourceGained"))

    def test_shared_reward_totals_follow_the_last_claim_for_that_resource(self):
        dora, moros = "questClaim:QuestHelpDora", "questClaim:QuestUnlockMoros"
        fish = "questClaim:QuestCatchFish"
        # Let both resources update the last-reward field. Claims execute in
        # lexical order, so Fish is applied before the two GiftPoints claims.
        policy = self.scripts / "ResourceData.lua"
        policy.write_text(policy.read_text().replace("IgnoreAsLastResourceGained = true",
                                                      "IgnoreAsLastResourceGained = false"))
        self.declare()
        for first, last in ((dora, moros), (moros, dora)):
            with self.subTest(last=last):
                self.reload()
                for claim in (first, last, fish):
                    self.stage(claim, "set", True)
                review = self.stage("playerStat:TotalTime", "set", 44)
                rows = {tuple(row["path"]): (action["id"], row["after"])
                        for action in review["actions"] for row in action["effects"]}
                self.assertEqual(len(rows), review["effectCount"])
                self.assertEqual(rows["GameState", "Resources", "GiftPoints"], (last, 28))
                self.assertEqual(rows["GameState", "LifetimeResourcesGained", "GiftPoints"], (last, 108))
                self.assertEqual(rows["CurrentRun", "ResourcesGained", "GiftPoints"], (last, 12))
                self.assertEqual(rows["GameState", "Resources", "MetaCurrency"], (fish, 7))
                self.assertEqual(rows["GameState", "QuestsCompleted", "QuestUnlockMoros"], (moros, True))
                self.assertEqual(rows["GameState", "UnviewedLastResourceGained"], (last, "GiftPoints"))
                remaining = self.unstage(last)
                self.assertEqual([action["id"] for action in remaining["actions"] for row in action["effects"]
                                  if row["path"] == ["GameState", "Resources", "GiftPoints"]], [first])

    def test_explicit_overlaps_including_source_equal_values_are_rejected(self):
        self.stage("questClaim:QuestHelpDora", "set", True)
        for identifier, operation, value in (
            ("resource:GiftPoints", "set", 20),
            ("resource:GiftPoints", "set", 90),
            ("quest:QuestHelpDora", "setEnum", "Complete"),
            ("questObservation:QuestsCompleted:QuestHelpDora", "set", False),
        ):
            with self.assertRaises(Refused, msg=identifier) as conflict:
                self.stage(identifier, operation, value)
            self.assertEqual((conflict.exception.error["code"], conflict.exception.error["presentation"]),
                             ("invalid_request", "hades2.saveEditor.error.typedLuaConflict"))
        original = self.path.read_bytes()
        basket = self.review()
        def entry(path):
            return next(row["id"] for row in self.rows(path[:-1]) if row["rawId"] == path[-1])
        paths = ((["GameState", "QuestsCompleted", "QuestHelpDora"], True),
                 (["GameState", "QuestStatus", "QuestHelpDora"], "Complete"),
                 (["GameState", "Resources", "GiftPoints"], 20),
                 (["GameState", "LifetimeResourcesGained", "GiftPoints"], 100),
                 (["CurrentRun", "ResourcesGained", "GiftPoints"], 4))
        for path, unchanged in paths:
            with self.subTest(path=path):
                with self.assertRaises(Refused) as conflict:
                    self.stage(entry(path), "set", unchanged)
                self.assertEqual((conflict.exception.error["code"], conflict.exception.error["presentation"]),
                                 ("invalid_request", "hades2.saveEditor.error.typedLuaConflict"))
                self.assertEqual(self.review(), basket)
                self.assertEqual(self.path.read_bytes(), original)
        separate = entry(["GameState", "GiftResourceRecord", "GiftPoints"])
        self.assertEqual(self.stage(separate, "set", 11), basket)
        self.assertEqual(self.stage(separate, "set", 12)["actionCount"], 2)
        self.cancel()
        completed = entry(paths[0][0])
        before_grant = self.stage(completed, "set", False)
        with self.assertRaises(Refused) as conflict:
            self.stage("questClaim:QuestHelpDora", "set", True)
        self.assertEqual((conflict.exception.error["code"], conflict.exception.error["presentation"]),
                         ("invalid_request", "hades2.saveEditor.error.typedLuaConflict"))
        self.assertEqual(self.review(), before_grant)
        self.assertEqual(self.path.read_bytes(), original)

    def test_changed_reward_evidence_and_positive_legacy_callback_are_explicit(self):
        original = self.path.read_bytes()
        staged = self.stage("questClaim:QuestHelpDora", "set", True)
        # A cached read-only page or prior Stage cannot attest the current mutation sources.
        page = self.query(domain="investigate", search="Nemesis")
        self.assertEqual(page["sourceStatus"], "available")
        for filename in ("QuestLogLogic.lua", "ResourceLogic.lua", "ResourceData.lua"):
            with self.subTest(filename=filename):
                path = self.scripts / filename
                authority = path.read_bytes()
                path.write_bytes(authority + b"\n-- source bytes changed after Stage\n")
                with self.assertRaisesRegex(Refused, "do not match") as changed:
                    self.apply()
                self.assertEqual((changed.exception.error["code"], changed.exception.error["presentation"]),
                                 ("invalid_request", "hades2.saveEditor.error.typedLuaMutation"))
                self.assertEqual(self.path.read_bytes(), original)
                path.write_bytes(authority)
                self.assertEqual(self.review(), staged)
        (self.scripts / "QuestData.lua").write_text(self.quest_source.replace("Amount = 3", "Amount = 9"))
        with self.assertRaisesRegex(Refused, "source has changed"):
            self.apply()
        self.assertEqual(self.path.read_bytes(), original)
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["Resources"]["GiftPoints"], 20)
        self.assertEqual(self.unstage("questClaim:QuestHelpDora")["actionCount"], 0)
        self.current["Hero"] = {"Traits": {1: {"GiftPointHealthMultiplier": 5}}}
        self.write()
        self.reload()
        with self.assertRaisesRegex(ValueError, "processed native health-trait"):
            self.stage("questClaim:QuestHelpDora", "set", True)
        self.stage("resource:GiftPoints", "set", 25)
        self.stage("quest:QuestHelpDora", "setEnum", "CashedOut")
        self.apply()
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["Resources"]["GiftPoints"], 25)

    def test_same_resource_rewards_merge_and_missing_owners_are_created(self):
        for key in ("Resources", "LifetimeResourcesGained", "QuestsCompleted"):
            self.state.pop(key)
        self.current.pop("ResourcesGained")
        self.write()
        self.reload()
        self.stage("questClaim:QuestUnlockMoros", "set", True)
        self.stage("questClaim:QuestHelpDora", "set", True)
        self.apply()
        saved = read_save(self.path).roots[0]
        self.assertEqual(saved["GameState"]["Resources"]["GiftPoints"], 8)
        self.assertEqual(saved["GameState"]["LifetimeResourcesGained"]["GiftPoints"], 8)
        self.assertEqual(saved["CurrentRun"]["ResourcesGained"]["GiftPoints"], 8)
        self.assertIs(saved["GameState"]["QuestsCompleted"]["QuestUnlockMoros"], True)

    def test_callback_trait_input_cannot_be_changed_behind_pending_reward(self):
        self.current["Hero"] = {"Traits": {}}
        self.write()
        self.reload()
        self.stage("questClaim:QuestHelpDora", "set", True)
        trait_row = next(row for row in self.query(domain="advanced", path=["CurrentRun", "Hero"])["items"]
                         if row["rawId"] == "Traits")
        with self.assertRaises(ValueError):
            self.stage(trait_row["id"], "set", {"luaType": "table", "entries": [
                {"key": {"luaType": "number", "value": 1}, "value": {"luaType": "table", "entries": [
                    {"key": {"luaType": "string", "value": "GiftPointHealthMultiplier"},
                     "value": {"luaType": "number", "value": 5}}]}}]})
        self.assertEqual(self.review()["actionCount"], 1)

    def test_quoted_override_and_inline_duplicate_revalidate_only_the_affected_claim(self):
        source = self.scripts / "QuestData.lua"
        key = "questClaim:QuestHelpDora"
        original = self.path.read_bytes()
        staged = self.stage(key, "set", True)
        parent = 'InheritFrom = { "RewardParent" }'
        override = self.quest_source.replace(parent, parent + ", ['RewardResourceAmount']=77")
        for variant in (override, override.replace("'", '"'),
                        self.quest_source.replace("Amount = 3", 'Amount = 3, ["RewardResourceAmount"]=77'),
                        self.quest_source + "\nOverwriteTableKeys(QuestData, { QuestHelpDora = {} })"):
            source.write_text(variant)
            for operation in (self.review, self.apply):
                with self.assertRaises(ValueError):
                    operation()
            self.assertEqual(self.path.read_bytes(), original)
            source.write_text(self.quest_source)
            self.assertEqual(self.review(), staged)

        source.write_text(self.quest_source + "\nOverwriteTableKeys(QuestData, { Other = { QuestHelpDora = {} } })")
        self.assertEqual(self.review(), staged)
        self.unstage(key)
        source.write_text(override)
        self.stage(key, "set", True)
        self.apply()
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["Resources"]["GiftPoints"], 97)

    def test_bracketed_metadata_cannot_override_or_hide_a_direct_reward(self):
        source = self.scripts / "QuestData.lua"
        key = "questClaim:QuestHelpDora"
        parent = 'InheritFrom = { "RewardParent" }'
        before = self.path.read_bytes()
        for data in ('Other = { RewardResourceAmount = 2, RewardResourceAmount = 77 }',
                     '["Data"] = { X=1, ["RewardResourceAmount"] = 77 }',
                     'Data = { ["Name"] = { X=1 }, ["RewardResourceAmount"] = 77 }'):
            self.path.write_bytes(before)
            source.write_text(self.quest_source)
            self.reload()
            draft = self.stage(key, "set", True)
            for fields in (parent + ", " + data, data + ", " + parent):
                variant = self.quest_source.replace(parent, fields)
                source.write_text(variant)
                self.assertEqual(self.review(), draft)
                self.assertEqual(self.stage(key, "set", True), draft)
                self.assertEqual(source.read_text(), variant)
                self.assertEqual(self.path.read_bytes(), before)
            self.apply()
            self.assertEqual(read_save(self.path).roots[0]["GameState"]["Resources"]["GiftPoints"], 23)

    def test_ambiguous_native_reward_field_blocks_only_explicit_claim(self):
        source = self.quest_source.replace('RewardResourceAmount = 3',
            'RewardResourceAmount = 3, RewardResourceAmount = 8')
        (self.scripts / "QuestData.lua").write_text(source)
        with self.assertRaisesRegex(ValueError, "duplicat"):
            self.stage("questClaim:QuestHelpDora", "set", True)
        self.stage("questClaim:QuestCatchFish", "set", True)
        self.stage("quest:QuestHelpDora", "setEnum", "Complete")
        self.assertEqual(self.review()["actionCount"], 1)

    def test_dialogue_and_reward_fields_stay_editable_with_unverified_scripts(self):
        scene = "HecatePostTrueEnding01"
        self.state["TextLinesRecord"] = {scene: True, "Keep": True}
        self.state["TextLinesChoiceRecord"] = {scene: "ChoiceA"}
        binary = b"Unknown\xff".decode("utf-8", "surrogateescape")
        self.state["TextLinesRecord"][binary] = True
        self.state["TextLinesChoiceRecord"]["OtherScene"] = binary
        self.state["LifetimeResourcesGained"][binary] = 1
        self.state["GiftTextLinesOrderRecord"] = {}
        self.state["UnviewedLastResourceGained"] = "GiftPoints"
        self.current["TextLinesRecord"] = {scene: True}
        self.write()
        self.reload()
        (self.scripts / "QuestLogLogic.lua").write_text("-- changed quest owner\n")
        (self.scripts / "StoryResetData.lua").write_text("-- changed dialogue owner\n")
        original = self.path.read_bytes()
        story = self.query(domain="entities", scope="story", search=scene, language="en")
        visible = {row["id"]: row for group in story["entities"] for row in group["items"]}
        self.assertTrue(visible["dialogue:" + scene]["editable"])
        self.assertTrue(visible["dialogueChoice:" + scene]["editable"])
        self.assertNotIn("dialogueReset:" + scene, visible)
        with self.assertRaises(Refused) as refused:
            self.stage("dialogueReset:" + scene, "set", False)
        self.assertEqual(refused.exception.error["presentation"], "hades2.saveEditor.error.evidenceUnavailable")
        for section in ("story", "resources"):
            payload = self.query(domain="entities", scope=section, language="en")
            json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.stage("dialogue:" + scene, "set", False)
        self.stage("dialogueChoice:" + scene, "set", "ChoiceB")
        with self.assertRaises(ValueError):
            self.stage("questClaim:QuestHelpDora", "set", True)

        resources = self.query(domain="entities", scope="resources", search="reward", language="en")
        fields = {tuple(row["path"]): row for group in resources["entities"] for row in group["items"]
                  if all(isinstance(key, str) for key in row["path"])}
        changes = {
            ("GameState", "LifetimeResourcesGained", "GiftPoints"): 111,
            ("CurrentRun", "ResourcesGained", "GiftPoints"): 9,
            ("GameState", "UnviewedLastResourceGained"): "MetaCurrency",
        }
        for path, value in changes.items():
            row = fields[path]
            self.assertTrue(row["editable"])
            self.stage(row["id"], "set", value)
        self.assertEqual(self.review()["actionCount"], 5)
        self.assertEqual(self.path.read_bytes(), original)
        self.apply()
        saved = read_save(self.path).roots[0]
        self.assertFalse(saved["GameState"]["TextLinesRecord"][scene])
        self.assertEqual(saved["GameState"]["TextLinesChoiceRecord"][scene], "ChoiceB")
        self.assertTrue(saved["GameState"]["TextLinesRecord"]["Keep"])
        self.assertTrue(saved["CurrentRun"]["TextLinesRecord"][scene])
        self.assertEqual(saved["GameState"]["Resources"]["GiftPoints"], 20)
        self.assertEqual(saved["GameState"]["QuestStatus"]["QuestHelpDora"], "Complete")
        for path, value in changes.items():
            owner = saved
            for key in path:
                owner = owner[key]
            self.assertEqual(owner, value)
        self.assertEqual(saved["CurrentRun"]["KeepRun"], "unchanged")

    def test_mixed_workflows_keep_the_original_source_and_explicit_target(self):
        self.state["MetaUpgradeState"] = {}
        self.state["Flags"]["FutureFlag"] = False
        deep = "preserved at codec depth limit"
        for _ in range(126):
            deep = {"Child": deep}
        self.state["UnknownDeep"] = deep
        self.write()
        self.reload()
        original_source = self.path.read_bytes()
        target = self.saves / "Profile2.sav"
        target.write_bytes(original_source)
        self.call("target", target={"rootId": "main", "relativePath": target.name})
        # Neither a new source version nor a later target version may silently
        # replace the originally opened document's requested values.
        def other(marker):
            return save_bytes([{"GameState": self.state | {"KeepUnknown": marker}, "CurrentRun": self.current}])
        later_source, previous_target = other("external source"), other("external target")
        self.path.write_bytes(later_source)
        target.write_bytes(previous_target)
        edits = (
            ("questClaim:QuestHelpDora", "set", True),
            ("gift:Hecate:GiftPoints", "set", 10),
            ("history:gathering:fishing:FishingFails", "set", 12),
            ("card:ChanneledCast:Level", "set", 2),
            ("familiarSelected:FrogFamiliar", "set", True),
            ("resource:MetaCurrency", "set", 200),
            ("flag:FutureFlag", "set", True),
            ("dialogue:A", "set", False),
        )
        for identity, operation, value in edits:
            self.stage(identity, operation, value)
        raw = next(row for row in self.query(domain="advanced", path=["GameState"])["items"]
                   if row["rawId"] == "KeepUnknown")
        self.stage(raw["id"], "set", "requested raw value")
        stamp = next(row for row in self.query(domain="advanced", path=[{"saveContainer": "header"}])["items"]
                     if row["rawId"] == "timestamp")
        self.stage(stamp["id"], "set", "101")
        review = self.review()
        self.assertEqual(review["actionCount"], 10)
        effects = {row["id"] for row in review["changes"]}
        self.assertIn("linked:giftTotal:GiftPoints", effects)
        self.assertIn("linked:arcanaCache:MetaUpgradeCardLayout", effects)
        self.assertEqual(target.read_bytes(), previous_target)
        result = self.apply()
        installed = read_save(target)
        self.assertEqual(installed.timestamp, 101)
        saved = installed.roots[0]
        state = saved["GameState"]
        self.assertEqual(self.path.read_bytes(), later_source)
        self.assertEqual(state["KeepUnknown"], "requested raw value")
        deep = state["UnknownDeep"]
        for _ in range(126):
            deep = deep["Child"]
        self.assertEqual(deep, "preserved at codec depth limit")
        self.assertEqual(state["QuestStatus"]["QuestHelpDora"], "CashedOut")
        self.assertEqual(state["Resources"]["GiftPoints"], 23)
        self.assertEqual(state["GiftRecord"]["Hecate"]["GiftPoints"], 10)
        self.assertEqual(state["GiftResourceRecord"]["GiftPoints"], 14)
        self.assertEqual(state["FishingFails"], 12)
        self.assertEqual(state["MetaUpgradeState"]["ChanneledCast"]["Level"], 2)
        self.assertTrue(state["MetaUpgradeState"]["ChanneledCast"]["Unlocked"])
        self.assertEqual(state["EquippedFamiliar"], "FrogFamiliar")
        self.assertTrue(state["FamiliarsUnlocked"]["FrogFamiliar"])
        self.assertEqual(state["Resources"]["MetaCurrency"], 200)
        self.assertTrue(state["Flags"]["FutureFlag"])
        self.assertIs(state["TextLinesRecord"]["A"], False)
        self.assertEqual(saved["CurrentRun"]["ResourcesGained"]["GiftPoints"], 7)
        self.assertEqual(saved["CurrentRun"]["GiftRecord"]["Hecate"]["GiftPoints"], 1)
        self.assert_snapshot(result, target, previous_target)
        self.assertEqual(self.review()["actionCount"], 0)

    def test_unrelated_container_edits_coexist_with_each_transaction_in_either_order(self):
        for identity, value in (("questClaim:QuestHelpDora", True), ("gift:Hecate:GiftPoints", 10)):
            for reverse in (False, True):
                with self.subTest(identity=identity, reverse=reverse):
                    self.write()
                    self.reload()
                    stamp = next(row for row in self.query(domain="advanced", path=[{"saveContainer": "header"}])["items"]
                                 if row["rawId"] == "timestamp")
                    payload = next(row for row in self.query(domain="advanced")["items"]
                                   if row["path"] == [{"saveContainer": "payload"}])
                    edits = [(identity, "set", value), (stamp["id"], "set", "101"),
                             (payload["id"], "set", {"luaType": "table", "entries": [{"key": node("number", 1), "value": node("number", 9.25)}]})]
                    for entry, operation, after in reversed(edits) if reverse else edits:
                        self.stage(entry, operation, after)
                    self.assertEqual(self.review()["actionCount"], 3)
                    self.apply()
                    saved = read_save(self.path)
                    self.assertEqual(saved.timestamp, 101)
                    self.assertEqual(saved.roots[1:], [9.25])
                    if identity.startswith("questClaim:"):
                        self.assertEqual(saved.roots[0]["GameState"]["Resources"]["GiftPoints"], 23)
                        self.assertEqual(saved.roots[0]["GameState"]["QuestStatus"]["QuestHelpDora"], "CashedOut")
                    else:
                        self.assertEqual(saved.roots[0]["GameState"]["GiftRecord"]["Hecate"]["GiftPoints"], 10)
                        self.assertEqual(saved.roots[0]["GameState"]["GiftResourceRecord"]["GiftPoints"], 14)


    def test_one_browse_uses_one_source_capture_for_all_reward_rows(self):
        ids = json.loads((Path(__file__).resolve().parents[1] / "data/save_native_ids.json").read_bytes())["questIDs"]
        path = self.scripts / "QuestData.lua"
        path.write_text("QuestData = {\n" + "\n".join(
            name + ' = { RewardResourceName = "GiftPoints", RewardResourceAmount = 3 },' for name in sorted(ids)) + "\n}")
        trace = self.base / "installed-source-reads.txt"
        before = trace.read_text().splitlines()
        rows = self.query(domain="quests", search="Quest", limit=200)["items"]
        claims = [r["rawId"] for r in rows if r["id"].startswith("questClaim:")]
        self.assertEqual(Counter(claims), Counter(ids))
        reads = Counter(Path(name) for name in trace.read_text().splitlines()[len(before):])
        expected = ("StoryResetData.lua", "QuestData.lua", "ResourceData.lua", "ResourceLogic.lua", "QuestLogLogic.lua")
        self.assertEqual(reads, Counter(self.scripts / name for name in expected))
        self.stage("questClaim:QuestHelpDora", "set", True)
        path.write_text(path.read_text().replace("Amount = 3", "Amount = 9"))
        with self.assertRaisesRegex(ValueError, "source has changed"):
            self.apply()

    def test_browse_localizes_only_the_displayed_language(self):
        manifest = self.base / "module.json"
        launch_fixture([self.worker, manifest, "quest-reward-labels"],
                       env=probe_environment(manifest),
                       journey="hades2.quest_reward_labels", provisional=True, check=True)
        text_root = self.scripts.parent / "Game/Text"
        expected = [("zh-CN", "多拉的请求", "花蜜", "发放奖励并标记已领取"),
                    ("en", "Dora's request", "Nectar", "Grant reward and mark claimed")]
        for language, title, resource, action in expected:
            (text_root / f"Reward.{language}.sjson").write_text(
                '{ Texts = [{ Id = "QuestHelpDora" DisplayName = "' + title + '" },'
                '{ Id = "GiftPoints" DisplayName = "' + resource + '" }] }')
        for language, title, resource, action in expected:
            rows = self.query(domain="quests", search="QuestHelpDora", language=language)["items"]
            claim = next(row for row in rows if row["id"] == "questClaim:QuestHelpDora")
            self.assertEqual(claim["entityName"], title)
            self.assertEqual(claim["name"], action)
            self.assertEqual(claim["englishName"], "Grant reward and mark claimed")
            self.assertIn(resource, claim["reason"])


def exercise(worker):
    RewardCases.worker = worker
    result = unittest.TextTestRunner(verbosity=1).run(unittest.defaultTestLoader.loadTestsFromTestCase(RewardCases))
    assert result.wasSuccessful()
    print("hades2_swift_quest_rewards_15_source_authority_and_physical_transaction_cases_ok", flush=True)
