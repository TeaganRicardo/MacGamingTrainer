"""Differential journeys for Hades next-equip selectors and native rank records."""

import json
from pathlib import Path

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, RawNumber, build_save, environment


def check_aspects(home, saves, service, request, run):
    catalog = json.loads((Path(__file__).resolve().parents[2] / "backend/save_catalog.json").read_text())
    weapons = catalog["weapons"]
    assert catalog["weaponOrder"] == list(weapons)
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    oracle, py_service = environment(home / "aspects", running=True)
    selector, rank = "aspectSelection:SwordWeapon", "aspectRank:SwordWeapon:2"
    first, second = weapons["SwordWeapon"][:2]

    def edit(label, command, **params):
        return request(label, "save_editor_" + command, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, key, number):
        return edit(label, "stage", entryId=key, operation="set", value=save_values.typed(number))

    def ieee(label, key, bits):
        return edit(label, "stage", entryId=key, operation="set",
                    value={"luaType": "number", "encoding": "ieee754", "value": bits})

    def compare(game, batch, *, apply=False):
        game["Opaque"] = Entries([("twice", 5), ("twice", 6), (True, b"\xff")])
        raw = build_save(state={"GameState": game}, extra=(RawNumber("010000000000f87f"), None))
        previous = build_save(999)
        for folder in (oracle, saves):
            (folder / "Profile1.sav").write_bytes(raw)
            (folder / "Profile2.sav").write_bytes(previous)
        commit = edit("apply", "apply", draftEntryIds=[rank, "aspectRank:FistWeapon:4", "p:old:0/1"])
        opened, *replies = run(request("open", "save_editor_open", source=source, target=target), *batch,
                               *([commit, commit, stage("stale", rank, 1)] if apply else []))
        actual = {r["id"]: r for r in replies}
        baseline = opened["result"]["baselineGeneration"]
        ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
        generation = ws.baseline_generation

        def normalized(value):
            return json.loads(json.dumps(value).replace(generation, baseline))

        for item in batch:
            label, params = item["id"], item["params"].copy()
            op = item["command"].removeprefix("save_editor_")
            del params["workspaceId"], params["baselineGeneration"]
            reply = actual[label]
            if op == "query":
                page = ws.query(**params)
                rows = [row for row in page["rows"] if row["id"].startswith("aspect")]
                result = reply["result"]
                assert result["rows"] == normalized(rows), (label, [r["id"] for r in result["rows"]])
                if page["total"] <= 30 and len(rows) == page["limit"]:
                    assert result == normalized(dict(page, workspaceId=opened["result"]["workspaceId"])), label
                continue
            try:
                if op == "detail":
                    expected = ws.detail(params["entryId"], params["language"])
                elif op == "review":
                    expected = ws.review(**params)
                elif op == "stage":
                    expected = ws.stage(params["entryId"], "set", params["value"], baseline_generation=generation)
                else:
                    assert op == "unstage"
                    expected = ws.unstage(params["entryId"], baseline_generation=generation)
            except ValueError:
                assert not reply["ok"], (label, reply)
            else:
                assert reply["ok"] and reply["result"] == normalized(expected), (label, reply, expected)
        assert (saves / "Profile1.sav").read_bytes() == raw
        if apply:
            assert replies[-3] == replies[-2] and replies[-1]["error"]["code"] == "stale_baseline"
            receipt = ws.apply(baseline_generation=generation, draft_entry_ids=commit["params"]["draftEntryIds"])
            written = actual["apply"]["result"]
            for field in ("changeCount", "continuousDraftEntryIds", "hot", "verified"):
                assert written[field] == receipt[field], field
            expected = HadesSaveDocument.load(oracle / "Profile2.sav")
            result = HadesSaveDocument.load(saves / "Profile2.sav")
            assert expected.header == result.header and encode_lua(expected.lua_values) == encode_lua(result.lua_values)
            sid = written["previousSnapshotId"]
            checkpoint = service.store.load_verified_snapshot(sid)
            assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == previous
            restored, = run(request("restore", "core.save.restore", snapshotId=sid, preserveCurrent=True))
            assert restored["result"]["operation"]["hot"] and restored["result"]["operation"]["restored"]
        assert (saves / "Profile2.sav").read_bytes() == previous
        return actual

    def query(label, **params):
        return edit(label, "query", domain="equipment", **params)

    searches = [("en", catalog["names"][second["trait"]]["zh-CN"]),
                ("zh-CN", catalog["names"][first["trait"]]["en"].upper()),
                ("zh-CN", "Stygian " + catalog["names"][second["trait"]]["zh-CN"]), ("en", "no such trait")]
    responses = compare({}, [
        query("all"), query("localized", language="zh-CN"), query("partial", offset=2, limit=6),
        query("final", offset=26, limit=1), query("past", offset=31, limit=3),
        *(query(f"search{i}", language=lang, query=text, limit=3) for i, (lang, text) in enumerate(searches)),
        edit("detail", "detail", entryId=selector, language="zh-CN"),
        stage("missing-zero", rank, 0), stage("default", selector, 1), stage("locked", selector, 2),
        stage("unlock", rank, 3), stage("same", selector, 2), stage("bad", selector, 1),
        stage("other", "aspectRank:SpearWeapon:3", 3), stage("zero", rank, 0),
        edit("unstage", "unstage", entryId=rank), stage("fraction", rank, 2.5),
        stage("wrong", selector, True), stage("missing", "aspectRank:GunWeapon:0", 4),
        stage("too-high", rank, 6), stage("negative", rank, -1), stage("bounds", selector, 5),
        stage("paired", "mirror:2", True), edit("review", "review", language="zh-CN"),
    ], apply=True)
    assert responses["all"]["result"]["total"] == 30
    assert responses["same"]["result"]["effectCount"] == 6
    assert responses["review"]["result"]["effectCount"] == 8
    assert not any(responses[key]["ok"] for key in ("bad", "other", "zero", "unstage", "locked"))

    # Existing zero is a real record: leveling it never changes the selector.
    levels = {weapon: [0] * len(aspects) for weapon, aspects in weapons.items()}
    batch = []
    for weapon, aspects in weapons.items():
        for item in aspects:
            key = f"aspectRank:{weapon}:{item['index']}"
            batch.append(stage(key, key, item["maxRank"]))
        key = "aspectSelection:" + weapon
        batch.extend((stage(key, key, 4), edit("drop-" + key, "unstage", entryId=key)))
    leveled = compare({"WeaponUnlocks": levels}, [
        *batch, stage("equipped", selector, 2), edit("review", "review"),
    ], apply=True)
    assert leveled["review"]["result"]["count"] == 25
    assert leveled["review"]["result"]["effectCount"] == 3
    assert leveled["aspectRank:SwordWeapon:2"]["result"]["effectCount"] == 0
    for weapon in weapons:
        assert leveled["aspectSelection:" + weapon]["result"]["effectCount"] == 3

    recorded = {"LastWeaponUpgradeData": {"SwordWeapon": {"Index": 1}},
                "LastInteractedWeaponUpgrade": {"ItemIndex": 1, "WeaponName": "SwordWeapon"}}
    # An ordinary default withdraws a pending edit. A raw input of the same
    # number can still materialize absent native fields, but never rewrites
    # records that already have identical bits.
    zero, one = "0000000000000000", "000000000000f03f"
    missing = compare({}, [
        ieee("raw-zero", rank, zero), stage("withdraw-zero", rank, 0),
        ieee("raw-one", selector, one), stage("withdraw-one", selector, 1),
        ieee("write-zero", rank, zero), ieee("write-one", selector, one),
        stage("bad-rank", rank, 11), stage("bad-choice", selector, 4), edit("review", "review"),
    ], apply=True)
    assert missing["raw-zero"]["result"]["count"] == 1
    assert missing["raw-one"]["result"]["effectCount"] == 3
    assert missing["withdraw-zero"]["result"]["count"] == missing["withdraw-one"]["result"]["count"] == 0
    assert missing["review"]["result"] == missing["write-one"]["result"]
    assert missing["review"]["result"]["count"] == 2
    partial = compare({"LastWeaponUpgradeData": {"SwordWeapon": {"Index": 1}}},
                      [stage("plain", selector, 1), ieee("raw", selector, one)], apply=True)
    assert partial["plain"]["result"]["count"] == 0 and partial["raw"]["result"]["effectCount"] == 2
    present = compare({**recorded, "WeaponUnlocks": {"SwordWeapon": {2: 0}}},
                      [ieee("zero", rank, zero), ieee("one", selector, one)])
    assert present["zero"]["result"]["count"] == present["one"]["result"]["count"] == 0

    raw = ieee("raw", rank, "0000000000000840")
    original = compare(recorded, [raw, stage("same", selector, 2), stage("withdraw", selector, 1)], apply=True)
    assert original["withdraw"]["result"]["count"] == 1

    for owner in ({"WeaponUnlocks": {"SwordWeapon": Entries([(2, 1), (2, 3), (3, True)])}},
                  {"LastWeaponUpgradeData": Entries([("SwordWeapon", {}), ("SwordWeapon", {})])},
                  {"LastInteractedWeaponUpgrade": {"ItemIndex": 2, "WeaponName": "SwordWeapon"}},
                  {"WeaponUnlocks": {"SwordWeapon": 2}},
                  {"LastWeaponUpgradeData": {"SwordWeapon": 2}},
                  {"LastInteractedWeaponUpgrade": 7}):
        compare(owner, [query("check"), stage("rank", rank, 1), edit("review", "review")])
    print("Hades Swift Save: six next-equip selectors, 24 ranks, linked effects and hot checkpoints verified")
