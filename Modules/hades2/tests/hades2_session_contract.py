"""Independent #1529 replay: python3 -I -S hades2_session_contract.py STAGED_DIR.

Use the Host, recorded Swift worker, manifest and terminology from
test_hades2_worker_reads.build. No legacy adapter, framing or journal reader.
The differential test still owns compilation and Python comparisons.
"""

import argparse
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

FIXTURES = Path(__file__).resolve().parent / "fixtures"
if __name__ == "__main__":
    sys.path[:0] = [str(FIXTURES.parent), str(FIXTURES.parents[3] / "tests")]
from hades2_worker_connect import check_connect
from hades2_worker_recovery import check_recovery
from hades2_worker_scenes import DATA_DIR, scene_replies
from macos_fixture_policy import FixtureWorker, launch_fixture


def fixture_text(root):
    for lang, title in (("en", "Root"), ("zh-CN", "树根")):
        directory = root / "Fixture.app/Contents/Resources/Content/Game/Text" / lang
        directory.mkdir(parents=True)
        (directory / "HelpText.sjson").write_text(
            f'Id="Leaf" InheritFrom="Root" Id="Root" DisplayName="{title}" Description="{title} 🌱"'
        )


def run(root, mode="swift", *, journey=None):
    if mode != "swift":
        raise ValueError(f"Retired worker mode: {mode!r}")
    launch_fixture([str(root / "host"), FixtureWorker(str(root / "worker")), str(root / "module.json"), str(root), mode],
                   env=dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root)),
                   journey=journey or "hades2.worker_reads." + mode, provisional=True, check=True, capture_output=True)
    return json.loads((root / (mode + ".json")).read_bytes())


def check_runtime_reset(root):
    # Each observe frame is a process query, not a resident call. No status,
    # release or mutation may slip in between the reset and the explicit read.
    frames, requests = [], []
    owner = {4242: "birth-A"}

    def send(command, **params):
        index = len(requests)
        requests.append(dict(id=str(index), command=command, params=params))
        return index

    def replay(index):
        requests.append(requests[index])
        return len(requests) - 1

    def observe(command="observe_status", targets=owner):
        frames.append(["observe", json.dumps(targets)])
        return send(command)

    def status(generation, health):
        row = dict(scene="run", status="ready", health=health, resources=[{"id": "Leaf", "count": health}],
                   activeFeatures={"invincibility": True}, capabilities={"setResource": True},
                   __trainerObservation=dict(generation=generation, revision=1, retained=[]))
        frames.extend([["status:0", json.dumps(row)], ["ack", ""]])
        return send("status")

    first = status("A", 37)
    reset = observe("runtime_reset")
    stale = send("catalog", generation="A")
    blocked = send("set_resource", resource="Leaf", amount=7)
    previous = replay(first)  # An immutable receipt is not a new observation.
    waiting = observe()
    replaced = observe(targets={4242: "birth-B"})
    fresh = status("B", 42)
    repeated = replay(reset)  # Replaying a reset cannot retire the new generation.
    old = send("catalog", generation="A")
    current = send("catalog", generation="B")
    catalog = dict(catalogGeneration="B", rewards=[], boons=[], nativeRarityOrder=[], occurrenceTargets=[])
    frames.extend([["catalog:B", json.dumps(catalog)], ["ack", ""]])
    again = observe("runtime_reset")
    # Even the same generation token cannot resurrect the retired collection baseline.
    row = dict(scene="run", status="ready", __trainerObservation=dict(generation="B", revision=2, retained=["resources"]))
    frames.extend([["status:0", "terminal:" + json.dumps(row)], ["ack", ""]])
    invalid = send("status")
    reset_again = observe("runtime_reset")
    waiting_again = observe()
    restored = status("C", 55)

    transcript = dict(pid=4242, identity="birth-A", resultLimit=8192, seconds=2, frames=frames)
    (root / "transcript.json").write_text(json.dumps(transcript))
    (root / "requests.json").write_text(json.dumps(requests))
    actual = run(root, "swift")
    assert actual[first] == actual[previous] and actual[reset] == actual[repeated]
    for index in (reset, waiting, again):
        result = actual[index]["result"]
        assert actual[index]["targetScope"] == {"kind": "process", "pid": 4242}
        assert result["connected"] and result["status"] == "waiting" and result["scene"] == "loading"
        assert result["catalogGeneration"] is None and not result["hasCurrentRuntimeObservations"]
        assert not result["capabilities"]["setResource"] and not result["activeFeatures"]["invincibility"]
        assert not {"health", "resources"} & result.keys()
    assert actual[stale]["result"] == actual[old]["result"] == {}
    assert actual[blocked]["error"]["code"] == "disconnected"
    assert actual[replaced]["result"]["status"] == "disconnected"
    assert actual[fresh]["result"]["health"] == 42 and actual[current]["result"]["catalogGeneration"] == "B"
    assert actual[invalid]["error"]["code"] == "outcome_unknown"
    assert actual[invalid]["error"]["completedUnconfirmed"]
    for index in (reset_again, waiting_again):
        state = actual[index]["result"]
        assert state["connected"] and state["status"] == "waiting"
        assert not state["hasCurrentRuntimeObservations"] and state["catalogGeneration"] is None
    assert actual[restored]["result"]["health"] == 55
    assert actual[restored]["result"]["catalogGeneration"] == "C"


def check_resource_readback(root, journal):
    def snapshot(revision, count, other, **action):
        return dict(scene="run", status="ready", capabilities=dict(setFeature=True, setResource=True),
                    resources=[dict(id="Leaf", count=count), dict(id="Root", count=other)],
                    __trainerObservation=dict(generation="A", revision=revision, retained=[]), **action)

    def counts(state):
        return {row["id"]: row["count"] for row in state["resources"]}

    write = dict(requestId="zero", applied=True, actionOutcome="completed",
                 lastAction=dict(command="set_resource", requestId="zero", outcome="completed"))
    frames = [
        ["status:0", json.dumps(snapshot(1, 17, 9))], ["ack", ""],
        ["set:A:1:zero:Leaf:0", json.dumps(snapshot(2, 0, 9, **write))], ["ack", ""],
        ["status:2", json.dumps(snapshot(3, 0, 13))], ["ack", ""],
        ["set:A:3:refused:Leaf:60", "refusal"], ["observe", '{"4242":"birth-A"}'],
    ]
    requests = [
        dict(id="connect", command="connect"),
        dict(id="zero", command="set_resource", params=dict(resource="Leaf", amount=0)),
        dict(id="read", command="status"),
        dict(id="invalid", command="set_resource", params=dict(resource="Leaf", amount=True)),
        dict(id="refused", command="set_resource", params=dict(resource="Leaf", amount=60)),
        dict(id="cached", command="observe_status"),
    ]
    transcript = dict(pid=4242, identity="birth-A", resultLimit=8192, seconds=2, connect="ready", frames=frames)
    (root / "transcript.json").write_text(json.dumps(transcript))
    (root / "requests.json").write_text(json.dumps(requests))
    replies = run(root, "swift")
    assert [row["id"] for row in replies] == [row["id"] for row in requests]
    connected, edit, current, invalid, refused, cached = replies
    assert all(row["ok"] is True for row in (connected, edit, current, cached))
    assert counts(connected["result"]) == {"Leaf": 17, "Root": 9}
    patch = edit["result"]
    assert counts(patch) == {"Leaf": 0, "Root": 9}
    assert "connected" not in patch and "catalogGeneration" not in patch  # A real delta.
    assert all(patch[field] == value for field, value in write.items())
    full = current["result"]
    assert full["connected"] and full["catalogGeneration"] == "A" and full["capabilities"]["setResource"]
    assert counts(full) == {"Leaf": 0, "Root": 13}
    assert invalid["ok"] is False and invalid["error"]["code"] == "invalid_request"
    assert invalid["error"]["presentation"] == "hades2.error.amountRange"
    assert refused["ok"] is False and refused["error"] == {
        "code": "waiting", "presentation": "hades2.error.commandNotExecuted",
    }
    for state in (full, refused["state"], cached["result"]):
        assert counts(state) == {"Leaf": 0, "Root": 13}
        assert not {"lastAction", "requestId", "applied", "actionOutcome"} & state.keys()
    for reply in (connected, edit, current, refused, cached):
        assert reply["targetScope"] == {"kind": "process", "pid": 4242}
    trace = json.loads((root / "transcript.json.closed.events").read_bytes())
    assert trace == ["bootstrap", "ping", "lease", *(name for name, _ in frames), "close"]
    assert not journal.exists()


def check(staged, limit):
    with tempfile.TemporaryDirectory(prefix="mgt-h2-session-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        manifest = json.loads((staged / "module.json").read_bytes())
        locales = [resource["destination"] for resource in manifest["appResources"]
                   if resource["destination"].endswith((".en.json", ".zh-CN.json"))]
        for name in ("host", "worker", "module.json", "ui_terminology.json", *locales):
            shutil.copy(staged / name, root / name)
        fixture_text(root)
        directory = root / DATA_DIR
        directory.mkdir(parents=True)
        (directory / "desired-state.json").write_text('{"invincibility":true}')
        replies = scene_replies(root, run, "swift", limit)
        check_runtime_reset(root)
        check_connect(root, run, directory)
        recovery = check_recovery(root, run, directory)
        check_resource_readback(root, directory / "runtime-recovery.json")
        return dict(scenes=replies, recovery=recovery)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("staged", type=Path)
    parser.add_argument("--limit", type=int, default=8192)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    evidence = check(args.staged, args.limit)
    if args.output:
        args.output.write_text(json.dumps(evidence))
    print("Hades II independent scene, runtime reset, Connect and recovery contracts passed")
