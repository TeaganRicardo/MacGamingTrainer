"""Restart real workers around a missing receipt on a disposable synthetic target."""

from contextlib import contextmanager
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "tests")]

from Tools.headless_worker import WorkerSession  # noqa: E402
from reference_module_project import MODULE_ID, create_project, tool  # noqa: E402
from replay_trace import Replay, run_isolated  # noqa: E402


def run(base):
    project = base / "checkout"
    module = create_project(project)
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
    tool(project, "build_swift_worker.py", MODULE_ID, "--output", worker)
    manifest = module / "module.json"
    trace = Replay("reference-recovery", dict(pid=4242, generation=1, gold=0, enabled=False, desired=True))

    @contextmanager
    def start(home):
        argv = [worker, manifest, "--game", MODULE_ID]
        with WorkerSession(argv, home=base / home, manifest=manifest) as session:
            if not session.send(dict(id="hello", command="hello"))["ok"]:
                raise ValueError(f"{home}: hello failed")
            yield session

    def step(session, tick, request_id, command, expected, **params):
        def perform():
            reply = session.send(dict(id=request_id, command=command, params=dict(tickMs=tick, **params)))
            return reply["result"] if reply["ok"] else reply["error"]["code"]

        trace.check(request_id, tick, perform, expected)

    def state(gold, *sends, blocked=False, late=False, generation=1):
        pending = dict(pid=4242, method="set_gold", requestId="lost", outcome="unknown", receipt=None)
        return dict(
            connected=True,
            enabled=True,
            gold=gold,
            ready=not blocked,
            recovery=pending if blocked else None,
            lateRejected=late,
            sends=["restore", *sends],
            generation=generation,
        )

    history = ("write", "invalid", "lost")
    with start("a") as a, start("b") as b:
        step(a, 0, "open-a", "connect", state(0))
        step(a, 10, "write", "set_gold", state(12, "write"), value=12)
        step(a, 20, "invalid", "set_gold", "invalid_value", value=-1)
        step(a, 30, "after-failure", "status", state(12, "write", "invalid"))
        step(a, 40, "lost", "set_gold", "outcome_unknown", value=77, deliverAtMs=80)
        step(a, 50, "safe-read", "status", state(77, *history, blocked=True))
        step(a, 60, "blocked", "set_gold", "restart_required", value=99)
        step(a, 70, "rebind", "connect", state(77, *history, blocked=True))
        step(a, 80, "late", "status", state(77, *history, blocked=True, late=True))
        step(b, 90, "open-b", "connect", state(0))
        step(b, 100, "write-b", "set_gold", state(31, "write-b"), value=31)
    with start("a") as restarted:
        step(restarted, 110, "restart", "connect", state(77, *history, blocked=True))
        step(restarted, 120, "still-blocked", "set_gold", "restart_required", value=55)
        step(restarted, 130, "status", "status", state(77, *history, blocked=True))
        step(restarted, 140, "new-target", "connect", state(0, *history, "restore", generation=2), replacement=True)
        step(
            restarted, 150, "new-write", "set_gold", state(42, *history, "restore", "new-write", generation=2), value=42
        )
    return trace.report()


if __name__ == "__main__":
    run_isolated(run)
