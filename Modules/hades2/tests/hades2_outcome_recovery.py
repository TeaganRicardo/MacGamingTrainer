"""A lost worker's command, proven or not, after the game finished it (#1647).

The production Host (TrainerBackendSession -> BackendClient -> BackendProcess) runs the real
Hades II worker behind a test-only wrapper that names the worker's PID. The Host sends a
recoverable command; the owned fixture game SIGKILLs that worker, then finishes the command,
so its receipt is never read. The Host sees an unknown outcome, fences the game and restarts
the worker, which may prove the outcome from the receipt the game kept.

Only the receipt the worker journaled, under the same key and request ID, that passes the
strict receipt check, lifts the fence: then Connect and status work again without a game
restart. A receipt for another request, one that reports an unknown outcome, a Lua-prefixed
unknown marker, or a journal row whose generation, sequence or request ID no longer matches,
keeps the restart required. For post-ACK loss the wrapper instead withholds a completed
reply from the Host and exits with the Worker. The action runs once, or zero times
for a definite refusal.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import sys


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path[:0] = [str(HERE), str(ROOT / "Tools"), str(ROOT / "tests")]

import test_hades2_direct_session_macos as direct  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from manifest_contract import HOST_PROTOCOL_VERSION  # noqa: E402
from swift_build import build_probe, main_actor_entrypoint  # noqa: E402

COMMAND = "open_sell_traits"
NO_START = {"after-refusal", "handoff-refused"}

# (name, fixture scene, journal field the wrapper changes before the restarted worker reads it, lifts)
SCENARIOS = [
    ("proven", "kill-producer-once", "", True),
    ("after-ack", "handoff-then-drop", "", True),
    ("after-refusal", "lua-fail-once", "", True),
    ("handoff-refused", "handoff-unsupported", "", True),
    ("missing-proof", "deliver-then-drop", "receipt", False),
    ("changed-history", "deliver-then-drop", "sequence", False),
    ("other-request", "kill-producer-other-id-once", "", False),
    ("runtime-unknown", "kill-producer-unknown-once", "", False),
    ("lua-marker", "kill-producer-marker-once", "", False),
    ("journal-sequence", "kill-producer-once", "sequence", False),
    ("journal-generation", "kill-producer-once", "generationLow", False),
    ("journal-request", "kill-producer-once", "requestId", False),
]

# Test-only wrapper. The worker checks that its parent is the Host named in
# session.json; the wrapper is its parent here, so it names itself. The worker
# inherits stdin, stdout and stderr, and the wrapper exits when it does.
WRAPPER = r"""
import json, os, signal, subprocess, sys
from pathlib import Path

session = Path(os.environ["MGT_JSONL_SESSION_V1"]) / "session.json"
config = json.loads(session.read_text(encoding="utf-8"))
config["hostPID"] = os.getpid()
staged = session.with_name(".session.json.wrapper")
staged.write_text(json.dumps(config), encoding="utf-8")
os.chmod(staged, 0o600)
os.replace(staged, session)

starts = Path(os.environ["MGT_FIXTURE_WORKER_STARTS"])
count = (int(starts.read_text(encoding="utf-8")) if starts.exists() else 0) + 1
starts.write_text(str(count), encoding="utf-8")
tamper = os.environ.get("MGT_FIXTURE_TAMPER", "")
if count == 2 and tamper:
    journal = Path(os.environ["HOME"]) / "Library/Application Support/MacGamingTrainer/hades2/runtime-recovery.json"
    document = json.loads(journal.read_text(encoding="utf-8"))
    row, = [row for row in document["requests"] if row["method"] == "open_sell_traits"]
    if tamper == "receipt":
        row["receipt"] = None
    elif tamper == "requestId":
        row["requestId"] = "another-request"
    else:
        value = int(row["ownedMailbox"][tamper])
        row["ownedMailbox"][tamper] = str(value + 1 if value < 2**64 - 1 else value - 1)
    journal.write_text(json.dumps(document), encoding="utf-8")

drop = os.environ.get("MGT_FIXTURE_DROP", "") if count == 1 else ""
worker = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE if drop else None)
Path(os.environ["MGT_FIXTURE_WORKER_PID"]).write_text(str(worker.pid), encoding="utf-8")


def stop(signum, _frame):
    if worker.poll() is None:
        worker.send_signal(signal.SIGTERM)
        try:
            worker.wait(1.0)
        except subprocess.TimeoutExpired:
            worker.kill()
            worker.wait()
    os._exit(143)


signal.signal(signal.SIGTERM, stop)
if drop:
    path = Path(os.environ["HOME"]) / "Library/Application Support/MacGamingTrainer/hades2/runtime-recovery.json"
    for line in worker.stdout:
        frame = json.loads(line)
        rows = json.loads(path.read_bytes())["requests"] if path.exists() else []
        if any(row["outcome"] == drop and row["requestId"] == frame.get("id")
               and row["method"] == "open_sell_traits" for row in rows):
            # The production Worker finished its durable transition. Fail
            # delivery to the real Host before it receives this exact reply.
            worker.kill()
            break
        sys.stdout.buffer.write(line)
        sys.stdout.buffer.flush()
status = worker.wait()
os._exit(128 - status if status < 0 else status)
"""

HOST = (Path(__file__).parent / "fixtures/Hades2OutcomeRecoveryHost.swift").read_text(encoding="utf-8").replace("COMMAND", json.dumps(COMMAND))


def check(name: str, lifts: bool, summary: dict, evals: list[str]) -> list[str]:
    problems = []
    lost = summary["lost"]
    if not lost["started"] or lost["ok"] or not lost["unknown"]:
        problems.append(f"the lost command was not reported unknown: {lost}")
    ran = [line for line in evals if line.startswith(f"mutation={COMMAND} ")]
    if len(ran) != (0 if name in NO_START else 1):
        problems.append(f"the game ran the command {len(ran)} times: {ran}")
    if not summary["recovered"] or len(summary["recoveryLogs"]) != 1:
        problems.append(f"the Host did not settle one recovery: {summary['recoveryLogs']}")
    proved = any("proved request" in line for line in summary["recoveryLogs"])
    follow_connect, follow_status, scan = summary["followConnect"], summary["followStatus"], summary["scan"]
    if lifts:
        if any("did not start" in line for line in summary["recoveryLogs"]) != (name in NO_START):
            problems.append(f"the disposition did not match the original action: {summary['recoveryLogs']}")
        if (not proved or summary["requiresTargetRestart"] or
                summary["unresolvedOutcome"] != "none" or summary["errorCode"] != "none"):
            problems.append(f"a proven receipt did not lift the fence: {summary}")
        if not follow_connect["ok"] or not follow_status["ok"] or follow_status["status"] != "ready":
            problems.append(f"the game did not reconnect without a restart: {follow_connect} {follow_status}")
    else:
        # Recovery feedback is not the sticky uncertainty. The current
        # error can clear while the original action and its gate persist.
        if (proved or not summary["requiresTargetRestart"] or
                summary["unresolvedOutcome"] != "host.backend.error.outcomeUnknown" or
                summary["unresolvedAction"] != COMMAND):
            problems.append(f"an unproven outcome lost its fence or original warning: {summary}")
        for refused in (follow_connect, follow_status):
            if refused["started"] or refused["ok"]:
                problems.append(f"trusted work crossed an unproven outcome: {refused}")
        if not scan["ok"] or scan["status"] != "restart_required":
            problems.append(f"the worker did not report a required restart: {scan}")
    return [f"{name}: {problem}" for problem in problems]


def _run_scenario(
    *,
    name: str,
    scene: str,
    tamper: str,
    lifts: bool,
    host: Path,
    wrapper: Path,
    worker: Path,
    manifest: Path,
    exe_path: Path,
    home: Path,
    rdv: Path,
    scenario_root: Path,
    module_protocol: int,
) -> tuple[str, dict | None, list[str]]:
    with direct.TargetAppRun(exe_path, scenario_root / f"run-{name}", initial_scene="ready") as game:
        result = launch_fixture(
            [
                str(host), sys.executable, str(wrapper), str(worker), str(manifest),
                str(HOST_PROTOCOL_VERSION), str(module_protocol), str(game.workdir), str(game.pid), scene,
            ],
            journey="hades2.outcome_recovery",
            provisional=True,
            cwd=str(scenario_root),
            env={
                **os.environ,
                "HOME": str(home),
                "MGT_MAILBOX_RENDEZVOUS_DIR": str(rdv),
                "MGT_FIXTURE_WORKER_PID": str(game.workdir / "worker.pid"),
                "MGT_FIXTURE_WORKER_STARTS": str(scenario_root / f"starts-{name}"),
                "MGT_FIXTURE_TAMPER": tamper,
                "MGT_FIXTURE_DROP": "settledRefusal" if name in NO_START else (
                    "settled" if scene in {"handoff-then-drop", "deliver-then-drop"} else ""),
            },
            text=True,
            capture_output=True,
        )
        evals = game.eval_lines()
    if scene == "deliver-then-drop" and tamper:
        # A malformed record must remain fenced even across a
        # process change. Verify it stayed fenced and isolate from any next case.
        journal = home / "Library/Application Support/MacGamingTrainer/hades2/runtime-recovery.json"
        rejected, = json.loads(journal.read_bytes())["requests"]
        assert rejected["outcome"] == "settled", rejected
        if tamper == "receipt":
            assert rejected["receipt"] is None, rejected
        journal.rename(scenario_root / f"rejected-{name}.json")
    lines = (result.stdout or "").splitlines()
    evidence = "\n".join([
        f"--- {name} host ---", *[line for line in lines if " backend " not in line],
        "--- game eval.log ---", *evals,
        "--- host stderr tail ---", (result.stderr or "")[-2000:],
    ])
    summary_line = next((line for line in lines if line.startswith("OUTCOME_RECOVERY_SUMMARY ")), None)
    if result.returncode != 0 or summary_line is None:
        return evidence, None, [f"{name}: harness failed rc={result.returncode}"]
    summary = json.loads(summary_line.split(" ", 1)[1])
    return evidence, summary, check(name, lifts, summary, evals)


def run(root: Path, cfg: dict, *, stage_lane=None) -> None:
    module_protocol = json.loads((direct.MODULE / "module.json").read_text(encoding="utf-8"))["protocolVersion"]
    host = root / "host"
    source = root / "main.swift"
    source.write_text("import Foundation\n" + main_actor_entrypoint(HOST), encoding="utf-8")
    build_probe(
        "hades2_outcome_recovery", core=True,
        harness_sources=[source], output=host,
    )
    wrapper = root / "wrapper.py"
    wrapper.write_text(WRAPPER, encoding="utf-8")

    results: dict[str, tuple[str, dict | None, list[str]]] = {}
    if stage_lane is None:
        home = Path(cfg["home"])
        worker = Path(cfg["worker"])
        manifest = Path(cfg["manifest"])
        exe_path = Path(cfg["exe_path"])
        rdv = root / "rdv"
        with direct.WorkerClient(worker, manifest, home, rdv, root / "ipc-prepare") as client:
            row, _ = client.call("prepare")
            assert row["ok"] is True, row
        for name, scene, tamper, lifts in SCENARIOS:
            results[name] = _run_scenario(
                name=name, scene=scene, tamper=tamper, lifts=lifts,
                host=host, wrapper=wrapper, worker=worker, manifest=manifest,
                exe_path=exe_path, home=home, rdv=rdv, scenario_root=root,
                module_protocol=module_protocol,
            )
    else:
        lane_count = 4
        buckets = [SCENARIOS[index::lane_count] for index in range(lane_count)]

        def run_lane(lane_index: int) -> list[tuple[str, tuple[str, dict | None, list[str]]]]:
            lane_root, lane_cfg = stage_lane(f"r{lane_index}")
            lane_home = Path(lane_cfg["home"])
            worker = Path(lane_cfg["worker"])
            manifest = Path(lane_cfg["manifest"])
            exe_path = Path(lane_cfg["exe_path"])
            prepare_rdv = lane_root / "rdv-prepare"
            with direct.WorkerClient(worker, manifest, lane_home, prepare_rdv, lane_root / "ipc-prepare") as client:
                row, _ = client.call("prepare")
                assert row["ok"] is True, row
            # Each scenario in the lane gets its own copy of the prepared HOME
            # and a short rendezvous directory (for Darwin's 104-byte sockaddr_un)
            # so journals and sockets never collide.
            lane_results = []
            for scenario_index, (name, scene, tamper, lifts) in enumerate(buckets[lane_index]):
                sc_root = lane_root / f"s{scenario_index}"
                sc_root.mkdir()
                sc_home = sc_root / "h"
                shutil.copytree(lane_home, sc_home)
                sc_exe = sc_home / exe_path.relative_to(lane_home)
                sc_rdv = root / f"r{lane_index}{scenario_index}"
                sc_rdv.mkdir(mode=0o700)
                outcome = _run_scenario(
                    name=name, scene=scene, tamper=tamper, lifts=lifts,
                    host=host, wrapper=wrapper, worker=worker, manifest=manifest,
                    exe_path=sc_exe, home=sc_home, rdv=sc_rdv, scenario_root=sc_root,
                    module_protocol=module_protocol,
                )
                lane_results.append((name, outcome))
            return lane_results

        with ThreadPoolExecutor(max_workers=lane_count) as pool:
            for lane_entries in pool.map(run_lane, range(lane_count)):
                for name, outcome in lane_entries:
                    results[name] = outcome

    problems = []
    for name, *_ in SCENARIOS:
        evidence, summary, scenario_problems = results[name]
        print(evidence)
        if summary is not None:
            print(name, "summary", json.dumps(summary, sort_keys=True))
        problems += scenario_problems
    assert not problems, "\n".join(problems)
    print("hades2_outcome_recovery_ok", json.dumps([name for name, *_ in SCENARIOS]))
