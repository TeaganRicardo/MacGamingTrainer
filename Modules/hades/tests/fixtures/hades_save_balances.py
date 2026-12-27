"""Hades I native balance aliases and independent lifetime records, including exact edited bytes."""

import json
from pathlib import Path

from hades_save import Entries, RawNumber, build_save, check_edited_save, roots
from hades_save_evidence import captured_results, check_results, typed_counter, verified_checkpoint


def check_balances(saves, snapshots, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    catalog = Path(__file__).resolve().parents[2] / "data/resource_catalog.json"
    ids = [row["id"] for row in json.loads(catalog.read_bytes())["items"]]
    balances = Entries([("MetaPoints", 10), ("GiftPoints", 2), ("GiftPoints", 3), ("LockKeys", True),
                        ("LockKeys", 8), (b"\x80", 14), ("Unknown", 1), ("SuperGems", -2), ("SuperLockKeys", 0)])
    game = {"Resources": balances, "LifetimeResourcesGained": dict.fromkeys(ids, 7),
            "LifetimeResourcesSpent": dict.fromkeys(ids, 3)}
    raw = build_save(state={"GameState": game}, extra=(b"\xff", RawNumber("010000000000f87f")))
    previous = build_save(543)
    (saves / "Profile1.sav").write_bytes(raw)
    (saves / "Profile2.sav").write_bytes(previous)

    def edit(label, op, **params):
        return request(label, "save_editor_" + op, workspaceId="$open", baselineGeneration="$open", **params)

    def query(label, **params):
        return edit(label, "query", domain="resources", **params)

    def stage(label, path, value):
        wire = value if isinstance(value, dict) else typed_counter(value)
        return edit(label, "stage", entryId=path, operation="set", value=wire)

    inventory, gains, spent = ["p:$open:0/1/" + key for key in ("1", "3", "5")]
    physical, logical = inventory + "/1", "resource:MetaPoints"
    encoded_zero = {"luaType": "number", "encoding": "ieee754", "value": "0000000000000000"}
    batch = [
        query("page"), query("zh", language="zh-CN"), edit("implicit", "query"), query("child", parentId=inventory),
        query("gained", parentId=gains, language="zh-CN"), query("zh-search", query="黑暗"),
        query("en-search", language="zh-CN", query="Nectar"), query("owner", query="累计消耗"),
        query("offset", offset=5, limit=1), query("last", offset=21, limit=3), query("empty", offset=99),
        edit("detail", "detail", entryId=physical), edit("lifetime", "detail", entryId=gains + "/3", language="zh-CN"),
        stage("semantic", logical, 25), stage("shared", physical, 25), stage("undoOne", logical, 10),
        stage("sameAgain", logical, 25), edit("withdraw", "unstage", entryId=physical),
        stage("baseline", physical, 10), edit("cancel", "cancel"),
        stage("pFirst", physical, 27), stage("lSecond", logical, 27), stage("pUndo", physical, 10),
        edit("reset", "cancel"), stage("implicitZero", "resource:Gems", 0),
        stage("createZero", "resource:Gems", encoded_zero), stage("undoZero", "resource:Gems", 0),
        stage("negativeZero", "resource:SuperLockKeys", dict(encoded_zero, value="0000000000000080")),
        stage("undoNegativeZero", inventory + "/17", encoded_zero), edit("clearZero", "cancel"),
        stage("presentZero", "resource:SuperLockKeys", encoded_zero), stage("explicitZero", "resource:Gems", encoded_zero),
        stage("gain", gains + "/1", 150), stage("spend", spent + "/1", 13),
        stage("physicalDuplicate", inventory + "/5", 42), stage("negative", inventory + "/15", -3),
        stage("balance", logical, 66), stage("alias", physical, 66), edit("review", "review", language="zh-CN"),
    ]
    conflicts = [stage("wrong", physical, 67), stage("type", physical, True), stage("other", logical, 68)]
    batch[:0] = [*(stage(f"raw{i}", inventory + f"/{i}", 9) for i in (9, 11, 13)), edit("clearRaw", "cancel"),
                 stage("key", inventory + "/8", 9), edit("clearKey", "cancel")]
    denied = [stage("reject" + str(i), key, 9) for i, key in enumerate([
        inventory + "/99",
        "resource:GiftPoints", "resource:LockKeys", "resource:LockKeys", "resource:SuperGems", inventory])]
    apply = edit("apply", "apply")
    opened, *replies = run(request("open", "save_editor_open", source=source, target=target),
                           *batch, *conflicts, *denied, edit("retained", "review", language="zh-CN"),
                           apply, apply, stage("stale", physical, 255))
    actual = {r["id"]: r for r in replies}
    expected = captured_results("hades_save_balance_receipts.json.gz")
    assert {item["id"] for item in batch} == expected.keys()
    check_results(opened["result"], actual, expected, batch)
    # The shipped Pack must retain an explicitly authored byte-form +0.
    # An ordinary reselection is a no-op; a raw zero materializes the absent
    # semantic balance. The unchanged frozen receipts and final Save bytes
    # independently pin both branches.
    assert actual["implicitZero"]["result"]["count"] == 0
    created = actual["createZero"]["result"]
    assert created["count"] == 1
    assert created["actions"][0]["value"] == encoded_zero
    assert actual["undoZero"]["result"]["count"] == 0
    assert actual["explicitZero"]["result"]["actions"][0]["value"] == encoded_zero
    for bad in conflicts:
        assert actual[bad["id"]]["error"]["presentation"] == "hades.saveEditor.error.overlappingActions"
    assert not [item["id"] for item in denied if actual[item["id"]]["ok"]]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["hot"] and applied["verified"] and applied["changeCount"] == 7
    final = {
        "Resources": Entries([("MetaPoints", 66), ("GiftPoints", 2), ("GiftPoints", 42), ("LockKeys", True),
                              ("LockKeys", 8), (b"\x80", 14), ("Unknown", 1), ("SuperGems", -3),
                              ("SuperLockKeys", 0), ("Gems", 0)]),
        "LifetimeResourcesGained": dict.fromkeys(ids, 7) | {"MetaPoints": 150},
        "LifetimeResourcesSpent": dict.fromkeys(ids, 3) | {"MetaPoints": 13},
    }
    check_edited_save(saves / "Profile2.sav", roots({"GameState": final}, b"\xff", RawNumber("010000000000f87f")))
    assert (saves / "Profile1.sav").read_bytes() == raw
    sid = applied["previousSnapshotId"]
    assert (verified_checkpoint(snapshots, sid) / "main/Profile2.sav").read_bytes() == previous
    _, unchanged, restore = run(request("open", "save_editor_open", source=target, target=target),
                               stage("same", "resource:Gems", encoded_zero),
                               request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert unchanged["result"]["count"] == 0 and restore["result"]["operation"]["restored"]
    assert (saves / "Profile2.sav").read_bytes() == previous
    print("Hades Swift Save: resource ownership, dual-entry edits, lifetime counters, explicit zero and rollback verified")
