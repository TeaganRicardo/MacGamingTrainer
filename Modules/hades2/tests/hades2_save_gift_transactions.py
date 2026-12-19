"""Stored gift quantity, aggregate, native interaction labels and their independent physical owners."""
from hashlib import sha256
import json
import unittest
from pathlib import Path

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase


class GiftTransactions(SwiftSaveCase):
    def start_gifts(self):
        self.start()
        self.saves = self.path.parent
        self.base = self.saves.parent
        self.state = {"Resources": {"GiftPoints": 20}, "Flags": {},
                      "GiftRecord": {"Hecate": {1: "GiftPoints", "GiftPoints": 7, "FutureGift": 2},
                                     "Odysseus": {"GiftPoints": 3}},
                      "GiftResourceRecord": {"GiftPoints": 11, "FutureGift": 2},
                      "GiftTextLinesOrderRecord": {"Hecate": {1: "A", 2: "B"}},
                      "TextLinesRecord": {"A": True}, "KeepUnknown": "yes"}
        self.current = {"GiftRecord": {"Hecate": {"GiftPoints": 1}}, "GiftResourceRecord": {"GiftPoints": 1}}

    def backup(self, receipt, path):
        return self.base / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main" / path.name

    def query(self, **params):
        return self.call("query", **params)

    def write(self):
        self.path.write_bytes(save_bytes([{"GameState": self.state, "CurrentRun": self.current}]))

    def reload(self):
        if self.own:
            self.call("close")
            self.own = {}
        self.reopen()

    def setUp(self):
        self.start_gifts()
        self.write()
        self.reload()

    def test_each_known_special_interaction_keeps_its_authored_counter(self):
        data = Path(__file__).resolve().parents[1] / "data"
        groups = json.loads((data / "save_native_ids.json").read_bytes())["specialInteractionFunctions"]
        labels = json.loads((data / "save_editor_metadata.json").read_bytes())["relationships"]["actionLabels"]
        self.assertLessEqual({handler for handlers in groups.values() for handler in handlers}, labels.keys())
        for language, at, counter in (("en", 2, " count"), ("zh-CN", 1, "次数")):
            rows = {}
            offset = 0
            while True:
                page = self.query(domain="relationships", language=language, offset=offset, limit=200)
                rows.update((row["id"], row) for row in page["items"])
                offset += len(page["items"])
                if offset >= page["total"]:
                    break
                self.assertTrue(page["items"])
            for owner, handlers in groups.items():
                row = rows["specialInteraction:" + owner]
                expected = list(dict.fromkeys(labels[h][at] for h in handlers))
                self.assertEqual(row["name"].split(" · ")[0], " / ".join(expected) + counter)
                self.assertEqual(row["path"], ["GameState", "SpecialInteractRecord", owner])

    def test_existing_quantity_is_editable_despite_nonmatching_event_order(self):
        row = next(row for row in self.query(domain="relationships", language="en", search="Hecate")["items"]
                   if row["id"] == "gift:Hecate:GiftPoints")
        self.assertTrue(row["editable"], "a reliable stored quantity is blocked by unproven order coupling")
        self.assertIn("without replaying a gift", row.get("warning", ""))
        original = self.path.read_bytes()
        self.stage(row["id"], "set", 12)
        self.stage("gift:Odysseus:GiftPoints", "set", 1)
        review = self.review()
        self.assertEqual(review["actionCount"], 2)
        total = next(effect for effect in review["changes"] if effect["id"] == "linked:giftTotal:GiftPoints")
        self.assertEqual((total["before"], total["after"]), (11, 14))
        self.stage(row["id"], "set", 10)
        self.unstage("gift:Odysseus:GiftPoints")
        self.assertEqual(next(effect for effect in self.review()["changes"] if effect["id"] == total["id"])["after"], 14)
        self.assertEqual(self.path.read_bytes(), original)
        result = self.apply()
        saved = read_save(self.path).roots[0]
        self.assertEqual(saved["GameState"]["GiftRecord"]["Hecate"]["GiftPoints"], 10)
        self.assertEqual(saved["GameState"]["GiftResourceRecord"]["GiftPoints"], 14)
        self.assertEqual(saved["GameState"]["GiftRecord"]["Hecate"][1], "GiftPoints")
        self.assertEqual(saved["GameState"]["GiftTextLinesOrderRecord"]["Hecate"][2], "B")
        self.assertEqual(saved["GameState"]["Resources"]["GiftPoints"], 20)
        self.assertEqual(saved["CurrentRun"]["GiftResourceRecord"]["GiftPoints"], 1)
        backup = self.backup(result, self.path)
        self.assertEqual(backup.read_bytes(), original)
        manifest = json.loads((backup.parents[2] / "manifest.json").read_bytes())
        member, = [row for row in manifest["files"] if row["rootId"] == "main" and row["relativePath"] == self.path.name]
        self.assertEqual((member["size"], member["sha256"]), (len(original), sha256(original).hexdigest()))
        self.reload()
        self.assertEqual(self.review()["actionCount"], 0)

    def test_missing_aggregate_is_rebuilt_from_all_reliable_people_and_unknown_resources(self):
        self.state.pop("GiftResourceRecord")
        self.write()
        self.reload()
        self.stage("gift:Hecate:GiftPoints", "set", 8)
        self.stage("gift:Odysseus:GiftPoints", "set", 4)
        self.stage("gift:Hecate:FutureGift", "set", 5)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        self.assertEqual(saved["GiftResourceRecord"]["GiftPoints"], 12)
        self.assertEqual(saved["GiftResourceRecord"]["FutureGift"], 5)

    def test_multiple_deltas_are_combined_before_range_validation(self):
        self.state["GiftResourceRecord"]["GiftPoints"] = 3
        self.write()
        self.reload()
        self.stage("gift:Odysseus:GiftPoints", "set", 8)
        self.stage("gift:Hecate:GiftPoints", "set", 2)
        self.apply()
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["GiftResourceRecord"]["GiftPoints"], 3)

    def test_combined_totals_follow_the_last_contributor_per_resource(self):
        hecate = "gift:Hecate:GiftPoints"
        odysseus = "gift:Odysseus:GiftPoints"
        future = "gift:Hecate:FutureGift"
        self.stage(hecate, "set", 12)
        self.stage(odysseus, "set", 1)
        self.stage(future, "set", 5)
        self.stage("playerStat:TotalTime", "set", 44)

        def effects_by_action():
            return {action["id"]: [(row["id"], row["before"], row["after"]) for row in action["effects"]]
                    for action in self.review()["actions"]}

        self.assertEqual(effects_by_action(), {
            hecate: [], odysseus: [("linked:giftTotal:GiftPoints", 11, 14)],
            future: [("linked:giftTotal:FutureGift", 2, 5)], "playerStat:TotalTime": [],
        })
        self.stage(hecate, "set", 10)
        self.assertEqual(effects_by_action()[odysseus], [("linked:giftTotal:GiftPoints", 11, 12)])
        self.unstage(odysseus)
        self.assertEqual(effects_by_action()[hecate], [("linked:giftTotal:GiftPoints", 11, 14)])

    def test_review_validates_the_combined_total_without_replaying_isolated_deltas(self):
        self.state["GiftResourceRecord"]["GiftPoints"] = 3
        self.write()
        self.reload()
        original = self.path.read_bytes()
        self.stage("gift:Odysseus:GiftPoints", "set", 12)  # +9
        review = self.stage("gift:Hecate:GiftPoints", "set", 0)  # -7, invalid alone
        self.assertEqual((review["actionCount"], review["effectCount"]), (2, 1))
        self.assertEqual([(action["id"], row["before"], row["after"])
                          for action in review["actions"] for row in action["effects"]],
                         [("gift:Hecate:GiftPoints", 3, 5)])
        with self.assertRaises(Refused):
            self.unstage("gift:Odysseus:GiftPoints")
        self.assertEqual(self.path.read_bytes(), original)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        self.assertEqual(saved["GiftResourceRecord"]["GiftPoints"], 5)
        self.assertEqual(saved["GiftRecord"]["Hecate"]["GiftPoints"], 0)
        self.assertEqual(saved["GiftRecord"]["Odysseus"]["GiftPoints"], 12)

    def test_ambiguity_is_scoped_to_actual_required_owner(self):
        self.state["GiftRecord"]["Hecate"] = [("GiftPoints", 7), ("GiftPoints", 9), ("FutureGift", 2)]
        self.write()
        self.reload()
        rows = {row["id"]: row for row in self.query(domain="relationships", search="Hecate")["items"]}
        self.assertFalse(rows["gift:Hecate:GiftPoints"]["editable"])
        self.assertTrue(rows["gift:Hecate:FutureGift"]["editable"])
        self.stage("gift:Hecate:FutureGift", "set", 3)
        with self.assertRaises(Refused):
            self.stage("gift:Hecate:GiftPoints", "set", 4)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        self.assertEqual([value for key, value in saved["GiftRecord"]["Hecate"].pairs if key == "GiftPoints"], [7, 9])
        self.assertEqual(saved["GiftResourceRecord"]["FutureGift"], 3)

    def test_bad_values_and_explicit_aggregate_overlaps_preserve_intent(self):
        self.stage("gift:Hecate:GiftPoints", "set", 8)
        for value in (-1, 1.5, True, {"luaType": "number", "encoding": "nonfinite", "value": "inf"}):
            with self.assertRaises(Refused):
                self.stage("gift:Hecate:GiftPoints", "set", value)
        with self.assertRaisesRegex(RuntimeError, "Out of range float values"):
            self.stage("gift:Hecate:GiftPoints", "set", float("inf"))
        aggregate = next(row for row in self.query(domain="advanced", path=["GameState", "GiftResourceRecord"])["items"]
                         if row["rawId"] == "GiftPoints")
        with self.assertRaises(Refused):
            self.stage(aggregate["id"], "set", 99)
        held = self.review()
        original = self.path.read_bytes()
        with self.assertRaises(Refused) as conflict:
            self.stage(aggregate["id"], "set", 11)
        self.assertEqual(conflict.exception.error["presentation"], "hades2.saveEditor.error.typedLuaConflict")
        def physical(person, resource):
            return next(row["id"] for row in self.rows(["GameState", "GiftRecord", person]) if row["rawId"] == resource)
        for value in (7, 9):
            with self.assertRaises(Refused):
                self.stage(physical("Hecate", "GiftPoints"), "set", value)
        self.assertEqual(self.stage(physical("Odysseus", "GiftPoints"), "set", 3), held)
        self.assertEqual(self.stage(physical("Hecate", "FutureGift"), "set", 2), held)
        self.assertEqual(self.review(), held)
        self.assertEqual(self.path.read_bytes(), original)
        self.cancel()
        raw = self.stage(aggregate["id"], "set", 99)
        with self.assertRaises(Refused):
            self.stage("gift:Hecate:GiftPoints", "set", 8)
        self.assertEqual(self.review(), raw)

    def test_missing_interaction_owners_are_created_and_observed_unknown_counts_are_writable(self):
        self.stage("interaction:NPC_Dora_01", "set", 4)
        self.stage("specialInteraction:NPC_Dora_01", "set", 2)
        self.stage("objective:OpenInventory", "set", 6)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        self.assertEqual(saved["NPCInteractions"]["NPC_Dora_01"], 4)
        self.assertEqual(saved["SpecialInteractRecord"]["NPC_Dora_01"], 2)
        self.assertEqual(saved["ObjectivesCompleted"]["OpenInventory"], 6)
        self.state.update(NPCInteractions={"NPC_Dora_01": 4, "FutureNPC": 8},
                          SpecialInteractRecord={"NPC_Dora_01": 2}, ObjectivesCompleted={"OpenInventory": 6})
        self.write()
        self.reload()
        self.stage("interaction:FutureNPC", "set", 10)
        self.apply()
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["NPCInteractions"]["FutureNPC"], 10)

    def test_unknown_observed_interaction_values_use_their_actual_scalar_type(self):
        self.state["NPCInteractions"] = {"FutureFraction": -2.5, "FutureString": " original "}
        self.state["SpecialInteractRecord"] = {"FutureBoolean": True}
        self.write()
        self.reload()
        unknown = next(row for row in self.query(domain="relationships", search="FutureString", language="en")["items"]
                       if row["id"] == "interaction:FutureString")
        self.assertIn("not catalogued", unknown.get("warning", ""))
        self.stage("interaction:FutureFraction", "set", -3.25)
        self.stage("interaction:FutureString", "set", " ")
        self.stage("specialInteraction:FutureBoolean", "set", False)
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        self.assertEqual(saved["NPCInteractions"]["FutureFraction"], -3.25)
        self.assertEqual(saved["NPCInteractions"]["FutureString"], " ")
        self.assertIs(saved["SpecialInteractRecord"]["FutureBoolean"], False)

    def test_aggregate_reconstruction_owns_all_contributing_quantity_inputs(self):
        self.state.pop("GiftResourceRecord")
        self.write()
        self.reload()
        self.stage("gift:Hecate:GiftPoints", "set", 8)
        other = next(row for row in self.query(domain="advanced", path=["GameState", "GiftRecord", "Odysseus"])["items"]
                     if row["rawId"] == "GiftPoints")
        original = self.path.read_bytes()
        held = self.review()
        self.assertEqual(self.stage(other["id"], "set", 3), held)  # No change to reconstruction inputs.
        with self.assertRaises(Refused):
            self.stage(other["id"], "set", 20)
        self.assertEqual(self.review(), held)
        self.assertEqual(self.path.read_bytes(), original)


def exercise(worker):
    GiftTransactions.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(GiftTransactions))
    assert result.wasSuccessful()
    print("hades2_native_gift_quantities_aggregates_and_relationship_mutations_ok", flush=True)
