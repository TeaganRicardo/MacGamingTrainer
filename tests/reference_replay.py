"""Restart real workers around a missing receipt on a disposable synthetic target."""

from contextlib import contextmanager
import json
from pathlib import Path
import sys
import subprocess

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "tests")]

from Tools.headless_worker import WorkerSession  # noqa: E402
from reference_module_project import MODULE_ID, build_reference_worker, create_swift_project  # noqa: E402
from replay_trace import Replay, run_isolated  # noqa: E402


# Scenario expectations, not transport validation. This adapter returns no
# state or target on refusal. Even the lost one-shot leaves the worker usable.
HELLO = dict(ok=True, targetScope=dict(kind="independent"))
OBSERVATION = dict(ok=True, targetScope=dict(kind="observation"))
REFUSAL = dict(ok=False, terminal=False, outcomeUnknown=False)
LOST = dict(ok=False, terminal=False, outcomeUnknown=True)


def receipt(reply):
    fields = {key: reply[key] for key in ("ok", "targetScope", "state") if key in reply}
    if not reply["ok"]:
        error = reply["error"]
        fields["terminal"] = error.get("terminal", False)
        fields["outcomeUnknown"] = error.get("outcomeUnknown", error["code"] == "outcome_unknown")
    return fields


def run(base, *, development=False):
    project = base / "checkout"
    module = create_swift_project(project)
    adapter = module / "worker/ReferenceWorker.swift"
    source = adapter.read_text()
    alias = "typealias SelectedWorkerAdapter = ReferenceWorker"
    if source.count(alias) != 1:
        raise ValueError("expected a single Reference worker binding")
    fixture = ROOT / "tests/fixtures/reference_fixture/ReplayAdapter.swift"
    adapter.write_text(
        source.replace(alias, "typealias SelectedWorkerAdapter = ReplayAdapter") + "\n" + fixture.read_text()
    )
    worker = base / "worker"
    if development:
        build_reference_worker(project, worker)
    else:
        subprocess.run(["bash", ROOT / "Tools/BuildSupport/run.sh", "build-swift-worker", project, MODULE_ID, worker], check=True)
    manifest = module / "module.json"

    def session_for(home):
        return WorkerSession([worker, manifest, "--game", MODULE_ID], home=base / home, manifest=manifest)

    return replay(session_for)


def replay(session_for):
    trace = Replay("reference-recovery", dict(pid=4242, generation=1, gold=0, enabled=False, desired=True))

    @contextmanager
    def start(home):
        with session_for(home) as session:
            actual = receipt(session.send(dict(id="hello", command="hello")))
            if actual != HELLO:
                raise AssertionError(f"{trace.name}, {home}, request hello: expected {HELLO!r}, got {actual!r}")
            yield session

    def step(session, tick, request_id, command, expected, *, envelope=OBSERVATION, **params):
        def perform():
            reply = session.send(dict(id=request_id, command=command, params=dict(tickMs=tick, **params)))
            actual = receipt(reply)
            if actual != envelope:
                raise AssertionError(f"expected receipt {envelope!r}, got {actual!r}")
            return reply["result"] if reply["ok"] else reply["error"]["code"]

        trace.check(request_id, tick, perform, expected)

    def state(gold, *sends, blocked=False, late=False, generation=1):
        pending = dict(pid=4242, method="set_gold", requestId="lost", outcome="unknown", receipt=None)
        return dict(
            connected=True,
            enabled=True,
            active=True,
            gold=gold,
            sampleScale=1, sampleChance=25, sampleOutput=80,
            ready=not blocked,
            recovery=pending if blocked else None,
            lateRejected=late,
            sends=["restore", *sends],
            generation=generation,
        )

    history = ("write", "invalid", "lost")
    with start("a") as a, start("b") as b:
        data = a.home / "Library/Application Support/MacGamingTrainer" / MODULE_ID
        journal, target = data / "journal.json", data / "synthetic-target.json"
        step(a, 0, "open-a", "connect", state(0))
        step(a, 10, "write", "set_gold", state(12, "write"), value=12)
        written = target.read_bytes()
        step(a, 20, "invalid", "set_gold", "invalid_value", envelope=REFUSAL, value=-1)
        assert not journal.exists() and target.read_bytes() == written, "refusal changed durable state"
        step(a, 30, "after-failure", "status", state(12, "write", "invalid"))
        step(a, 40, "lost", "set_gold", "outcome_unknown", envelope=LOST, value=77, deliverAtMs=80)
        pending, sent = journal.read_bytes(), target.read_bytes()
        [request] = json.loads(pending)["requests"]
        assert request["requestId"] == "lost" and request["outcome"] == "unknown" and request["receipt"] is None
        step(a, 50, "safe-read", "status", state(77, *history, blocked=True))
        step(a, 60, "blocked", "set_gold", "restart_required", envelope=REFUSAL, value=99)
        step(a, 70, "rebind", "connect", state(77, *history, blocked=True))
        step(a, 80, "late", "status", state(77, *history, blocked=True, late=True))
        step(b, 90, "open-b", "connect", state(0))
        step(b, 100, "write-b", "set_gold", state(31, "write-b"), value=31)
    with start("a") as restarted:
        step(restarted, 110, "restart", "connect", state(77, *history, blocked=True))
        step(restarted, 120, "still-blocked", "set_gold", "restart_required", envelope=REFUSAL, value=55)
        step(restarted, 130, "status", "status", state(77, *history, blocked=True))
        assert (journal.read_bytes(), target.read_bytes()) == (pending, sent), "late reply or restart changed saved evidence"
        step(restarted, 140, "new-target", "connect", state(0, *history, "restore", generation=2), replacement=True)
        step(
            restarted, 150, "new-write", "set_gold", state(42, *history, "restore", "new-write", generation=2), value=42
        )
        final = target.read_bytes()
        assert not journal.exists(), "new lifetime kept the previous unknown receipt"
        assert json.loads(final) == dict(generation=2, enabled=True, gold=42, sends=["restore", *history, "restore", "new-write"])
        repeated = restarted.send(dict(id="new-write", command="set_gold", params=dict(tickMs=150, value=42)))
        assert repeated["result"] == trace.steps[-1]["observed"] and target.read_bytes() == final, "replayed duplicate write"
    return trace.report()


if __name__ == "__main__":
    run_isolated(run)
