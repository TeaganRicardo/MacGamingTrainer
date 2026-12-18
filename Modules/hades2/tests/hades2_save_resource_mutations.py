"""Typed Hades II persistent inventory changes through the Swift Save editor."""
from hashlib import sha256
import json
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import lua_roots, save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase, node
from hades2_raw_corpus import _check_lua_edit, literal_lz4, unpack_lz4


class ResourceMutations(SwiftSaveCase):
    def setUp(self):
        self.start()
        self.current = {"ResourcesGained": {"MetaCurrency": 8}}
        self.sibling = self.path.with_name("Profile2.sav")
        self.sibling_bytes = self.sibling.read_bytes()

    def roots(self, state):
        return [{"GameState": state, "CurrentRun": self.current}]

    def install(self, state):
        self.original = save_bytes(self.roots(state), timestamp=123, progress=(1, 2, 3, 4, 5))
        raw_lua = lua_roots(self.roots(state))
        self.header = self.original[8:-(4 + len(literal_lz4(raw_lua)))]
        self.path.write_bytes(self.original)
        self.reopen()

    def discover(self, name):
        page = self.call("query", domain="discover", search=name, language="en")
        path = ["GameState", "Resources", name]
        return [row for row in page["items"] if row["path"] == path]

    def check_installed(self, expected, receipt):
        assert receipt["sourceSHA256"] == sha256(self.original).hexdigest()
        output = self.path.read_bytes()
        assert receipt["installedSHA256"] == sha256(output).hexdigest()
        _check_lua_edit(output, self.header, lua_roots(self.roots(expected)), decompress=unpack_lz4)
        backup = self.path.parents[1] / "data/saves/snapshots" / receipt["previousSnapshotId"]
        manifest = json.loads((backup / "manifest.json").read_bytes())
        files = {row["relativePath"]: row for row in manifest["files"]}
        for name, raw in ((self.path.name, self.original), (self.sibling.name, self.sibling_bytes)):
            assert (backup / "files/main" / name).read_bytes() == raw
            assert (files[name]["size"], files[name]["sha256"]) == (len(raw), sha256(raw).hexdigest())
        assert self.sibling.read_bytes() == self.sibling_bytes

    def test_missing_resources_only_appear_after_confirmed_zero(self):
        state = {"Flags": {}}
        self.install(state)
        absent, = self.discover("MetaCurrency")
        assert absent["id"] == "resource:MetaCurrency" and absent["editable"] and not absent["beforePresent"]
        assert "Resources" not in read_save(self.path).roots[0]["GameState"]
        self.stage(absent["id"], "set", 0)
        intent, = self.review()["actions"]
        assert not intent["beforePresent"] and intent["afterPresent"] and intent["after"] == 0
        assert self.path.read_bytes() == self.original
        applied = self.apply()
        self.check_installed(state | {"Resources": {"MetaCurrency": 0}}, applied)

    def test_unknown_resources_keep_actual_types_and_do_not_gain_semantic_authority(self):
        before = {"MetaCurrency": 2, "FutureCount": 3, "FutureFlag": True, "FutureFraction": 1.25,
                  "FutureText": "old", "FutureMembers": {"kept": True}}
        state = {"Resources": before, "Flags": {}}
        self.install(state)
        values = (("FutureCount", "number", 11), ("FutureFlag", "boolean", False),
                  ("FutureFraction", "number", 9.125), ("FutureText", "string", "  exact text  "),
                  ("FutureMembers", "table", {"new": True}))
        for name, kind, value in values:
            raw, = self.discover(name)
            assert raw["domain"] == "advanced" and raw["warning"] and raw["editable"]
            assert raw["valueType"] == kind
            if kind == "table":
                wire = {"luaType": "table", "arraySize": 0, "hashSize": 1, "entries": [
                    {"key": node("string", "new"), "value": node("boolean", True)},
                ]}
            else:
                wire = node(kind, value)
            self.stage(raw["id"], "set", wire)
        review = self.review()
        assert review["actionCount"] == len(values) and review["effectCount"] == 0
        assert self.path.read_bytes() == self.original
        applied = self.apply()
        self.check_installed(state | {"Resources": before | {name: value for name, _, value in values}}, applied)

    def test_known_malformed_resource_is_repaired_by_its_physical_type(self):
        state = {"Resources": {"MetaCurrency": "malformed legacy value"}, "Flags": {}}
        self.install(state)
        malformed, = self.discover("MetaCurrency")
        assert malformed["id"].startswith("advanced:") and malformed["editable"]
        assert malformed["valueType"] == "string" and malformed["value"] == "malformed legacy value"
        self.stage(malformed["id"], "set", node("number", 10))
        applied = self.apply()
        self.check_installed(state | {"Resources": {"MetaCurrency": 10}}, applied)
        self.reopen()
        recovered, = self.discover("MetaCurrency")
        assert recovered["id"] == "resource:MetaCurrency" and recovered["editable"] and recovered["value"] == 10

    def test_two_occurrences_are_read_only_and_unique_sibling_applies(self):
        state = {"Resources": [("FutureCount", 1), ("FutureCount", 2), ("OtherCount", 3)], "Flags": {}}
        self.install(state)
        first, second = self.discover("FutureCount")
        assert first["id"] != second["id"]
        assert {first["value"], second["value"]} == {1, 2}
        for row in (first, second):
            assert row["pathAmbiguous"] and not row["editable"] and row["reason"]
            with self.assertRaises(Refused):
                self.stage(row["id"], "set", node("number", 7))
        sibling, = self.discover("OtherCount")
        assert sibling["editable"] and self.review()["actionCount"] == 0
        self.stage(sibling["id"], "set", node("number", 9))
        applied = self.apply()
        self.check_installed(state | {"Resources": [("FutureCount", 1), ("FutureCount", 2), ("OtherCount", 9)]}, applied)


def exercise(worker):
    ResourceMutations.worker = worker
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(ResourceMutations)
    assert unittest.TextTestRunner().run(suite).wasSuccessful()
    print("hades2_native_persistent_resources_actual_types_exact_bytes_and_backups_ok", flush=True)
