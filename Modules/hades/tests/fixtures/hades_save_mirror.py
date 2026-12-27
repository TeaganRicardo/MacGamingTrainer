"""Verify paired Mirror unlocks and exact Progression save bytes."""

import json
from pathlib import Path

from hades_save import Entries, RawNumber, build_save, check_edited_save, roots
from hades_save_evidence import captured_results, check_receipt, check_results, typed_counter, verified_checkpoint


def check_mirror(saves, snapshots, request, run):
    catalog = Path(__file__).resolve().parents[2] / "data/save_catalog.json"
    data = json.loads(catalog.read_text())
    pairs = data["mirrorRows"]
    ids = [f"mirror:{n}" for n in range(1, len(pairs) + 1)]
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    # Historical bilingual projections and receipts with only request-local IDs normalized.
    evidence = captured_results("hades_save_mirror_receipts.json.gz")
    state = {"GameState": {"Resources": {"MetaPoints": 5}, "Future": Entries([("dup", 1), ("dup", 2)])}}
    extra = (b"\xff", RawNumber("010000000000f87f"), None)
    initial = build_save(state=state, extra=extra)
    (saves / "Profile1.sav").write_bytes(initial)
    (saves / "Profile2.sav").write_bytes(build_save(352))

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, key, value):
        wire_value = {"luaType": "string", "value": value} if isinstance(value, str) else typed_counter(value)
        return edit(label, "stage", entryId=key, operation="set", value=wire_value)

    def normalized(value, opened):
        return json.loads(json.dumps(value).replace(opened["baselineGeneration"], "$generation")
                          .replace(opened["workspaceId"], "$workspace"))

    def snapshot_ids():
        return {manifest.parent.name for manifest in snapshots.glob("*/manifest.json")}

    first, second = (data["names"][key] for key in pairs[0])
    searches = [("en", first["zh-CN"]), ("zh-CN", second["en"].upper()),
                ("en", first["zh-CN"] + " " + second["en"]), ("en", "not-a-mirror-entry")]

    # Create all pairs on a missing owner, then switch them all off after a new open.
    for enabled, selected in [(True, source), (False, target)]:
        before_snapshots = snapshot_ids()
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
        expected = evidence["modes"][str(enabled).lower()]
        for label in ("english", "chinese"):
            rows = results[label]["rows"]
            assert [row["id"] for row in rows[:len(ids)]] == ids
            check_receipt(normalized(rows, results["open"]), expected[label], domain="progression", language="en" if label == "english" else "zh-CN", label=label)
        row_ids = [row["id"] for row in results["default"]["rows"]]
        assert normalized(row_ids, results["open"]) == expected["default"]
        page = results["partial"]
        assert page["rows"] == results["english"]["rows"][3:7]
        assert (page["offset"], page["limit"], page["nextOffset"], page["total"]) == (3, 4, 7, len(results["english"]["rows"]))
        for i in range(len(searches)):
            label = f"search{i}"
            page = results[label]
            rows = page["rows"]
            check_receipt(normalized(rows, results["open"]), expected[label], domain="progression", language=searches[i][0], label=label)
            assert page["total"] == len(rows)
            assert len({row["id"] for row in rows}) == len(rows)
        for label in ("detail", "same", "initial", "mixed", "cancel", *ids, "review"):
            check_receipt(normalized(results[label], results["open"]), expected[label], language="zh-CN" if label in ("detail", "review") else "en", label=label)
        assert results["same"]["count"] == 0
        check_receipt(normalized(results["retarget"]["review"], results["open"]), expected["retarget"])
        assert results["review"]["effectCount"] == 2 * len(ids)
        applied = results["apply"]
        assert applied["continuousDraftEntryIds"] == ["resource:MetaPoints"]
        assert applied["changeCount"] == len(ids) and applied["hot"] and applied["verified"]
        sid = applied["previousSnapshotId"]
        assert snapshot_ids() == before_snapshots | {sid} and sid not in before_snapshots
        assert (verified_checkpoint(snapshots, sid) / "main/Profile2.sav").read_bytes() == previous
        state["GameState"]["MetaUpgradesUnlocked"] = {key: enabled for pair in pairs for key in pair}
        check_edited_save(saves / "Profile2.sav", roots(state, *extra))
        assert (saves / "Profile1.sav").read_bytes() == initial

    left, right = pairs[0]
    variants = ({"GameState": {"MetaUpgradesUnlocked": {left: True, right: False}}},
                {"GameState": {"MetaUpgradesUnlocked": Entries([(left, False), (left, True)])}},
                {"GameState": {"MetaUpgradesUnlocked": 8}}, {})
    assert len(variants) == len(evidence["special"])
    for variant, expected in zip(variants, evidence["special"]):
        raw = build_save(state=variant)
        (saves / "Profile1.sav").write_bytes(raw)
        opened, page, same, change = run(
            request("open", "save_editor_open", source=source),
            edit("page", "query", domain="progression"),
            stage("off", ids[0], False), stage("on", ids[0], True),
        )
        rows = page["result"]["rows"]
        check_receipt(normalized(rows, opened["result"]), expected["rows"], domain="progression")
        if any(row["id"] == ids[0] for row in rows):
            assert same["result"]["count"] == 0
            check_receipt(normalized(change["result"], opened["result"]), expected["change"])
            assert change["result"]["effectCount"] == 1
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
    (saves / "Profile1.sav").write_bytes(raw)
    (saves / "Profile2.sav").write_bytes(previous)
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
    raw_edits = [stage("raw" + str(i), prefix + path, 9) for i, path in enumerate([
        "7/27", "7/29", "7/31", "7/33", "7/35", "13/111", "13/113", "13/115",
        "3/" + str(2*metadata.index("BaseMetaUpgrade") + 1)])]
    edits = [*raw_edits, edit("clearRaw", "cancel"), *edits]
    apply = edit("apply", "apply")
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target),
                           *edits, *conflicts, edit("retained", "review", language="zh-CN"),
                           apply, apply, stage("stale", a, False))
    actual = {r["id"]: r for r in replies}
    expected = evidence["expert"]
    assert {item["id"] for item in edits} == expected.keys()
    check_results(opened["result"], actual, expected, edits)
    for bad in conflicts:
        assert actual[bad["id"]]["error"]["presentation"] == "hades.saveEditor.error.overlappingActions", bad["id"]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["hot"] and applied["verified"] and applied["changeCount"] == 10
    for talent in (right, *pairs[1]):
        unlocked[talent] = True
    game["MetaUpgradeStagesUnlocked"] = 0
    game["MetaUpgradesSelected"].entries[12] = (1, left)
    game["MetaUpgradeState"][metadata[0]] = 42
    game["AssistUnlocks"]["FuryAssistTrait"] = False
    game["MetaUpgrades"][metadata[0]] = 0
    game["ActiveMutators"].entries[0] = (metadata[0], 7)
    check_edited_save(saves / "Profile2.sav", roots({"GameState": game}, *extra))
    assert (saves / "Profile1.sav").read_bytes() == raw
    sid = applied["previousSnapshotId"]
    assert (verified_checkpoint(snapshots, sid) / "main/Profile2.sav").read_bytes() == previous
    _, restored = run(request("open", "save_editor_open", source=target, target=target),
                      request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert restored["result"]["operation"]["restored"] and (saves / "Profile2.sav").read_bytes() == previous
    print("Hades Swift Save: all seven Progression owners, shared Mirror entries and hot undo verified")
