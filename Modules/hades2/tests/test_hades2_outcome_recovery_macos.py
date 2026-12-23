# mgt-test: macos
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
keeps the restart required. In every case the game ran the command exactly once.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path[:0] = [str(HERE), str(ROOT / "Tools"), str(ROOT / "tests")]

import test_hades2_direct_session_macos as direct  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from manifest_contract import HOST_PROTOCOL_VERSION  # noqa: E402
from swift_fixture_layout import main_actor_entrypoint, portable_runtime_core_module  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402

COMMAND = "open_sell_traits"

# (name, fixture scene, journal field the wrapper changes before the restarted worker reads it, lifts)
SCENARIOS = [
    ("proven", "kill-producer-once", "", True),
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
    row, = [row for row in document["requests"] if row["outcome"] == "unknown"]
    if tamper == "requestId":
        row["requestId"] = "another-request"
    else:
        value = int(row["ownedMailbox"][tamper])
        row["ownedMailbox"][tamper] = str(value + 1 if value < 2**64 - 1 else value - 1)
    journal.write_text(json.dumps(document), encoding="utf-8")

worker = subprocess.Popen(sys.argv[1:])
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
status = worker.wait()
os._exit(128 - status if status < 0 else status)
"""

HOST = r"""
let args = CommandLine.arguments
precondition(args.count == 10, "host python wrapper worker manifest hostProtocol moduleProtocol gameDir gamePID scene")
let gameDirectory = URL(fileURLWithPath: args[7], isDirectory: true)
let gamePID: Int? = Int(args[8])
let scene = args[9]
func note(_ text: String) {
    print("host \(text)")
    fflush(stdout)
}
func spin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    return done()
}
final class Outcome {
    let command: String
    var started = false
    var completed = false
    var ok = false
    var code: String?
    var unknown = false
    var result: [String: Any]?
    init(_ command: String) { self.command = command }
    var row: [String: Any] {
        ["command": command, "started": started, "completed": completed, "ok": ok, "code": code ?? "none",
         "unknown": unknown, "status": result?["status"] as? String ?? "none"]
    }
}

let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-u", args[2], args[3]])
let session = TrainerBackendSession(client: BackendClient(process: process))
var recoveryLogs: [String] = []
try session.start(
    descriptor: GameModuleDescriptor(id: "hades2", expectedHostProtocolVersion: Int(args[5])!,
                                     expectedModuleProtocolVersion: Int(args[6])!),
    recoversLostOutcomes: true,
    backendScriptURL: URL(fileURLWithPath: args[4]),
    applyPayload: { _ in },
    resetGameState: {},
    log: { text in
        if text.hasPrefix("Outcome recovery") { recoveryLogs.append(text) }
        note("log \(text)")
    },
    backendLog: { note("backend \($0)") },
    targetPresence: { (running: true, pid: gamePID) }
)
func issue(_ command: String, _ params: [String: Any] = [:], timeout: TimeInterval, trusted: Bool,
           wait: TimeInterval) -> Outcome {
    let outcome = Outcome(command)
    session.send(command, params: params, operation: command, timeout: timeout, requiresTrustedTarget: trusted,
        started: { outcome.started = true },
        reply: { reply in
            outcome.ok = reply.success
            outcome.code = reply.failure?.code
            outcome.unknown = reply.failure?.outcomeUnknown ?? false
            outcome.result = reply.success ? reply.result : reply.state
        },
        failed: { failure in
            if outcome.code == nil { outcome.code = failure.code }
            outcome.unknown = outcome.unknown || failure.outcomeUnknown
        },
        completion: { _ in outcome.completed = true })
    _ = spin(wait, until: { outcome.completed })
    note("completed \(outcome.row)")
    return outcome
}

let connect = issue("connect", ["probeRuntime": true], timeout: 90, trusted: true, wait: 100)
let ready = issue("status", timeout: 30, trusted: true, wait: 35)
if !connect.ok || !ready.ok {
    note("the game did not connect")
    exit(3)
}

// The game SIGKILLs the worker while it runs this command, then finishes it.
try Data(scene.utf8).write(to: gameDirectory.appendingPathComponent("scene.txt"))
let lost = issue(COMMAND, [:], timeout: 6, trusted: true, wait: 10)
let recovered = spin(60, until: {
    !recoveryLogs.isEmpty && session.currentStatus.backendAvailable && !session.currentStatus.busy
})
let afterRecovery = session.currentStatus
note("recovery \(recoveryLogs) status=\(afterRecovery)")

let followConnect = issue("connect", ["probeRuntime": true], timeout: 90, trusted: true, wait: 100)
let followStatus = issue("status", timeout: 30, trusted: true, wait: 35)
let scan = issue("scan", timeout: 40, trusted: false, wait: 45)

let summary: [String: Any] = [
    "lost": lost.row,
    "recovered": recovered,
    "recoveryLogs": recoveryLogs,
    "requiresTargetRestart": afterRecovery.requiresTargetRestart,
    "errorCode": afterRecovery.errorCode ?? "none",
    "followConnect": followConnect.row,
    "followStatus": followStatus.row,
    "scan": scan.row,
]
let encoded = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
print("OUTCOME_RECOVERY_SUMMARY " + String(decoding: encoded, as: UTF8.self))
session.beginTermination()
session.stop()
_ = spin(5, until: { !session.isStarted })
print("hades2_outcome_recovery_fixture_done")
""".replace("COMMAND", json.dumps(COMMAND))


def check(name: str, lifts: bool, summary: dict, evals: list[str]) -> list[str]:
    problems = []
    lost = summary["lost"]
    if not lost["started"] or lost["ok"] or not lost["unknown"]:
        problems.append(f"the lost command was not reported unknown: {lost}")
    ran = [line for line in evals if line.startswith(f"mutation={COMMAND} ")]
    if len(ran) != 1:
        problems.append(f"the game ran the command {len(ran)} times: {ran}")
    if not summary["recovered"] or len(summary["recoveryLogs"]) != 1:
        problems.append(f"the Host did not settle one recovery: {summary['recoveryLogs']}")
    proved = any("proved request" in line for line in summary["recoveryLogs"])
    follow_connect, follow_status, scan = summary["followConnect"], summary["followStatus"], summary["scan"]
    if lifts:
        if not proved or summary["requiresTargetRestart"] or summary["errorCode"] != "none":
            problems.append(f"a proven receipt did not lift the fence: {summary}")
        if not follow_connect["ok"] or not follow_status["ok"] or follow_status["status"] != "ready":
            problems.append(f"the game did not reconnect without a restart: {follow_connect} {follow_status}")
    else:
        if proved or not summary["requiresTargetRestart"] or summary["errorCode"] != "outcome_unknown":
            problems.append(f"an unproven outcome lifted the fence: {summary}")
        for refused in (follow_connect, follow_status):
            if refused["started"] or refused["ok"]:
                problems.append(f"trusted work crossed an unproven outcome: {refused}")
        if not scan["ok"] or scan["status"] != "restart_required":
            problems.append(f"the worker did not report a required restart: {scan}")
    return [f"{name}: {problem}" for problem in problems]


def main() -> None:
    module_protocol = json.loads((direct.MODULE / "module.json").read_text(encoding="utf-8"))["protocolVersion"]
    with tempfile.TemporaryDirectory(prefix="h2r-", dir="/tmp") as tmp:
        root = Path(tmp).resolve()
        cfg = direct._compile_fixture(root)
        home = Path(cfg["home"])
        worker = Path(cfg["worker"])
        manifest = Path(cfg["manifest"])
        rdv = root / "rdv"
        with direct.WorkerClient(worker, manifest, home, rdv, root / "ipc-prepare") as client:
            row, _ = client.call("prepare")
            assert row["ok"] is True, row

        host = root / "host"
        source = root / "main.swift"
        source.write_text("import Foundation\n" + main_actor_entrypoint(HOST), encoding="utf-8")
        build_offline_fixture(
            "hades2_outcome_recovery", modules=[portable_runtime_core_module(ROOT)],
            harness_sources=[source], output=host,
        )
        wrapper = root / "wrapper.py"
        wrapper.write_text(WRAPPER, encoding="utf-8")

        problems = []
        for name, scene, tamper, lifts in SCENARIOS:
            with direct.TargetAppRun(Path(cfg["exe_path"]), root / f"run-{name}", initial_scene="ready") as game:
                result = launch_fixture(
                    [
                        str(host), sys.executable, str(wrapper), str(worker), str(manifest),
                        str(HOST_PROTOCOL_VERSION), str(module_protocol), str(game.workdir), str(game.pid), scene,
                    ],
                    journey="hades2.outcome_recovery",
                    provisional=True,
                    cwd=str(root),
                    env={
                        **os.environ,
                        "HOME": str(home),
                        "MGT_MAILBOX_RENDEZVOUS_DIR": str(rdv),
                        "MGT_FIXTURE_WORKER_PID": str(game.workdir / "worker.pid"),
                        "MGT_FIXTURE_WORKER_STARTS": str(root / f"starts-{name}"),
                        "MGT_FIXTURE_TAMPER": tamper,
                    },
                    text=True,
                    capture_output=True,
                )
                evals = game.eval_lines()
            lines = (result.stdout or "").splitlines()
            evidence = "\n".join([
                f"--- {name} host ---", *[line for line in lines if " backend " not in line],
                "--- game eval.log ---", *evals,
                "--- host stderr tail ---", (result.stderr or "")[-2000:],
            ])
            print(evidence)
            summary_line = next((line for line in lines if line.startswith("OUTCOME_RECOVERY_SUMMARY ")), None)
            if result.returncode != 0 or summary_line is None:
                problems.append(f"{name}: harness failed rc={result.returncode}")
                continue
            summary = json.loads(summary_line.split(" ", 1)[1])
            print(name, "summary", json.dumps(summary, sort_keys=True))
            problems += check(name, lifts, summary, evals)
        assert not problems, "\n".join(problems)
        print("hades2_outcome_recovery_ok", json.dumps([name for name, *_ in SCENARIOS]))


if __name__ == "__main__":
    main()
