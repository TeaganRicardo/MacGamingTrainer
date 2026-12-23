# mgt-test: macos
"""A status the game has claimed and is still running, after a delayed request delivery (#2085).

The production Host (TrainerBackendSession -> BackendClient -> BackendProcess) starts its deadline
when it dispatches a request and sends that deadline with the request. A test-only relay sits
between the Host and the real Hades II worker and forwards every request line DELAY_SECONDS after
the Host wrote it. The owned fixture game claims the next status and keeps running it past the
Host's status deadline. An unrelated scan is queued in the Host behind that status.

The safe outcome: the worker, not the Host deadline, settles the status as unknown before that
deadline; the Host does not stop the worker; the queued scan is dispatched and answered; the game
ran the claimed command exactly once and nothing ran on it afterwards.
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

DELAY_SECONDS = 2.5

# Test-only stdin relay. The worker checks that its parent is the Host named in
# session.json; the relay is its parent here, so it names itself. Replies and
# stderr pass straight through on inherited descriptors.
RELAY = r"""
import json, os, queue, signal, subprocess, sys, threading, time
from pathlib import Path

delay = float(os.environ["MGT_DELIVERY_DELAY_SECONDS"])
log_path = Path(os.environ["MGT_DELIVERY_DELAY_LOG"])
lock = threading.Lock()


def note(text):
    with lock, log_path.open("a", encoding="utf-8") as log:
        log.write(f"relay {time.time():.3f} pid={os.getpid()} {text}\n")


def describe(line):
    try:
        row = json.loads(line)
        return f"id={row.get('id')} command={row.get('command')}"
    except ValueError:
        return f"bytes={len(line)}"


session = Path(os.environ["MGT_JSONL_SESSION_V1"]) / "session.json"
config = json.loads(session.read_text(encoding="utf-8"))
config["hostPID"] = os.getpid()
staged = session.with_name(".session.json.relay")
staged.write_text(json.dumps(config), encoding="utf-8")
os.chmod(staged, 0o600)
os.replace(staged, session)

worker = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, bufsize=0)
note(f"started worker={worker.pid} delay={delay}")


def stop(signum, _frame):
    note(f"signal={signum} received; stopping worker")
    if worker.poll() is None:
        worker.send_signal(signal.SIGTERM)
        try:
            worker.wait(1.0)
        except subprocess.TimeoutExpired:
            worker.kill()
            worker.wait()
    note(f"worker exited status={worker.returncode}")
    os._exit(143)


signal.signal(signal.SIGTERM, stop)
pending = queue.Queue()


def forward():
    while True:
        item = pending.get()
        if item is None:
            break
        arrived, line = item
        time.sleep(max(0.0, arrived + delay - time.monotonic()))
        note(f"forward {describe(line)}")
        try:
            worker.stdin.write(line)
        except OSError:
            break
    try:
        worker.stdin.close()
    except OSError:
        pass


threading.Thread(target=forward, daemon=True).start()
while True:
    line = sys.stdin.buffer.readline()
    if not line:
        break
    note(f"received {describe(line)}")
    pending.put((time.monotonic(), line))
note("stdin closed")
pending.put(None)
status = worker.wait()
note(f"worker exited status={status}")
sys.exit(0)
"""

HOST = r"""
let args = CommandLine.arguments
precondition(args.count == 11, "host python relay worker manifest hostProtocol moduleProtocol gameDir gamePID statusTimeout scanTimeout")
let gameDirectory = URL(fileURLWithPath: args[7], isDirectory: true)
let gamePID: Int? = Int(args[8])
let statusTimeout = TimeInterval(args[9])!
let scanTimeout = TimeInterval(args[10])!
func now() -> Double { Date().timeIntervalSince1970 }
func note(_ text: String) {
    print("host \(String(format: "%.3f", now())) \(text)")
    fflush(stdout)
}
func spin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    return done()
}
final class Outcome {
    let command: String
    var dispatched: Double?
    var completed: Double?
    var source = "none"
    var code: String?
    var unknown = false
    var ok = false
    init(_ command: String) { self.command = command }
    func row(since origin: Double) -> [String: Any] {
        func relative(_ time: Double?) -> Any {
            guard let time = time else { return NSNull() }
            return time - origin
        }
        return ["command": command, "dispatched": relative(dispatched), "completed": relative(completed),
                "source": source, "code": code ?? "none", "unknown": unknown, "ok": ok]
    }
}

let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-u", args[2], args[3]])
let session = TrainerBackendSession(client: BackendClient(process: process))
var backendExits: [Double] = []
try session.start(
    descriptor: GameModuleDescriptor(id: "hades2", expectedHostProtocolVersion: Int(args[5])!,
                                     expectedModuleProtocolVersion: Int(args[6])!),
    backendScriptURL: URL(fileURLWithPath: args[4]),
    applyPayload: { _ in },
    resetGameState: {},
    log: { note("log \($0)") },
    backendLog: { text in
        if text.contains("Backend exited status=") { backendExits.append(now()) }
        note("backend \(text)")
    },
    targetPresence: { (running: true, pid: gamePID) }
)
func issue(_ command: String, _ params: [String: Any] = [:], timeout: TimeInterval, trusted: Bool) -> Outcome {
    let outcome = Outcome(command)
    session.send(command, params: params, operation: command, timeout: timeout, requiresTrustedTarget: trusted,
        started: {
            outcome.dispatched = now()
            note("dispatched \(command)")
        },
        reply: { reply in
            outcome.source = "worker"
            outcome.ok = reply.success
            outcome.code = reply.failure?.code
            outcome.unknown = reply.failure?.outcomeUnknown ?? false
        },
        failed: { failure in
            guard outcome.source == "none" else { return }
            outcome.source = "host"
            outcome.code = failure.code
            outcome.unknown = failure.outcomeUnknown
        },
        completion: { ok in
            outcome.completed = now()
            note("completed \(command) ok=\(ok) source=\(outcome.source) code=\(outcome.code ?? "none") unknown=\(outcome.unknown)")
        })
    return outcome
}

let connect = issue("connect", ["probeRuntime": true], timeout: 90, trusted: true)
if !spin(100, until: { connect.completed != nil }) || !connect.ok {
    note("connect did not succeed: \(connect.row(since: 0))")
    exit(3)
}
let warm = issue("status", timeout: statusTimeout, trusted: true)
if !spin(statusTimeout + 5, until: { warm.completed != nil }) || !warm.ok {
    note("warm status did not succeed: \(warm.row(since: 0))")
    exit(3)
}

// The game claims the next status and keeps running it past the Host deadline.
try Data("hang-once".utf8).write(to: gameDirectory.appendingPathComponent("scene.txt"))
let origin = now()
note("scenario start")
let first = issue("status", timeout: statusTimeout, trusted: true)
let second = issue("scan", timeout: scanTimeout, trusted: false)
note("scan queued behind status: \(second.dispatched == nil)")
_ = spin(statusTimeout + 15, until: { first.completed != nil && second.completed != nil })

// Let the game finish the claimed command, then ask again: nothing may run it a second time.
let eval = gameDirectory.appendingPathComponent("eval.log")
_ = spin(45, until: { ((try? String(contentsOf: eval, encoding: .utf8)) ?? "").contains("mode=hang-once ") })
_ = spin(1, until: { false })
// The Host logs a worker exit only after the process has gone, well after it
// fails the requests it stopped. Count exits once the claimed command is over.
let exitsDuringScenario = backendExits.count
let followStatus = issue("status", timeout: statusTimeout, trusted: true)
_ = spin(statusTimeout + 5, until: { followStatus.completed != nil })
let followScan = issue("scan", timeout: scanTimeout, trusted: false)
_ = spin(scanTimeout + 5, until: { followScan.completed != nil })

let summary: [String: Any] = [
    "delaySeconds": Double(ProcessInfo.processInfo.environment["MGT_DELIVERY_DELAY_SECONDS"] ?? "") ?? -1,
    "statusTimeout": statusTimeout,
    "origin": origin,
    "first": first.row(since: origin),
    "second": second.row(since: origin),
    "followStatus": followStatus.row(since: origin),
    "followScan": followScan.row(since: origin),
    "backendExitsDuringScenario": exitsDuringScenario,
    "backendExits": backendExits.map { $0 - origin },
]
let encoded = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
print("DELIVERY_DELAY_SUMMARY " + String(decoding: encoded, as: UTF8.self))
note("stopping")
session.beginTermination()
session.stop()
_ = spin(5, until: { !session.isStarted })
print("hades2_host_delivery_delay_fixture_done")
"""


def main() -> None:
    commands = {
        row["name"]: row["timeoutSeconds"]
        for row in json.loads((direct.MODULE / "commands.json").read_text(encoding="utf-8"))
    }
    module_protocol = json.loads((direct.MODULE / "module.json").read_text(encoding="utf-8"))["protocolVersion"]
    with tempfile.TemporaryDirectory(prefix="h2d-", dir="/tmp") as tmp:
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
            "hades2_host_delivery_delay", modules=[portable_runtime_core_module(ROOT)],
            harness_sources=[source], output=host,
        )
        relay = root / "relay.py"
        relay.write_text(RELAY, encoding="utf-8")
        relay_log = root / "relay.log"

        with direct.TargetAppRun(Path(cfg["exe_path"]), root / "run", initial_scene="ready") as game:
            result = launch_fixture(
                [
                    str(host), sys.executable, str(relay), str(worker), str(manifest),
                    str(HOST_PROTOCOL_VERSION), str(module_protocol), str(game.workdir), str(game.pid),
                    str(commands["status"]), str(commands["scan"]),
                ],
                journey="hades2.host_delivery_delay",
                provisional=True,
                cwd=str(root),
                env={
                    **os.environ,
                    "HOME": str(home),
                    "MGT_MAILBOX_RENDEZVOUS_DIR": str(rdv),
                    "MGT_DELIVERY_DELAY_SECONDS": str(DELAY_SECONDS),
                    "MGT_DELIVERY_DELAY_LOG": str(relay_log),
                },
                text=True,
                capture_output=True,
            )
            evals = game.eval_lines()

        host_lines = (result.stdout or "").splitlines()
        relay_lines = relay_log.read_text(encoding="utf-8").splitlines() if relay_log.exists() else []
        timeline = [
            line for line in host_lines
            if line.startswith("host ") and " backend " not in line or "Backend exited" in line
        ]
        evidence = "\n".join([
            "--- host timeline ---", *timeline,
            "--- relay ---", *relay_lines,
            "--- game eval.log ---", *evals,
            "--- host stderr tail ---", (result.stderr or "")[-3000:],
        ])
        print(evidence)
        summary_line = next((line for line in host_lines if line.startswith("DELIVERY_DELAY_SUMMARY ")), None)
        assert result.returncode == 0 and summary_line is not None, f"harness failed rc={result.returncode}\n{evidence}"
        summary = json.loads(summary_line.split(" ", 1)[1])
        print("summary", json.dumps(summary, sort_keys=True))

        first, second = summary["first"], summary["second"]
        claims = [index for index, line in enumerate(evals) if "mode=claim-hang-once " in line]
        after_claim = evals[claims[0] + 1:] if claims else []
        replays = [line for line in after_claim if "mode=hang-once " not in line]
        problems = []
        if first["source"] != "worker" or first["code"] == "backend_timeout":
            problems.append(f"claimed status was settled by the Host deadline, not the worker: {first}")
        elif not first["unknown"] or first["completed"] >= summary["statusTimeout"]:
            problems.append(f"the worker did not report the claimed status as unknown before the Host deadline: {first}")
        if summary["backendExitsDuringScenario"]:
            problems.append(f"the Host stopped the worker: exits at {summary['backendExits']} s after dispatch")
        if second["source"] != "worker" or not second["ok"]:
            problems.append(f"the unrelated queued scan was dropped or failed: {second}")
        if summary["followStatus"]["ok"]:
            problems.append(f"a status ran on the game after the unknown outcome: {summary['followStatus']}")
        if len(claims) != 1:
            problems.append(f"the game claimed the hanging status {len(claims)} times")
        if replays:
            problems.append(f"commands ran on the game after the unknown status: {replays}")
        assert not problems, "\n".join(problems)
        margin = summary["statusTimeout"] - first["completed"]
        print("hades2_host_delivery_delay_ok", json.dumps({"first": first, "second": second,
                                                           "hostDeadlineMarginSeconds": margin}, sort_keys=True))


if __name__ == "__main__":
    main()
