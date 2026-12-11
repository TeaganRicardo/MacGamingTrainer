"""The normal Host admits a launch receipt, then detaches only after native reset."""

from __future__ import annotations

import os
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test, main_actor_entrypoint  # noqa: E402


WORKER = r"""
import json
import os
from pathlib import Path
import sys

root = Path(os.environ["MGT_DEADCELLS_FIXTURE_REPO"])
sys.path.insert(0, str(root / "Backend"))
from core.adapter import AdapterError, GameAdapterContext
from core.module_manifest import GameModuleManifest
from core.protocol import JsonlRequestRouter
from core.reply_target import ScopedReply
from games.deadcells.adapter import DeadCellsAdapter
from games.deadcells.runtime.fields import FIELDS
from games.deadcells.runtime.session import _observation

home = Path.home()
pid = 1234
effects = {"lifeLock": True, "stopGameTime": True, "gameSpeed": 0.25}
cleared = {"lifeLock": False, "stopGameTime": False, "gameSpeed": 1}
unknown = os.environ["MGT_DEADCELLS_FIXTURE_MODE"] == "unknown"


def ready():
    # Use the historic gameplay asset's receipt format, not a second frontend wire model.
    rows = [
        "-" if field.name == "heroInfection" else
        str(effects[field.name]).lower() if field.name in effects else
        "false" if field.kind == "boolean" else "7"
        for field in FIELDS
    ]
    receipt = [
        "2", "12", *rows, "-", "0", "-", "-", "PrisonStart", "35", "23", "43",
        "false", "-,TheBadSeed", "-", "2:QuickSword:2:-:-", "-", "-", "-", "-", "-",
    ]
    observed, _, _ = _observation(receipt)
    return ScopedReply(
        {"live": {"phase": "ready", "pid": pid, **observed}, "connected": True},
        {"kind": "process", "pid": pid},
    )


class LifecycleFixture(DeadCellsAdapter):
    def dispatch(self, command, params, request_id):
        if command == "live_launch":
            (home / "native.pid").touch()
            return ScopedReply(
                {"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False},
                {"kind": "independent"},
            )
        if command == "live_disable":
            if unknown:
                raise AdapterError("outcome_unknown", "deadcells.live.unknownOutcome")
            effects.update(cleared)
        elif command == "live_set":
            effects[params["field"]] = params["value"]
        elif command != "live_state":
            return super().dispatch(command, params, request_id)
        return ready()


manifest = GameModuleManifest.load(root / "Modules/deadcells/module.json", layout="source")
router = JsonlRequestRouter(LifecycleFixture(GameAdapterContext.from_manifest(manifest)),
                            save_data_root=home / "fixture-backup", target_running_probe=lambda: False)
for line in sys.stdin:
    request = json.loads(line)
    if request["command"].startswith("live_"):
        with (home / "live-requests.log").open("a", encoding="ascii") as trace:
            trace.write(request["command"] + "\n")
    print(router.handle_encoded(request), flush=True)
"""


JOURNEY = r"""
func wait(_ predicateDescription: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition(), predicateDescription)
}

let env = ProcessInfo.processInfo.environment
let home = URL(fileURLWithPath: env["HOME"]!)
let trace = home.appendingPathComponent("live-requests.log")
func requests() -> [String] {
    ((try? String(contentsOf: trace, encoding: .ascii)) ?? "").split(separator: "\n").map(String.init)
}
NSApplication.shared.setActivationPolicy(.accessory)
let monitor = TrainerTargetProcessMonitor(snapshot: {
    // An unbundled executable publishes no NSWorkspace launch notice. Only
    // a Host presence refresh can read this later process observation.
    let started = FileManager.default.fileExists(atPath: home.appendingPathComponent("native.pid").path)
    return TrainerTargetObservation(isRunning: started, launchGeneration: 0, processIdentifier: started ? 1234 : nil)
})
let session = TrainerBackendSession(client: BackendClient(
    process: BackendProcess(executableURL: URL(fileURLWithPath: CommandLine.arguments[1]), argumentsPrefix: ["-u"])
))
let context = TrainerGameContext<DeadCellsGameModule>(
    session: session, backendScriptURL: URL(fileURLWithPath: CommandLine.arguments[2]),
    logSink: TrainerLogSink(url: home.appendingPathComponent("host.log")),
    targetMonitor: monitor, makeModel: { DeadCellsModel(services: $0, defaults: InMemoryDefaults()) }
)
let model = context.model
wait("backend should be available") { model.hostActionsEnabled }
precondition(!monitor.isRunning && !model.connected)
context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
wait("the Host should admit the launch-owned process and read one ready state") { model.liveReady }
precondition(monitor.targetObservation.processIdentifier == 1234)
precondition(requests().first == "live_launch" && requests().contains("live_state"))
precondition(model.infiniteHealthEnabled && model.freezeTimerPresentation.active && model.gameSpeed == 0.25)

let unknown = env["MGT_DEADCELLS_FIXTURE_MODE"] == "unknown"
model.disconnectFromHost()
if unknown {
    wait("an unknown reset must close the target trust gate") {
        model.backendStatus.requiresTargetRestart && !model.busy
    }
    precondition(!model.liveReady)
} else {
    wait("disconnect must settle after a real clear receipt") { !model.liveReady && !model.busy }
    precondition(model.live?.effectsCleared == true)
    let reads = requests()
    model.refreshFromHost()
    wait("detached refresh should finish without reconnecting") { !model.busy }
    precondition(requests() == reads && !model.liveReady)
    model.connectFromHost(reason: .manual)
    wait("manual reconnect should observe, not reapply, effects") { model.liveReady && !model.busy }
    precondition(model.live?.effectsCleared == true && requests().last == "live_state")
    model.setInfiniteHealth(true)
    wait("the fixture should acknowledge Life Lock") { !model.busy && model.infiniteHealthEnabled }
}

context.beginTermination()
var terminated = false
context.prepareForTermination { terminated = true }
wait("trainer shutdown should finish after the owned worker settles") { terminated }
let expected = unknown
    ? ["live_launch", "live_disable"]
    : ["live_launch", "live_disable", "live_set", "live_disable"]
precondition(requests().filter { $0 != "live_state" } == expected, "unexpected game mutations: \(requests())")
print("deadcells_live_lifecycle_fixture_ok")
"""


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-lifecycle-") as directory:
        temp = Path(directory).resolve()
        harness = temp / "Harness.swift"
        worker = temp / "worker.py"
        binary = temp / "deadcells-lifecycle"
        harness.write_text("import AppKit\nimport Foundation\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        worker.write_text(WORKER, encoding="utf-8")
        compile_swift_test(
            games=("deadcells",),
            harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", harness],
            output=binary,
            cwd=temp,
        )
        for mode in ("clean", "unknown"):
            home = temp / mode
            home.mkdir()
            result = launch_fixture(
                [str(binary), FixtureWorker(sys.executable), str(worker)],
                journey=f"deadcells.live_lifecycle.{mode}",
                provisional=True,
                diagnostics=[home / "host.log", home / "live-requests.log"],
                cwd=temp,
                env={
                    **os.environ,
                    "HOME": str(home),
                    "CFFIXED_USER_HOME": str(home),
                    "TMPDIR": str(home),
                    "MGT_DEADCELLS_FIXTURE_MODE": mode,
                    "MGT_DEADCELLS_FIXTURE_REPO": str(ROOT),
                    "PYTHONDONTWRITEBYTECODE": "1",
                },
                text=True,
                capture_output=True,
            )
            log = home / "host.log"
            assert result.returncode == 0 and "deadcells_live_lifecycle_fixture_ok" in result.stdout, (
                mode,
                result.stdout,
                result.stderr,
                log.read_text(encoding="utf-8") if log.exists() else "",
            )
    print("deadcells_live_lifecycle_test_ok")


if __name__ == "__main__":
    main()
