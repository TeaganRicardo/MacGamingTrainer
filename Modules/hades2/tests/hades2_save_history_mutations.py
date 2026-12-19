"""Edit Hades II historical facts as independent stored values, not replayed game events."""
from copy import deepcopy
from functools import reduce
from operator import getitem
import unittest

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_save import lua_roots, save_bytes
from fixtures.hades2_save_case import Refused, SwiftSaveCase, node
from hades2_raw_corpus import _check_lua_edit, literal_lz4, unpack_lz4


class HistoryMutations(SwiftSaveCase):
    def setUp(self):
        self.start()
        self.sibling = self.path.with_name("Profile2.sav")
        self.sibling_source = self.sibling.read_bytes()
        text = self.path.parents[1] / "native-game/Contents/Resources/Content/Game/Text/History.en.sjson"
        text.write_text("\n".join(f'{{ Id = "{identity}" DisplayName = "{name}" }}' for identity, name in (
            ("UnknownBoon", "Historic Boon"), ("UnknownFish", "Silver Carp"), ("UnknownShade", "Quiet Shade"))))
        self.state = {
            "Resources": {}, "Flags": {}, "FishingFails": 2, "FishingSuccesses": 9,
            "FishingSuccessesManual": 4, "FishingSuccessesFamiliar": 5,
            "FishCaught": {"UnknownFish": 3}, "ExorcisedNames": {"UnknownShade": 2},
            "LifetimeTraitStats": {"UnknownBoon": {"UseCount": 5, "ClearCount": 2, "FastestTimeSurface": 9.75,
                                                  "HighestShrinePointsSurface": 12, "FutureMeasure": 999}},
            "RunHistory": {1: {"RunResult": 2, "GameplayTime": 123.5, "ShrinePointsCache": 4,
                               "EndingRoomName": "F_Boss01", "ActiveBounty": "BountyFixture",
                               "TraitCache": {"UnknownBoon": 2}, "UnknownBoolean": True}},
            "FutureStat": {"Counter": 42, "Boolean": True, "String": "old"},
        }
        self.current = {"RunResult": 2, "GameplayTime": 999, "TraitCache": {"UnknownBoon": 88}}
        self.write(self.state)

    def tearDown(self):
        assert self.sibling.read_bytes() == self.sibling_source

    def reopen(self):
        if self.own:
            self.call("close")
            self.own = {}
        super().reopen()

    def expected(self, state):
        return [{"GameState": state, "CurrentRun": self.current}]

    def write(self, state):
        self.path.write_bytes(save_bytes(self.expected(state), timestamp=123, progress=(1, 2, 3, 4, 5)))
        self.reopen()

    def exact(self, game):
        expected = self.expected(game)
        payload = lua_roots(expected)
        reference = save_bytes(expected, timestamp=123, progress=(1, 2, 3, 4, 5))
        fixed = reference[8:-(4 + len(literal_lz4(payload)))]
        _check_lua_edit(self.path.read_bytes(), fixed, payload, decompress=unpack_lz4)

    def records(self):
        page = self.call("query", domain="entities", scope="records", limit=100)
        return {row["id"]: row for group in page["entities"] for row in group["items"]}

    def test_fishing_failure_has_no_event_or_counter_side_effects(self):
        identity = "history:gathering:fishing:FishingFails"
        assert self.records()[identity]["editable"]
        original = self.path.read_bytes()
        self.stage(identity, "set", 7)
        result = self.review()
        assert (result["actionCount"], result["effectCount"]) == (1, 0)
        assert (result["actions"][0]["before"], result["actions"][0]["after"]) == (2, 7)
        assert self.path.read_bytes() == original
        receipt = self.apply()
        backup = self.path.parents[1] / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main/Profile1.sav"
        assert backup.read_bytes() == original
        self.exact(self.state | {"FishingFails": 7})
        self.reopen()
        assert self.records()[identity]["value"] == 7

    def test_twelve_run_lifetime_and_collection_fields_are_independent(self):
        edits = {
            "history:run:1:GameplayTime": 17.25, "history:run:1:ShrinePointsCache": 30,
            "history:run:1:trait:UnknownBoon": 11, "history:run:1:EndingRoomName": "  Future_Room  ",
            "history:run:1:ActiveBounty": "", "history:trait:UnknownBoon:UseCount": 3,
            "history:trait:UnknownBoon:ClearCount": 20, "history:trait:UnknownBoon:FastestTimeSurface": 5.125,
            "history:trait:UnknownBoon:HighestShrinePointsSurface": 22,
            "history:collection:FishCaught:UnknownFish": 0, "history:collection:ExorcisedNames:UnknownShade": 8,
        }
        rows = self.records()
        for identity, value in edits.items():
            assert rows[identity]["editable"]
            self.stage(identity, "set", value)
        outcome = rows["history:run:1:RunResult"]
        assert outcome["value"] == 2 and outcome["choiceNames"]["3"] == "Surface · Cleared"
        self.stage(outcome["id"], "setEnum", "3")
        review = self.call("review", language="zh-CN")
        assert review["actionCount"] == 12 and review["effectCount"] == 0
        result = next(r for r in review["actions"] if r["entryId"] == outcome["id"])
        assert result["after"] == 3 and result["choiceNames"]["3"] == "地表 · 通关"
        self.apply()
        expected = deepcopy(self.state)
        run = expected["RunHistory"][1]
        run.update(GameplayTime=17.25, ShrinePointsCache=30, RunResult=3, EndingRoomName="  Future_Room  ", ActiveBounty="")
        run["TraitCache"]["UnknownBoon"] = 11
        expected["LifetimeTraitStats"]["UnknownBoon"].update(UseCount=3, ClearCount=20, FastestTimeSurface=5.125,
                                                             HighestShrinePointsSurface=22)
        expected["FishCaught"]["UnknownFish"] = 0
        expected["ExorcisedNames"]["UnknownShade"] = 8
        self.exact(expected)
        self.reopen()
        disk = read_save(self.path).roots[0]
        for identity, value in edits.items():
            assert reduce(getitem, rows[identity]["path"], disk) == value
        assert self.records()[outcome["id"]]["value"] == 3

    def test_absent_zero_is_created_and_then_observed(self):
        del self.state["FishingFails"]
        self.write(self.state)
        identity = "history:gathering:fishing:FishingFails"
        row = self.records()[identity]
        assert row["value"] == 0 and not row["beforePresent"] and row["ownerState"] == "absent" and "Not recorded" in row["reason"]
        action, = self.stage(identity, "set", 0)["actions"]
        assert action["beforePresent"] is False and action["afterPresent"] is True
        self.apply()
        self.exact(self.state | {"FishingFails": 0})
        self.reopen()
        assert self.records()[identity]["beforePresent"]
        self.stage(identity, "set", 4)
        self.apply()
        self.exact(self.state | {"FishingFails": 4})

    def test_invalid_inputs_do_not_poison_semantic_or_raw_intent(self):
        counter, duration, outcome = ("history:gathering:fishing:FishingFails", "history:run:1:GameplayTime",
                                      "history:run:1:RunResult")
        original = self.path.read_bytes()
        for identity, operation, values in (
            (counter, "set", (-1, 1.5, True, "4", 9_007_199_254_740_993)),
            (duration, "set", (-0.1, True, "2.5")), (outcome, "setEnum", (True, 1.5, "not-a-result", 77)),
        ):
            for value in values:
                with self.assertRaises(Refused, msg=f"{identity}: {value!r}"):
                    self.stage(identity, operation, value)
        for identity in (counter, duration):
            for not_json in (float("inf"), float("nan")):
                with self.assertRaisesRegex(RuntimeError, "Out of range float values"):
                    self.stage(identity, "set", not_json)
        assert self.review()["actionCount"] == 0
        previous = self.stage(counter, "set", 7)
        raw = next(r for r in self.rows(["GameState"]) if r["rawId"] == "FishingFails")
        with self.assertRaises(Refused):
            self.stage(raw["id"], "set", 8)
        assert self.review() == previous and self.path.read_bytes() == original

    def test_unknown_typed_values_stay_available_only_by_physical_identity(self):
        edits = {"Counter": -3.5, "Boolean": False, "String": "  new  "}
        for row in self.rows(["GameState", "FutureStat"]):
            assert row["editable"]
            self.stage(row["id"], "set", edits[row["rawId"]])
        for path, key, value in ((["GameState", "LifetimeTraitStats", "UnknownBoon"], "FutureMeasure", 12),
                                 (["GameState", "RunHistory", 1], "RunResult", 777)):
            row = next(r for r in self.rows(path) if r["rawId"] == key)
            self.stage(row["id"], "set", value)
        self.stage("history:gathering:fishing:FishingFails", "set", 6)
        self.apply()
        expected = deepcopy(self.state)
        expected["FutureStat"].update(edits)
        expected["LifetimeTraitStats"]["UnknownBoon"]["FutureMeasure"] = 12
        expected["RunHistory"][1]["RunResult"] = 777
        expected["FishingFails"] = 6
        self.exact(expected)
        self.reopen()
        assert self.records()["history:run:1:RunResult"]["value"] == 777

    def test_ambiguous_and_malformed_owners_do_not_hide_other_statistics(self):
        self.state["RunHistory"][1]["GameplayTime"] = {"malformed": True}
        duplicate = [*self.state.items(), ("FishingFails", 4)]
        self.write(duplicate)
        rows = self.records()
        blocked = rows["history:unavailable:FishingFails"]
        assert not blocked["editable"] and blocked["reason"] and blocked["reasonCode"] == "ambiguousHistoryPath"
        malformed = rows["history:run:1:GameplayTime"]
        assert not malformed["editable"] and malformed["reasonCode"] == "unsupportedHistoryValue"
        with self.assertRaises(Refused):
            self.stage("history:gathering:fishing:FishingFails", "set", 7)
        self.stage("history:gathering:fishing:FishingSuccesses", "set", 12)
        self.apply()
        expected = [(k, 12 if k == "FishingSuccesses" else v) for k, v in duplicate]
        self.exact(expected)
        assert [v for k, v in read_save(self.path).roots[0]["GameState"].pairs if k == "FishingFails"] == [2, 4]

    def test_unseen_default_cannot_share_a_new_physical_key(self):
        del self.state["FishingFails"]
        self.write(self.state)
        original = self.path.read_bytes()
        identity = "history:gathering:fishing:FishingFails"
        owner = next(r for r in self.rows() if r["rawId"] == "GameState")
        addition = {"key": node("string", "FishingFails"), "value": node("number", 0)}
        # The GameState namespace has no raw membership mutation, before or after staging.
        # Swift workspaces use immutable source bytes rather than externally mutable Python tables.
        assert "addMembership" not in owner["mutationKinds"]
        with self.assertRaises(Refused):
            self.stage(owner["id"], "addMembership", addition)
        previous = self.stage(identity, "set", 0)
        with self.assertRaises(Refused):
            self.stage(owner["id"], "addMembership", addition)
        assert self.review() == previous and self.path.read_bytes() == original
        # A new frame of the same source now sees an explicit zero. It must not
        # accept the older absent-owner generation or change the existing basket.
        self.state["FishingFails"] = 0
        newer = save_bytes(self.expected(self.state), timestamp=123, progress=(1, 2, 3, 4, 5))
        self.path.write_bytes(newer)
        key = {"rootId": "main", "relativePath": self.path.name}
        fresh = self.call("open", source=key, target=key)
        with self.assertRaises(Refused):
            self.call("stage", workspaceId=fresh["workspaceId"], entryId=identity, operation="set", value=0)
        assert self.review() == previous and self.path.read_bytes() == newer
        new_scope = {k: fresh[k] for k in ("workspaceId", "baselineGeneration")}
        rows = self.call("query", domain="entities", scope="records", limit=100, **new_scope)["entities"]
        observed = next(r for group in rows for r in group["items"] if r["id"] == identity)
        assert observed["beforePresent"] and observed["value"] == 0
        assert self.call("stage", entryId=identity, operation="set", value=0, **new_scope)["actionCount"] == 0
        assert self.cancel()["count"] == 0 and self.path.read_bytes() == newer


def exercise(worker):
    HistoryMutations.worker = worker
    result = unittest.TextTestRunner().run(unittest.defaultTestLoader.loadTestsFromTestCase(HistoryMutations))
    assert result.wasSuccessful()
    print("hades2_native_history_mutations_and_physical_owners_ok", flush=True)
