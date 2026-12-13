"""Differential journeys for Hades next-equip selectors and native rank records."""

import json
from pathlib import Path

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument, encode_lua
from games.hades.save_workspace import HadesSaveWorkspace
from hades_save import Entries, RawNumber, build_save, compare_stored_rows, environment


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

    def compare(game, batch, *, apply=False, hero=None, invalid=()):
        game = {**game, "Opaque": Entries([("twice", 5), ("twice", 6), (True, b"\xff")])}
        state = {"GameState": game}
        if hero is not None:
            state["CurrentRun"] = {"Hero": hero, "Money": 30}
        raw = build_save(state=state, extra=(RawNumber("010000000000f87f"), None))
        previous = build_save(999)
        for folder in (oracle, saves):
            (folder / "Profile1.sav").write_bytes(raw)
            (folder / "Profile2.sav").write_bytes(previous)
        commit = edit("apply", "apply", draftEntryIds=[rank, "aspectRank:FistWeapon:4", "p:old:0/1"])
        opened, *replies = run(request("open", "save_editor_open", source=source, target=target), *batch, *invalid,
                               *([commit, commit, stage("stale", rank, 1)] if apply else []))
        actual = {r["id"]: r for r in replies}
        ws = HadesSaveWorkspace.open(py_service, source=source, target=target)
        generation = ws.baseline_generation
        for item in batch:
            try:
                compare_stored_rows(ws, opened, [item], actual)
            except ValueError:
                assert not actual[item["id"]]["ok"], item["id"]
        assert not [item["id"] for item in invalid if actual[item["id"]]["ok"]]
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
    # Stored progression and the next-equip controls intentionally expose the
    # same slots. Exercise both write orders as well as a shared, unchanged link.
    game = {
        "WeaponsUnlocked": {weapon: True for weapon in weapons},
        "WeaponUnlocks": levels,
        **recorded,
        "KeepsakeChambers": Entries([("MaxHealthKeepsakeTrait", 6), ("MaxHealthKeepsakeTrait", 1),
                                     ("UnknownTrait", 7), (b"\xff", 1), ("\ufeffMaxHealthKeepsakeTrait", 3)]),
        "LastAwardTrait": "MaxHealthKeepsakeTrait", "LastAssistTrait": "FuryAssistTrait",
    }
    hero = {"Name": "Hero", "Weapons": {"SwordWeapon": True}, "Health": 34, "MaxHealth": 50,
            "Traits": [{"Name": "Keepsake", "Rarity": "Rare", "Ignore": 42}]}
    root = "p:$open:0/1/"
    level, selected, recent, name = (root + p for p in ("3/1/3", "5/1/1", "7/1", "7/3"))
    current = "p:$open:0/3/1"
    edits = [
        query("equipment", limit=200), query("cn", limit=200, language="zh-CN"),
        query("mid", offset=46, limit=2), query("none", offset=500, limit=1),
        query("hero", parentId=current), query("trait", parentId=current + "/9/1", language="zh-CN"),
        query("nested", parentId=root + "3/1", language="zh-CN"),
        query("weapon", query="冥府兵器"), query("search", query=searches[0][1]),
        query("effect", query="祝福与效果 #1"), query("equipped", query="Zagreus", language="zh-CN"),
        *(edit("rank" + str(i), "detail", entryId=root + f"3/{i // 4 * 2 + 1}/{i % 4 * 2 + 1}")
          for i in range(24)),
        stage("physical", level, 3), stage("conflict", rank, 2), stage("alias", rank, 3),
        stage("withdraw", level, 0), stage("reverse", level, 4), stage("sameLevel", level, 3),
        edit("dropAlias", "unstage", entryId=rank),
        stage("select", selector, 2), stage("disagree", selected, 3), stage("agree", selected, 2),
        stage("badRecent", recent, 3), stage("unchangedLink", name, "BowWeapon"), stage("paired", recent, 2),
        edit("dropSelection", "unstage", entryId=selector), stage("conflictingChoice", selector, 3),
        stage("restoreChoice", selector, 2), stage("relock", level, 0),
        stage("weaponFlag", root + "1/1", False), stage("chambers", root + "9/3", 24),
        stage("award", root + "11", "OtherKeepsake"), stage("assist", root + "13", "\udc80\x00"),
        stage("sword", current + "/3/1", False), stage("rarity", current + "/9/1/3", "Epic"),
        edit("review", "review", language="zh-CN"),
    ]
    invalid = [stage(f"unknown{i}", path, 5) for i, path in enumerate(
        [root + "9/5", root + "9/7", root + "9/9", current + "/9/1/5"])]
    results = compare(game, edits, apply=True, hero=hero, invalid=invalid)
    for label in ("conflict", "reverse", "disagree", "badRecent", "unchangedLink", "conflictingChoice"):
        assert results[label]["error"]["presentation"] == "hades.saveEditor.error.overlappingActions", label
    assert results["relock"]["error"]["presentation"] == "hades.saveEditor.error.aspectRequiresUnlock"

    # Restore only the revised entry. The other alias continues to own the
    # rank, and a separate flag must survive the conflict, revision and Apply.
    for initial, bits in [(0, zero), (-0.0, "0000000000000080"), (1, one), (2, "0000000000000040")]:
        owner = {"WeaponsUnlocked": {"SwordWeapon": True}, "WeaponUnlocks": {"SwordWeapon": {1: 1, 2: initial}}}
        revised = compare(owner, [
            stage("flag", root + "1/1", False),
            stage("rawFirst", level, 3), stage("rankSecond", rank, 3),
            stage("withdrawRank", rank, initial), stage("restoreRank", rank, 3),
            ieee("withdrawRaw", level, bits), stage("withdrawBoth", rank, initial),
            stage("rankFirst", rank, 3), stage("rawSecond", level, 3),
            stage("withdrawRawAgain", level, initial), stage("restoreRaw", level, 3),
            ieee("different", rank, zero if bits != zero else "0000000000000080"),
            ieee("withdrawRankAgain", rank, bits), edit("kept", "review"),
        ], apply=True)
        assert revised["different"]["error"]["presentation"] == "hades.saveEditor.error.overlappingActions"
        assert revised["withdrawBoth"]["result"]["count"] == 1
        assert [row["id"].split(":")[0] for row in revised["kept"]["result"]["actions"]] == ["p", "p"]

    # Duplicate rank occurrences remain independent; numeric strings, booleans,
    # fractions and out-of-range slots never masquerade as one-based indexes.
    duplicates = {"WeaponUnlocks": {"SwordWeapon": Entries([
        (2, 1), (2, 2), ("2", 3), (True, 1), (0, 5), (1.5, 6), (5, 3)])}}
    rejected = [stage("fake" + str(i), root + f"1/1/{i}", 1) for i in range(5, 14, 2)]
    checked = compare(duplicates, [query("duplicates"), stage("ambiguous", rank, 2),
                                   stage("first", root + "1/1/1", 3), stage("second", root + "1/1/3", 4)],
                      apply=True, invalid=rejected)
    assert not checked["ambiguous"]["ok"]
    print("Hades Swift Save: eight equipment roots, 24 ranks, linked effects and hot checkpoints verified")
