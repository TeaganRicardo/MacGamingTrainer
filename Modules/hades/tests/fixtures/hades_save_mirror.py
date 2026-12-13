"""Compare paired Mirror unlocks against Python without using personal saves."""

import json
from pathlib import Path

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, HadesSaveValueError, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, RawNumber, build_save, compare_stored_rows, environment


def check_mirror(home, saves, service, request, run):
    catalog = Path(__file__).resolve().parents[2] / "backend/save_catalog.json"
    data = json.loads(catalog.read_text())
    pairs = data["mirrorRows"]
    ids = [f"mirror:{n}" for n in range(1, len(pairs) + 1)]
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, py_service = environment(home / "mirror", running=True)
    state = {"GameState": {"Resources": {"MetaPoints": 5}, "Future": Entries([("dup", 1), ("dup", 2)])}}
    extra = (b"\xff", RawNumber("010000000000f87f"), None)
    initial = build_save(state=state, extra=extra)
    for folder in (oracle, saves):
        (folder / "Profile1.sav").write_bytes(initial)

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, key, value):
        return edit(label, "stage", entryId=key, operation="set", value=save_values.typed(value))

    def projected(ws, **params):
        rows = ws.query(domain="progression", limit=200, **params)["rows"]
        for row in rows:
            if row["hasChildren"]:
                row.update(editable=False, operations=[])
            else:
                row["operations"] = ["set"]
        return rows

    first, second = (data["names"][key] for key in pairs[0])
    searches = [("en", first["zh-CN"]), ("zh-CN", second["en"].upper()),
                ("en", first["zh-CN"] + " " + second["en"]), ("en", "not-a-mirror-entry")]

    # Create all pairs on a missing owner, then switch them all off after a new open.
    for enabled, selected in [(True, source), (False, target)]:
        snapshot_count = len(service.list_state()["snapshots"])
        previous = (saves / "Profile2.sav").read_bytes()
        apply = edit("apply", "apply", draftEntryIds=[ids[0], "resource:MetaPoints"])
        batch = [
            request("open", "save_editor_open", source=selected, target=target),
            edit("english", "query", domain="progression"), edit("chinese", "query", domain="progression", language="zh-CN"),
            edit("default", "query"), edit("partial", "query", domain="progression", offset=3, limit=4),
            *(edit(f"search{i}", "query", domain="progression", language=lang, query=term)
              for i, (lang, term) in enumerate(searches)),
            edit("detail", "detail", entryId=ids[-1], language="zh-CN"),
            stage("same", ids[0], not enabled), stage("initial", ids[0], enabled),
            stage("mixed", "resource:MetaPoints", 33), edit("cancel", "cancel"),
            *(stage(key, key, enabled) for key in ids),
            stage("wrong-type", ids[0], 1), stage("unknown", "mirror:0", True),
            edit("retarget", "target", target=target), edit("review", "review", language="zh-CN"),
            apply, apply, stage("stale", ids[0], not enabled),
        ]
        replies = run(*batch)
        assert replies[-3] == replies[-2] and replies[-1]["error"]["code"] == "stale_baseline"
        by_id = {reply["id"]: reply for reply in replies}
        assert not by_id["wrong-type"]["ok"] and not by_id["unknown"]["ok"]
        results = {key: reply["result"] for key, reply in by_id.items() if reply["ok"]}
        ws = HadesSaveWorkspace.open(py_service, source=selected, target=target)
        generation = ws.baseline_generation

        def normalized(expected):
            return json.loads(json.dumps(expected).replace(generation, results["open"]["baselineGeneration"]))

        for label, language in (("english", "en"), ("chinese", "zh-CN")):
            rows = normalized(projected(ws, language=language))
            assert [row["id"] for row in rows[:len(ids)]] == ids
            assert results[label]["rows"] == rows, (label, results[label]["rows"][0], rows[0])
        expected = normalized(ws.query(domain="resources")["rows"])
        assert [row["id"] for row in results["default"]["rows"]] == [row["id"] for row in expected]
        page = results["partial"]
        assert page["rows"] == results["english"]["rows"][3:7]
        assert (page["offset"], page["limit"], page["nextOffset"], page["total"]) == (3, 4, 7, len(results["english"]["rows"]))
        for i, (lang, term) in enumerate(searches):
            rows = normalized(projected(ws, language=lang, query=term))
            page = results[f"search{i}"]
            assert page["rows"] == rows and page["total"] == len(rows)
            assert len({row["id"] for row in rows}) == len(rows)
        assert results["detail"] == normalized(ws.detail(ids[-1], "zh-CN"))
        assert results["same"]["count"] == 0
        for label in ("initial", "mixed", "cancel", *ids):
            if label == "cancel":
                expected = ws.cancel(baseline_generation=generation)
            else:
                params = next(req["params"] for req in batch if req["id"] == label)
                expected = ws.stage(params["entryId"], "set", params["value"], baseline_generation=generation)
            assert results[label] == normalized(expected), (label, results[label], expected)
        assert results["retarget"]["review"] == normalized(ws.review())
        assert results["review"] == normalized(ws.review("zh-CN"))
        assert results["review"]["effectCount"] == 2 * len(ids)
        receipt = ws.apply(baseline_generation=generation, draft_entry_ids=apply["params"]["draftEntryIds"])
        applied = results["apply"]
        assert applied["continuousDraftEntryIds"] == receipt["continuousDraftEntryIds"] == ["resource:MetaPoints"]
        assert applied["changeCount"] == len(ids) and applied["hot"] and applied["verified"]
        assert len(service.list_state()["snapshots"]) == snapshot_count + 1
        checkpoint = service.store.load_verified_snapshot(applied["previousSnapshotId"])
        assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == previous
        state["GameState"]["MetaUpgradesUnlocked"] = {key: enabled for pair in pairs for key in pair}
        wanted = HadesSaveDocument.from_bytes(build_save(state=state, extra=extra))
        for folder in (oracle, saves):
            actual = HadesSaveDocument.load(folder / "Profile2.sav")
            assert actual.header == wanted.header and encode_lua(actual.lua_values) == encode_lua(wanted.lua_values)
            assert (folder / "Profile1.sav").read_bytes() == initial

    left, right = pairs[0]
    for custom in ({"GameState": {"MetaUpgradesUnlocked": {left: True, right: False}}},
                   {"GameState": {"MetaUpgradesUnlocked": Entries([(left, False), (left, True)])}},
                   {"GameState": {"MetaUpgradesUnlocked": 8}}, {}):
        raw = build_save(state=custom)
        for folder in (oracle, saves):
            (folder / "Profile1.sav").write_bytes(raw)
        opened, page, same, change = run(
            request("open", "save_editor_open", source=source),
            edit("page", "query", domain="progression"),
            stage("off", ids[0], False), stage("on", ids[0], True),
        )
        results = {"open": opened["result"]}
        ws = HadesSaveWorkspace.open(py_service, source=source)
        generation = ws.baseline_generation
        rows = normalized(projected(ws))
        assert page["result"]["rows"] == rows
        if any(row["id"] == ids[0] for row in rows):
            assert same["result"]["count"] == 0
            expected = ws.stage(ids[0], "set", save_values.typed(True), baseline_generation=generation)
            assert change["result"] == normalized(expected) and expected["effectCount"] == 1
        else:
            assert not same["ok"] and not change["ok"]
        assert (saves / "Profile1.sav").read_bytes() == raw
    print(f"Hades Swift Save: {len(ids)} Mirror pairs, linked receipts, replay, half/ambiguous owners verified")

    # Pair 1 is half unlocked. The paired command still owns the already
    # enabled half, even though its review reports just one changed field.
    talents = [key for pair in pairs for key in pair]
    metadata = data["nativeIds"]["meta"]
    unlocked = dict.fromkeys(talents, False)
    unlocked[left] = True
    game = {
        "MetaUpgradesUnlocked": unlocked, "MetaUpgrades": dict.fromkeys(metadata, 3),
        "MetaUpgradeStagesUnlocked": 2,
        "MetaUpgradesSelected": Entries([*(enumerate(talents[::2], 1)), (1, "duplicate"), (0, 7), (13, 6),
                                          (True, 4), (1.5, 2), ("1", 3)], array=12),
        "MetaUpgradeState": dict.fromkeys(metadata, 1), "AssistUnlocks": {"FuryAssistTrait": True},
        "ActiveMutators": Entries([(key, 2) for key in metadata] +
                                  [("UnknownMeta", 3), (b"\x80", 2), ("\ufeff" + left, True)]),
    }
    raw = build_save(state={"GameState": game}, extra=extra)
    previous = build_save(74)
    for folder in (saves, oracle):
        (folder / "Profile1.sav").write_bytes(raw)
        (folder / "Profile2.sav").write_bytes(previous)
    prefix = "p:$open:0/1/"
    a, b, c, d = [prefix + "1/" + str(i) for i in (1, 3, 5, 7)]

    def query(key, **opts):
        return edit(key, "query", domain="progression", **opts)

    edits = [
        query("first", limit=200), query("last", offset=150, language="zh-CN"),
        query("nested", parentId=prefix + "7"), query("row", query="圣镜天赋行 #12"),
        query("pair", query=first["zh-CN"] + " " + second["en"]),
        query("mutator", query="挑战条件"), query("assist", query="Companion unlocks", language="zh-CN"),
        edit("assistDetail", "detail", entryId=prefix + "11/1"),
        *(edit("talent" + str(i), "detail", entryId=prefix + "1/" + str(2*i + 1)) for i in range(len(talents))),
        stage("half", ids[0], True), stage("same", b, True), stage("undoRaw", b, False),
        stage("removePair", ids[0], False), stage("physical", b, True), stage("both", ids[0], True),
        edit("dropPair", "unstage", entryId=ids[0]), edit("clear", "cancel"),
        stage("leftRaw", c, True), stage("rightRaw", d, True), stage("noopPair", ids[1], False),
        stage("bothRaw", ids[1], True), edit("dropRaw", "unstage", entryId=d),
        stage("stages", prefix + "5", 0), stage("select", prefix + "7/25", left),
        stage("stored", prefix + "9/1", 42), stage("companion", prefix + "11/1", False),
        stage("active", prefix + "3/1", 0), stage("condition", prefix + "13/1", 7),
        stage("enable", ids[0], True), stage("alias", b, True), edit("review", "review", language="zh-CN"),
    ]
    conflicts = [stage("left", a, False), stage("right", b, 0), stage("halfOff", ids[0], False)]
    invalid = [stage("bad" + str(i), prefix + path, 9) for i, path in enumerate([
        "7/27", "7/29", "7/31", "7/33", "7/35", "13/111", "13/113", "13/115",
        "3/" + str(2*metadata.index("BaseMetaUpgrade") + 1)])]
    apply = edit("apply", "apply")
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target),
                           *edits, *conflicts, *invalid, edit("retained", "review", language="zh-CN"),
                           apply, apply, stage("stale", a, False))
    actual = {r["id"]: r for r in replies}
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    compare_stored_rows(ws, opened, edits, actual)
    for bad in conflicts:
        assert actual[bad["id"]]["error"]["presentation"] == "hades.saveEditor.error.overlappingActions", bad["id"]
        item = bad["params"]
        try:
            ws.stage(item["entryId"].replace("$open", ws.baseline_generation), "set", item["value"],
                     baseline_generation=ws.baseline_generation)
        except HadesSaveValueError:
            pass
        else:
            raise AssertionError(bad["id"])
    assert not [r["id"] for r in invalid if actual[r["id"]]["ok"]]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    expected = ws.apply(baseline_generation=ws.baseline_generation)
    assert applied["hot"] and applied["verified"] and applied["changeCount"] == expected["changeCount"]
    saved = HadesSaveDocument.load(saves / "Profile2.sav")
    wanted = HadesSaveDocument.load(oracle / "Profile2.sav")
    assert saved.header == wanted.header and encode_lua(saved.lua_values) == encode_lua(wanted.lua_values)
    assert (saves / "Profile1.sav").read_bytes() == raw
    sid = applied["previousSnapshotId"]
    _, restored = run(request("open", "save_editor_open", source=target, target=target),
                      request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert restored["result"]["operation"]["restored"] and (saves / "Profile2.sav").read_bytes() == previous
    print("Hades Swift Save: all seven Progression owners, shared Mirror entries and hot undo verified")
