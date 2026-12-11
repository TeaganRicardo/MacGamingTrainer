"""Exercise Dead Cells' launch-owned lifecycle and repeated player actions through the Host."""

from __future__ import annotations

import json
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
import time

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
cleared = {
    "lifeLock": False, "stopGameTime": False, "gameSpeed": 1,
    "invincible": False, "unlimitedJumps": False, "noMalaise": False,
}
mode = os.environ["MGT_DEADCELLS_FIXTURE_MODE"]
scroll_count = 0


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
        "false", "-,TheBadSeed", "-", "2:QuickSword:2:-:-", "-", "-", "-", "-", "-", "false",
    ]
    observed, _, _ = _observation(receipt)
    return ScopedReply(
        {"live": {"phase": "ready", "pid": pid, **observed}, "connected": True},
        {"kind": "process", "pid": pid},
    )


class LifecycleFixture(DeadCellsAdapter):
    def dispatch(self, command, params, request_id):
        if command == "live_launch":
            (home / "native.pid").write_text(str(pid), encoding="ascii")
            return ScopedReply(
                {"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False},
                {"kind": "independent"},
            )
        if command == "live_disable":
            if mode == "unknown":
                raise AdapterError("outcome_unknown", "deadcells.live.unknownOutcome")
            effects.update(cleared)
        elif command == "live_add_scroll":
            global scroll_count
            scroll_count += 1
            trace = home / "scroll-requests.jsonl"
            with trace.open("a", encoding="ascii") as stream:
                stream.write(json.dumps({"id": request_id, "params": params}) + "\n")
            # Hold the first receipt until the player has queued the burst.
            if scroll_count == 1:
                release = home / "release-scroll"
                deadline = time.monotonic() + 8
                while not release.exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                assert release.exists(), "Host fixture did not release the first scroll receipt"
                if mode == "scroll-unknown":
                    raise AdapterError("outcome_unknown", "deadcells.live.unknownOutcome")
        elif command == "live_set":
            with (home / "set-requests.jsonl").open("a", encoding="ascii") as stream:
                stream.write(json.dumps(params) + "\n")
            effects[params["field"]] = params["value"]
        elif command == "live_state" and (home / "miss-one-status").exists():
            (home / "miss-one-status").unlink()
            return ScopedReply(
                {"live": {"phase": "stale", "pid": pid, "runId": 12, "rows": []}, "connected": True},
                {"kind": "process", "pid": pid},
            )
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
    let file = home.appendingPathComponent("native.pid")
    let identifier = (try? String(contentsOf: file, encoding: .ascii)).flatMap(Int32.init)
    return TrainerTargetObservation(isRunning: identifier != nil, launchGeneration: 0, processIdentifier: identifier)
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
let liveToggles = [("invincibility", "invincible"), ("unlimitedJumps", "unlimitedJumps"), ("noMalaise", "noMalaise")]
wait("backend should be available") { model.hostActionsEnabled }
precondition(!monitor.isRunning && !model.connected)
for (feature, _) in liveToggles {
    precondition(model.liveToggleUnavailableReason(feature) == nil)
    precondition(!model.liveTogglePresentation(feature).canActivate)
    precondition(model.liveTogglePresentation(feature).canEditDesired)
}
context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
wait("the Host should admit the launch-owned process and read one ready state") { model.liveReady }
precondition(monitor.targetObservation.processIdentifier == 1234)
precondition(requests().first == "live_launch" && requests().contains("live_state"))
precondition(model.infiniteHealthEnabled && model.freezeTimerPresentation.active && model.gameSpeed == 0.25)

try Data().write(to: home.appendingPathComponent("miss-one-status"))
model.refreshFromHost()
wait("a missed read reports delayed status") {
    !model.busy && model.hostCurrentIssues.first?.text.key == "deadcells.live.observationDelayed"
}
precondition(model.liveReady && model.infiniteHealthEnabled && model.freezeTimerPresentation.active && model.gameSpeed == 0.25)
model.refreshFromHost()
wait("a complete read clears the delayed status") { !model.busy && model.hostCurrentIssues.isEmpty }
precondition(model.liveReady && model.infiniteHealthEnabled && model.freezeTimerPresentation.active && model.gameSpeed == 0.25)

let mode = env["MGT_DEADCELLS_FIXTURE_MODE"]!
if mode != "unknown" {
    precondition(model.runShortcutText("addScroll") == "⌃⌥O")
    precondition(model.canPerformRunAction("addScroll"))
    model.liveScrollStat = "brutality"
    model.performRunShortcut("addScroll")
    model.performRunShortcut("addScroll")
    model.liveScrollStat = "survival"
    model.performRunShortcut("addScroll")
    wait("one scroll should be active while later intents are queued") {
        model.busy && requests().filter { $0 == "live_add_scroll" }.count == 1
    }
    if mode == "scroll-replaced" {
        try "4321".write(to: home.appendingPathComponent("native.pid"), atomically: true, encoding: .ascii)
        monitor.refresh()
        precondition(!model.liveReady && monitor.targetObservation.processIdentifier == 4321)
    }
    try Data().write(to: home.appendingPathComponent("release-scroll"))
    wait("the scroll request lane should settle") { !model.busy }
    if mode == "scroll-unknown" {
        precondition(model.backendStatus.requiresTargetRestart && !model.liveReady)
    } else if mode == "clean" {
        precondition(model.liveReady && requests().filter { $0 == "live_add_scroll" }.count == 3)
    }
}

if mode == "clean" || mode == "unknown" {
    model.disconnectFromHost()
    if mode == "unknown" {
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

        // Read the real fixture receipt, then turn on the three live-only controls.
        for (feature, field) in liveToggles {
            precondition(model.liveTogglePresentation(feature).canActivate)
            precondition(model.live?.flag(field) == false)
            model.toggleLiveFeature(feature)
            precondition(!model.liveTogglePresentation(feature).active, "an unacknowledged toggle looked active")
            wait("the fixture should acknowledge " + field) {
                !model.busy && model.live?.flag(field) == true && model.liveTogglePresentation(feature).active
            }
        }
        precondition(model.live?.hasActiveEffects == true && model.live?.effectsCleared == false)
        model.disableAll()
        wait("Disable All should reset all three live-only toggles and leave the game connected") {
            !model.busy && model.liveReady && model.live?.effectsCleared == true && liveToggles.allSatisfy { pair in
                model.live?.flag(pair.1) == false && !model.liveTogglePresentation(pair.0).active
            }
        }

        model.setInfiniteHealth(true)
        wait("the fixture should acknowledge Life Lock") { !model.busy && model.infiniteHealthEnabled }
    }
}

context.beginTermination()
var terminated = false
context.prepareForTermination { terminated = true }
wait("trainer shutdown should finish after the owned worker settles") { terminated }
let expected: [String]
switch mode {
case "unknown":
    expected = ["live_launch", "live_disable"]
case "clean":
    expected = ["live_launch", "live_add_scroll", "live_add_scroll", "live_add_scroll",
                "live_disable", "live_set", "live_set", "live_set", "live_disable", "live_set", "live_disable"]
default:
    expected = ["live_launch", "live_add_scroll"]
}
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
        for mode in ("clean", "unknown", "scroll-unknown", "scroll-replaced"):
            home = temp / mode
            home.mkdir()
            result = launch_fixture(
                [str(binary), FixtureWorker(sys.executable), str(worker)],
                journey=f"deadcells.live_lifecycle.{mode}",
                provisional=True,
                diagnostics=[
                    home / "host.log", home / "live-requests.log", home / "scroll-requests.jsonl",
                    home / "set-requests.jsonl",
                ],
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
            if mode == "clean":
                sets = [
                    json.loads(row) for row in (home / "set-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                assert sets == [
                    {"field": field, "value": True} for field in ("invincible", "unlimitedJumps", "noMalaise", "lifeLock")
                ], sets
            if mode != "unknown":
                records = [
                    json.loads(row) for row in (home / "scroll-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                stats = ["brutality", "brutality", "survival"] if mode == "clean" else ["brutality"]
                assert [record["params"] for record in records] == [{"runId": 12, "stat": stat} for stat in stats], (
                    records
                )
                assert len({record["id"] for record in records}) == len(stats), records
    print("deadcells_live_lifecycle_test_ok")


if __name__ == "__main__":
    main()
