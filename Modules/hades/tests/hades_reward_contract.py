"""#1527: python3 -I -S hades_reward_contract.py /path/to/Occurrence.

Preserve the #1551 hub transitions, stale-room refusal and mismatched/lost
receipts without the Python router, Lua capture or journal decoder. Dispatch
counts are not evidence of pickup creation; the Lua differential keeps that.
"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def receipt(method, scene, *, room=None, hero="first"):
    state = dict(scene=scene, heroReady=True, heroId=hero, status="ready")
    if room:
        state["world"] = dict(roomId=room)
    return {"__mgtReceipt": {"method": method}, "result": state}


def check(binary, root):
    (root / "catalog.json").write_text(json.dumps(dict(entries=[], traitNames={}, traitDescriptions={})))
    (root / "resource_catalog.json").write_text('{"groups":[],"items":[]}')
    (root / "world_catalog.json").write_text(json.dumps(dict(
        rewards={"GemDrop": {}}, rewardOrder=["GemDrop"], terms={}, descriptions={})))

    def journey(start, end, *, stale_token=False, **fault):
        initial = receipt("configure", start, room="A" if start == "run" else None)
        params = dict(target={"heroId": "first"}, reward="GemDrop", requestId="spoof")
        if start == "run" or stale_token:
            params["roomId"] = "A"
        return [
            dict(request=dict(id="open", command="connect"), raw=initial),
            dict(request=dict(id="gem", command="spawn_reward", params=params), raw=end, **fault),
        ]

    house = receipt("spawn_reward", "house")
    court = receipt("spawn_reward", "courtyard")
    run = receipt("spawn_reward", "run", room="A")
    cases = {
        "toCourt": journey("house", court),
        "toHouse": journey("courtyard", house),
        "sameRoom": journey("run", run),
        "oldToken": journey("house", house, stale_token=True),
        "staleRoom": journey("run", run, fault="refused", effects=["0:0:0", "0:0:0"]),
        "endedRun": journey("run", house),
        "newRun": journey("house", run),
        "newRoom": journey("run", receipt("spawn_reward", "run", room="B")),
        "oldWorld": journey("house", receipt("spawn_reward", "courtyard", room="A")),
        "newHero": journey("house", receipt("spawn_reward", "courtyard", hero="other")),
        "lostReply": journey("house", court, fault="lost"),
        "lostAck": journey("house", court, fault="ack"),
    }
    (root / "cases.json").write_text(json.dumps(cases))
    argv = [str(binary), str(root), str(root)]
    env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root))
    if sys.platform == "darwin":
        sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
        from macos_fixture_policy import launch_fixture

        result = launch_fixture(argv, journey="hades.reward_contract", budgets={"hades.reward_contract": 15},
                                env=env, capture_output=True)
    else:
        result = subprocess.run(argv, timeout=30, env=env, capture_output=True)
    assert result.returncode == 0, result.stderr
    rows = [json.loads(line) for line in result.stdout.splitlines()]
    success = {"toCourt": "courtyard", "toHouse": "house", "sameRoom": "run"}
    for name in cases:
        opened, action, summary = [row for row in rows if row["case"] == name]
        assert opened["ready"] is True and opened["reply"]["ok"] is True and opened["sends"] == 1
        # Occurrence repeats every request, checks identical bytes and probes
        # a replacement worker against retained evidence without resending.
        trace = [dict(method="connect", values={})]
        if name != "oldToken":
            values = dict(target={"heroId": "first"}, reward="GemDrop", requestId="gem")
            if name in ("sameRoom", "endedRun", "newRoom", "staleRoom"):
                values["roomId"] = "A"
            trace.append(dict(method="spawn_reward", values=values))
        assert summary["trace"] == trace and action["sends"] == len(trace), name
        reply = action["reply"]
        assert reply["id"] == "gem" and reply["ok"] is (name in success), name
        assert action["ready"] is (name in success or name == "oldToken"), name
        marker = root / name / "runtime-request.json"
        if name in success or name in ("oldToken", "staleRoom"):
            assert not marker.exists(), name
        if name in success:
            assert reply["targetScope"] == {"kind": "process", "pid": 42}
            state = reply["result"]
            assert state["scene"] == success[name] and state["target"] == {"heroId": "first"}
            if name == "sameRoom":
                assert state["world"] == {"roomId": "A"}
            else:
                assert "world" not in state
            continue
        assert "result" not in reply and "state" not in reply
        failure = reply["error"]
        if name in ("oldToken", "staleRoom"):
            assert (failure["code"], failure["presentation"]) == ("runtime_not_ready", "hades.error.staleRoom")
            continue
        confirmed = name == "lostAck"
        unconfirmed = name not in ("lostReply", "lostAck")
        assert failure.get("completedUnconfirmed", False) is unconfirmed
        assert (failure["code"], failure["presentation"]) == (
            ("restart_required", "hades.error.commandResultConnectionLost") if confirmed else
            ("outcome_unknown", "host.backend.error.targetOutcomeUnknown"))
        document = json.loads(marker.read_bytes())
        records = document.pop("requests")
        assert document == dict(pid=42, identity="owned-fixture", schemaVersion=5), (name, document)
        assert len(records) == 1 and records[0].pop("id")
        record = records[0]
        evidence = None
        if confirmed or unconfirmed:
            nonce = record["receipt"]["ackId"]
            assert isinstance(nonce, str) and nonce and nonce not in ("gem", "spoof")
            evidence = dict(method="spawn_reward", ackId=nonce, ackSequence=2, requestId="gem")
            if confirmed:
                evidence.update(connected=True, heroId="first")
        assert record == dict(method="spawn_reward", requestId="gem",
                              outcome="confirmed" if confirmed else "unconfirmed" if unconfirmed else "unknown",
                              receipt=evidence), name


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]).resolve(), Path(tmp))
    print("hades_reward_contract_ok")
