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


def run(root, mode, *, journey=None):
    worker, entry = ((sys.executable, FIXTURES / "hades2_recorded_reads.py")
                     if mode == "python" else (root / "worker", root / "module.json"))
    launch_fixture([str(root / "host"), FixtureWorker(str(worker)), str(entry), str(root), mode],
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
    frames.append(["status:0", json.dumps(row)])
    invalid = send("status")
    tainted = observe("runtime_reset")
    locked = observe()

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
    assert actual[tainted]["result"]["status"] == actual[locked]["result"]["status"] == "restart_required"


def check(staged, limit):
    with tempfile.TemporaryDirectory(prefix="mgt-h2-session-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        for name in ("host", "worker", "module.json", "ui_terminology.json"):
            shutil.copy(staged / name, root / name)
        fixture_text(root)
        directory = root / DATA_DIR
        directory.mkdir(parents=True)
        (directory / "desired-state.json").write_text('{"invincibility":true}')
        replies = scene_replies(root, run, "swift", limit)
        check_runtime_reset(root)
        check_connect(root, run, directory)
        recovery = check_recovery(root, run, directory)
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
