"""Measure physical Hades II Save history work and exact stored owners."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from fixtures.hades2_journey_reader import read_save
from fixtures.hades2_journey_setup import probe_environment, stage
from fixtures.hades2_save import save_bytes
from hades2_save_history import Records, fields, groups
from headless_worker import WorkerSession


def history_state(runs, traits):
    return {
        "RunHistory": {n: {"RunResult": 777 if n == runs else 2, "GameplayTime": 123.5,
                           "ShrinePointsCache": 4, "TraitCache": {f"Trait{t}": t for t in range(traits)}}
                       for n in range(1, runs + 1)},
        "LifetimeTraitStats": {f"Trait{n}": {"UseCount": n, "ClearCount": 1} for n in range(runs)},
        "FishCaught": {f"Fish{n}": 1 for n in range(runs)},
    }


def history_labels(base):
    folder = base / "native-game/Contents/Resources/Content/Game/Text"
    literal = "神祇:Trait:UseCount"
    for language, title in (("en", "Historic Name"), ("zh-CN", "历史名")):
        names = {literal: title} | {f"Trait{n}": f"Trait {n}" for n in range(128)}
        names |= {f"Fish{n}": f"Fish {n}" for n in range(128)}
        (folder / f"WorkHistory.{language}.sjson").write_text("\n".join(
            f"{{ Id = {json.dumps(key, ensure_ascii=False)} DisplayName = {json.dumps(label, ensure_ascii=False)} }}"
            for key, label in names.items()), encoding="utf-8")


def row(page, entity, key):
    return fields(groups(page)[entity])[key]


def direct_lookups(worker, manifest, ids, language="en"):
    request = manifest.with_name("history-lookups.json")
    request.write_text(json.dumps({"ids": ids, "language": language}), encoding="utf-8")
    replies = json.loads(subprocess.check_output(
        [worker, manifest, "history-lookups"], env=probe_environment(manifest), timeout=30))
    assert [reply["id"] for reply in replies] == ids
    assert all(reply["matchesProjection"] for reply in replies)
    return {reply["id"]: reply["exact"] for reply in replies}


def check_reopen_and_fresh_conflict(records):
    state = history_state(2, 2)
    entry = "history:run:1:GameplayTime"
    first = records.open(state)
    target = records.target.read_bytes()
    assert row(records.page(), "history:run:1", "GameplayTime")["value"] == 123.5
    state["RunHistory"][1]["GameplayTime"] = 44
    changed = save_bytes([{"GameState": {"Resources": {}, "Flags": {}} | state, "CurrentRun": {}}])
    records.source.write_bytes(changed)
    # External file replacement cannot change the baseline of an open document.
    assert row(records.page(), "history:run:1", "GameplayTime")["value"] == 123.5
    assert changed != first
    records.send("close")
    assert records.open(state) == changed
    assert row(records.page(), "history:run:1", "GameplayTime")["value"] == 44
    records.stage(entry, 12)
    reviewed, = records.send("review")["actions"]
    assert (reviewed["before"], reviewed["after"]) == (44, 12)
    state["RunHistory"][1] = list(state["RunHistory"][1].items()) + [("GameplayTime", 55)]
    duplicate = save_bytes([{"GameState": {"Resources": {}, "Flags": {}} | state, "CurrentRun": {}}])
    records.source.write_bytes(duplicate)
    pinned, = records.send("review")["actions"]
    assert (pinned["before"], pinned["after"]) == (44, 12)
    records.send("close")
    assert records.open(state) == duplicate
    denied = row(records.page(), "history:run:1", "GameplayTime")
    assert denied["id"] == entry and not denied["editable"]
    assert denied["reasonCode"] == "ambiguousHistoryPath"
    assert records.stage(entry, 12, ok=False)["code"] == "invalid_request"
    assert records.send("review")["count"] == 0
    assert records.source.read_bytes() == duplicate and records.target.read_bytes() == target
    records.send("close")


def check_apply_rotates_history_baseline(records):
    sibling = records.target
    sibling_bytes = sibling.read_bytes()
    # Source and target intentionally refer to the same authored slot.
    records = Records(records.session, records.source, records.source)
    state = history_state(2, 2)
    state["RunHistory"][1]["GameplayTime"] = 44
    entry = "history:run:1:GameplayTime"
    records.open(state)
    original_scope = dict(records.owner)
    assert row(records.page(), "history:run:1", "GameplayTime")["value"] == 44
    records.stage(entry, 12)
    assert row(records.page(search="run 1"), "history:run:1", "GameplayTime")["value"] == 44
    pending = records.send("review")
    staged, = pending["actions"]
    assert (staged["id"], staged["before"], staged["after"]) == (entry, 44, 12)

    state["RunHistory"][1] = list(state["RunHistory"][1].items()) + [("GameplayTime", 55)]
    newer = save_bytes([{"GameState": {"Resources": {}, "Flags": {}} | state, "CurrentRun": {}}])
    records.source.write_bytes(newer)
    assert records.send("review") == pending
    assert records.source.read_bytes() == newer

    receipt = records.send("apply", allowRunning=False)
    assert receipt["applied"] and receipt["verified"] and receipt["changeCount"] == 1
    assert receipt["workspaceId"] == original_scope["workspaceId"]
    assert receipt["baselineGeneration"] != original_scope["baselineGeneration"]
    backup = records.source.parents[1] / "data/saves/snapshots" / receipt["previousSnapshotId"] / "files/main" / records.source.name
    assert backup.read_bytes() == newer
    installed = records.source.read_bytes()
    assert receipt["installedSHA256"] == sha256(installed).hexdigest()
    result = read_save(records.source).roots[0]["GameState"]["RunHistory"][1]
    assert [value for key, value in result.pairs if key == "GameplayTime"] == [12]

    records.owner["baselineGeneration"] = receipt["baselineGeneration"]
    assert records.send("review")["count"] == 0
    assert row(records.page(), "history:run:1", "GameplayTime")["value"] == 12
    rejected = records.stage(entry, 18, ok=False, **original_scope)
    assert rejected["presentation"] == "hades2.saveEditor.error.typedLuaConflict"
    assert records.send("review")["count"] == 0
    records.stage(entry, 18)
    action, = records.send("review")["actions"]
    assert (action["id"], action["before"], action["after"]) == (entry, 12, 18)
    assert records.send("cancel")["count"] == 0
    assert records.source.read_bytes() == installed and sibling.read_bytes() == sibling_bytes
    records.send("close")


def check_ids_and_owners(records, lookup):
    state = history_state(2, 2)
    original = records.open(state)
    invalid = ["history:run:01:RunResult", "history:run:1.0:RunResult", "history:run:0:RunResult",
               "history:run:1:FutureStat", "history:trait:Trait0:FutureStat", "history:gathering:fishing:ExorcismFails"]
    if lookup:
        assert not any(lookup(invalid).values())
    for index, entry in enumerate(invalid):
        value, operation = ("1", "setEnum") if index < 3 else (1, "set")
        assert records.stage(entry, value, operation, ok=False)["code"] == "invalid_request", entry
    assert not records.send("review")["changes"]
    assert records.source.read_bytes() == original
    records.send("close")

    run = state["RunHistory"][1]
    state["RunHistory"] = list(state["RunHistory"].items()) + [(1.0, run)]
    original = records.open(state)
    by_id = groups(records.page())
    duplicate = by_id["history:run:1"]["items"]
    assert duplicate and all(not one["editable"] and one["reasonCode"] == "ambiguousHistoryPath" for one in duplicate)
    assert records.stage("history:run:1:RunResult", "1", "setEnum", ok=False)["code"] == "invalid_request"
    good = fields(by_id["history:run:2"])["RunResult"]
    assert good["editable"] and good["value"] == 777 and "777" in good["choices"]
    records.stage(good["id"], "1", "setEnum")
    selected, = records.send("review")["actions"]
    assert selected["before"] == 777
    assert records.source.read_bytes() == original
    records.send("cancel")
    records.send("close")

    state = history_state(2, 2)
    state["RunHistory"] = list(state["RunHistory"].items()) + [(True, {"RunResult": 1})]
    stats = state["LifetimeTraitStats"]
    state["LifetimeTraitStats"] = list(stats.items()) + [("Trait0", stats["Trait0"])]
    original = records.open(state)
    by_id = groups(records.page())
    unavailable, = by_id["history:unavailable:RunHistory"]["items"]
    assert not unavailable["editable"] and unavailable["reasonCode"] == "unsupportedHistoryOwner"
    assert "history:run:1" not in by_id
    assert records.stage("history:run:1:RunResult", "1", "setEnum", ok=False)["code"] == "invalid_request"
    bad = fields(by_id["history:trait:Trait0"])["UseCount"]
    assert not bad["editable"] and bad["reasonCode"] == "ambiguousHistoryPath"
    assert records.stage(bad["id"], 12, ok=False)["code"] == "invalid_request"
    good = fields(by_id["history:trait:Trait1"])["UseCount"]
    assert good["editable"] and good["value"] == 1
    records.stage(good["id"], 12)
    selected, = records.send("review")["actions"]
    assert (selected["before"], selected["after"]) == (1, 12)
    assert records.source.read_bytes() == original
    records.send("cancel")
    records.send("close")


def check_literal_identities(records, lookup):
    state = history_state(2, 2)
    identifier = "神祇:Trait:UseCount"
    state["RunHistory"][1]["TraitCache"][identifier] = 3
    state["LifetimeTraitStats"][identifier] = {"UseCount": 5}
    state["FishCaught"][identifier] = 7
    original = records.open(state)
    for language, label in (("en", "Historic Name"), ("zh-CN", "历史名")):
        page = records.page(language, search=identifier)
        expected = [
            (f"history:run:1:trait:{identifier}", "history:run:1", f"trait:{identifier}",
             ["GameState", "RunHistory", 1, "TraitCache", identifier], 3),
            (f"history:trait:{identifier}:UseCount", f"history:trait:{identifier}", "UseCount",
             ["GameState", "LifetimeTraitStats", identifier, "UseCount"], 5),
            (f"history:collection:FishCaught:{identifier}", "history:collection:FishCaught", identifier,
             ["GameState", "FishCaught", identifier], 7),
        ]
        if lookup:
            descriptors = lookup([record[0] for record in expected], language)
        for entry, owner, key, path, initial in expected:
            item = row(page, owner, key)
            if lookup:
                descriptor, = descriptors[entry]
                assert (descriptor["path"], descriptor["value"]) == (path, initial)
            assert (item["id"], item["path"], item["value"]) == (entry, path, initial)
            assert label in item["name"] + item["entityName"]
            records.stage(entry, 12, language=language)
            action = next(action for action in records.send("review", language=language)["actions"] if action["id"] == entry)
            assert label in action["name"] + action["entityName"]
            assert (action["before"], action["after"]) == (initial, 12)
        assert records.send("cancel")["count"] == 0 and records.send("review")["count"] == 0
    assert records.source.read_bytes() == original
    records.send("close")


def check_page_labels(records, base):
    raw = records.open(history_state(2, 1))
    target = records.target.read_bytes()
    folder = base / "native-game/Contents/Resources/Content/Game/Text"
    owner = "history:trait:Trait0"
    # Both locale indexes supply aliases, including for the other language.
    assert owner in groups(records.page(search="trait0"))
    for source, label, other in (("zh-CN", "金玫瑰", "en"), ("en", "GoldenRose", "zh-CN")):
        original = records.page(other, search="trait0")
        assert owner not in groups(records.page(other, search=label))
        path = folder / f"WorkHistory.{source}.sjson"
        new = path.with_suffix(".new")
        new.write_text(path.read_text(encoding="utf-8").replace('"Trait 0"', f'"{label}"'), encoding="utf-8")
        new.replace(path)
        found = groups(records.page(other, search=label))
        assert found[owner]["name"] == groups(original)[owner]["name"]
        assert label in groups(records.page(source, search=label))[owner]["name"]
    assert records.source.read_bytes() == raw and records.target.read_bytes() == target
    records.send("close")


def semantic_checks(worker, *, probe=False):
    with TemporaryDirectory(prefix="mgt-hades2-history-owners-") as directory:
        base = Path(directory).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        history_labels(base)
        manifest = base / "module.json"
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            records = Records(session, base / "saves/Profile1.sav", base / "saves/Profile2.sav")
            def lookup(ids, language="en"):
                return direct_lookups(worker, manifest, ids, language)
            check_reopen_and_fresh_conflict(records)
            check_apply_rotates_history_baseline(records)
            check_ids_and_owners(records, lookup if probe else None)
            check_literal_identities(records, lookup if probe else None)
            check_page_labels(records, base)
            print(f"history_owner_contracts_ok requests={len(session.steps)} direct_lookups={probe}", flush=True)


def visits(reply):
    metric = reply["historyPhysicalVisits"]
    assert set(metric) == {"entries", "named"}
    assert type(metric["entries"]) is int and metric["entries"] > 0
    assert 0 <= metric["named"] <= metric["entries"]
    return metric["entries"]


def sample(worker, runs, traits):
    with TemporaryDirectory(prefix="mgt-hades2-history-work-") as directory:
        base = Path(directory).resolve()
        stage(base, "editor", Path(__file__).resolve().parents[1])
        history_labels(base)
        (base / "history-visits.enabled").touch()
        manifest = base / "module.json"
        with WorkerSession([worker, manifest, "--game", "hades2"], home=base / "home", manifest=manifest) as session:
            records = Records(session, base / "saves/Profile1.sav", base / "saves/Profile2.sav")
            original = records.open(history_state(runs, traits))
            target = records.target.read_bytes()
            (base / "measured-run.txt").write_text(str(runs), encoding="utf-8")
            report = json.loads(subprocess.check_output(
                [worker, manifest, "history-work"], env=probe_environment(manifest), timeout=30))
            assert report["rows"] == runs * (traits + 6) + 1
            assert report["descriptor"] == {"value": 123.5, "id": f"history:run:{runs}:GameplayTime",
                                             "path": ["GameState", "RunHistory", runs, "GameplayTime"]}
            counts = {"rows": visits(report["projection"]), "descriptor": visits(report["lookup"])}
            assert report["lookup"]["historyPhysicalVisits"]["named"] == 0
            page = records.page(limit=100)
            assert page["total"] >= runs
            counts["query"] = visits(page)
            # Paging and searching a pinned history must not rescan every named owner.
            assert page["historyPhysicalVisits"]["named"] > 0
            for offset in (0, 1):
                following = records.page(limit=1, offset=offset, search="history:run:")
                assert following["total"] == runs and len(following["entities"]) == 1
                assert following["historyPhysicalVisits"]["named"] == 0, following["historyPhysicalVisits"]
            path = ["GameState", "RunHistory", runs]
            advanced = records.send("query", domain="advanced", path=path, limit=10)
            physical, = [item for item in advanced["items"] if item["path"] == path + ["GameplayTime"]]
            detail = records.send("detail", entryId=physical["id"])
            assert detail["typedValue"] == {"luaType": "number", "value": 123.5}
            counts["detail"] = visits(detail)
            entry = f"history:run:{runs}:GameplayTime"
            counts["stage"] = counts["review"] = 0
            for value in (17.25, 18.25, 19.25):
                staged = records.stage(entry, value)
                assert staged["actionCount"] == 1
                counts["stage"] += visits(staged)
            for _ in range(3):
                review = records.send("review")
                action, = review["actions"]
                assert (action["id"], action["before"], action["after"]) == (entry, 123.5, 19.25)
                counts["review"] += visits(review)
            assert records.send("cancel")["count"] == 0

            chosen = f"history:run:{runs}:RunResult"
            staged = records.stage(chosen, "1", "setEnum")
            assert visits(staged) and staged["historyPhysicalVisits"]["named"] == 0
            review = records.send("review")
            action, = review["actions"]
            assert (action["id"], action["before"], action["after"]) == (chosen, 777, 1)
            assert visits(review) and review["historyPhysicalVisits"]["named"] == 0
            assert records.source.read_bytes() == original and records.target.read_bytes() == target
            return counts


def exercise(worker):
    semantic_checks(worker, probe=True)
    for axis, shapes in (("runs-and-lifetime", ((32, 16), (64, 16), (128, 16))),
                         ("traits-per-run", ((2, 32), (2, 64), (2, 128)))):
        previous = None
        for runs, traits in shapes:
            counts = sample(worker, runs, traits)
            print(f"history_physical_scaling {axis} {runs=} {traits=} {counts}", flush=True)
            if previous:
                assert counts.keys() == previous.keys()
                for operation, count in counts.items():
                    assert count <= previous[operation] * 2.2 + 100, (axis, runs, traits, operation, previous, counts)
            previous = counts
