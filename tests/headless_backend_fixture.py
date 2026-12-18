"""Exercise the real terminal entry point, including transport and cleanup."""

import json
import os
from pathlib import Path
from shlex import quote
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from Tools.run_backend import difference  # noqa: E402
from Tools.manifest_contract import HOST_PROTOCOL_VERSION  # noqa: E402


def run(root, *args, code=0):
    scratch = root / "tmp"
    scratch.mkdir(exist_ok=True)
    env = dict(os.environ, TMPDIR=str(scratch), HOME=str(root / "unused"), CFFIXED_USER_HOME=str(root / "unused"))
    result = subprocess.run(
        [sys.executable, "-I", "-B", ROOT / "Tools/run_backend.py", *args],
        cwd=root,
        env=env,
        capture_output=True,
        timeout=45,
    )
    assert result.returncode == code, (result.stderr, result.stdout[:2000])
    assert not list(scratch.iterdir()) and not (root / "unused").exists()
    report = json.loads(result.stdout)
    assert report["ok"] is (code == 0)
    return report


def sequence(root, *requests, options=(), **kwargs):
    return run(root, *options, *(arg for request in requests for arg in ("--request", json.dumps(request))), **kwargs)


def journeys(root, *options):
    report = run(root, *options, "--scenario", "reference-smoke")
    assert report["stateDiff"] == {"connected": {"before": False, "after": True}, "gold": {"after": 42}}
    assert report["cleanShutdown"] and report["startupThroughHelloMs"] > 0 and report["warmMs"] > 0
    assert not {"startupThroughHelloSeconds", "warmSeconds"} & report.keys()
    steps = report["steps"]
    assert [s["request"]["command"] for s in steps] == ["hello", "status", "connect", "set_gold", "status"]
    assert steps[-1]["reply"]["targetScope"] == {"kind": "observation"}
    assert steps[-1]["reply"]["result"]["gold"] == 42
    assert all(step["elapsedMs"] >= 0 and "seconds" not in step for step in steps)

    report = run(root, *options, "--scenario", "reference-save")
    opened, query, close = report["steps"][2:5]
    assert query["request"]["params"]["workspaceId"] == opened["reply"]["result"]["workspaceId"]
    assert query["reply"]["result"]["rows"][0]["value"] == 12
    assert close["reply"]["result"]["closed"] and report["cleanShutdown"]

    bad = {"id": "bad", "command": "status", "params": None}
    invalid = sequence(root, bad, {"command": "connect"}, options=options, code=1)
    assert invalid["steps"][2]["request"] == bad
    assert invalid["steps"][2]["reply"]["id"] == "bad"
    assert invalid["steps"][2]["reply"]["error"]["code"] == "invalid_request"
    assert "targetScope" not in invalid["steps"][2]["reply"]
    assert invalid["stateDiff"] == {} and len(invalid["steps"]) == 4 and invalid["cleanShutdown"]

    old = {"id": "old", "command": "set_gold", "params": {"value": 0}}
    conflict = {**old, "params": {"value": False}}
    report = sequence(
        root,
        {"command": "connect"},
        old,
        {"command": "set_gold", "params": {"value": 25}},
        old,
        conflict,
        options=options,
        code=1,
    )
    original, _, repeated, rejected = report["steps"][3:7]
    assert repeated["previousStep"] == 3 and repeated["sameReceipt"]
    assert original["reply"] == repeated["reply"]
    assert not rejected["sameReceipt"] and rejected["reply"]["error"]["code"] == "duplicate_conflict"
    assert report["stateDiff"]["gold"] == {"after": 25}  # Do not treat a frozen replay as current state.

    shortcuts = {f"Key{i}": {"keyCode": i, "modifiers": 256, "keyLabel": "名字"} for i in range(300)}
    profile = {"command": "save_profile", "id": "large", "params": {"name": "fixture", "shortcuts": shortcuts}}
    result = sequence(root, profile, profile, options=options)
    for step in result["steps"][2:4]:
        assert step["requestFramed"] and step["replyFramed"]
        assert step["reply"]["result"]["profiles"][0]["shortcuts"] == shortcuts
    assert result["steps"][3]["sameReceipt"]


def receipt_contract(root):
    """Run the same receipt bodies used by the Swift BackendClient callback test."""
    vectors = json.loads((ROOT / "tests/fixtures/backend_receipts.json").read_text())
    worker = root / "receipts"
    script = root / "receipts.py"
    worker.write_text(f'#!/bin/sh\nexec {quote(sys.executable)} -I -B {quote(str(script))} "$@"\n')
    worker.chmod(0o700)
    script.write_text(f"version = {HOST_PROTOCOL_VERSION}\n" + """
import json, sys
with open(sys.argv[1]) as handle:
    module = json.load(handle)
identity = dict(type="result", gameID=module["id"], protocolVersion=version,
                moduleProtocolVersion=module["protocolVersion"])
for line in sys.stdin:
    request = json.loads(line)
    receipt = request.get("params", {}).get("receipt", {"ok": True, "result": {}})
    if request["command"] == "hello":
        receipt["result"] = {"game": {"id": module["id"], "protocolVersion": module["protocolVersion"]},
                             "hostProtocolVersion": version}
    if request["id"] == "probe":
        for schema, phase, timing in (
            (1, "old", {"seconds": 0.005}),
            (99, "future", {"future_time": 15}),
            (2, "current", {"elapsed_ms": 0.125}),
        ):
            record = dict(schema=schema, component="fixture", request_id="probe", phase=phase, **timing)
            print("INFO OperationProfile " + json.dumps(record), file=sys.stderr, flush=True)
    print(json.dumps({**identity, "id": request["id"], **receipt}), flush=True)
""")

    def check(receipt, code):
        report = sequence(
            root,
            {"id": "probe", "command": "status", "params": {"receipt": receipt}},
            {"id": "next", "command": "connect"},
            options=("--implementation", "swift", "--worker", str(worker)),
            code=code,
        )
        commands = [step["request"]["command"] for step in report["steps"]]
        # The first two are hello and the initial status. A protocol failure
        # must not dispatch another command or even the final status probe.
        tail = {0: ["connect", "status"], 1: ["status"], 2: []}[code]
        assert commands == ["hello", "status", "status", *tail], report
        return report

    success = check(vectors["success"], 0)
    phases = success["steps"][2]["phases"]
    assert [(row["schema"], row["phase"], row["elapsed_ms"]) for row in phases] == [
        (2, "old", 5), (2, "current", 0.125),
    ]
    check(vectors["refusal"], 1)
    for name, receipt in vectors["invalid"].items():
        report = check(receipt, 2)
        assert "invalid or mismatched worker receipt" in report["failure"], name
        assert report["steps"][-1]["reply"]["id"] == "probe"
    unknown = {"code": "outcome_unknown", "presentation": "Unknown outcome"}
    assert "unknown outcome" in check({"ok": False, "error": unknown}, 2)["failure"]


def main():
    assert difference({"a": False, "b": None}, {"a": 0, "c": None}) == {
        "a": {"before": False, "after": 0},
        "b": {"before": None},
        "c": {"after": None},
    }
    with tempfile.TemporaryDirectory(prefix="mgt-runner-test-") as directory:
        root = Path(directory).resolve()
        if len(sys.argv) > 1:
            worker = Path(sys.argv[1]).resolve()
        else:
            from reference_module_project import MODULE_ID, create_swift_project, tool

            checkout = root / "project"
            create_swift_project(checkout)
            worker = root / "reference-worker"
            tool(checkout, "build_swift_worker.py", MODULE_ID, "--output", worker)
        journeys(root, "--worker", worker)
        receipt_contract(root)

        dead = root / "abrupt"
        dead.write_text("#!/bin/sh\nexit 7\n")
        dead.chmod(0o700)
        failed = run(root, "--implementation", "swift", "--worker", dead, "--scenario", "reference-smoke", code=2)
        assert "no retry" in failed["failure"] and len(failed["steps"]) == 1 and not failed["cleanShutdown"]
        dead.write_text("""#!/bin/sh
read request
echo '{"type":"result","id":"unrelated","ok":true,"result":{}}'
""")
        mismatch = run(root, "--implementation", "swift", "--worker", dead, "--scenario", "reference-smoke", code=2)
        assert "mismatched" in mismatch["failure"] and len(mismatch["steps"]) == 1
        assert "supply --worker" in run(root, "--scenario", "reference-smoke", code=2)["failure"]
        for raw in (
            '{"command":"status","type":"mgt.file"}',
            '{"command":"status","params":NaN}',
            '{"command":"bogus"}',
        ):
            assert not run(root, "--worker", worker, "--request", raw, code=2).get("steps")


if __name__ == "__main__":
    main()
    print("headless_backend_ok")
