"""Unified Hades I ordinary pages through the real Host vs the Python workspace."""

from games.hades.save_workspace import HadesSaveWorkspace, physical
from hades_save import Entries, build_save, root_state
from hades_save_comparison import compare_stored_rows, environment


def check_all(home, saves, request, run):
    oracle, service = environment(home / "all")
    state = root_state()
    game = state["GameState"]
    # Prophecy progress is a new Swift semantic projection, verified through
    # the native save route in test_hades_worker_save_progress.py.
    del game["QuestStatus"]
    game["RunHistory"] += [{"GameplayTime": 10, "Cleared": False}] * 30
    game["WeaponUnlocks"] = {"SwordWeapon": {2: 3}}
    game["AssistUnlocks"] = Entries([("FuryAssistTrait", 1), ("FuryAssistTrait", 1), (b"\xff", 3)])
    game["RecordLastClearedShrineReward"] = {"SwordWeapon": {"A_Boss01": {0: True}}}
    state["CurrentRun"]["Hero"]["Traits"] = [{"Name": "Name1", "Rarity": "Rare"}]
    state["TextLinesRecord"] = {"InspectHouse01": True}
    raw = build_save(state=state)
    for folder in (saves, oracle):
        (folder / "Profile1.sav").write_bytes(raw)
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    ws = HadesSaveWorkspace.open(service, source=source)

    def entry(*keys):
        return "p:$open:" + "/".join(map(str, physical(ws.document, keys)))

    def page(label, **params):
        return request(label, "save_editor_query", workspaceId="$open", baselineGeneration="$open", domain="all", **params)

    # Page across all domains once: a common owner can span distant roots.
    offset, pages = 0, []
    while True:
        pages.append(page(f"page{offset}", offset=offset, limit=37))
        expected = ws.query(domain="all", offset=offset, limit=37)
        offset = expected["nextOffset"]
        if offset >= expected["total"]:
            break
    assert offset > 200
    assist = entry("GameState", "AssistUnlocks")
    resources = entry("GameState", "Resources")
    batch = [*pages, page("zh", language="zh-CN"), page("inside", offset=21, limit=1), page("end", offset=offset),
             page("direct", parentId=resources), page("assist", parentId=assist, language="zh-CN"),
             page("deep", query=" "), page("hero", query="祝福与效果 #1"), page("slot", query="圣镜天赋行 #1"),
             page("gift", query="新获信物与效果 #1"), page("dialogue", query="冥王圣殿"),
             page("unlock", query="宝典解锁页 #1"), page("heat", query="热度奖励记录 #0"),
             page("history", query="挑战记录 #2"), page("mirror", query="影子袭击"),
             page("combined", language="zh-CN", query="rARE 祝福"), page("missing", query="UnknownFutureField")]
    opened, *replies = run(request("open", "save_editor_open", source=source), *batch)
    actual = {r["id"]: r for r in replies}
    # The broad bilingual query now also matches an unrecorded boon in the
    # Swift-only permanent collection. Verify it explicitly before comparing
    # the rest of the page and its pagination with the legacy oracle.
    combined = actual["combined"]["result"]
    collection, *legacy = combined["rows"]
    assert (collection["id"], collection["englishName"], collection["name"], collection["typedValue"]) == (
        "traitTaken:HarvestBoonTrait", "Rare Crop", "罕见收获", {"luaType": "boolean", "value": False},
    )
    actual["combined"] = {**actual["combined"], "result": {
        **combined, "rows": legacy, "limit": combined["limit"] - 1,
        "nextOffset": combined["nextOffset"] - 1, "total": combined["total"] - 1,
    }}
    compare_stored_rows(ws, opened, batch, actual)
    generation = opened["result"]["baselineGeneration"]
    ids = [row["id"].replace(generation, "$open") for q in pages for row in actual[q["id"]]["result"]["rows"]]
    assert len(ids) == len(set(ids)) == offset
    assert {"resource:MetaPoints", "mirror:1", "aspectRank:SwordWeapon:2", entry("GameState", "WeaponUnlocks", "SwordWeapon", 2),
            assist + "/1", assist + "/3", entry("CurrentRun", "Hero"), entry("CurrentRun", "GameplayTime")} <= set(ids)
    assert resources + "/1" not in ids and (saves / "Profile1.sav").read_bytes() == raw
    print("Hades Swift Save: unified ordinary pagination, overlap, search and duplicate occurrences verified")
