"""Hades I balance aliases and independent lifetime records, with a separate Python oracle."""

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua, HadesSaveValueError
from games.hades.save_workspace import HadesSaveWorkspace, resource_catalog
from hades_save import Entries, RawNumber, build_save
from hades_save_comparison import compare_stored_rows, environment


def check_balances(home, saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, py_service = environment(home / "balances", running=True)
    ids = [item["id"] for item in resource_catalog("en")]
    balances = Entries([("MetaPoints", 10), ("GiftPoints", 2), ("GiftPoints", 3), ("LockKeys", True),
                        ("LockKeys", 8), (b"\x80", 14), ("Unknown", 1), ("SuperGems", -2), ("SuperLockKeys", 0)])
    game = {"Resources": balances, "LifetimeResourcesGained": dict.fromkeys(ids, 7),
            "LifetimeResourcesSpent": dict.fromkeys(ids, 3)}
    raw = build_save(state={"GameState": game}, extra=(b"\xff", RawNumber("010000000000f87f")))
    previous = build_save(543)
    for folder in (saves, oracle):
        (folder / "Profile1.sav").write_bytes(raw)
        (folder / "Profile2.sav").write_bytes(previous)

    def edit(label, op, **params):
        return request(label, "save_editor_" + op, workspaceId="$open", baselineGeneration="$open", **params)

    def query(label, **params):
        return edit(label, "query", domain="resources", **params)

    def stage(label, path, value):
        wire = value if isinstance(value, dict) else save_values.typed(value)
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
    ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
    compare_stored_rows(ws, opened, batch, actual)
    for bad in conflicts:
        assert actual[bad["id"]]["error"]["presentation"] == "hades.saveEditor.error.overlappingActions"
        try:
            ws.stage(bad["params"]["entryId"].replace("$open", ws.baseline_generation),
                     "set", bad["params"]["value"], baseline_generation=ws.baseline_generation)
        except HadesSaveValueError:
            pass
        else:
            raise AssertionError(bad["id"])
    assert not [item["id"] for item in denied if actual[item["id"]]["ok"]]
    assert actual["retained"]["result"] == actual["review"]["result"]
    assert replies[-3] == replies[-2] and actual["stale"]["error"]["code"] == "stale_baseline"
    applied = actual["apply"]["result"]
    assert applied["hot"] and applied["verified"] and applied["changeCount"] == 7
    ws.apply(baseline_generation=ws.baseline_generation)
    expected = HadesSaveDocument.load(oracle / "Profile2.sav")
    saved = HadesSaveDocument.load(saves / "Profile2.sav")
    assert saved.header == expected.header and encode_lua(saved.lua_values) == encode_lua(expected.lua_values)
    assert (saves / "Profile1.sav").read_bytes() == raw
    sid = applied["previousSnapshotId"]
    checkpoint = service.store.load_verified_snapshot(sid)
    assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == previous
    _, unchanged, restore = run(request("open", "save_editor_open", source=target, target=target),
                               stage("same", "resource:Gems", encoded_zero),
                               request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
    assert unchanged["result"]["count"] == 0 and restore["result"]["operation"]["restored"]
    assert (saves / "Profile2.sav").read_bytes() == previous
    print("Hades Swift Save: resource ownership, dual-entry edits, lifetime counters, explicit zero and rollback verified")
