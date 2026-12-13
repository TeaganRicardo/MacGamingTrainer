"""Exercise the actual headless selector, failure diagnostics, and cleanup."""

import json
import os
from pathlib import Path
import sys
import tempfile

from portable_worker_fixture import launch_worker_fixture
from replay_trace import Replay

ROOT = Path(__file__).resolve().parents[1]

MGT_PLATFORM = "both"


def invoke(name):
    with tempfile.TemporaryDirectory() as scratch:
        result = launch_worker_fixture(
            [sys.executable, "-B", str(ROOT / "Tools/run_backend.py"), "--scenario", name],
            journey="native.reference_replay",
            budgets={"native.reference_replay": 90.0},
            env=dict(os.environ, TMPDIR=scratch),
            capture_output=True,
            text=True,
        )
        assert not list(Path(scratch).iterdir()), list(Path(scratch).iterdir())
        return result.returncode, json.loads(result.stdout)


code, report = invoke("reference-recovery")
assert code == 0 and report["ok"], report
rows = {step["id"]: step["observed"] for step in report["steps"]}
assert rows["late"]["lateRejected"] and not rows["restart"]["ready"]
assert rows["new-write"]["sends"].count("lost") == 1
assert rows["new-write"]["sends"].count("restore") == 2
assert rows["new-write"]["gold"] == 42 and rows["write-b"]["gold"] == 31
code, failure = invoke("../not-a-scenario")
assert code and "unknown offline scenario" in failure["failure"], failure

trace = Replay("probe", {})
try:
    trace.check("mismatched-1", 10, lambda: dict(value=False), dict(value=0))
except AssertionError as error:
    assert all(key in str(error) for key in ("probe", "10 ms", "mismatched-1", "expected", "got")), error
    assert not trace.steps
else:
    raise AssertionError("replay ignored divergence")

print("reference_offline_replay_ok", report["warmSeconds"])
