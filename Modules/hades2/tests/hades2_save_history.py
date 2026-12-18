"""Physical Hades II history projection and draft boundaries in the offline Swift worker."""
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import stage
from fixtures.hades2_save import save_bytes
from headless_worker import WorkerSession


class Records:
    def __init__(self, session, source, target):
        self.session = session
        self.source, self.target = source, target
        self.owner = {}

    def send(self, verb, *, ok=True, **params):
        reply = self.session.send({"id": str(len(self.session.steps)), "command": "save_editor_" + verb,
                                   "params": self.owner | params})
        assert reply["ok"] is ok, (verb, reply)
        return reply["result" if ok else "error"]

    def open(self, state):
        state = {"Resources": {}, "Flags": {}} | state
        raw = save_bytes([{"GameState": state, "CurrentRun": {}}])
        self.source.write_bytes(raw)
        self.owner = {}
        result = self.send("open", source={"rootId": "main", "relativePath": self.source.name},
                           target={"rootId": "main", "relativePath": self.target.name})
        self.owner = {key: result[key] for key in ("workspaceId", "baselineGeneration")}
        return raw

    def page(self, language="en", **params):
        return self.send("query", domain="entities", scope="records", language=language, **params)

    def stage(self, entry, value, operation="set", **options):
        return self.send("stage", entryId=entry, value=value, operation=operation, **options)


def groups(page):
    return {group["id"]: group for group in page["entities"]}


def fields(group):
    return {row["rawId"]: row for row in group["items"]}


def labels(base):
    folder = base / "native-game/Contents/Resources/Content/Game/Text"
    for language, historic, boon, fish in (("en", "Historic Boon", "Divine Strike", "Silver Carp"),
                                         ("zh-CN", "旧日祝福", "神圣攻击", "银鲤")):
        (folder / f"History.{language}.sjson").write_text("\n".join(
            f"{{ Id = {json.dumps(key, ensure_ascii=False)} DisplayName = {json.dumps(name, ensure_ascii=False)} }}"
            for key, name in (("UnknownHistoricBoon", historic), ("KnownBoon", boon),
                              ("UnknownFish", fish), ("KnownFish", fish))), encoding="utf-8")


def check_projection(records):
    raw = records.open({
        "RunHistory": {
            1: {"RunResult": 2, "GameplayTime": 123.5, "EndingRoomName": "F_Boss01",
                "ShrinePointsCache": 4, "TraitCache": {"UnknownHistoricBoon": 1}},
            2: {"RunResult": 3, "GameplayTime": 98.25, "ShrinePointsCache": 12},
        },
        "LifetimeTraitStats": {"UnknownHistoricBoon": {"UseCount": 5, "ClearCount": 2,
            "ClearCountUnderworld": 1, "ClearCountSurface": 1, "FastestTimeUnderworld": 123.5,
            "FastestTimeSurface": 98.25, "HighestShrinePointsUnderworld": 4,
            "HighestShrinePointsSurface": 12, "UnknownFutureMeasure": 999}},
        "FishingSuccesses": 7, "FishingSuccessesManual": 4, "FishingSuccessesFamiliar": 3, "FishingFails": 2,
        "ExorcismSuccesses": 9, "ExorcismFails": 1, "HarvestSuccesses": 12, "FishCaught": {"UnknownFish": 3},
    })
    page = records.page(limit=100)
    by_id = groups(page)
    assert {"history:run:1", "history:run:2", "history:trait:UnknownHistoricBoon",
            "history:gathering:fishing"} <= by_id.keys()
    assert all(row["editable"] and row["mutationKinds"]
               for group in by_id.values() if group["id"].startswith("history:") for row in group["items"])
    assert all(not any(key.startswith("_") for key in row)
               for group in page["entities"] for row in group["items"])

    run = fields(by_id["history:run:1"])
    assert (run["RunResult"]["value"], run["RunResult"]["choiceNames"]["2"]) == (2, "Underworld · Failed")
    assert run["GameplayTime"]["value"] == 123.5 and "seconds" in run["GameplayTime"]["name"]
    assert run["EndingRoomName"]["value"] == "F_Boss01"
    assert run["trait:UnknownHistoricBoon"]["path"] == ["GameState", "RunHistory", 1, "TraitCache", "UnknownHistoricBoon"]
    assert all(row["reason"] and row["reasonCode"] == "editable" for row in run.values())
    trait = fields(by_id["history:trait:UnknownHistoricBoon"])
    assert (trait["UseCount"]["value"], trait["ClearCountSurface"]["value"],
            trait["HighestShrinePointsSurface"]["value"]) == (5, 1, 12)
    assert "UnknownFutureMeasure" not in trait

    found = records.page("zh-CN", search="UnknownHistoricBoon")
    assert "history:trait:UnknownHistoricBoon" in groups(found)
    assert all("UnknownHistoricBoon" not in group["name"] for group in found["entities"])
    small = records.page(limit=1)
    assert len(small["entities"]) == 1 and small["hasMore"]
    first, = small["entities"]
    assert first["items"] == by_id[first["id"]]["items"]
    for language, needle in (("en", "Underworld"), ("zh-CN", "Underworld"),
                             ("en", "未通关"), ("zh-CN", "冥界")):
        assert "history:run:1" in groups(records.page(language, search=needle))

    target = records.target.read_bytes()
    records.stage(run["GameplayTime"]["id"], 11.5)
    assert records.send("review")["actionCount"] == 1
    assert records.send("cancel")["count"] == 0
    assert records.send("review")["count"] == 0
    assert records.source.read_bytes() == raw and records.target.read_bytes() == target
    saved = read_save(records.source).roots[0]["GameState"]
    assert saved["RunHistory"][1]["GameplayTime"] == 123.5
    assert saved["LifetimeTraitStats"]["UnknownHistoricBoon"]["UnknownFutureMeasure"] == 999
    records.send("close")

    records.open({"RunHistory": {1: {"RunResult": 777}}})
    unknown = groups(records.page(search="777"))["history:run:1"]
    result = fields(unknown)["RunResult"]
    assert result["value"] == 777 and "777" in result["choices"]
    records.send("close")
    for state, recorded in (({}, False), ({"FishingFails": 0}, True)):
        records.open(state)
        fishing = fields(groups(records.page())["history:gathering:fishing"])["FishingFails"]
        assert fishing["editable"] and fishing["beforePresent"] is recorded and fishing["value"] == 0
        records.send("close")


def check_ownership(records):
    bad = records.open({"RunHistory": {1: "not a run"}, "FishingFails": 2})
    by_id = groups(records.page())
    limitation, = by_id["history:unavailable:RunHistory"]["items"]
    assert not limitation["editable"] and limitation["reasonCode"] == "unsupportedHistoryOwner"
    assert fields(by_id["history:gathering:fishing"])["FishingFails"]["value"] == 2
    assert records.source.read_bytes() == bad
    assert read_save(records.source).roots[0]["GameState"]["RunHistory"][1] == "not a run"
    records.send("close")

    duplicates = [("KnownBoon", 1), ("KnownBoon", 2)]
    for owner, value in (("RunHistory", {1: {"RunResult": 1, "TraitCache": duplicates}}), ("FishCaught", duplicates)):
        original = records.open({owner: value})
        by_id = groups(records.page())
        duplicate, = [row for group in by_id.values() for row in group["items"]
                      if row["path"][-1] == "KnownBoon"]
        assert not duplicate["editable"] and duplicate["reasonCode"] == "ambiguousHistoryPath"
        assert records.stage(duplicate["id"], 11, ok=False)["code"] == "invalid_request"
        assert not records.send("review")["changes"]
        if owner == "RunHistory":
            assert fields(by_id["history:run:1"])["RunResult"]["editable"]
        assert records.source.read_bytes() == original
        records.send("close")


def check_labels(records):
    records.open({
        "RunHistory": {1: {"RunResult": 1, "TraitCache": {"KnownBoon": 2}}},
        "LifetimeTraitStats": {"KnownBoon": {"UseCount": 3}},
        "FishCaught": {"KnownFish": 1},
    })
    for language, boon, fish in (("en", "Divine Strike", "Silver Carp"), ("zh-CN", "神圣攻击", "银鲤")):
        by_id = groups(records.page(language, limit=100))
        assert boon in by_id["history:trait:KnownBoon"]["name"]
        row = fields(by_id["history:run:1"])["trait:KnownBoon"]
        assert boon in row["name"] and row["englishName"] == "Trait · Divine Strike"
        assert by_id["history:collection:FishCaught"]["items"][0]["name"] == fish
    records.send("close")


def exercise(worker):
    with TemporaryDirectory(prefix="mgt-hades2-history-") as directory:
        base = Path(directory).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        labels(base)
        manifest = base / "module.json"
        saves = base / "saves"
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            records = Records(session, saves / "Profile1.sav", saves / "Profile2.sav")
            check_projection(records)
            check_ownership(records)
            check_labels(records)
    print("hades2_swift_save_history_projection_paging_bilingual_ambiguity_and_cancel_ok", flush=True)


def exercise_visits(worker):
    subprocess.run([worker, Path(worker).with_name("unused-manifest.json"), "history-visits"],
                   check=True, timeout=30)
