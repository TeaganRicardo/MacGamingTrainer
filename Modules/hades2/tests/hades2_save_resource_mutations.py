"""Typed Hades II persistent inventory changes through the Swift Save editor."""
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import lua_roots, save_bytes
from fixtures.hades2_journey_setup import stage
from hades2_raw_corpus import _check_lua_edit, literal_lz4, unpack_lz4
from headless_worker import WorkerSession


def node(kind, value):
    return {"luaType": kind, "value": value}


class ResourceMutations(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory(prefix="mgt-native-resource-mutations-")
        self.addCleanup(directory.cleanup)
        base = Path(directory.name).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        manifest = base / "module.json"
        process = WorkerSession([self.worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest)
        self.session = process.__enter__()
        self.addCleanup(process.__exit__, None, None, None)
        self.path = base / "saves/Profile1.sav"
        self.own = {}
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

    def call(self, verb, *, ok=True, **params):
        reply = self.session.send({"id": str(len(self.session.steps)), "command": "save_editor_" + verb,
                                   "params": self.own | {"language": "en"} | params})
        assert reply["ok"] is ok, (verb, params, reply)
        return reply["result"] if ok else reply["error"]

    def reopen(self):
        key = {"rootId": "main", "relativePath": self.path.name}
        opened = self.call("open", source=key, target=key)
        self.own = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}

    def browse(self, name):
        path = ["GameState", "Resources", name]
        rows = self.call("query", domain="entities", scope="resources", search=name, limit=100)["entities"]
        balances = [row for group in rows for row in group["items"] if row["path"] == path]
        cross = self.call("query", domain="discover", search=name)["items"]
        assert {row["id"] for row in balances} == {row["id"] for row in cross if row["path"] == path}
        return balances

    def stage(self, entry, operation, value, *, ok=True):
        return self.call("stage", entryId=entry, operation=operation, value=value, ok=ok)

    def apply(self):
        receipt = self.call("apply", draftEntryIds=[])
        assert receipt["verified"] and not receipt["runtimeReloaded"]
        self.own["baselineGeneration"] = receipt["baselineGeneration"]
        return receipt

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
        absent, = self.browse("MetaCurrency")
        assert absent["id"] == "resource:MetaCurrency" and absent["editable"] and not absent["beforePresent"]
        assert "Resources" not in read_save(self.path).roots[0]["GameState"]
        self.stage(absent["id"], "set", 0)
        intent, = self.call("review")["actions"]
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
            raw, = self.browse(name)
            assert raw["domain"] == "advanced" and raw["warning"] and raw["editable"]
            assert raw["valueType"] == kind
            if kind == "table":
                wire = {"luaType": "table", "arraySize": 0, "hashSize": 1, "entries": [
                    {"key": node("string", "new"), "value": node("boolean", True)},
                ]}
            else:
                wire = node(kind, value)
            self.stage(raw["id"], "set", wire)
        review = self.call("review")
        assert review["actionCount"] == len(values) and review["effectCount"] == 0
        assert self.path.read_bytes() == self.original
        applied = self.apply()
        self.check_installed(state | {"Resources": before | {name: value for name, _, value in values}}, applied)

    def test_known_malformed_resource_is_repaired_by_its_physical_type(self):
        state = {"Resources": {"MetaCurrency": "malformed legacy value"}, "Flags": {}}
        self.install(state)
        malformed, = self.browse("MetaCurrency")
        assert malformed["id"].startswith("advanced:") and malformed["editable"]
        assert malformed["valueType"] == "string" and malformed["value"] == "malformed legacy value"
        self.stage(malformed["id"], "set", node("number", 10))
        applied = self.apply()
        self.check_installed(state | {"Resources": {"MetaCurrency": 10}}, applied)
        self.reopen()
        recovered, = self.browse("MetaCurrency")
        assert recovered["id"] == "resource:MetaCurrency" and recovered["editable"] and recovered["value"] == 10

    def test_two_occurrences_are_read_only_and_unique_sibling_applies(self):
        state = {"Resources": [("FutureCount", 1), ("FutureCount", 2), ("OtherCount", 3)], "Flags": {}}
        self.install(state)
        first, second = self.browse("FutureCount")
        assert first["id"] != second["id"]
        assert {first["value"], second["value"]} == {1, 2}
        for row in (first, second):
            assert row["pathAmbiguous"] and not row["editable"] and row["reason"]
            assert row["readOnlyReason"]
            refusal = self.stage(row["id"], "set", node("number", 7), ok=False)
            assert (refusal["code"], refusal["presentation"]) == ("invalid_request", "hades2.saveEditor.error.typedLuaMutation")
        sibling, = self.browse("OtherCount")
        assert sibling["editable"] and self.call("review")["actionCount"] == 0
        self.stage(sibling["id"], "set", node("number", 9))
        applied = self.apply()
        self.check_installed(state | {"Resources": [("FutureCount", 1), ("FutureCount", 2), ("OtherCount", 9)]}, applied)


def exercise(worker):
    ResourceMutations.worker = worker
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(ResourceMutations)
    assert unittest.TextTestRunner().run(suite).wasSuccessful()
    print("hades2_native_persistent_resources_actual_types_exact_bytes_and_backups_ok", flush=True)
