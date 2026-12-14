"""Replay read-only scene and owner transitions through both recorded workers."""

import json

DATA_DIR = "Library/Application Support/MacGamingTrainer/hades2"


def scene_replies(root, run, mode, limit):
    frames, requests = [], []
    old, new = "slot-\u00e9", "slot-e\u0301"
    rows = [{"id": "Leaf", "count": 2}, {"id": "Root", "count": 5}]
    traits = [{"name": "Leaf"}, {"name": "Root"}]
    owner = {"4242": "birth-A"}
    live = dict(setFeature=True, setResource=True, setHealth=True, traitMutation=True)
    hub = dict(live, setHealth=False, traitMutation=False)
    observed = dict(resources=rows, elements=[{"id": "Fire", "count": 3}], currentRunTraits=traits)
    prior = 0

    def request(key, command, **params):
        requests.append(dict(id=key, command=command, params=params))

    def status(key, generation, revision, scene, capabilities, retained=(), **fields):
        nonlocal prior
        request(key, "status")
        report = dict(fields, scene=scene, capabilities=capabilities,
                      status="waiting" if scene == "main_menu" else "ready",
                      __trainerObservation=dict(generation=generation, revision=revision, retained=list(retained)))
        frames.extend([[f"status:{prior}", json.dumps(report)], ["ack", ""]])
        prior = revision

    def observe(key, targets):
        request(key, "observe_status")
        frames.append(["observe", json.dumps(targets)])

    status("crossroads", old, 1, "crossroads", hub, health=None, money=19, **dict(observed, currentRunTraits=[]))
    status("room", old, 2, "run", live, health=75, money=19, **observed)
    status("picker", old, 3, "run", live, retained=observed, facilityReason="hades2.facility.unavailable.scene")
    status("tray", old, 4, "run", live, retained=observed, health=0, facilityReason=None,
           lastAction={"command": "prior"}, requestId="already-settled", applied=True)
    observe("poll", owner)
    between_polls = len(requests)
    observe("again", owner)
    status("death", old, 5, "main_menu", hub, retained=["resources"], health=None, money=19,
           currentRunTraits=[], elements=[])
    status("return", old, 6, "crossroads", hub, retained=["resources"], health=None, money=19)
    status("slot", new, 1, "crossroads", live, health=42, money=17, **dict(observed, resources=rows[::-1]))
    request("old", "catalog", generation=old)  # No resident call, even on the same PID.
    request("stale", "catalog", generation=new)
    page = dict(__trainerStatusPage="月", offset=0, totalBytes=limit + 1)
    frames.extend([["catalog:" + new, json.dumps(page)], ["ack", ""],
                   [f"page:{new}:3", '{"catalogUnavailable":true}'], ["ack", ""]])
    request("current", "catalog", generation=new)
    catalog = dict(catalogGeneration=new, rewards=[dict(kind="trait", trait=t["name"]) for t in traits],
                   boons=[], occurrenceTargets=[], nativeRarityOrder=["Rare", "Common"])
    frames.extend([["catalog:" + new, json.dumps(catalog)], ["ack", ""]])
    status("text", new, 2, "crossroads", live, health=42, money=17, **dict(observed, resources=rows[::-1]))
    requests[-1].update(fixtureResident=True, fixtureText='Id="Leaf" InheritFrom="Root" Id="Root" '
                        'DisplayName="树叶" Description="树叶 🌱"')
    observe("exit", {})

    source = root / "Fixture.app/Contents/Resources/Content/Game/Text/zh-CN/HelpText.sjson"
    original = source.read_bytes()
    directory = root / DATA_DIR

    def persisted():
        return {path: path.read_bytes() for path in directory.rglob("*.json")}

    baseline = persisted()
    transcript = dict(pid=4242, identity="birth-A", resultLimit=limit,
                      seconds=2, frames=frames)
    (root / "transcript.json").write_text(json.dumps(transcript))
    # Only Swift exposes the recorded diagnostic refusal. It must not consume
    # a resident frame, republish a previous action or alter the next poll.
    if mode == "swift":
        requests.insert(between_polls, dict(id="diagnostics", command="diagnostics"))
    (root / "requests.json").write_text(json.dumps(requests))
    try:
        actual = run(root, mode)
    finally:
        source.write_bytes(original)
    assert persisted() == baseline
    assert [reply["id"] for reply in actual] == [request["id"] for request in requests]
    if mode == "python":
        return actual
    diagnostic = actual.pop(between_polls)
    assert diagnostic["error"]["code"] == "operation_failed"
    assert all(reply["ok"] is True for reply in actual)
    state = {reply["id"]: reply["result"] for reply in actual}
    assert state["crossroads"]["money"] == 19 and not state["crossroads"]["capabilities"]["setHealth"]
    assert [state[key]["scene"] for key in ("crossroads", "room", "picker", "tray", "death", "return", "slot")] == [
        "crossroads", "run", "run", "run", "main_menu", "crossroads", "crossroads"]
    for reply in actual:
        passive = reply["id"] in ("old", "stale", "exit")
        target = {"kind": "observation"} if passive else {"kind": "process", "pid": 4242}
        assert reply["targetScope"] == target, reply["id"]
    assert state["room"]["catalogGeneration"] == old
    assert state["room"]["health"] == 75 and state["room"]["capabilities"]["setHealth"]
    assert "health" not in state["picker"] and state["picker"]["currentRunTraits"] == state["room"]["currentRunTraits"]
    assert state["tray"]["health"] == 0 and state["tray"]["facilityReason"] is None
    assert state["poll"] == state["again"] and not {"requestId", "lastAction", "applied"} & state["poll"].keys()
    assert state["death"]["health"] is None and not state["death"]["currentRunTraits"]
    assert not state["death"]["capabilities"]["setHealth"] and state["death"]["capabilities"]["setResource"]
    assert state["slot"]["health"] == 42 and state["slot"]["catalogGeneration"] == new
    assert state["text"]["catalogGeneration"] == new and state["slot"]["pid"] == state["room"]["pid"]
    assert state["return"]["resources"] == state["room"]["resources"]
    assert state["old"] == state["stale"] == {}
    assert [r["trait"] for r in state["current"]["rewards"]] == ["Leaf", "Root"]
    assert state["current"]["nativeRarityOrder"] == ["Rare", "Common"]
    assert [r["id"] for r in state["slot"]["resources"]] == ["Root", "Leaf"]
    assert state["slot"]["resources"][1] == state["room"]["resources"][0]
    original_leaf = state["room"]["resources"][0]
    assert original_leaf["name"] == "树根" and original_leaf["englishName"] == "Root"
    assert [original_leaf["officialDescription"][k]["text"] for k in ("en", "zh-CN")] == ["Root 🌱", "树根 🌱"]
    leaf = state["text"]["resources"][1]
    assert leaf["name"] == "树叶" and leaf["englishName"] == "Root"
    assert [leaf["officialDescription"][k]["text"] for k in ("en", "zh-CN")] == ["Root 🌱", "树叶 🌱"]
    assert state["exit"]["status"] == "not_running" and not state["exit"]["hasCurrentRuntimeObservations"]
    closed = json.loads((root / "transcript.json.closed").read_bytes())
    assert closed["frames"] == len(frames) and closed["calls"] == 1
    return actual
