"""Round-trip Hades I native catch and objective ledgers through the Swift Save Editor."""

from games.hades import save_values
from games.hades.save_document import HadesSaveDocument
from hades_save import Entries, build_save


def check_records(saves, service, request, run):
    source = {"rootId": "main", "relativePath": "Profile1.sav"}
    target = {"rootId": "main", "relativePath": "Profile2.sav"}
    fish = "Fish_Tartarus_Common_01"
    held, total, current = [f"record:{field}:{fish}" for field in ("CaughtFish", "TotalCaughtFish", "CurrentRun")]
    objective = ["record:" + field + ":FishPrompt" for field in (
        "ObjectivesCompleted", "ObjectivesFailed", "LastObjectiveCompletedRun", "LastObjectiveFailedRun")]
    zero_fish = "Fish_Tartarus_Rare_01"
    unset_fish = "Fish_Tartarus_Legendary_01"
    unchanged_fish = "Fish_Elysium_Common_01"
    game = {"CaughtFish": {fish: 2, zero_fish: 0, unset_fish: 0, unchanged_fish: 1, "FutureFish": 7},
            "TotalCaughtFish": {fish: 9},
            "ObjectivesCompleted": {"FishPrompt": 1, "FuturePrompt": 3}, "Resources": {"MetaPoints": 80}}
    raw = build_save(state={"GameState": game, "CurrentRun": {"Money": 8}})
    previous = build_save(90)
    (saves / "Profile1.sav").write_bytes(raw)
    (saves / "Profile2.sav").write_bytes(previous)

    def edit(label, action, **params):
        return request(label, "save_editor_" + action, workspaceId="$open", baselineGeneration="$open", **params)

    def stage(label, key, value):
        return edit(label, "stage", operation="set", entryId=key, value=save_values.typed(value))

    opened = request("open", "save_editor_open", source=source, target=target)
    replies = run(
        opened, edit("fish", "query", domain="statistics", query="地狱鱼", limit=1),
        edit("held", "query", domain="resources", query="Hellfish", language="zh-CN"),
        edit("objective", "query", domain="all", query="把鱼交给大厨", limit=1),
        edit("detail", "detail", entryId=current), stage("absent", current, 0), stage("empty", objective[1], 0),
        stage("negative", held, -1), stage("fraction", current, 1.5), stage("boolean", total, True),
        stage("unknown", "record:CaughtFish:FutureFish", 2), stage("overflow", objective[0], 2**53),
        stage("remove", held, 0), stage("collision", "p:$open:0/1/1/1", 1),
        edit("missingUnset", "stage", operation="unset", entryId=current),
        stage("same", "record:CaughtFish:" + unchanged_fish, 1),
        edit("zero", "detail", entryId="record:CaughtFish:" + zero_fish),
        stage("zeroSet", "record:CaughtFish:" + zero_fish, 0),
        edit("zeroUnset", "stage", operation="unset", entryId="record:CaughtFish:" + unset_fish),
        stage("total", total, 12), stage("current", current, 3),
        *(stage(f"prompt{i}", key, value) for i, (key, value) in enumerate(zip(objective, (5, 4, 18, 12), strict=True))),
        edit("review", "review"), edit("apply", "apply"))
    actual = {r["id"]: r for r in replies}
    rejected = {"negative", "fraction", "boolean", "unknown", "overflow", "collision", "missingUnset"}
    assert {r["id"] for r in replies if not r["ok"]} == rejected, [r for r in replies if not r["ok"]]
    result = {k: v["result"] for k, v in actual.items() if v["ok"]}
    assert [r["id"] for r in result["fish"]["rows"]] == [held, total, current]
    assert [r["displayValue"] for r in result["fish"]["rows"]] == ["2", "9", "0"]
    assert [(r["id"], r["owner"]) for r in result["held"]["rows"]] == [(held, "地狱鱼")]
    assert [r["id"] for r in result["objective"]["rows"]] == objective
    assert result["detail"]["row"]["id"] == current and result["detail"]["row"]["operations"] == ["set"]
    assert result["absent"]["count"] == result["empty"]["count"] == 0 and result["same"]["count"] == 1
    assert result["zero"]["row"]["displayValue"] == "0" and result["zero"]["row"]["operations"] == ["set", "unset"]
    assert result["zeroSet"]["count"] == 2 and result["zeroUnset"]["count"] == 3
    assert result["review"]["count"] == 9 and result["review"]["effectCount"] == 0
    for operation, key in (("set", zero_fish), ("unset", unset_fish)):
        action = next(a for a in result["review"]["actions"] if a["id"] == "record:CaughtFish:" + key)
        assert (action["operation"], action["before"], action["after"]) == (operation, "0", "∅")
    applied = result["apply"]
    assert applied["verified"] and applied["changeCount"] == 9
    assert (saves / "Profile1.sav").read_bytes() == raw
    checkpoint = service.store.load_verified_snapshot(applied["previousSnapshotId"])
    assert (checkpoint["root"] / "files/main/Profile2.sav").read_bytes() == previous
    saved = HadesSaveDocument.load(saves / "Profile2.sav").lua_state
    assert saved["CurrentRun"] == {"CaughtFish": {fish: 3}, "Money": 8}
    assert saved["GameState"] == {
        "CaughtFish": {unchanged_fish: 1, "FutureFish": 7}, "TotalCaughtFish": {fish: 12}, "Resources": {"MetaPoints": 80},
        "ObjectivesCompleted": {"FishPrompt": 5, "FuturePrompt": 3}, "ObjectivesFailed": {"FishPrompt": 4},
        "LastObjectiveCompletedRun": {"FishPrompt": 18}, "LastObjectiveFailedRun": {"FishPrompt": 12}}

    _, cleared = run(request("open", "save_editor_open", source=target, target=target),
                     edit("cleared", "detail", entryId="record:CaughtFish:" + zero_fish))
    assert cleared["result"]["row"]["displayValue"] == "0"
    assert cleared["result"]["row"]["operations"] == ["set"]

    # A duplicate species or malformed counter has no unique semantic value.
    game = {"CaughtFish": Entries([(fish, 1), (fish, 3)]), "TotalCaughtFish": {fish: False},
            "ObjectivesCompleted": {}, "ObjectivesFailed": False}
    (saves / "Profile1.sav").write_bytes(build_save(state={"GameState": game}))
    _, duplicate, wrong_type, no_run, bad_owner, add, applied = run(
        opened, stage("duplicate", held, 5), stage("wrong", total, 9), stage("noRun", current, 1),
        stage("badOwner", objective[1], 1), stage("add", objective[0], 7), edit("apply", "apply"))
    assert not any(r["ok"] for r in (duplicate, wrong_type, no_run, bad_owner))
    assert add["result"]["count"] == 1 and applied["result"]["verified"]
    saved = HadesSaveDocument.load(saves / "Profile2.sav").lua_state
    assert "CurrentRun" not in saved and saved["GameState"]["ObjectivesCompleted"] == {"FishPrompt": 7}
    print("Hades Swift Save: independent fishing and objective records, sparse keys and exact owner checks verified")
