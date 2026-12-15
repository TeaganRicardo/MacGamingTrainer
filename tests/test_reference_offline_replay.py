"""Exercise the actual headless selector, failure diagnostics, and cleanup."""

from contextlib import nullcontext
import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace

from portable_worker_fixture import launch_worker_fixture
from reference_replay import replay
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


# Corrupt just the receipt metadata around an otherwise matching observation.
# The real CLI run above supplies the payloads, never the scenario expectations.
def reject_receipt(request_id, tick, field, **changes):
    sent = []

    def send(request):
        key = request["id"]
        sent.append(key)
        if key == "hello":
            reply = dict(id=key, ok=True, result={}, targetScope=dict(kind="independent"))
        elif isinstance(rows[key], dict):
            reply = dict(id=key, ok=True, result=rows[key], targetScope=dict(kind="observation"))
        else:
            reply = dict(id=key, ok=False, error=dict(code=rows[key], presentation="fixture"))
        if key == request_id:
            reply.update(changes)
        return reply

    session = SimpleNamespace(send=send)
    try:
        replay(lambda home: nullcontext(session))
    except AssertionError as error:
        assert all(
            part in str(error) for part in ("reference-recovery", f"request {request_id}", field, "expected", "got")
        ), error
        if tick is not None:
            assert f"{tick} ms" in str(error), error
        assert sent[-1] == request_id and sent.count(request_id) == 1, sent
    else:
        raise AssertionError(f"continued after mismatched receipt: {sent}")


reject_receipt("hello", None, "targetScope", targetScope=dict(kind="observation"))
reject_receipt("open-a", 0, "targetScope", targetScope=dict(kind="independent"))
reject_receipt("safe-read", 50, "targetScope", targetScope=dict(kind="process", pid=4242))
reject_receipt("blocked", 60, "targetScope", targetScope=dict(kind="observation"), state={})
reject_receipt(
    "invalid", 20, "outcomeUnknown", error=dict(code="invalid_value", presentation="fixture", outcomeUnknown=True)
)
reject_receipt("lost", 40, "terminal", error=dict(code="outcome_unknown", presentation="fixture", terminal=True))

trace = Replay("probe", {})
try:
    trace.check("mismatched-1", 10, lambda: dict(value=False), dict(value=0))
except AssertionError as error:
    assert all(key in str(error) for key in ("probe", "10 ms", "mismatched-1", "expected", "got")), error
    assert not trace.steps
else:
    raise AssertionError("replay ignored divergence")

print("reference_offline_replay_ok", f"warm_ms={report['warmMs']:.3f}")
