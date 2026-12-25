"""Physically addressed Advanced fields, duplicate keys and exact scalar encodings."""
from contextlib import contextmanager
import copy
import json
import math
import struct
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase, node


class AdvancedEdits(SwiftSaveCase):
    def setUp(self):
        self.start()
        self.raw = {"Boolean": True, "Number": 3.5, "String": " old ", "Nil": None,
                    "Members": [(True, "bool"), (1.0, "number"), ("1", "string")],
                    "Bytes": b"\xff\x00raw".decode("utf8", "surrogateescape"), "Unknown": {"Keep": "unchanged"}}
        self.state = {"Resources": {"MetaCurrency": 10.0},
                      "MetaUpgradeState": {"LowManaDamageBonus": {"Unlocked": True, "Equipped": True, "Level": 2}},
                      "MetaUpgradeCostCache": 2.0, "Raw": self.raw}
        self.root = {"GameState": self.state, "CurrentRun": {}}
        self.install()

    def install(self, root=None):
        self.path.write_bytes(save_bytes([self.root if root is None else root], timestamp=123))
        self.original = self.path.read_bytes()
        self.reopen()

    def rows(self, path=("GameState", "Raw")):
        return super().rows(path)

    def row(self, key, path=("GameState", "Raw")):
        return next(row for row in self.rows(path) if row["rawId"] == key)

    def assert_physical_members(self, value, typed):
        self.assertEqual(value.array_size, typed["arraySize"])
        self.assertEqual(len(value.pairs) - value.array_size, typed["hashSize"])
        # This fixture contains only scalar keys and values; compare key types
        # as well as payloads, since Lua true and the numeric key 1 are distinct.
        def scalar(v):
            kind = "boolean" if type(v) is bool else "number" if isinstance(v, float) else "string"
            return node(kind, v)
        self.assertEqual([{"key": scalar(k), "value": scalar(v)} for k, v in value.pairs], typed["entries"])

    @contextmanager
    def refusal(self, presentation):
        with self.assertRaises(Refused) as failed:
            yield
        error = failed.exception.error
        self.assertEqual((error["code"], error["presentation"]), ("invalid_request", presentation))

    def test_unknown_scalars_are_writable_by_actual_type_then_apply_and_reopen(self):
        for key, value in (("Boolean", False), ("Number", -42.25), ("String", "  new value  ")):
            row = self.row(key)
            self.assertTrue(row["editable"], "Unique unknown scalar is technically writable, not read-only")
            self.assertIn("set", row["mutationKinds"])
            self.stage(row["id"], "set", value)
        self.assertEqual(self.path.read_bytes(), self.original)
        self.assertEqual(self.row("Number")["value"], 3.5)
        self.assertEqual(self.review()["actionCount"], 3)
        result = self.apply()
        self.assertTrue(result["verified"])
        backup = self.path.parents[1] / "data/saves/snapshots" / result["previousSnapshotId"] / "files/main/Profile1.sav"
        self.assertEqual(backup.read_bytes(), self.original)
        reopened = read_save(self.path)
        raw = reopened.roots[0]["GameState"]["Raw"]
        self.assertIs(raw["Boolean"], False)
        self.assertEqual(raw["Number"], -42.25)
        self.assertEqual(raw["String"], "  new value  ")
        self.assertEqual(raw["Unknown"]["Keep"], "unchanged")
        self.assertEqual(raw["Bytes"].encode("utf8", "surrogateescape"), b"\xff\x00raw")
        self.assertEqual(reopened.header["timestamp"], 123)

    def test_derived_arcana_effects_conflict_with_raw_edits_in_both_staging_orders(self):
        cache = self.row("MetaUpgradeCostCache", path=("GameState",))
        card_id = "card:LowManaDamageBonus:Equipped"
        self.stage(cache["id"], "set", 10)
        with self.assertRaises(Refused):
            self.stage(card_id, "set", False)
        self.assertEqual([action["entryId"] for action in self.review()["actions"]], [cache["id"]])
        self.unstage(cache["id"])
        self.stage(card_id, "set", False)
        with self.assertRaises(Refused):
            self.stage(cache["id"], "set", 10)
        self.assertEqual([action["entryId"] for action in self.review()["actions"]], [card_id])
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]
        self.assertEqual(saved["MetaUpgradeCostCache"], 0)
        self.assertIsNone(saved["MetaUpgradeState"]["LowManaDamageBonus"].get("Equipped"))

    def test_arcana_keeps_ownership_of_a_cache_whose_projected_value_is_unchanged(self):
        key = "MetaUpgradeMaxLevelCountCache"
        self.state[key] = 1.0
        self.install()
        cache_id = self.row(key, ("GameState",))["id"]
        card_id = "card:LowManaDamageBonus:Level"
        raw_action = (cache_id, "set", node("number", 7))
        card_action = (card_id, "set", 3)
        for first, second in ((raw_action, card_action), (card_action, raw_action)):
            with self.subTest(first=first[0]):
                self.cancel()
                self.stage(*first)
                with self.refusal("hades2.saveEditor.error.typedLuaConflict"):
                    self.stage(*second)
                review = self.review()
                self.assertEqual([action["entryId"] for action in review["actions"]], [first[0]])
                self.assertNotIn(key, {row["rawId"] for row in review["changes"] if row["id"].startswith("linked:")})

        self.cancel()
        self.stage(*raw_action)
        self.assertTrue(self.apply()["verified"])
        self.assertEqual(read_save(self.path).roots[0]["GameState"][key], 7)
        self.stage(card_id, "set", 3)
        self.stage(self.row("Number")["id"], "set", 4)
        self.assertTrue(self.apply()["verified"])
        saved = read_save(self.path).roots[0]["GameState"]
        self.assertEqual(saved[key], 1)
        self.assertEqual(saved["MetaUpgradeState"]["LowManaDamageBonus"]["Level"], 3)
        self.assertEqual(saved["Raw"]["Number"], 4)

    def test_arcana_reset_owns_an_unchanged_card_field_but_allows_independent_siblings(self):
        name = "LowManaDamageBonus"
        card_path = ("GameState", "MetaUpgradeState", name)
        card = self.state["MetaUpgradeState"][name]
        card["Level"], card["UnknownNote"] = 1.0, "old"
        self.install()
        self.stage(f"card:{name}:Unlocked", "set", False)
        raw_level = self.row("Level", card_path)["id"]
        with self.refusal("hades2.saveEditor.error.typedLuaConflict"):
            self.stage(raw_level, "set", 3)
        raw_sibling = self.row("UnknownNote", card_path)["id"]
        self.stage(raw_sibling, "set", "new")
        self.assertTrue(self.apply()["verified"])
        saved = read_save(self.path).roots[0]["GameState"]["MetaUpgradeState"][name]
        self.assertIsNone(saved.get("Unlocked"))
        self.assertEqual(saved["Level"], 1)
        self.assertEqual(saved["UnknownNote"], "new")

    def test_typed_and_delimited_paths_round_trip_through_apply(self):
        root = self.root
        state = root["GameState"]
        state["MixedKeys"] = [
            (1.0, "numeric"), ("1.0", "text"), (True, "boolean"), ("True", "textual boolean"),
        ]
        state["a/b"] = {"c": "first"}
        state["a"] = {"b/c": "second"}
        self.install(root)

        mixed_path = ["GameState", "MixedKeys"]
        page = self.call("query", domain="advanced", path=mixed_path)
        rows = page["items"]
        self.assertEqual(page["total"], 4)
        self.assertEqual(len({row["id"] for row in rows}), 4)
        self.assertEqual({type(row["path"][-1]) for row in rows}, {int, str, bool})
        self.assertTrue(all(row["editable"] and "set" in row["mutationKinds"] for row in rows))
        self.assertEqual(self.call("query", domain="advanced", path=mixed_path)["items"], rows)
        paged = self.call("query", domain="advanced", path=mixed_path, offset=1, limit=2)
        self.assertEqual([row["id"] for row in paged["items"]], [row["id"] for row in rows[1:3]])

        first, = self.rows(("GameState", "a/b"))
        second, = self.rows(("GameState", "a"))
        self.assertEqual(first["path"], ["GameState", "a/b", "c"])
        self.assertEqual(second["path"], ["GameState", "a", "b/c"])
        self.assertNotEqual(first["id"], second["id"])

        before = self.path.read_bytes()
        changed = [f"changed {index}" for index in range(len(rows))]
        for row, value in zip(rows, changed):
            self.stage(row["id"], "set", value)
        self.assertEqual(self.review()["actionCount"], 4)
        self.assertEqual(self.path.read_bytes(), before)
        self.assertTrue(self.apply()["verified"])
        state = read_save(self.path).roots[0]["GameState"]
        self.assertEqual([state["MixedKeys"][row["path"][-1]] for row in rows], changed)
        self.assertEqual(state["a/b"]["c"], "first")
        self.assertEqual(state["a"]["b/c"], "second")

    def test_members_have_independent_revisable_actions_and_real_key_types(self):
        members = self.row("Members")
        self.stage(members["id"], "addMembership", {"key": node("string", "New"), "value": node("number", 8)})
        self.stage(members["id"], "addMembership", {"key": node("boolean", False), "value": node("string", "false key")})
        review = self.review()
        self.assertEqual(review["actionCount"], 2)
        action = next(action for action in review["actions"] if action["rawId"] == "New")
        self.stage(action["entryId"], "set", node("number", 9))
        self.assertEqual(self.detail(action["entryId"])["typedValue"], node("number", 9))
        detail = self.detail(members["id"])
        self.assertEqual(next(e["value"]["value"] for e in detail["typedValue"]["entries"] if e["key"] == node("string", "New")), 9)
        self.unstage(next(action["entryId"] for action in review["actions"] if action["rawId"] == "False"))
        self.stage(members["id"], "removeMembership", {"key": node("boolean", True)})
        self.apply()
        after = read_save(self.path).roots[0]["GameState"]["Raw"]["Members"]
        with self.assertRaises(KeyError):
            after[True]
        self.assertEqual(after[1.0], "number")
        self.assertEqual(after["1"], "string")
        self.assertEqual(after["New"], 9)

    def test_table_detail_and_binary_values_round_trip_without_reclassification(self):
        row = self.row("Members")
        self.assertNotIn("typedValue", row, "lazy table query serialized the whole subtree")
        detail = self.detail(row["id"])
        replacement = copy.deepcopy(detail["typedValue"])
        replacement["entries"].append({"key": node("string", "Nested"),
            "value": {"luaType": "table", "entries": [{"key": node("number", 2), "value": node("nil", None)}]}})
        replacement["hashSize"] += 1
        self.stage(row["id"], "set", replacement)
        review = self.review()
        expected = copy.deepcopy(replacement)
        expected["entries"][-1]["value"].update(arraySize=0, hashSize=1)
        self.assertEqual(review["actions"][0]["typedAfter"], expected)
        self.unstage(row["id"])
        binary = self.row("Bytes")
        self.assertEqual(binary["valueType"], "binary")
        self.assertIsNone(binary["value"])
        self.stage(binary["id"], "set", {"luaType": "string", "encoding": "base64", "value": "AP8="})
        self.stage(row["id"], "set", replacement)
        self.apply()
        raw = read_save(self.path).roots[0]["GameState"]["Raw"]
        self.assertEqual(raw["Bytes"].encode("utf8", "surrogateescape"), b"\x00\xff")
        self.assertIsNone(raw["Members"]["Nested"][2])

    def test_nil_set_and_field_delete_have_distinct_presence_and_revision(self):
        row = self.row("Nil")
        review = self.stage(row["id"], "unset")
        self.assertEqual(review["actionCount"], 1)
        self.assertFalse(review["actions"][0]["afterPresent"])
        self.stage(row["id"], "set", node("nil", None))
        self.assertEqual(self.review()["actionCount"], 0)
        self.stage(row["id"], "unset")
        self.apply()
        raw = read_save(self.path).roots[0]["GameState"]["Raw"]
        with self.assertRaises(KeyError):
            raw["Nil"]

    def test_physical_duplicate_reads_sets_and_removals_never_choose_an_entry(self):
        # Retired Python LuaTable setter behavior now crosses the real physical
        # field API instead of testing methods on a second in-memory codec.
        self.raw["Duplicate"] = [("MetaCurrency", 5), ("MetaCurrency", 99), ("SafeUnrelated", 7)]
        self.raw["Numeric"] = [(1, "integer"), (1.0, "float"), (True, "boolean")]
        self.install()
        path = ("GameState", "Raw", "Duplicate")
        rows = self.rows(path)
        self.assertEqual([r["value"] for r in rows[:2]], [None, None])
        self.assertEqual(len({r["id"] for r in rows[:2]}), 2)
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["Raw"]["Duplicate"].pairs[:2],
                         [("MetaCurrency", 5), ("MetaCurrency", 99)])
        self.assertTrue(all(r["pathAmbiguous"] and not r["editable"] for r in rows[:2]))
        for row in rows[:2]:
            for op, after in (("set", 8), ("unset", None)):
                with self.assertRaises(Refused):
                    self.stage(row["id"], op, after)
        numeric = self.rows(("GameState", "Raw", "Numeric"))
        self.assertTrue(all(r["pathAmbiguous"] and not r["editable"] for r in numeric[:2]))
        self.assertTrue(numeric[2]["editable"] and numeric[2]["value"] == "boolean")
        self.assertEqual(self.path.read_bytes(), self.original)
        self.stage(rows[2]["id"], "set", 8)
        self.apply()
        raw = read_save(self.path).roots[0]["GameState"]["Raw"]
        self.assertEqual(raw["Duplicate"].pairs, [("MetaCurrency", 5), ("MetaCurrency", 99), ("SafeUnrelated", 8)])
        self.assertTrue(type(raw["Numeric"].pairs[2][0]) is bool)
        self.assertEqual(raw["Numeric"].pairs[2][1], "boolean")

    def test_semantic_owners_refuse_duplicate_root_leaves_and_linked_fields(self):
        def state_root(state):
            return {"GameState": state, "CurrentRun": {}}

        def duplicate(key, left, right):
            return [(key, left), (key, right)]

        def refuse(entry_id, value):
            prefix, identity, *_ = entry_id.split(":")
            domain = {"resource": "resources", "playerStat": "playerStats", "flag": "flags",
                      "interaction": "relationships", "card": "arcana", "weapon": "weapons", "familiar": "weapons"}[prefix]
            rows = self.call("query", domain=domain, search=identity)["items"]
            field, = [row for row in rows if row["id"] == entry_id]
            self.assertEqual((field["editable"], field["ownerState"], field["blockReasonCode"]),
                             (False, "ambiguous", "ambiguousOwner"))
            with self.assertRaises(Refused) as failed:
                self.stage(entry_id, "set", value)
            self.assertEqual(failed.exception.error["code"], "invalid_request")

        def resources(amount):
            return {"Resources": {"MetaCurrency": amount}}

        self.install(duplicate("GameState", resources(5.0), resources(99.0)))
        refuse("resource:MetaCurrency", 10)
        self.assertEqual(self.review()["count"], 0)

        balances = [("MetaCurrency", 5.0), ("MetaCurrency", 99.0), ("GiftPoints", 1.0)]
        self.install(state_root([
            ("Resources", balances), ("GameplayTime", 10.0), ("GameplayTime", 20.0),
        ]))
        self.stage("resource:GiftPoints", "set", 2)
        before = self.path.read_bytes()
        refuse("resource:MetaCurrency", 42)
        refuse("playerStat:GameplayTime", 300.0)
        review = self.review()
        self.assertEqual(review["count"], 1)
        self.assertEqual(review["changes"][0]["id"], "resource:GiftPoints")
        self.assertEqual(self.path.read_bytes(), before)

        weapons = [("WorldUpgrades", {}), ("WorldUpgradesAdded", {})]
        arcana = {"ChanneledCast": [("Unlocked", True), ("Level", 2.0), ("Level", 3.0)]}
        cases = (
            ([("Flags", {}), ("Flags", {"HasPinnedAnyBoon": True}),
              ("Resources", {"MetaCurrency": 5.0})], "flag:HasPinnedAnyBoon", True),
            ([("NPCInteractions", duplicate("NPC_Nemesis_01", 1.0, 8.0)),
              ("Resources", {"MetaCurrency": 5.0})], "interaction:NPC_Nemesis_01", 4),
            ([("QuestStatus", {}), ("MetaUpgradeState", arcana)], "card:ChanneledCast:Level", 3),
            ([*weapons, ("WeaponsUnlocked", duplicate("WeaponDagger", True, False))],
             "weapon:WeaponDagger", False),
            ([*weapons, ("WeaponsUnlocked", {}), ("FamiliarsUnlocked", duplicate("CatFamiliar", True, False))],
             "familiar:CatFamiliar", False),
        )
        for state, entry, value in cases:
            with self.subTest(entry=entry):
                self.install(state_root(state))
                refuse(entry, value)
                self.assertEqual(self.review()["count"], 0)

    def test_duplicate_paths_are_specific_read_only_and_do_not_block_other_fields(self):
        state = self.state
        state["Raw"] = [
            *state["Raw"].items(),
            ("Duplicates", [("same", 1), ("same", 2)]),
            ("Twice", {"Name": "first"}), ("Twice", {"Name": "second"}),
        ]
        self.install()
        duplicate_path = ("GameState", "Raw", "Duplicates")
        rows = self.rows(duplicate_path)
        self.assertEqual(len(rows), 2)
        self.assertEqual(len({row["id"] for row in rows}), 2)
        self.assertEqual(self.rows(duplicate_path), rows)
        self.assertTrue(all(row["pathAmbiguous"] and not row["editable"] and row["readOnlyReason"] for row in rows))
        containers = [row for row in self.rows() if row["rawId"] == "Twice"]
        self.assertEqual(len(containers), 2)
        self.assertEqual(len({row["id"] for row in containers}), 2)
        self.assertTrue(all(row["pathAmbiguous"] and row["childCount"] == 1 for row in containers))
        with self.refusal("hades2.saveEditor.error.invalidQuery"):
            self.rows(("GameState", "Raw", "Twice"))
        self.assertEqual(len(self.rows(("GameState", "Raw", "Unknown"))), 1)
        with self.assertRaises(ValueError):
            self.stage(rows[0]["id"], "set", 4)
        self.stage(self.row("Number")["id"], "set", 4)
        self.assertEqual(self.review()["actionCount"], 1)

    def test_typed_table_edits_preserve_native_number_bits(self):
        payload_bits = bytes.fromhex("010000000000f8ff")
        nested_bits = [(key, bytes.fromhex(bits)) for key, bits in (
            ("Duplicate", "020000000000f07f"),
            ("Duplicate", "030000000000f87f"),
            ("PositiveZero", "0000000000000000"),
            ("NegativeZero", "0000000000000080"),
            ("PositiveInfinity", "000000000000f07f"),
            ("NegativeInfinity", "000000000000f0ff"),
        )]
        unknown = self.raw["Unknown"]
        unknown["Payload"] = struct.unpack("<d", payload_bits)[0]
        unknown["Nested"] = [(key, struct.unpack("<d", bits)[0]) for key, bits in nested_bits]
        self.install()

        row = self.row("Unknown")
        before = self.detail(row["id"])["typedValue"]
        duplicates = [item for item in self.rows((*row["path"], "Nested")) if item["rawId"] == "Duplicate"]
        self.assertEqual(len(duplicates), 2)
        for item in duplicates:
            # Query identifies both physical occurrences. Ambiguous Detail
            # refuses to substitute an effective key for either (#1466).
            self.assertTrue(item["pathAmbiguous"] and not item["editable"] and item["readOnlyReason"])
            with self.refusal("hades2.saveEditor.error.invalidQuery"):
                self.detail(item["id"])
        self.assertEqual(self.stage(row["id"], "set", before)["actionCount"], 0)

        replacement = copy.deepcopy(before)
        keep = next(entry for entry in replacement["entries"] if entry["key"]["value"] == "Keep")
        keep["value"]["value"] = "changed"
        review = self.stage(row["id"], "set", replacement)
        self.assertEqual(review["actionCount"], 1)
        self.assertEqual(review["effectCount"], 0)
        action = review["actions"][0]
        self.assertEqual(action["typedBefore"], before)
        self.assertEqual(action["typedAfter"], replacement)
        json.dumps(review, allow_nan=False)
        self.assertTrue(self.apply()["verified"])

        saved = read_save(self.path).roots[0]["GameState"]["Raw"]["Unknown"]
        self.assertEqual(saved["Keep"], "changed")
        self.assertEqual(struct.pack("<d", saved["Payload"]), payload_bits)
        self.assertEqual([(key, struct.pack("<d", value)) for key, value in saved["Nested"].pairs], nested_bits)

        payload = self.row("Payload", row["path"])
        legacy_nan = {"luaType": "number", "encoding": "nonfinite", "value": "nan"}
        review = self.stage(payload["id"], "set", legacy_nan)
        self.assertEqual(review["actionCount"], 1)
        action = review["actions"][0]
        self.assertEqual(action["typedBefore"], {
            "luaType": "number", "encoding": "ieee754", "value": payload_bits.hex()})
        self.assertEqual(action["typedAfter"], legacy_nan)
        self.assertTrue(self.apply()["verified"])
        saved = read_save(self.path).roots[0]["GameState"]["Raw"]["Unknown"]
        self.assertEqual(struct.pack("<d", saved["Payload"]), struct.pack("<d", float("nan")))
        self.assertEqual(self.stage(payload["id"], "set", legacy_nan)["actionCount"], 0)

    def test_wrong_types_nonfinite_and_overlapping_intents_preserve_basket(self):
        numeric = self.row("Number")
        for value in (float("nan"), float("inf")):
            # These are not valid JSON. An explicit tagged nonfinite number
            # is independently exercised below and in the container coverage.
            with self.assertRaisesRegex(RuntimeError, "not JSON compliant"):
                self.stage(numeric["id"], "set", value)
            self.assertNotIn("reply", self.session.steps[-1])
        for value in (True, "123", 9007199254740993):
            with self.assertRaises(ValueError):
                self.stage(numeric["id"], "set", value)
        for bits in (None, "010000000000f8f", "x10000000000f8ff", " 10000000000f8ff"):
            with self.assertRaises(ValueError):
                self.stage(numeric["id"], "set", {**node("number", bits), "encoding": "ieee754"})
        self.stage(numeric["id"], "set", 5)
        with self.assertRaisesRegex(ValueError, "overlap"):
            self.stage(self.row("Raw", ("GameState",))["id"], "unset")
        self.assertEqual(self.review()["actionCount"], 1)
        self.cancel()
        self.stage("resource:MetaCurrency", "set", 20)
        raw_resource = self.row("MetaCurrency", ("GameState", "Resources"))
        with self.refusal("hades2.saveEditor.error.typedLuaConflict"):
            self.stage(raw_resource["id"], "set", 30)
        self.assertEqual(self.review()["actionCount"], 1)

    def test_integers_beyond_64_bits_reach_the_save_exactly_or_not_at_all(self):
        exact, inexact = 2**64, 2**64 + 1
        self.raw["Wide"] = [(float(exact), {"Child": "old"}), (1.0, {"Child": "one"})]
        self.install()
        wide = ("GameState", "Raw", "Wide")
        for component in (inexact, node("number", inexact)):
            with self.refusal("hades2.saveEditor.error.invalidQuery"):
                self.rows((*wide, component))
        number, members = self.row("Number"), self.row("Members")
        nested = {"luaType": "table", "entries": [{"key": node("number", inexact), "value": node("number", 1)}]}
        for value in (inexact, node("number", inexact), nested):
            with self.refusal("hades2.saveEditor.error.typedLuaMutation"):
                self.stage(number["id"], "set", value)
        with self.refusal("hades2.saveEditor.error.typedLuaMutation"):
            self.stage(members["id"], "addMembership", {"key": node("number", inexact), "value": node("number", 1)})
        self.assertEqual(self.review()["actionCount"], 0)

        # The path spelling 1 or 1.0 is part of the entry ID, not of the Lua key.
        one, real = self.rows((*wide, 1))[0], self.rows((*wide, 1.0))[0]
        self.assertNotEqual(one["id"], real["id"])
        self.assertEqual(one["value"], real["value"])

        child, = self.rows((*wide, exact))
        self.stage(child["id"], "set", "changed")
        self.stage(number["id"], "set", exact)
        self.stage(members["id"], "addMembership", {"key": node("number", exact), "value": node("number", 2**53 + 2)})
        self.apply()
        saved = read_save(self.path).roots[0]["GameState"]["Raw"]
        self.assertEqual((saved["Number"], saved["Wide"][float(exact)]["Child"]), (float(exact), "changed"))
        self.assertEqual(saved["Members"][float(exact)], 2**53 + 2)

    def test_advanced_bypasses_semantic_whitelist_but_not_linked_action_conflicts(self):
        raw_resource = self.row("MetaCurrency", ("GameState", "Resources"))
        self.stage(raw_resource["id"], "set", -10)
        self.apply()
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["Resources"]["MetaCurrency"], -10)
        self.stage("card:LowManaDamageBonus:Unlocked", "set", False)
        level = self.row("Level", ("GameState", "MetaUpgradeState", "LowManaDamageBonus"))
        with self.refusal("hades2.saveEditor.error.typedLuaConflict"):
            self.stage(level["id"], "set", 3)
        self.assertEqual(self.review()["actionCount"], 1)

    def test_signed_zero_and_physical_table_edits_are_not_discarded_as_noops(self):
        raw = self.raw
        raw["SignedZero"] = 0.0
        raw["NestedZero"] = {"Value": 0.0}
        self.install()
        scalar = self.row("SignedZero")
        self.stage(scalar["id"], "set", -0.0)
        nested = self.row("NestedZero")
        replacement = self.detail(nested["id"])["typedValue"]
        replacement["entries"][0]["value"]["value"] = -0.0
        self.stage(nested["id"], "set", replacement)
        members = self.row("Members")
        replacement = self.detail(members["id"])["typedValue"]
        replacement["arraySize"], replacement["hashSize"] = 1, len(replacement["entries"]) - 1
        replacement["entries"].reverse()
        self.stage(members["id"], "set", replacement)
        self.assertEqual(self.review()["actionCount"], 3)
        self.apply()
        installed = read_save(self.path).roots[0]["GameState"]["Raw"]
        self.assertEqual(math.copysign(1.0, installed["SignedZero"]), -1.0)
        self.assertEqual(math.copysign(1.0, installed["NestedZero"]["Value"]), -1.0)
        self.assert_physical_members(installed["Members"], replacement)

        allocation = self.detail(members["id"])["typedValue"]
        allocation["arraySize"], allocation["hashSize"] = 0, len(allocation["entries"])
        self.stage(members["id"], "set", allocation)
        self.assertEqual(self.review()["actionCount"], 1)
        self.apply()
        installed = read_save(self.path).roots[0]["GameState"]["Raw"]["Members"]
        self.assertEqual(installed.array_size, 0)
        self.assert_physical_members(installed, allocation)
        reordered = copy.deepcopy(allocation)
        reordered["entries"].reverse()
        self.stage(members["id"], "set", reordered)
        self.stage(scalar["id"], "set", 0.0)
        self.assertEqual(self.review()["actionCount"], 2)
        self.apply()
        installed = read_save(self.path).roots[0]["GameState"]["Raw"]
        self.assertEqual(math.copysign(1.0, installed["SignedZero"]), 1.0)
        self.assert_physical_members(installed["Members"], reordered)

    def test_real_command_validation_accepts_typed_detail_and_long_unique_identity(self):
        key = "LongUniqueKey" * 50
        self.raw[key] = "text"
        self.install()
        entry = self.row(key)
        self.assertGreater(len(entry["id"]), 512)
        self.assertEqual(self.detail(entry["id"])["typedValue"], node("string", "text"))
        review = self.stage(entry["id"], "set", "  exact  ")
        self.assertEqual(review["actionCount"], 1)
        self.apply()
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["Raw"][key], "  exact  ")

    def test_encoded_byte_keys_and_nonfinite_values_do_not_poison_other_rows(self):
        raw = self.raw
        byte_key = b"\xffkey".decode("utf8", "surrogateescape")
        raw[byte_key] = {"Child": "old"}
        raw["BadNumber"] = float("inf")
        self.install()
        bad = self.row("BadNumber")
        self.assertTrue(bad["editable"])
        self.assertEqual(bad["typedValue"], {"luaType": "number", "encoding": "nonfinite", "value": "inf"})
        tagged = {"luaType": "string", "encoding": "base64", "value": "/2tleQ=="}
        byte_row = next(r for r in self.rows() if r["path"][-1] == tagged)
        child = self.rows(byte_row["path"])[0]
        self.stage(child["id"], "set", "new")
        self.stage(self.row("String")["id"], "set", "other")
        self.apply()
        after = read_save(self.path).roots[0]["GameState"]["Raw"]
        self.assertEqual(after[byte_key]["Child"], "new")
        self.assertEqual(after["BadNumber"], float("inf"))

    def test_namespace_root_is_protected_but_its_independent_typed_child_is_writable(self):
        # #1713 made the children addressable but explicitly retained the namespace roots.
        state = self.row("GameState", ())
        self.assertFalse(state["editable"])
        with self.assertRaises(Refused):
            self.stage(state["id"], "set", node("string", "invalid reserved root replacement"))
        self.assertEqual(self.path.read_bytes(), self.original)
        raw = self.row("Raw", ("GameState",))
        self.stage(raw["id"], "set", node("string", "explicit raw replacement"))
        self.apply()
        self.assertEqual(read_save(self.path).roots[0]["GameState"]["Raw"], "explicit raw replacement")

    def test_codec_depth_failure_is_rejected_before_replacing_acknowledged_intent(self):
        row = self.row("Number")
        self.stage(row["id"], "set", 7)
        deep = node("number", 1)
        for _ in range(128):
            deep = {"luaType": "table", "entries": [{"key": node("string", "Child"), "value": deep}]}
        with self.assertRaises(Refused) as error:
            self.stage(row["id"], "set", deep)
        self.assertEqual(error.exception.error["presentation"], "hades2.saveEditor.error.typedLuaMutation")
        self.assertEqual(error.exception.error["diagnostic"], "Luabins nesting exceeds 128.")
        self.assertEqual(self.review()["actions"][0]["after"], 7)


def exercise(worker):
    AdvancedEdits.worker = worker
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(AdvancedEdits)
    result = unittest.TextTestRunner().run(suite)
    assert result.wasSuccessful()
    print(f"hades2_advanced_{result.testsRun}_physical_field_cases_ok", flush=True)
