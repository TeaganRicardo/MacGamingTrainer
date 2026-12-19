"""Container namespaces, typed mutations and native codec limits over physical SGB1 files."""
import json
import math
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


def node(kind, value):
    return {"luaType": kind, "value": value}


class Refused(ValueError):
    def __init__(self, error):
        self.error = error
        super().__init__(error.get("diagnostic") or error["presentation"])


class ContainerEdits(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory(prefix="mgt-native-container-")
        self.addCleanup(temporary.cleanup)
        base = Path(temporary.name).resolve()
        stage(base, "container", Path(__file__).resolve().parents[1])
        self.path = base / "saves/Profile1.sav"
        self.main = {"GameState": {"Resources": {"MetaCurrency": 3}, "saveContainer": "a real native Lua key"},
                     "header": "native header key", "payload": "native payload key", "\udcff": {"ByteChild": True},
                     "Same": {1.5: [("First", "one"), ("Second", "two"), (True, "literal")]}}
        self.values = [self.main, 12.5, {"Child": "original"}, None]
        self.notable = ("GameState", "CurrentRun")
        manifest = base / "module.json"
        session = WorkerSession([self.worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest)
        self.session = session.__enter__()
        self.addCleanup(session.__exit__, None, None, None)
        self.own = {}
        self.install()
        self.original = self.path.read_bytes()

    def install(self):
        self.path.write_bytes(save_bytes(self.values, timestamp=2**64 - 1, flags=7, progress=(1, 2, 3, 4, 5), notable=self.notable))
        key = {"rootId": "main", "relativePath": self.path.name}
        opened = self.call("open", source=key, target=key)
        self.own = {k: opened[k] for k in ("workspaceId", "baselineGeneration")}

    def call(self, command, **params):
        reply = self.session.send({"id": str(len(self.session.steps)), "command": "save_editor_" + command,
                                   "params": self.own | {"language": "en"} | params})
        if not reply["ok"]:
            raise Refused(reply["error"])
        return reply["result"]

    def stage(self, entry, operation, value=None):
        params = {"entryId": entry, "operation": operation}
        if value is not None:
            params["value"] = value
        return self.call("stage", **params)

    def apply(self, drafts=()):
        receipt = self.call("apply", draftEntryIds=list(drafts))
        assert receipt["verified"] and not receipt["runtimeReloaded"]
        self.own["baselineGeneration"] = receipt["baselineGeneration"]
        return receipt

    def review(self):
        return self.call("review")

    def cancel(self):
        return self.call("cancel")

    def detail(self, entry):
        return self.call("detail", entryId=entry)

    def rows(self, path=()):
        return self.call("query", domain="advanced", path=list(path), limit=200)["items"]

    def namespace(self, name):
        return next(row for row in self.rows() if row["path"] == [{"saveContainer": name}])

    def field(self, name):
        return next(row for row in self.rows(self.namespace("header")["path"]) if row["rawId"] == name)

    def test_header_scalars_keep_uint64_precision_through_review_apply_and_reopen(self):
        stamp = self.field("timestamp")
        self.assertTrue(stamp["editable"], "the codec-supported header is not writable")
        self.assertEqual(stamp["value"], "18446744073709551615")
        self.stage(stamp["id"], "set", "18446744073709551614")
        for key, value in (("save_flags", 65535), ("completed_runs", 4294967295),
                           ("easy_mode", 255), ("location", "  未知地点  ")):
            self.stage(self.field(key)["id"], "set", value)
        self.assertEqual(self.path.read_bytes(), self.original)
        review = self.review()
        action = next(row for row in review["actions"] if row["entryId"] == stamp["id"])
        self.assertEqual(action["typedAfter"], node("string", "18446744073709551614"))
        result = self.apply()
        self.assertTrue(result["verified"])
        snapshot = self.path.parents[1] / "data/saves/snapshots" / result["previousSnapshotId"] / "files/main/Profile1.sav"
        self.assertEqual(snapshot.read_bytes(), self.original)
        reopened = read_save(self.path)
        self.assertEqual(reopened.header["timestamp"], 18446744073709551614)
        self.assertEqual(reopened.header["save_flags"], 65535)
        self.assertEqual(reopened.header["completed_runs"], 4294967295)
        self.assertEqual(reopened.header["easy_mode"], 255)
        self.assertEqual(reopened.header["location"], "  未知地点  ")
        self.assertEqual(reopened.roots[1], 12.5)
        self.assertEqual(reopened.roots[2]["Child"], "original")
        self.assertEqual(reopened.roots[0]["header"], "native header key")

    def test_apply_retires_reindexed_container_controls_but_continues_scalar_drafts(self):
        generation = self.own["baselineGeneration"]
        payload = self.rows(self.namespace("payload")["path"])
        removed, shifted = payload[:2]
        scalar = "resource:MetaCurrency"
        self.stage(removed["id"], "unset")
        result = self.apply([shifted["id"], scalar])
        self.assertNotEqual(result["baselineGeneration"], generation)
        self.assertEqual(result["continuousDraftEntryIds"], [scalar])
        # The same old positional id now resolves to another payload value.
        self.assertEqual(self.detail(shifted["id"])["typedValue"], node("nil", None))
        committed = self.path.read_bytes()
        for stale in (None, generation):
            with self.assertRaises(ValueError):
                self.call("stage", baselineGeneration=stale, entryId=shifted["id"],
                          operation="set", value=node("string", "wrong document"))
        self.assertEqual(self.path.read_bytes(), committed)
        self.assertEqual(self.review()["actionCount"], 0)
        self.stage(scalar, "set", 9)
        same_field = self.apply([scalar])
        self.assertEqual(same_field["continuousDraftEntryIds"], [scalar])

    def test_vector_deletion_continues_earlier_slots_and_their_children(self):
        root = self.namespace("payload")
        rows = self.rows(root["path"])
        child = self.rows(rows[1]["path"])[0]
        self.stage(rows[-1]["id"], "unset")
        result = self.apply([root["id"], rows[0]["id"], child["id"]])
        self.assertEqual(result["continuousDraftEntryIds"], [rows[0]["id"], child["id"]])

    def test_whole_subtree_replacement_does_not_continue_child_drafts(self):
        parent = next(row for row in self.rows(self.namespace("payload")["path"])
                      if row["valueType"] == "table")
        child = self.rows(parent["path"])[0]
        replacement = self.detail(parent["id"])["typedValue"]
        replacement["entries"][0]["value"] = node("string", "replacement")
        self.stage(parent["id"], "set", replacement)
        result = self.apply([child["id"], "resource:MetaCurrency"])
        self.assertEqual(result["continuousDraftEntryIds"], ["resource:MetaCurrency"])

    def test_root_leaf_batch_carries_unrelated_container_and_semantic_drafts(self):
        main = self.namespace("main")
        timestamp = self.field("timestamp")
        notable = self.field("notable_lua_data")
        notable_child = self.rows(notable["path"])[0]
        payload = self.rows(self.namespace("payload")["path"])[0]
        native = next(row for row in self.rows() if row["path"] == ["header"])
        replacement = self.detail(main["id"])["typedValue"]
        next(entry for entry in replacement["entries"]
             if entry["key"] == node("string", "header"))["value"] = node("string", "new main value")
        self.stage(main["id"], "set", replacement)
        retained = [timestamp["id"], notable["id"], notable_child["id"], payload["id"]]
        result = self.apply([*retained, main["id"], native["id"], "resource:MetaCurrency"])
        self.assertEqual(result["continuousDraftEntryIds"], [*retained, "resource:MetaCurrency"])
        installed = read_save(self.path)
        self.assertEqual(installed.roots[0]["header"], "new main value")
        self.assertEqual(installed.header["timestamp"], 18446744073709551615)
        self.assertEqual(installed.header["notable_lua_data"], ("GameState", "CurrentRun"))
        self.assertEqual(installed.roots[1], 12.5)

    def test_container_paths_cross_real_command_validation_and_never_alias_native_keys(self):
        result = self.call("query", domain="advanced", path=[{"saveContainer": "header"}])
        self.assertTrue(any(row["rawId"] == "timestamp" for row in result["items"]))
        detail = self.detail(self.namespace("payload")["id"])
        self.assertEqual(detail["typedValue"]["luaType"], "table")
        native = next(row for row in self.rows() if row["path"] == ["header"])
        self.stage(native["id"], "set", "native changed")
        self.stage(self.field("location")["id"], "set", "header changed")
        self.apply()
        reopened = read_save(self.path)
        self.assertEqual(reopened.roots[0]["header"], "native changed")
        self.assertEqual(reopened.header["location"], "header changed")
        byte_rows = self.rows([{"luaType": "string", "encoding": "base64", "value": "/w=="}])
        self.assertEqual(byte_rows[0]["rawId"], "ByteChild")
        for bad in ([{"saveContainer": "Header"}], [{"saveContainer": "header", "luaType": "string"}],
                    [{"saveContainer": "payload", "index": 1}]):
            with self.assertRaises(ValueError):
                self.rows(bad)

    def test_extra_root_values_and_main_root_members_keep_canonical_actions(self):
        extra = self.namespace("payload")
        values = self.rows(extra["path"])
        self.stage(values[0]["id"], "set", node("boolean", False))
        child = self.rows(values[1]["path"])[0]
        self.stage(child["id"], "set", "edited")
        self.stage(values[2]["id"], "set", {"luaType": "table", "entries": [{"key": node("string", "nested"), "value": node("number", 8)}]})
        main = self.namespace("main")
        self.assertNotIn("childCount", main, "main structure row duplicated child navigation")
        self.stage(main["id"], "addMembership", {"key": node("string", "NewRoot"), "value": node("string", "new")})
        review = self.review()
        action = next(row for row in review["actions"] if row["rawId"] == "NewRoot")
        self.assertTrue(action["entryId"].startswith("advanced:"), "main root member received a namespace alias")
        self.stage(action["entryId"], "set", node("string", "revised"))
        self.assertEqual(self.path.read_bytes(), self.original)
        self.apply()
        reopened = read_save(self.path)
        self.assertIs(reopened.roots[1], False)
        self.assertEqual(reopened.roots[2]["Child"], "edited")
        self.assertEqual(reopened.roots[3]["nested"], 8)
        self.assertEqual(reopened.roots[0]["NewRoot"], "revised")
        self.assertEqual(reopened.header["timestamp"], 18446744073709551615)

    def test_format_transitions_show_conditional_header_field_changes(self):
        version = self.field("game_version")
        review = self.stage(version["id"], "set", 0x11)
        effect = next(row for row in review["changes"] if row["id"] == "linked:save-container:cosmetics_points")
        self.assertEqual((effect["before"], effect["after"]), (5, None))
        self.apply()
        self.assertIsNone(read_save(self.path).header["cosmetics_points"])
        self.assertFalse(any(row["rawId"] == "cosmetics_points" for row in self.rows(self.namespace("header")["path"])))
        review = self.stage(self.field("game_version")["id"], "set", 0x12)
        self.assertTrue(any(row["id"] == "linked:save-container:cosmetics_points" and row["after"] == 0
                            for row in review["changes"]))
        self.apply()
        self.assertEqual(read_save(self.path).header["cosmetics_points"], 0)
        self.stage(self.field("cosmetics_points")["id"], "set", 17)
        with self.assertRaises(ValueError):
            self.stage(self.field("game_version")["id"], "set", 0x11)
        self.assertEqual(self.review()["actionCount"], 1)
        self.apply()
        self.assertEqual(read_save(self.path).header["cosmetics_points"], 17)

    def test_real_codec_limits_reject_before_apply_and_retain_acknowledged_changes(self):
        self.stage(self.field("location")["id"], "set", "retained")
        for name, values in (("save_flags", (-1, 65536, 1.5, True)),
                             ("completed_runs", (-1, 4294967296)), ("easy_mode", (-1, 256)),
                             ("game_version", (0x10, 0x13)),
                             ("timestamp", ("-1", "18446744073709551616", "1.2", "12x")),
                             ("location", ("x" * (1024 * 1024 + 1),))):
            for value in values:
                with self.assertRaises(ValueError, msg=(name, str(value)[:30])):
                    self.stage(self.field(name)["id"], "set", value)
                self.assertEqual(self.review()["actionCount"], 1)
        self.assertEqual(self.path.read_bytes(), self.original)
        self.apply()
        self.assertEqual(read_save(self.path).header["location"], "retained")

    def test_header_and_payload_structures_support_membership_and_independent_namespaces(self):
        names = self.field("notable_lua_data")
        self.stage(names["id"], "addMembership", {"key": node("number", 3), "value": node("string", "Future")})
        extra = self.namespace("payload")
        self.stage(extra["id"], "addMembership", {"key": node("number", 4),
            "value": {"luaType": "string", "encoding": "base64", "value": "AP8="}})
        self.apply()
        reopened = read_save(self.path)
        self.assertEqual(reopened.header["notable_lua_data"], ("GameState", "CurrentRun", "Future"))
        self.assertEqual(reopened.roots[4].encode("utf8", "surrogateescape"), b"\x00\xff")
        self.stage(self.field("notable_lua_data")["id"], "removeMembership", {"key": node("number", 1)})
        values = self.rows(self.namespace("payload")["path"])
        self.stage(values[0]["id"], "unset")
        self.apply()
        reopened = read_save(self.path)
        self.assertEqual(reopened.header["notable_lua_data"], ("CurrentRun", "Future"))
        self.assertEqual(len(reopened.roots), 4)
        self.assertEqual(reopened.roots[1]["Child"], "original")
        self.assertIsNone(reopened.roots[2])

    def test_complete_batch_overlap_detection_covers_root_fields_and_index_shifts(self):
        header = self.namespace("header")
        replacement = self.detail(header["id"])["typedValue"]
        self.stage(self.field("location")["id"], "set", "first")
        with self.assertRaisesRegex(ValueError, "overlap"):
            replacement["entries"][3]["value"] = node("string", "root change")
            self.stage(header["id"], "set", replacement)
        self.assertEqual(self.review()["actionCount"], 1)
        self.cancel()
        extra = self.namespace("payload")
        values = self.rows(extra["path"])
        self.stage(self.rows(values[1]["path"])[0]["id"], "set", "child")
        for parent in (extra, values[1]):
            with self.assertRaisesRegex(ValueError, "overlap"):
                self.stage(parent["id"], "set", {"luaType": "table", "entries": []})
        with self.assertRaisesRegex(ValueError, "overlap"):
            self.stage(values[0]["id"], "unset")
        self.assertEqual(self.review()["actionCount"], 1)
        self.cancel()
        main = self.namespace("main")
        root = self.detail(main["id"])["typedValue"]
        root["entries"].append({"key": node("string", "Other"), "value": node("boolean", True)})
        root["hashSize"] += 1
        self.stage("resource:MetaCurrency", "set", 9)
        # The full-editor batch is leaf-only (#1642); it cannot grow or
        # rearrange the root even if the additional entry would be unrelated.
        with self.assertRaises(Refused):
            self.stage(main["id"], "set", root)
        self.assertEqual(self.review()["actionCount"], 1)
        # A change to a real existing leaf that the semantic action also
        # owns must report an actual conflict, not a malformed structure.
        effective = self.detail(main["id"])["typedValue"]
        current = effective
        for name in ("GameState", "Resources", "MetaCurrency"):
            current = next(pair["value"] for pair in current["entries"] if pair["key"] == node("string", name))
        current["value"] = 19
        with self.assertRaises(Refused) as conflict:
            self.stage(main["id"], "set", effective)
        self.assertEqual(conflict.exception.error["presentation"], "hades2.saveEditor.error.typedLuaConflict")
        self.assertEqual([a["id"] for a in self.review()["actions"]], ["resource:MetaCurrency"])
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_main_root_structure_cannot_discard_or_invent_reserved_owners(self):
        main = self.namespace("main")
        replacement = {"luaType": "table", "entries": [{"key": node("string", "Preserved"), "value": node("boolean", True)}]}
        with self.assertRaises(Refused):
            self.stage(main["id"], "set", replacement)
        with self.assertRaises(Refused):
            self.stage(main["id"], "removeMembership", {"key": node("string", "GameState")})
        with self.assertRaises(Refused):
            self.stage(main["id"], "set", node("number", 8))
        self.assertEqual(self.review()["actionCount"], 0)
        self.assertEqual(self.path.read_bytes(), self.original)
        # A missing reserved owner remains inspectable, not repairable by
        # inventing a GameState or CurrentRun through root membership (#1634).
        self.values[0] = {"Preserved": True}
        self.install()
        incomplete = self.path.read_bytes()
        main = self.namespace("main")
        for name in ("GameState", "CurrentRun"):
            with self.assertRaises(Refused):
                self.stage(main["id"], "addMembership", {"key": node("string", name),
                                                         "value": {"luaType": "table", "entries": []}})
        self.assertEqual(self.review()["actionCount"], 0)
        self.assertEqual(self.path.read_bytes(), incomplete)
        self.assertTrue(read_save(self.path).roots[0]["Preserved"])

    def test_header_root_does_not_silently_discard_explicit_conditional_field(self):
        root = self.namespace("header")
        replacement = self.detail(root["id"])["typedValue"]
        version = next(entry for entry in replacement["entries"] if entry["key"]["value"] == "game_version")
        version["value"] = node("number", 0x11)
        with self.assertRaises(ValueError):
            self.stage(root["id"], "set", replacement)
        self.assertEqual(self.review()["actionCount"], 0)
        replacement["entries"] = [entry for entry in replacement["entries"] if entry["key"]["value"] != "cosmetics_points"]
        replacement["hashSize"] -= 1
        self.stage(root["id"], "set", replacement)
        self.apply()
        self.assertEqual(read_save(self.path).header["game_version"], 0x11)

    def test_explicit_nonfinite_encoding_crosses_codec_and_finite_json(self):
        self.main["Nonfinite"] = float("inf")
        self.values[1] = float("nan")
        self.install()
        existing = next(row for row in self.rows() if row["rawId"] == "Nonfinite")
        self.assertTrue(existing["editable"], "codec-supported nonfinite value is policy-read-only")
        self.assertEqual(existing["typedValue"], {"luaType": "number", "encoding": "nonfinite", "value": "inf"})
        self.stage(existing["id"], "set", 6.25)
        payload = self.rows(self.namespace("payload")["path"])[0]
        nonfinite = {"luaType": "number", "encoding": "nonfinite", "value": "-inf"}
        self.stage(payload["id"], "set", nonfinite)
        self.stage(self.namespace("main")["id"], "addMembership", {
            "key": node("string", "NewNan"), "value": {**nonfinite, "value": "nan"}})
        json.dumps(self.review(), allow_nan=False)
        self.apply()
        reopened = read_save(self.path)
        self.assertEqual(reopened.roots[0]["Nonfinite"], 6.25)
        self.assertEqual(reopened.roots[1], -float("inf"))
        self.assertTrue(math.isnan(reopened.roots[0]["NewNan"]))
        nan_row = next(row for row in self.rows() if row["rawId"] == "NewNan")
        self.stage(nan_row["id"], "set", {**nonfinite, "value": "nan"})
        self.assertEqual(self.review()["actionCount"], 0, "typed NaN comparison is unstable")
        self.stage(nan_row["id"], "unset")
        self.apply()
        self.assertNotIn("NewNan", read_save(self.path).roots[0])

    def test_transport_wrappers_preserve_the_actual_codec_depth_boundary(self):
        deep = node("number", 1)
        def nested(value):
            return {"luaType": "table", "entries": [{"key": node("string", "Child"), "value": value}]}
        for _ in range(128):
            deep = nested(deep)
        extra = self.namespace("payload")
        replacement = self.detail(extra["id"])["typedValue"]
        replacement["entries"][0]["value"] = deep
        self.stage(extra["id"], "set", replacement)
        self.apply()
        path = [{"saveContainer": "payload"}, 1, *(["Child"] * 127)]
        leaf = self.rows(path)[0]
        self.assertEqual(len(leaf["path"]), 130)
        self.stage(leaf["id"], "set", 2)
        self.apply()
        after = read_save(self.path).roots[1]
        for _ in range(128):
            after = after["Child"]
        self.assertEqual(after, 2)
        replacement["entries"][0]["value"] = nested(deep)
        with self.assertRaises(ValueError):
            self.stage(self.namespace("payload")["id"], "set", replacement)
        self.assertEqual(self.review()["actionCount"], 0)

    def test_infinite_keys_keep_siblings_and_typed_paths_through_apply(self):
        self.main["InfiniteKeys"] = {float("inf"): {"Nested": "main"}, -float("inf"): "minus", "UniqueSibling": "original"}
        self.values[2] = {float("inf"): {"Nested": "extra"}, -float("inf"): "extra minus", "UniqueSibling": "original"}
        self.install()
        tagged = {"luaType": "number", "encoding": "nonfinite", "value": "inf"}
        paths = ([{"saveContainer": "payload"}, 2], ["InfiniteKeys"])
        for path in paths:
            rows = self.rows(path)
            json.dumps(rows, allow_nan=False)
            self.assertEqual(len(rows), 3)
            sibling = next(row for row in rows if row["rawId"] == "UniqueSibling")
            self.assertTrue(sibling["editable"])
            self.stage(sibling["id"], "set", "changed")
            positive = next(row for row in rows if row["rawId"] == "inf")
            self.assertEqual(positive["path"][-1], tagged)
            self.assertTrue(positive["editable"])
            nested = self.rows(positive["path"])[0]
            self.stage(nested["id"], "set", "edited inf child")
            negative = next(row for row in rows if row["rawId"] == "-inf")
            self.stage(negative["id"], "set", "edited -inf")
        self.stage(self.namespace("main")["id"], "addMembership", {
            "key": tagged, "value": node("string", "root added")})
        json.dumps(self.review(), allow_nan=False)
        self.apply()
        reopened = read_save(self.path)
        self.assertEqual(reopened.roots[0][float("inf")], "root added")
        for owner in (reopened.roots[0]["InfiniteKeys"], reopened.roots[2]):
            self.assertEqual(owner[float("inf")]["Nested"], "edited inf child")
            self.assertEqual(owner[-float("inf")], "edited -inf")
            self.assertEqual(owner["UniqueSibling"], "changed")
        boolean = next(r for r in self.rows(["Same", 1.5]) if r["path"][-1] is True)
        self.assertEqual(boolean["id"], 'advanced:["Same",1.5,true]:2')
        with self.assertRaises(ValueError):
            self.rows([{**tagged, "value": "nan"}])
        with self.assertRaises(ValueError):
            self.detail('advanced:[Infinity]:0')

    def test_sequence_appends_nine_and_ten_form_one_valid_stable_batch(self):
        self.values = [self.main, *range(1, 9)]
        self.notable = tuple("Original" + str(index) for index in range(1, 9))
        self.install()
        for root in (self.namespace("payload"), self.field("notable_lua_data")):
            for index in (9, 10):
                self.stage(root["id"], "addMembership", {"key": node("number", index),
                    "value": node("string", "Added" + str(index))})
        self.assertEqual(self.review()["actionCount"], 4)
        self.apply()
        reopened = read_save(self.path)
        self.assertEqual(reopened.roots[1:9], list(range(1, 9)))
        self.assertEqual(reopened.roots[9:], ["Added9", "Added10"])
        self.assertEqual(reopened.header["notable_lua_data"], tuple("Original" + str(index) for index in range(1, 9)) + ("Added9", "Added10"))


def exercise(worker):
    ContainerEdits.worker = worker
    test = unittest.defaultTestLoader.loadTestsFromTestCase(ContainerEdits)
    result = unittest.TextTestRunner().run(test)
    assert result.wasSuccessful()
    print(f"hades2_container_{result.testsRun}_raw_target_codec_transactions_ok", flush=True)
