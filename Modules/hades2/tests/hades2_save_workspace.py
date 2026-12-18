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
        discovery = self.query("discover", search="UnmodeledCurrency")["items"]
        unknown = next(row for row in discovery if row.get("path") == ["GameState", "Resources", "UnmodeledCurrency"])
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


def exercise(worker):
    Workspace.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(Workspace))
    assert result.wasSuccessful()
    print("hades2_native_workspace_and_independent_sources_ok", flush=True)
