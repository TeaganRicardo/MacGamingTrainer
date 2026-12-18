"""Typed Advanced edits cross the real codec and recoverable Core transaction."""

import copy
import json
import math
from pathlib import Path
import struct
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))
from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_service import CoreSaveService
from games.hades2.save_document import Hades2SaveDocument, Hades2SaveHeader, LuaTable
from games.hades2.save_workspace import Hades2SaveWorkspace
from games.hades2 import save_advanced
from games.hades2.command_contract import Hades2CommandContract


def table(entries):
    entries = list(entries.items()) if isinstance(entries, dict) else list(entries)
    return LuaTable(0, len(entries), entries)


def node(kind, value):
    return {"luaType": kind, "value": value}


class AdvancedSaveMutationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="mgt-typed-advanced-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.saves = self.root / "saves"
        self.saves.mkdir()
        self.path = self.saves / "Profile1.sav"
        self.raw = table({"Boolean": True, "Number": 3.5, "String": " old ", "Nil": None,
                          "Members": table([(True, "bool"), (1.0, "number"), ("1", "string")]),
                          "Bytes": b"\xff\x00raw".decode("utf8", "surrogateescape"),
                          "Unknown": table({"Keep": "unchanged"})})
        state = table({"Resources": table({"MetaCurrency": 10.0}),
                       "MetaUpgradeState": table({"LowManaDamageBonus": table({"Unlocked": True, "Equipped": True, "Level": 2.0})}),
                       "MetaUpgradeCostCache": 2.0,
                       "Raw": self.raw})
        header = Hades2SaveHeader(0x12, 0, 123, "Crossroads", 1, 2, 3, 4, 5, 0, 0,
                                 ("GameState", "CurrentRun"), "Hub_Main", "F_Opening01")
        self.path.write_bytes(Hades2SaveDocument(header, [table({"GameState": state, "CurrentRun": table({})})]).to_bytes())
        spec = SaveManagementSpec((SaveRootSpec("main", str(self.saves), ("Profile*.sav",)),),
                                  None, True, "stoppedOnly", True)
        self.service = CoreSaveService("hades2", spec, self.root / "data", lambda: False)
        self.open_workspace()

    def open_workspace(self):
        selection = {"rootId": "main", "relativePath": self.path.name}
        self.workspace = Hades2SaveWorkspace.open(
            self.service, game_path=self.service.store.data_root / "AbsentGame.app",
            source=selection, target=selection)

    def open_generated_root(self, root):
        header = self.workspace.document.header
        self.path.write_bytes(Hades2SaveDocument(header, [root]).to_bytes())
        self.open_workspace()

    def rows(self, path=("GameState", "Raw")):
        return self.workspace.query(domain="advanced", path=list(path), language="en")["items"]

    def row(self, key, path=("GameState", "Raw")):
        return next(row for row in self.rows(path) if row["rawId"] == key)

    def test_unknown_scalars_are_writable_by_actual_type_then_apply_and_reopen(self):
        for key, value in (("Boolean", False), ("Number", -42.25), ("String", "  new value  ")):
            row = self.row(key)
            self.assertTrue(row["editable"], "Unique unknown scalar is technically writable, not read-only")
            self.assertIn("set", row["mutationKinds"])
            self.workspace.stage(row["id"], "set", value)
        self.assertEqual(self.workspace.document.lua_state["GameState"]["Raw"]["Number"], 3.5)
        self.assertEqual(self.workspace.review()["actionCount"], 3)
        result = self.workspace.apply()
        self.assertTrue(result["applied"])
        self.service.store.load_verified_snapshot(result["previousSnapshotId"])
        reopened = Hades2SaveDocument.load(self.path)
        raw = reopened.lua_state["GameState"]["Raw"]
        self.assertIs(raw["Boolean"], False)
        self.assertEqual(raw["Number"], -42.25)
        self.assertEqual(raw["String"], "  new value  ")
        self.assertEqual(raw["Unknown"]["Keep"], "unchanged")
        self.assertEqual(raw["Bytes"].encode("utf8", "surrogateescape"), b"\xff\x00raw")
        self.assertEqual(reopened.header.timestamp, 123)

    def test_derived_arcana_effects_conflict_with_raw_edits_in_both_staging_orders(self):
        cache = self.row("MetaUpgradeCostCache", path=("GameState",))
        card_id = "card:LowManaDamageBonus:Equipped"
        self.workspace.stage(cache["id"], "set", 10)
        with self.assertRaises(save_advanced.AdvancedMutationError):
            self.workspace.stage(card_id, "set", False)
        self.assertEqual([action["entryId"] for action in self.workspace.review()["actions"]], [cache["id"]])
        self.workspace.unstage(cache["id"])
        self.workspace.stage(card_id, "set", False)
        with self.assertRaises(save_advanced.AdvancedMutationError):
            self.workspace.stage(cache["id"], "set", 10)
        self.assertEqual([action["entryId"] for action in self.workspace.review()["actions"]], [card_id])
        self.workspace.apply()
        saved = Hades2SaveDocument.load(self.path).lua_state["GameState"]
        self.assertEqual(saved["MetaUpgradeCostCache"], 0)
        self.assertIsNone(saved["MetaUpgradeState"]["LowManaDamageBonus"].get("Equipped"))

    def test_arcana_keeps_ownership_of_a_cache_whose_projected_value_is_unchanged(self):
        key = "MetaUpgradeMaxLevelCountCache"
        self.workspace.document.lua_state["GameState"][key] = 1.0
        cache_id = self.row(key, ("GameState",))["id"]
        card_id = "card:LowManaDamageBonus:Level"
        raw_action = (cache_id, "set", node("number", 7))
        card_action = (card_id, "set", 3)
        for first, second in ((raw_action, card_action), (card_action, raw_action)):
            with self.subTest(first=first[0]):
                self.workspace.cancel()
                self.workspace.stage(*first)
                with self.assertRaisesRegex(save_advanced.AdvancedMutationError, "same Lua path"):
                    self.workspace.stage(*second)
                review = self.workspace.review()
                self.assertEqual([action["entryId"] for action in review["actions"]], [first[0]])
                self.assertNotIn(key, {row["rawId"] for row in review["changes"] if row["id"].startswith("linked:")})

        self.workspace.cancel()
        self.workspace.stage(*raw_action)
        self.assertTrue(self.workspace.apply()["applied"])
        self.assertEqual(Hades2SaveDocument.load(self.path).lua_state["GameState"][key], 7)
        self.workspace.stage(card_id, "set", 3)
        self.workspace.stage(self.row("Number")["id"], "set", 4)
        self.assertTrue(self.workspace.apply()["applied"])
        saved = Hades2SaveDocument.load(self.path).lua_state["GameState"]
        self.assertEqual(saved[key], 1)
        self.assertEqual(saved["MetaUpgradeState"]["LowManaDamageBonus"]["Level"], 3)
        self.assertEqual(saved["Raw"]["Number"], 4)

    def test_arcana_reset_owns_an_unchanged_card_field_but_allows_independent_siblings(self):
        name = "LowManaDamageBonus"
        card_path = ("GameState", "MetaUpgradeState", name)
        card = self.workspace.document.lua_state["GameState"]["MetaUpgradeState"][name]
        card["Level"], card["UnknownNote"] = 1.0, "old"
        self.workspace.stage(f"card:{name}:Unlocked", "set", False)
        raw_level = self.row("Level", card_path)["id"]
        with self.assertRaisesRegex(save_advanced.AdvancedMutationError, "same Lua path"):
            self.workspace.stage(raw_level, "set", 3)
        raw_sibling = self.row("UnknownNote", card_path)["id"]
        self.workspace.stage(raw_sibling, "set", "new")
        self.assertTrue(self.workspace.apply()["applied"])
        saved = Hades2SaveDocument.load(self.path).lua_state["GameState"]["MetaUpgradeState"][name]
        self.assertIsNone(saved.get("Unlocked"))
        self.assertEqual(saved["Level"], 1)
        self.assertEqual(saved["UnknownNote"], "new")

    def test_typed_and_delimited_paths_round_trip_through_apply(self):
        root = self.workspace.document.lua_state
        state = root["GameState"]
        state["MixedKeys"] = table([
            (1.0, "numeric"), ("1.0", "text"), (True, "boolean"), ("True", "textual boolean"),
        ])
        state["a/b"] = table({"c": "first"})
        state["a"] = table({"b/c": "second"})
        self.open_generated_root(root)

        mixed_path = ["GameState", "MixedKeys"]
        page = self.workspace.query(domain="advanced", path=mixed_path)
        rows = page["items"]
        self.assertEqual(page["total"], 4)
        self.assertEqual(len({row["id"] for row in rows}), 4)
        self.assertEqual({type(row["path"][-1]) for row in rows}, {float, str, bool})
        self.assertTrue(all(row["editable"] and "set" in row["mutationKinds"] for row in rows))
        self.assertEqual(self.workspace.query(domain="advanced", path=mixed_path)["items"], rows)
        paged = self.workspace.query(domain="advanced", path=mixed_path, offset=1, limit=2)
        self.assertEqual([row["id"] for row in paged["items"]], [row["id"] for row in rows[1:3]])

        first, = self.rows(("GameState", "a/b"))
        second, = self.rows(("GameState", "a"))
        self.assertEqual(first["path"], ["GameState", "a/b", "c"])
        self.assertEqual(second["path"], ["GameState", "a", "b/c"])
        self.assertNotEqual(first["id"], second["id"])

        before = self.path.read_bytes()
        changed = [f"changed {index}" for index in range(len(rows))]
        for row, value in zip(rows, changed):
            self.workspace.stage(row["id"], "set", value)
        self.assertEqual(self.workspace.review()["actionCount"], 4)
        self.assertEqual(self.path.read_bytes(), before)
        self.assertTrue(self.workspace.apply()["applied"])
        state = Hades2SaveDocument.load(self.path).lua_state["GameState"]
        self.assertEqual([state["MixedKeys"][row["path"][-1]] for row in rows], changed)
        self.assertEqual(state["a/b"]["c"], "first")
        self.assertEqual(state["a"]["b/c"], "second")

    def test_members_have_independent_revisable_actions_and_real_key_types(self):
        members = self.row("Members")
        self.workspace.stage(members["id"], "addMembership", {"key": node("string", "New"), "value": node("number", 8)})
        self.workspace.stage(members["id"], "addMembership", {"key": node("boolean", False), "value": node("string", "false key")})
        review = self.workspace.review()
        self.assertEqual(review["actionCount"], 2)
        action = next(action for action in review["actions"] if action["rawId"] == "New")
        self.workspace.stage(action["entryId"], "set", node("number", 9))
        self.assertEqual(self.workspace.investigate(action["entryId"], "en")["typedValue"], node("number", 9))
        detail = self.workspace.investigate(members["id"], "en")
        self.assertEqual(save_advanced.value_from_typed(detail["typedValue"])["New"], 9)
        self.workspace.unstage(next(action["entryId"] for action in review["actions"] if action["rawId"] == "False"))
        self.workspace.stage(members["id"], "removeMembership", {"key": node("boolean", True)})
        self.workspace.apply()
        after = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]["Members"]
        with self.assertRaises(KeyError):
            after[True]
        self.assertEqual(after[1.0], "number")
        self.assertEqual(after["1"], "string")
        self.assertEqual(after["New"], 9)

    def test_table_detail_and_binary_values_round_trip_without_reclassification(self):
        row = self.row("Members")
        self.assertNotIn("typedValue", row, "lazy table query serialized the whole subtree")
        detail = self.workspace.investigate(row["id"], "en")
        replacement = copy.deepcopy(detail["typedValue"])
        replacement["entries"].append({"key": node("string", "Nested"),
            "value": {"luaType": "table", "entries": [{"key": node("number", 2), "value": node("nil", None)}]}})
        replacement["hashSize"] += 1
        self.workspace.stage(row["id"], "set", replacement)
        review = self.workspace.review()
        self.assertEqual(review["actions"][0]["typedAfter"], save_advanced.typed_value(save_advanced.value_from_typed(replacement)))
        self.workspace.unstage(row["id"])
        binary = self.row("Bytes")
        self.assertEqual(binary["valueType"], "binary")
        self.assertIsNone(binary["value"])
        self.workspace.stage(binary["id"], "set", {"luaType": "string", "encoding": "base64", "value": "AP8="})
        self.workspace.stage(row["id"], "set", replacement)
        self.workspace.apply()
        raw = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]
        self.assertEqual(raw["Bytes"].encode("utf8", "surrogateescape"), b"\x00\xff")
        self.assertIsNone(raw["Members"]["Nested"][2])

    def test_nil_set_and_field_delete_have_distinct_presence_and_revision(self):
        row = self.row("Nil")
        review = self.workspace.stage(row["id"], "unset")
        self.assertEqual(review["actionCount"], 1)
        self.assertFalse(review["actions"][0]["afterPresent"])
        self.workspace.stage(row["id"], "set", node("nil", None))
        self.assertEqual(self.workspace.review()["actionCount"], 0)
        self.workspace.stage(row["id"], "unset")
        self.workspace.apply()
        raw = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]
        with self.assertRaises(KeyError):
            raw["Nil"]

    def test_physical_duplicate_reads_sets_and_removals_never_choose_an_entry(self):
        duplicate = table([("MetaCurrency", 5.0), ("MetaCurrency", 99.0), ("SafeUnrelated", 7.0)])
        before = duplicate.entries()
        for name, operation in (
            ("read", lambda: duplicate["MetaCurrency"]),
            ("set", lambda: duplicate.__setitem__("MetaCurrency", 8.0)),
            ("remove", lambda: duplicate.__delitem__("MetaCurrency")),
        ):
            with self.subTest(operation=name), self.assertRaisesRegex(ValueError, "(?i)ambiguous"):
                operation()
            self.assertEqual(duplicate.entries(), before)
        duplicate["SafeUnrelated"] = 8.0
        self.assertEqual(duplicate["SafeUnrelated"], 8.0)
        self.assertEqual(duplicate.entries()[:2], before[:2])

        numeric = table([(1, "integer"), (1.0, "float"), (True, "boolean")])
        with self.assertRaisesRegex(ValueError, "(?i)ambiguous"):
            numeric[1]
        self.assertEqual(numeric[True], "boolean")

    def test_semantic_owners_refuse_duplicate_root_leaves_and_linked_fields(self):
        def state_root(state):
            return table({"GameState": table(state), "CurrentRun": table({})})

        def duplicate(key, left, right):
            return table([(key, left), (key, right)])

        def refuse(entry_id, value):
            with self.assertRaisesRegex(ValueError, "(?i)ambiguous"):
                self.workspace.stage(entry_id, "set", value)

        def resources(amount):
            return table({"Resources": table({"MetaCurrency": amount})})

        self.open_generated_root(duplicate("GameState", resources(5.0), resources(99.0)))
        refuse("resource:MetaCurrency", 10)
        self.assertEqual(self.workspace.review()["count"], 0)

        balances = table([("MetaCurrency", 5.0), ("MetaCurrency", 99.0), ("GiftPoints", 1.0)])
        self.open_generated_root(state_root([
            ("Resources", balances), ("GameplayTime", 10.0), ("GameplayTime", 20.0),
        ]))
        self.workspace.stage("resource:GiftPoints", "set", 2)
        before = self.path.read_bytes()
        pinned = self.workspace.document.to_bytes()
        refuse("resource:MetaCurrency", 42)
        refuse("playerStat:GameplayTime", 300.0)
        review = self.workspace.review()
        self.assertEqual(review["count"], 1)
        self.assertEqual(review["changes"][0]["id"], "resource:GiftPoints")
        self.assertEqual(self.workspace.document.to_bytes(), pinned)
        self.assertEqual(self.path.read_bytes(), before)

        weapons = [("WorldUpgrades", table({})), ("WorldUpgradesAdded", table({}))]
        arcana = table({"ChanneledCast": table([("Unlocked", True), ("Level", 2.0), ("Level", 3.0)])})
        cases = (
            ([("Flags", table({})), ("Flags", table({"HasPinnedAnyBoon": True})),
              ("Resources", table({"MetaCurrency": 5.0}))], "flag:HasPinnedAnyBoon", True),
            ([("NPCInteractions", duplicate("NPC_Nemesis_01", 1.0, 8.0)),
              ("Resources", table({"MetaCurrency": 5.0}))], "interaction:NPC_Nemesis_01", 4),
            ([("QuestStatus", table({})), ("MetaUpgradeState", arcana)], "card:ChanneledCast:Level", 3),
            ([*weapons, ("WeaponsUnlocked", duplicate("WeaponDagger", True, False))],
             "weapon:WeaponDagger", False),
            ([*weapons, ("WeaponsUnlocked", table({})), ("FamiliarsUnlocked", duplicate("CatFamiliar", True, False))],
             "familiar:CatFamiliar", False),
        )
        for state, entry, value in cases:
            with self.subTest(entry=entry):
                self.open_generated_root(state_root(state))
                refuse(entry, value)
                self.assertEqual(self.workspace.review()["count"], 0)

    def test_duplicate_paths_are_specific_read_only_and_do_not_block_other_fields(self):
        state = self.workspace.document.lua_state["GameState"]
        state["Raw"] = table([
            *state["Raw"].entries(),
            ("Duplicates", table([("same", 1), ("same", 2)])),
            ("Twice", table({"Name": "first"})), ("Twice", table({"Name": "second"})),
        ])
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
        with self.assertRaisesRegex(ValueError, "(?i)ambiguous"):
            self.rows(("GameState", "Raw", "Twice"))
        self.assertEqual(len(self.rows(("GameState", "Raw", "Unknown"))), 1)
        with self.assertRaises(ValueError):
            self.workspace.stage(rows[0]["id"], "set", 4)
        self.workspace.stage(self.row("Number")["id"], "set", 4)
        self.assertEqual(self.workspace.review()["actionCount"], 1)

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
        document = Hades2SaveDocument.load(self.path)
        unknown = document.lua_state["GameState"]["Raw"]["Unknown"]
        unknown["Payload"] = struct.unpack("<d", payload_bits)[0]
        unknown["Nested"] = table((key, struct.unpack("<d", bits)[0]) for key, bits in nested_bits)
        self.path.write_bytes(document.to_bytes())
        self.open_workspace()

        row = self.row("Unknown")
        before = self.workspace.investigate(row["id"], "en")["typedValue"]
        duplicates = [item for item in self.rows((*row["path"], "Nested")) if item["rawId"] == "Duplicate"]
        self.assertEqual(len(duplicates), 2)
        for item in duplicates:
            detail = self.workspace.investigate(item["id"], "en")
            self.assertTrue(detail["pathAmbiguous"])
            self.assertFalse(detail["editable"])
        self.assertEqual(self.workspace.stage(row["id"], "set", before)["actionCount"], 0)

        replacement = copy.deepcopy(before)
        keep = next(entry for entry in replacement["entries"] if entry["key"]["value"] == "Keep")
        keep["value"]["value"] = "changed"
        review = self.workspace.stage(row["id"], "set", replacement)
        self.assertEqual(review["actionCount"], 1)
        self.assertEqual(review["effectCount"], 0)
        action = review["actions"][0]
        self.assertEqual(action["typedBefore"], before)
        self.assertEqual(action["typedAfter"], replacement)
        json.dumps(review, allow_nan=False)
        self.assertTrue(self.workspace.apply()["applied"])

        saved = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]["Unknown"]
        self.assertEqual(saved["Keep"], "changed")
        self.assertEqual(struct.pack("<d", saved["Payload"]), payload_bits)
        self.assertEqual([(key, struct.pack("<d", value)) for key, value in saved["Nested"].entries()], nested_bits)

        payload = self.row("Payload", row["path"])
        legacy_nan = {"luaType": "number", "encoding": "nonfinite", "value": "nan"}
        review = self.workspace.stage(payload["id"], "set", legacy_nan)
        self.assertEqual(review["actionCount"], 1)
        action = review["actions"][0]
        self.assertEqual(action["typedBefore"], {
            "luaType": "number", "encoding": "ieee754", "value": payload_bits.hex()})
        self.assertEqual(action["typedAfter"], legacy_nan)
        self.assertTrue(self.workspace.apply()["applied"])
        saved = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]["Unknown"]
        self.assertEqual(struct.pack("<d", saved["Payload"]), struct.pack("<d", float("nan")))
        self.assertEqual(self.workspace.stage(payload["id"], "set", legacy_nan)["actionCount"], 0)

    def test_wrong_types_nonfinite_and_overlapping_intents_preserve_basket(self):
        numeric = self.row("Number")
        for value in (float("nan"), float("inf"), True, "123", 9007199254740993):
            with self.assertRaises(ValueError):
                self.workspace.stage(numeric["id"], "set", value)
        for bits in (None, "010000000000f8f", "x10000000000f8ff", " 10000000000f8ff"):
            with self.assertRaises(ValueError):
                self.workspace.stage(numeric["id"], "set", {**node("number", bits), "encoding": "ieee754"})
        self.workspace.stage(numeric["id"], "set", 5)
        with self.assertRaisesRegex(ValueError, "overlap"):
            self.workspace.stage(self.row("Raw", ("GameState",))["id"], "unset")
        self.assertEqual(self.workspace.review()["actionCount"], 1)
        self.workspace.cancel()
        self.workspace.stage("resource:MetaCurrency", "set", 20)
        raw_resource = self.row("MetaCurrency", ("GameState", "Resources"))
        with self.assertRaisesRegex(ValueError, "same Lua path"):
            self.workspace.stage(raw_resource["id"], "set", 30)
        self.assertEqual(self.workspace.review()["actionCount"], 1)

    def test_advanced_bypasses_semantic_whitelist_but_not_linked_action_conflicts(self):
        raw_resource = self.row("MetaCurrency", ("GameState", "Resources"))
        self.workspace.stage(raw_resource["id"], "set", -10)
        self.workspace.apply()
        self.assertEqual(Hades2SaveDocument.load(self.path).lua_state["GameState"]["Resources"]["MetaCurrency"], -10)
        self.workspace.stage("card:LowManaDamageBonus:Unlocked", "set", False)
        level = self.row("Level", ("GameState", "MetaUpgradeState", "LowManaDamageBonus"))
        with self.assertRaisesRegex(ValueError, "same Lua path"):
            self.workspace.stage(level["id"], "set", 3)
        self.assertEqual(self.workspace.review()["actionCount"], 1)

    def test_signed_zero_and_physical_table_edits_are_not_discarded_as_noops(self):
        raw = self.workspace.document.lua_state["GameState"]["Raw"]
        raw["SignedZero"] = 0.0
        raw["NestedZero"] = table({"Value": 0.0})
        scalar = self.row("SignedZero")
        self.workspace.stage(scalar["id"], "set", -0.0)
        nested = self.row("NestedZero")
        replacement = self.workspace.investigate(nested["id"], "en")["typedValue"]
        replacement["entries"][0]["value"]["value"] = -0.0
        self.workspace.stage(nested["id"], "set", replacement)
        members = self.row("Members")
        replacement = self.workspace.investigate(members["id"], "en")["typedValue"]
        replacement["arraySize"], replacement["hashSize"] = 1, len(replacement["entries"]) - 1
        replacement["entries"].reverse()
        self.workspace.stage(members["id"], "set", replacement)
        self.assertEqual(self.workspace.review()["actionCount"], 3)
        self.workspace.apply()
        installed = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]
        self.assertEqual(math.copysign(1.0, installed["SignedZero"]), -1.0)
        self.assertEqual(math.copysign(1.0, installed["NestedZero"]["Value"]), -1.0)
        self.assertEqual(save_advanced.typed_value(installed["Members"]), replacement)

        allocation = self.workspace.investigate(members["id"], "en")["typedValue"]
        allocation["arraySize"], allocation["hashSize"] = 0, len(allocation["entries"])
        self.workspace.stage(members["id"], "set", allocation)
        self.assertEqual(self.workspace.review()["actionCount"], 1)
        self.workspace.apply()
        installed = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]["Members"]
        self.assertEqual(installed.array_size, 0)
        self.assertEqual(save_advanced.typed_value(installed), allocation)
        reordered = copy.deepcopy(allocation)
        reordered["entries"].reverse()
        self.workspace.stage(members["id"], "set", reordered)
        self.workspace.stage(scalar["id"], "set", 0.0)
        self.assertEqual(self.workspace.review()["actionCount"], 2)
        self.workspace.apply()
        installed = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]
        self.assertEqual(math.copysign(1.0, installed["SignedZero"]), 1.0)
        self.assertEqual(save_advanced.typed_value(installed["Members"]), reordered)

    def test_real_command_validation_accepts_typed_detail_and_long_unique_identity(self):
        workspace = self.workspace
        key = "LongUniqueKey" * 50
        workspace.document.lua_state["GameState"]["Raw"][key] = "text"
        entry = self.row(key)
        self.assertGreater(len(entry["id"]), 512)
        class Adapter:
            def validate_save_workspace(self, identifier):
                if identifier != workspace.identifier:
                    raise ValueError("different workspace")
                return workspace
            def detail_save_editor(self, params):
                return workspace.investigate(params["entryId"], params["language"])
            def stage_save_editor(self, params):
                return workspace.stage(params["entryId"], params["operation"], params.get("value"), params["language"])
        contract = Hades2CommandContract(Adapter())
        detail = contract.dispatch("save_editor_detail", {"workspaceId": workspace.identifier, "baselineGeneration": workspace.baseline_generation,
            "entryId": entry["id"], "language": "en"}, "typed-detail")
        self.assertEqual(detail["typedValue"], node("string", "text"))
        review = contract.dispatch("save_editor_stage", {"workspaceId": workspace.identifier, "baselineGeneration": workspace.baseline_generation,
            "entryId": entry["id"], "operation": "set", "value": "  exact  ", "language": "en"}, "typed-stage")
        self.assertEqual(review["actionCount"], 1)
        self.workspace.apply()
        self.assertEqual(Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"][key], "  exact  ")

    def test_encoded_byte_keys_and_nonfinite_values_do_not_poison_other_rows(self):
        raw = self.workspace.document.lua_state["GameState"]["Raw"]
        byte_key = b"\xffkey".decode("utf8", "surrogateescape")
        raw[byte_key] = table({"Child": "old"})
        raw["BadNumber"] = float("inf")
        bad = self.row("BadNumber")
        self.assertTrue(bad["editable"])
        self.assertEqual(bad["typedValue"], {"luaType": "number", "encoding": "nonfinite", "value": "inf"})
        byte_row = self.row(save_advanced.display_key(byte_key))
        child = self.rows(byte_row["path"])[0]
        self.workspace.stage(child["id"], "set", "new")
        self.workspace.stage(self.row("String")["id"], "set", "other")
        self.workspace.apply()
        after = Hades2SaveDocument.load(self.path).lua_state["GameState"]["Raw"]
        self.assertEqual(after[byte_key]["Child"], "new")
        self.assertEqual(after["BadNumber"], float("inf"))

    def test_raw_table_and_type_changes_need_no_semantic_whitelist(self):
        state_row = self.row("GameState", ())
        self.workspace.stage(state_row["id"], "set", node("string", "explicit raw replacement"))
        self.workspace.apply()
        self.assertEqual(Hades2SaveDocument.load(self.path).lua_state["GameState"], "explicit raw replacement")

    def test_codec_depth_failure_is_rejected_before_replacing_acknowledged_intent(self):
        row = self.row("Number")
        self.workspace.stage(row["id"], "set", 7)
        deep = node("number", 1)
        for _ in range(128):
            deep = {"luaType": "table", "entries": [{"key": node("string", "Child"), "value": deep}]}
        with self.assertRaisesRegex(ValueError, "deep"):
            self.workspace.stage(row["id"], "set", deep)
        self.assertEqual(self.workspace.review()["actions"][0]["after"], 7)


if __name__ == "__main__":
    unittest.main()
