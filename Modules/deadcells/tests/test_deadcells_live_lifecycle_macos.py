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

from fixtures.offline_contract import DEFAULTS  # noqa: E402
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test, main_actor_entrypoint  # noqa: E402


WORKER = r"""
import json
import os
from pathlib import Path
import sys
import time
from unittest.mock import patch

root = Path(os.environ["MGT_DEADCELLS_FIXTURE_REPO"])
sys.path.insert(0, str(root / "Backend"))
from core.adapter import AdapterError, GameAdapterContext
from core.module_manifest import GameModuleManifest
from core.protocol import JsonlRequestRouter
from core.reply_target import ScopedReply
from games.deadcells.adapter import DeadCellsAdapter
from games.deadcells.runtime.fields import FIELDS
from games.deadcells.runtime.session import _observation
sys.path.insert(0, str(root / "Modules/deadcells/tests"))
from deadcells_live_fixture import GameFixture
from deadcells_transitions_fixture import TransitionGame

home = Path.home()
pid = 1234
effects = {
    "lifeLock": True, "stopGameTime": True, "gameSpeed": 0.25, "movementSpeed": 1.75, "damageMultiplier": 2.5, "blueprintDropChance": 20,
    "cellsMultiplier": 4, "equipmentDropChance": 80, "extraFoodDropChance": 50, "extraGemDropChance": 0,
}
cleared = {
    "lifeLock": False, "stopGameTime": False, "gameSpeed": 1, "movementSpeed": 1, "damageMultiplier": 1, "blueprintDropChance": -1,
    "invincible": False, "unlimitedJumps": False, "noMalaise": False, "cellsMultiplier": 1,
    "extraJumps": 2, "extraJumpsOverridden": False,
    "equipmentDropChance": -1, "extraFoodDropChance": -1, "extraGemDropChance": -1,
}
mode = os.environ["MGT_DEADCELLS_FIXTURE_MODE"]
scroll_count = 0
collector_purchased = False
added = []


def native_fixture():
    return mode == "transitions" or mode.startswith(("held-", "restore-")) or (home / "process-exited").exists()


def ready(adapter):
    # Use the historic gameplay asset's receipt format, not a second frontend wire model.
    rows = [
        "-" if field.name == "heroInfection" else
        str(effects[field.name]).lower() if field.name in effects else
        "false" if field.kind == "boolean" else "7"
        for field in FIELDS
    ]
    token = (home / "equipment-token").read_text(encoding="ascii") if (home / "equipment-token").exists() else "2"
    current = ",".join(added) if token == "2" and added else "-"
    choices = ["FireDamage", "Pierce", "-"][len(added)] if token == "2" else "Pierce"
    collector = "-"
    if (home / "collector-open").exists():
        collector = "66,QuickSword,20,0,true,false" if collector_purchased else "66,QuickSword,20,3,false,true"
    receipt = [
        "2", "12", *rows, "-", "0", "-", "-", "PrisonStart", "35", "23", "43",
        "false", "-,TheBadSeed", "-", f"{token}:QuickSword:2:{current}:-:-:{choices}", "-", "-", "-", "3:Amulet:5:-:-:-:Pierce", "-", "false", collector, "-",
    ]
    observed, _, _ = _observation(receipt)
    return adapter._live_payload({"phase": "ready", "pid": pid, **observed})


class LifecycleFixture(DeadCellsAdapter):
    delayed_recheck = False

    def dispatch(self, command, params, request_id):
        # The frontend uses the Swift-only catalog; this Python fixture has no archive.
        if command == "item_description_catalog" and not params:
            return ScopedReply({"itemDescriptions": {}}, {"kind": "independent"})
        if native_fixture():
            # Replace only launch and the game process. The real adapter,
            # mailbox and readback verification run through the Host.
            if command == "live_launch":
                game_dir = home / "native-mailbox"
                game_dir.mkdir()
                game = TransitionGame(game_dir) if mode == "transitions" else GameFixture(game_dir)
                game.preferences["gameSpeed"] = "1"
                game.confirm_preferences = mode != "restore-mismatch"
                self.live.process = game
                self.live.directory = game_dir
                if mode.startswith("scroll-unknown"):
                    # Deliver the launch receipt before the Host can see this process.
                    game.pid = 4321
                    (home / "candidate.pid").write_text(str(game.pid), encoding="ascii")
                else:
                    (home / "native.pid").write_text(str(game.pid), encoding="ascii")
                with patch.object(self.live, "launch", return_value=self.live._waiting()), patch(
                    "games.deadcells.workshop.live_catalog.read_live_catalog", return_value=game.catalog if mode == "transitions" else {}
                ):
                    return super().dispatch(command, params, request_id)
            return super().dispatch(command, params, request_id)
        if command == "live_launch":
            (home / "native.pid").write_text(str(pid), encoding="ascii")
            return ScopedReply(
                {"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False},
                {"kind": "independent"},
            )
        if command == "live_disable":
            if mode == "disconnect-refused":
                raise AdapterError("action_unavailable", "deadcells.live.actionUnavailable")
            if mode in ("unknown", "disconnect-unknown"):
                raise AdapterError("outcome_unknown", "deadcells.live.unknownOutcome")
            effects.update(cleared)
        elif command == "live_add_scroll":
            global scroll_count
            scroll_count += 1
            trace = home / "scroll-requests.jsonl"
            with trace.open("a", encoding="ascii") as stream:
                stream.write(json.dumps({"id": request_id, "params": params}) + "\n")
            # Hold the receipt while the player tries to use more scrolls.
            if scroll_count == 1:
                release = home / "release-scroll"
                deadline = time.monotonic() + 8
                while not release.exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                assert release.exists(), "Host fixture did not release the first scroll receipt"
                if mode.startswith("scroll-unknown"):
                    raise AdapterError("outcome_unknown", "deadcells.live.unknownOutcome")
        elif command == "live_complete_collector":
            global collector_purchased
            assert not collector_purchased and (home / "collector-open").exists()
            assert params == {"runId": 12, "profileGeneration": 7, "menuID": 66, "id": "QuickSword"}
            collector_purchased = True
        elif command == "live_set":
            with (home / "set-requests.jsonl").open("a", encoding="ascii") as stream:
                stream.write(json.dumps(params) + "\n")
            effects[params["field"]] = params["value"]
            if params["field"] == "extraJumps":
                effects["extraJumpsOverridden"] = True
        elif command == "live_affix":
            expected = ["FireDamage", "Pierce"][len(added)]
            assert params == {"runId": 12, "action": "add", "slot": "weapon1", "token": 2, "id": expected}
            added.append(expected)
        elif command == "live_state" and params == {"readOnly": True}:
            if mode == "scroll-reused":
                if not self.delayed_recheck:
                    self.delayed_recheck = True
                    return ScopedReply(
                        {"live": {"phase": "stale", "pid": pid, "runId": 12, "rows": []}, "connected": True},
                        {"kind": "process", "pid": pid},
                    )
                return ScopedReply(
                    {"live": {"phase": "stopped", "rows": []}, "connected": False}, {"kind": "observation"}
                )
            if mode.startswith("disconnect-"):
                effects["extraJumps"] = 9
            else:
                effects["gameSpeed"] = 0.5
        elif command == "live_state" and (home / "restart-required").exists():
            raise AdapterError("restart_required", "deadcells.live.unknownOutcome")
        elif command == "live_state" and (home / "title-screen").exists():
            return ScopedReply({"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False},
                               {"kind": "process", "pid": pid})
        elif command == "live_state" and (home / "miss-one-status").exists():
            (home / "miss-one-status").unlink()
            return ScopedReply(
                {"live": {"phase": "stale", "pid": pid, "runId": 12, "rows": []}, "connected": True},
                {"kind": "process", "pid": pid},
            )
        elif command != "live_state":
            return super().dispatch(command, params, request_id)
        return ready(self)


manifest = GameModuleManifest.load(root / "Modules/deadcells/module.json", layout="source")
adapter = LifecycleFixture(GameAdapterContext.from_manifest(manifest))
adapter._live_catalog["items"] = {"QuickSword": {"id": "QuickSword", "title": "Quick Sword", "names": {}}}
adapter._live_catalog["affixes"] = {
    key: {"id": key, "title": key, "names": {"en": "Fixture " + key, "zh-CN": "测试 " + key}, "category": "common"}
    for key in ("FireDamage", "Pierce")
}
router = JsonlRequestRouter(adapter, save_data_root=home / "fixture-backup", target_running_probe=lambda: False)
for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "set_desired" and request["params"].get("value") == 2.75:
        # Lose a reply after the retiring worker has already accepted the edit.
        router.handle_encoded(request)
        with (home / "lost.log").open("a", encoding="ascii") as trace:
            trace.write("lost\n")
        os._exit(17)
    if request["command"] == "restore_desired":
        with (home / "restored.jsonl").open("a", encoding="ascii") as trace:
            trace.write(json.dumps(request["params"]) + "\n")
    if request["command"].startswith("live_"):
        with (home / "live-requests.log").open("a", encoding="ascii") as trace:
            suffix = ":readOnly" if request["params"] == {"readOnly": True} else ""
            trace.write(request["command"] + suffix + "\n")
    step = None
    if mode == "transitions" and request["command"] == "live_state" and (home / "advance").exists():
        step = (home / "advance").read_text(encoding="ascii")
        (home / "advance").unlink()
        adapter.live.process.advance(step)
    encoded = router.handle_encoded(request)
    if mode.startswith("disconnect-") and request["command"] == "live_disable":
        step = "disable"
    if step:
        # Hold an already encoded shipping reply, not a hand-authored model payload.
        (home / f"held-{step}").touch()
        deadline = time.monotonic() + 8
        while not (home / f"release-{step}").exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert (home / f"release-{step}").exists(), step
        if mode == "disconnect-eof":
            os._exit(17)
    if mode.startswith("held-") and request["command"] in ("disable_all", "load_profile"):
        desired = json.loads(encoded)["result"]["desired"]
        assert desired == adapter.desired and desired["infiniteHealth"] is False
        with (home / "committed.jsonl").open("a", encoding="ascii") as trace:
            trace.write(json.dumps(desired) + "\n")
        deadline = time.monotonic() + 8
        while not (home / "release-settings").exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert (home / "release-settings").exists()
    if native_fixture() and request["command"].startswith("live_") and adapter.live.process is not None:
        (home / "native-operations.json").write_text(json.dumps(adapter.live.process.operations), encoding="ascii")
        if (mode, request["command"]) in {
            ("restore-read-lost", "live_state"), ("restore-lost", "live_apply_preferences"),
        }:
            # Keep evidence that the worker did finish the command before
            # interruption. Neither reply reaches the Host.
            (home / "lost-receipt.json").write_text(encoded, encoding="utf-8")
            os._exit(17)
    print(encoded, flush=True)
"""


HOST_OBSERVATION_WORKER = r"""
# Handwritten Host replies for transitions and occupied admission; no game fixture.
import json
import os
from pathlib import Path
import sys
import time


def gear(slot, token, item):
    return {
        "slot": slot, "token": token, "itemId": item, "title": item, "names": {}, "level": 7,
        "quality": 1, "legendary": False, "canMakeLegendary": True, "ranged": False,
        "affixes": [], "inactiveAffixes": [],
    }


assert sys.flags.isolated and sys.flags.no_site
occupied = os.environ["MGT_DEADCELLS_FIXTURE_MODE"] == "occupied"
home = Path.home()
advance = home / "advance"
run, profile, gold = 12, 41, 7
both = ["IceShield", "Whip"]
choices = both
equipment = [gear("weapon1", 2, "QuickSword"), gear("backpack", 3, "BeginnerBow")]
running = False
for line in sys.stdin:
    request = json.loads(line)
    command = request["command"]
    step = None
    scope = {"kind": "independent"}
    if command.startswith("live_"):
        assert not occupied, f"Occupied ownership unexpectedly reached the worker: {command}"
        with (home / "live-requests.log").open("a") as trace:
            trace.write(command + "\n")
    if command in ("status", "core.save.apply_staged"):
        result = {}
    elif command == "item_description_catalog":
        result = {"itemDescriptions": {}}
    elif command == "live_launch":
        running = True
        (home / "native.pid").write_text("1234")
        result = {"connected": False, "live": {"phase": "waiting", "pid": 1234, "rows": []}}
    elif command in ("live_state", "live_set"):
        if command == "live_set":
            with (home / "set-requests.jsonl").open("a") as trace:
                trace.write(json.dumps(request["params"]) + "\n")
            gold = request["params"]["value"]
        elif advance.exists():
            step = advance.read_text()
            advance.unlink()
            if step == "discovery":
                choices = ["IceShield"]
            elif step == "slot":
                equipment[0] = gear("weapon1", 8, "IceShield")
            elif step == "profile":
                profile, choices = 42, ["Whip"]
            elif step == "run":
                run, gold, choices = 13, 11, both
                equipment = equipment[:1]
            elif step == "exit":
                running = False
        if running:
            scope = {"kind": "process", "pid": 1234}
            result = {"connected": True, "live": {
                "phase": "ready", "pid": 1234, "runId": run, "rows": [{"id": "money", "value": gold}],
                "permanentRunes": {"profileGeneration": profile, "grants": []},
                "blueprintDiscovery": {"choices": [{"id": key, "title": key} for key in choices]},
                "equipment": equipment,
            }}
        else:
            scope = {"kind": "observation"}
            result = {"connected": False, "live": {"phase": "stopped", "rows": []}}
    else:
        raise AssertionError(command)
    encoded = json.dumps({
        "type": "result", "id": request["id"], "protocolVersion": 6, "gameID": "deadcells",
        "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": True, "result": result, "targetScope": scope,
    })
    if step:
        # Freeze the reply before the Host queues an edit or changes selection.
        (home / f"held-{step}").touch()
        release = home / f"release-{step}"
        deadline = time.monotonic() + 8
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        assert release.exists(), step
    print(encoded, flush=True)
"""


JOURNEY = r"""
func wait(_ predicateDescription: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition(), predicateDescription)
}

let env = ProcessInfo.processInfo.environment
let mode = env["MGT_DEADCELLS_FIXTURE_MODE"]!
let home = URL(fileURLWithPath: env["HOME"]!)
let trace = home.appendingPathComponent("live-requests.log")
func requests() -> [String] {
    ((try? String(contentsOf: trace, encoding: .ascii)) ?? "").split(separator: "\n").map(String.init)
}
NSApplication.shared.setActivationPolicy(.accessory)
var missingSnapshots = 0
var launchGeneration: UInt = 0
let monitor = TrainerTargetProcessMonitor(snapshot: {
    // An unbundled executable publishes no NSWorkspace launch notice. Only
    // a Host presence refresh can read this later process observation.
    let file = home.appendingPathComponent("native.pid")
    let identifier = (try? String(contentsOf: file, encoding: .ascii)).flatMap(Int32.init)
    if identifier == nil { missingSnapshots += 1 }
    return TrainerTargetObservation(isRunning: identifier != nil, launchGeneration: launchGeneration, processIdentifier: identifier)
})
let client = BackendClient(
    process: BackendProcess(
        executableURL: URL(fileURLWithPath: CommandLine.arguments[1]),
        argumentsPrefix: ["host-transitions", "occupied"].contains(mode) ? ["-I", "-S", "-u"] : ["-u"]
    )
)
let session = mode == "occupied"
    ? TrainerBackendSession(client: client, acquireTargetOwnership: { .occupied(ownerPID: nil) })
    : TrainerBackendSession(client: client)
let context = TrainerGameContext<DeadCellsGameModule>(
    session: session, backendScriptURL: URL(fileURLWithPath: CommandLine.arguments[2]),
    logSink: TrainerLogSink(url: home.appendingPathComponent("host.log")),
    targetMonitor: monitor, makeModel: { DeadCellsModel(services: $0, defaults: InMemoryDefaults()) }
)
let model = context.model
func waitForLaunchAdmission() {
    // Observing an exit starts Core's staged-save check on the same worker.
    // Wait for the actual card, not just the disappearance of the PID.
    wait("Host finished exit work and enabled Launch") {
        !monitor.isRunning && !context.saveManager.busy && !model.busy
            && model.unavailableReason(.liveLaunch) == nil
            && context.connectionStatusCard(onLaunch: model.launchActionFromHost).primaryActionEnabled
    }
}
let liveToggles = [("invincibility", "invincible"), ("unlimitedJumps", "unlimitedJumps"), ("noMalaise", "noMalaise")]
wait("backend should be available") { model.hostActionsEnabled }
precondition(!monitor.isRunning && !model.connected && model.collectorUnavailable != nil)
if mode == "occupied" {
    let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
    precondition(!card.primaryActionEnabled && model.unavailableReason(.liveLaunch)?.key == "host.liveSession.occupied")
    card.performPrimaryAction()
    model.launchActionFromHost?()
    precondition(!model.busy && requests().isEmpty)
    context.beginTermination()
    context.prepareForTermination {}
    print("deadcells_live_lifecycle_fixture_ok")
    return
}
model.completeCollectorBlueprint()
for (feature, _) in liveToggles {
    precondition(model.liveToggleUnavailableReason(feature) == nil)
    precondition(!model.liveTogglePresentation(feature).canActivate)
    precondition(model.liveTogglePresentation(feature).canEditDesired)
}
if mode == "host-transitions" || mode == "transitions" {
    waitForLaunchAdmission()
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
    wait("the generated owner never became ready") { model.liveReady && !model.busy }
    func checkOwner(_ run: Int, _ profile: Int, _ gold: Double, _ choices: [String]) {
        precondition(model.live?.pid == 1234 && model.live?.runId == run)
        precondition(model.livePermanentRunes?.profileGeneration == profile && model.liveValue("money") == gold)
        precondition(model.liveDiscoveryChoices?.map(\.id) == choices)
    }
    func refresh(_ step: String, draft: Double? = nil) throws {
        let oldGold = model.liveValue("money")
        try step.write(to: home.appendingPathComponent("advance"), atomically: true, encoding: .ascii)
        model.refreshFromHost()
        wait("missing held read: \(step)") {
            model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("held-" + step).path)
        }
        if let draft {
            precondition(model.canKeepLiveDraft)
            model.commitValueEdit(.value("money", draft))
            precondition(model.liveValue("money") == oldGold, "draft replaced observation before receipt")
        }
        if step == "slot" { model.equipment.selectedEquipmentSlot = .backpack }
        try Data().write(to: home.appendingPathComponent("release-" + step))
        wait("read did not settle: \(step)") { !model.busy && (step != "slot" || model.liveValue("money") == 73) }
    }
    let owner = model.progressionOwner
    let original = model.selectedLiveEquipment!
    precondition(original.token == 2 && original.slot == "weapon1")
    checkOwner(12, 41, 7, ["IceShield", "Whip"])
    try refresh("discovery")
    checkOwner(12, 41, 7, ["IceShield"])
    try refresh("slot", draft: 73)
    checkOwner(12, 41, 73, ["IceShield"])
    precondition(model.progressionOwner == owner && model.equipment.selectedEquipmentSlot == .backpack)
    precondition(model.selectedLiveEquipment?.token == 3 && !model.liveEquipment.contains(original))
    model.equipment.selectedEquipmentSlot = .primary
    precondition(model.selectedLiveEquipment?.token == 8 && model.selectedLiveEquipment?.itemId == "IceShield")
    model.setLiveGearLevel(9, item: original)
    precondition(!model.busy, "retired slot action was admitted")
    model.equipment.selectedEquipmentSlot = .backpack
    try refresh("profile", draft: 74)
    checkOwner(12, 42, 73, ["Whip"])
    precondition(model.progressionOwner != owner && model.runGeneration == owner.run)
    precondition(model.equipment.selectedEquipmentSlot == .backpack)
    try refresh("run", draft: 75)
    checkOwner(13, 42, 11, ["IceShield", "Whip"])
    precondition(model.runGeneration != owner.run && model.equipment.selectedEquipmentSlot == .primary)
    precondition(model.liveEquipment.map(\.token) == [8] && model.selectedLiveEquipment?.token == 8)
    try refresh("exit", draft: 76)
    precondition(model.live == nil && !model.connected && model.equipment.selectedEquipmentSlot == nil)
    precondition(model.liveEquipment.isEmpty && model.liveDiscoveryChoices == nil)
    try FileManager.default.removeItem(at: home.appendingPathComponent("native.pid"))
    monitor.refresh()
    waitForLaunchAdmission()
    precondition(requests().filter { !$0.hasPrefix("live_state") } == ["live_launch", "live_set"])
    context.beginTermination()
    var ended = false
    context.prepareForTermination { ended = true }
    wait("settle transition journey") { ended }
    print("deadcells_live_lifecycle_fixture_ok")
    return
}
if mode.hasPrefix("restore-") {
    model.setLocalMultiplier(.movementSpeed, 1.75)
    wait("acknowledge desired speed") { !model.busy && model.localMultiplier(.movementSpeed) == 1.75 }
    let original = session.lifecycleID
    context.restartBackend()
    wait("seed replacement with acknowledged settings") {
        session.lifecycleID != original && model.hostActionsEnabled
    }
    model.refreshFromHost()
    wait("inspect stored settings before launch") { !model.busy }
    precondition(!model.connected && model.localMultiplier(.movementSpeed) == 1.75 && requests().isEmpty)

    waitForLaunchAdmission()
    let launchingWorker = session.lifecycleID
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
    let accepted = mode == "restore-success"
    let lostRead = mode == "restore-read-lost"
    let lostWorker = lostRead || mode == "restore-lost"
    if lostWorker {
        wait("replace worker after losing its reply") {
            session.lifecycleID != launchingWorker && model.hostActionsEnabled
        }
        precondition(!model.connected && model.backendStatus.requiresTargetRestart == !lostRead)
    } else {
        wait("read back the trusted write or surface its failure") {
            model.liveReady && !model.busy && requests().contains("live_apply_preferences")
                && (accepted ? model.localMultiplier(.movementSpeed) == 1.75 : model.backendStatus.requiresTargetRestart)
        }
        for _ in 0..<2 {
            let count = requests().count
            model.refreshFromHost()
            wait("duplicate readiness is a read only") { !model.busy && requests().count > count }
            precondition(requests().last == (accepted ? "live_state" : "live_state:readOnly"))
            precondition(model.localMultiplier(.movementSpeed) == (accepted ? 1.75 : 1.0))
            precondition(model.backendStatus.requiresTargetRestart == !accepted)
        }
        if accepted {
            precondition(model.canPerformRunAction("addScroll") && model.backendStatus.errorCode == nil)
        } else {
            precondition(model.statusTitle.key == "deadcells.status.readOnly")
            let reason = model.runActionUnavailableReason("addScroll")
            precondition(reason?.key == "host.backend.admission.targetRestartRequired")
            precondition(model.localMultiplierUnavailableReason(.movementSpeed) == reason)
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            let search = DeadCellsGameModule.workbenchSearch(model: model)!
            let result = search.search("", localization).first { $0.id == "deadcells.search.addScroll" }!
            precondition(result.canNavigate && !result.isAvailable)
            precondition(result.unavailableReason == reason.map { localization.string($0) })
            let before = requests()
            model.setLocalMultiplier(.movementSpeed, 2)
            model.performRunShortcut("addScroll")
            model.disableAll()
            precondition(!model.busy && requests() == before)
            context.restartBackend()
            wait("replace worker after mismatch") {
                session.lifecycleID != launchingWorker && model.hostActionsEnabled
            }
        }
    }
    precondition(monitor.targetObservation.processIdentifier == 1234)
    if !accepted && !lostRead {
        let before = requests()
        precondition(model.unavailableReason(.status) == nil)
        model.refreshFromHost()
        wait("read offline settings without clearing process trust") { !model.busy }
        precondition(model.backendStatus.requiresTargetRestart && model.backendStatus.errorCode == "outcome_unknown")
        precondition(model.hostCurrentIssues.contains { $0.id == "deadcells.restartRequired" })
        precondition(model.unavailableReason(.liveApplyPreferences)?.key == "host.backend.admission.targetRestartRequired")
        model.performRunShortcut("addScroll")
        model.launchActionFromHost?()
        precondition(!model.busy && requests() == before)
    }
    precondition(requests().filter { !$0.hasPrefix("live_state") }
        == (lostRead ? ["live_launch"] : ["live_launch", "live_apply_preferences"]))
    context.beginTermination()
    var ended = false
    context.prepareForTermination { ended = true }
    wait("settle restoration journey") { ended }
    print("deadcells_live_lifecycle_fixture_ok")
    return
}
if mode == "title-screen" {
    let title = home.appendingPathComponent("title-screen")
    try Data().write(to: title)
    model.quickRunProbe = .zero // The player stays on the title screen past the quick phase.
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
    wait("a game on the title screen is read again") { requests().last == "live_state" && !model.busy }
    precondition(model.live?.phase == .waiting && !model.liveReady)
    try FileManager.default.removeItem(at: title)
    wait("a run that starts later is noticed without a refresh") { model.liveReady && !model.busy }

    // The player leaves that run and starts another one.
    model.quickRunProbe = .seconds(20)
    try Data().write(to: title)
    model.refreshFromHost()
    wait("the ended run is waiting again") { model.live?.phase == .waiting && !model.busy }
    try FileManager.default.removeItem(at: title)
    wait("the next run is noticed without a refresh") { model.liveReady && !model.busy }

    // Nothing but a game restart can help now, so stop asking and say so.
    try Data().write(to: title)
    model.refreshFromHost()
    wait("waiting before the process is refused") { model.live?.phase == .waiting && !model.busy }
    try Data().write(to: home.appendingPathComponent("restart-required"))
    wait("the refusal replaces the waiting status") {
        !model.busy && model.hostCurrentIssues.first?.text.key == "deadcells.live.unknownOutcome"
    }
    precondition(model.live == nil && model.statusTitle.key == "host.disconnected")
    let refused = requests()
    RunLoop.current.run(until: Date().addingTimeInterval(1))
    precondition(requests() == refused, "a refused process was polled again")
    precondition(refused.filter { $0 != "live_state" } == ["live_launch"])
    context.beginTermination()
    var ended = false
    context.prepareForTermination { ended = true }
    wait("settle title screen journey") { ended }
    print("deadcells_live_lifecycle_fixture_ok")
    return
}
if mode.hasPrefix("scroll-unknown") {
    model.setLocalMultiplier(.movementSpeed, 1.75)
    wait("acknowledge only movement speed") { !model.busy && model.localMultiplier(.movementSpeed) == 1.75 }
}
if mode.hasPrefix("held-") {
    let profile = mode == "held-profile"
    let newer = mode == "held-newer"
    let movement = profile ? 1.25 : 1.0
    let speed = newer ? 1.5 : 1.0
    if profile {
        model.setLocalMultiplier(.movementSpeed, movement)
        wait("stage a distinct profile with Life Lock off") { !model.busy && model.localMultiplier(.movementSpeed) == movement }
        var saved = false
        model.saveProfile("Off") { saved = $0 }
        wait("save profile") { saved && !model.busy }
    }
    model.setInfiniteHealth(true)
    model.setLocalMultiplier(.movementSpeed, 1.75)
    wait("acknowledge settings before reset") { !model.busy && model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75 }

    if profile { model.loadProfile("Off") } else { model.disableAll() }
    wait("worker committed before the Host received its receipt") {
        model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("committed.jsonl").path)
    }
    precondition(model.infiniteHealthEnabled)
    if newer {
        precondition(model.setGameSpeed(speed))
        precondition(model.gameSpeed == speed && model.settings.acknowledgedGameSpeed == 1)
    }
    let pidFile = home.appendingPathComponent("native.pid")
    try "4321".write(to: pidFile, atomically: true, encoding: .ascii)
    monitor.refresh()
    try Data().write(to: home.appendingPathComponent("release-settings"))
    wait("receipt and any later queued edit settled") { !model.busy && !model.settings.infiniteHealth && model.settings.acknowledgedGameSpeed == speed }
    func checkOffline() {
        precondition(model.live == nil && !model.connected && !model.infiniteHealthEnabled)
        precondition(model.localMultiplier(.movementSpeed) == movement && model.gameSpeed == speed)
    }
    checkOffline()
    let original = session.lifecycleID
    context.restartBackend()
    wait("replace worker after observation changed") { session.lifecycleID != original && model.hostActionsEnabled }
    model.refreshFromHost()
    wait("read replacement worker settings") { !model.busy }
    checkOffline()
    precondition(requests().isEmpty)
    try FileManager.default.removeItem(at: pidFile)
    monitor.refresh()
    waitForLaunchAdmission()
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
    wait("the admitted launch reached the worker") { requests().first == "live_launch" }
    wait("next eligible run sees only confirmed settings") {
        model.liveReady && !model.busy && !model.infiniteHealthEnabled && model.localMultiplier(.movementSpeed) == movement
            && model.gameSpeed == speed
    }
    precondition(monitor.targetObservation.processIdentifier == 1234)
    context.beginTermination()
    var done = false
    context.prepareForTermination { done = true }
    wait("terminate held settings fixture") { done }
    print("deadcells_live_lifecycle_fixture_ok")
    return
}
if mode == "clean" {
    model.setInfiniteHealth(true)
    model.setLocalMultiplier(.movementSpeed, 1.75)
    wait("worker acknowledged prelaunch preferences") {
        !model.busy && model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75
    }
    var saved = false
    model.saveProfile("Recovery") { saved = $0 }
    wait("save confirmed settings") { saved && !model.busy }
    let originalWorker = session.lifecycleID
    precondition(model.setGameSpeed(2.75))
    wait("automatic replacement after a lost edit") {
        session.lifecycleID != originalWorker && model.hostActionsEnabled
    }
    model.refreshFromHost()
    wait("read restored settings from the replacement") { !model.busy }
    precondition(!model.connected && model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75)
    precondition(!model.featurePresentation(DeadCellsCheats.infiniteHealth).active && model.gameSpeed == 1)

    func restartAndRead() {
        let worker = session.lifecycleID
        context.restartBackend()
        wait("manual replacement") { session.lifecycleID != worker && model.hostActionsEnabled }
        model.refreshFromHost()
        wait("read replacement state") { !model.busy }
    }
    model.disableAll()
    wait("reset supersedes snapshot") { !model.busy && !model.settings.infiniteHealth }
    restartAndRead()
    precondition(!model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1)
    model.loadProfile("Recovery")
    wait("profile supersedes reset") { !model.busy && model.settings.infiniteHealth }
    restartAndRead()
    precondition(model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75)
    precondition(requests().isEmpty)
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

func checkReadOnlyAfterUnknown() {
    precondition(model.backendStatus.requiresTargetRestart && model.connected)
    precondition(model.statusTitle.key == "deadcells.status.readOnly")
    precondition(model.infiniteHealthEnabled && model.gameSpeed == 0.25)
    precondition(!model.featurePresentation(DeadCellsCheats.infiniteHealth).canEditDesired)
    precondition(model.liveValueUnavailableReason("money")?.key == "host.backend.admission.targetRestartRequired")
    precondition(!model.canPerformRunAction("addScroll"))
    let before = requests()
    model.toggle(DeadCellsCheats.infiniteHealth)
    model.setLiveValue("money", value: 123)
    model.performRunShortcut("addScroll")
    model.disableAll()
    precondition(!model.busy && requests() == before)
    model.refreshFromHost()
    wait("Refresh reads verified status without reopening mutations") {
        !model.busy && model.gameSpeed == 0.5 && requests().last == "live_state:readOnly"
    }
    precondition(model.connected && model.backendStatus.requiresTargetRestart)
    precondition(model.infiniteHealthEnabled && model.hostCurrentIssues.map(\.id).contains("deadcells.restartRequired"))
    precondition(!model.canPerformRunAction("addScroll"))
}

if mode == "clean" {
    precondition(model.liveCollectorSelection == nil && model.collectorUnavailable != nil)
    try Data().write(to: home.appendingPathComponent("collector-open"))
    model.refreshFromHost()
    wait("Collector status should show the selected discovered row and no purchase") {
        !model.busy && model.liveCollectorSelection?.investedCells == 3
            && model.liveCollectorSelection?.unlocked == false && model.collectorUnavailable == nil
    }
    model.completeCollectorBlueprint()
    wait("Collector purchase should be reported by the current native receipt") {
        !model.busy && model.liveCollectorSelection?.unlocked == true
            && model.collectorUnavailable?.key == "deadcells.feature.collectorProgress.unlocked"
    }
    model.completeCollectorBlueprint()
}
if mode.hasPrefix("disconnect-") {
    let before = session.lifecycleID
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
    wait("hold the explicit disconnect receipt") {
        model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("held-disable").path)
    }
    launchGeneration += 1
    monitor.refresh()
    precondition(model.live == nil && !model.connected && model.statusTitle.key == "deadcells.status.disconnectPending")
    try Data().write(to: home.appendingPathComponent("release-disable"))
    if mode == "disconnect-eof" {
        wait("the worker must restart after losing the disconnect reply") {
            session.lifecycleID != before && model.hostActionsEnabled
        }
        precondition(model.live == nil && !model.connected && model.connectionDetailText.key == "deadcells.live.unknownOutcome",
                     "lost disconnect did not remain unknown across worker replacement")
        let retired = requests()
        model.refreshFromHost()
        wait("the replacement may refresh without adopting the retired owner") { !model.busy }
        precondition(requests() == retired && requests().last == "live_disable")
        precondition(model.hostCurrentIssues.first?.text.key == "deadcells.live.unknownOutcome")
    } else {
        wait("owner recheck after a delayed disconnect") {
            !model.busy && requests().last == "live_state:readOnly"
        }
        precondition(requests().suffix(2) == ["live_disable", "live_state:readOnly"])
        let checked = requests()
        if mode == "disconnect-late" {
            precondition(!model.connected && model.statusTitle.key == "host.disconnected")
            precondition(model.live?.effectsCleared == true && model.live?.value("extraJumps") == 9)
            model.refreshFromHost()
            wait("explicit disconnect remains in effect") { !model.busy }
            precondition(requests() == checked && !model.connected)
            model.connectFromHost(reason: .manual)
            wait("only a manual reconnect can resume") { model.liveReady && !model.busy }
        } else if mode == "disconnect-refused" {
            precondition(model.liveReady && model.live?.value("extraJumps") == 9 && model.live?.hasActiveEffects == true,
                         "a known refusal left the confirmed active session pending")
            precondition(model.hostCurrentIssues.first?.text.key == "deadcells.live.actionUnavailable")
            precondition(context.connectionStatusCard(onLaunch: model.launchActionFromHost).primaryActionEnabled)
            precondition(requests() == checked)
            try FileManager.default.removeItem(at: home.appendingPathComponent("native.pid"))
            monitor.refresh()
            waitForLaunchAdmission()
        } else {
            precondition(!model.connected && !model.canPerformRunAction("addScroll"))
            precondition(model.live == nil && model.connectionDetailText.key == "deadcells.live.unknownOutcome")
            precondition(model.hostCurrentIssues.first?.text.key == "deadcells.live.unknownOutcome")
            model.connectFromHost(reason: .manual)
            model.performRunShortcut("addScroll")
            precondition(!model.busy && requests() == checked)
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            wait("unknown reset still permits read-only refresh") {
                !model.busy && requests() == checked + ["live_state:readOnly"]
            }
            precondition(!model.connected && model.connectionDetailText.key == "deadcells.live.unknownOutcome")
        }
    }
} else if mode != "unknown" {
    let scrollShortcut = DeadCellsShortcutStore.defaultLayout()[.addScroll]!
    precondition(model.runShortcutText("addScroll") == scrollShortcut.displayText)
    precondition(model.canPerformRunAction("addScroll"))
    model.performRunShortcut("addScroll")
    precondition(!model.canPerformRunAction("addScroll"))
    model.performRunShortcut("addScroll")
    model.performRunShortcut("addScroll")
    wait("only one scroll request should reach the game") {
        model.busy && requests().filter { $0 == "live_add_scroll" }.count == 1
    }
    if mode == "scroll-replaced" {
        try "4321".write(to: home.appendingPathComponent("native.pid"), atomically: true, encoding: .ascii)
        monitor.refresh()
        precondition(!model.liveReady && monitor.targetObservation.processIdentifier == 4321)
    } else if mode == "scroll-reused" || mode == "scroll-late-launch" {
        // A definitive launch can follow discovery of the same PID or replace
        // the process without an intervening "not running" observation.
        let generation = model.runGeneration
        launchGeneration += 1
        monitor.refresh()
        precondition(monitor.targetObservation.processIdentifier == 1234)
        precondition(model.live == nil && !model.connected && model.runGeneration != generation,
                     "a new launch retained the previous run for the same PID")
        precondition(model.equipment.selectedEquipmentSlot == nil && model.liveValue("money") == nil)
    }
    try Data().write(to: home.appendingPathComponent("release-scroll"))
    wait("the scroll request lane should settle") { !model.busy }
    if mode.hasPrefix("scroll-unknown") {
        checkReadOnlyAfterUnknown()
        let oldWorker = session.lifecycleID
        let before = requests()
        context.restartBackend()
        wait("replace worker while the target is blocked") {
            session.lifecycleID != oldWorker && model.hostActionsEnabled
        }
        precondition(model.backendStatus.requiresTargetRestart && !model.connected)
        model.performRunShortcut("addScroll")
        model.launchActionFromHost?()
        model.refreshFromHost()
        wait("read-only refresh after worker replacement") { !model.busy }
        precondition(model.backendStatus.requiresTargetRestart && requests() == before)
        func tryLaunch() {
            if mode == "scroll-unknown-card" {
                context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            } else {
                model.launchActionFromHost?()
            }
        }
        tryLaunch()
        precondition(!model.busy && requests() == before)

        // Losing the monitor observation is not proof of a new process.
        let pidFile = home.appendingPathComponent("native.pid")
        try FileManager.default.removeItem(at: pidFile)
        monitor.refresh()
        precondition(model.backendStatus.requiresTargetRestart && !model.canPerformRunAction("addScroll"))
        waitForLaunchAdmission()
        try "1234".write(to: pidFile, atomically: true, encoding: .ascii)
        tryLaunch() // The launch preflight should rediscover the same process.
        precondition(monitor.targetObservation.processIdentifier == 1234 && model.backendStatus.requiresTargetRestart)
        precondition(!model.busy && requests() == before)

        try FileManager.default.removeItem(at: pidFile)
        try Data().write(to: home.appendingPathComponent("process-exited"))
        monitor.refresh()
        precondition(model.backendStatus.requiresTargetRestart && !model.connected)
        waitForLaunchAdmission()
        tryLaunch()
        wait("new launch receipt alone is not fresh process evidence") {
            model.live?.phase == .waiting && model.live?.pid == 4321 && !model.busy
        }
        let prior = missingSnapshots
        wait("startup probe still checks presence while locked") { missingSnapshots > prior }
        precondition(!monitor.isRunning && model.backendStatus.requiresTargetRestart && !model.connected)
        model.performRunShortcut("addScroll")
        precondition(!model.busy && requests() == before + ["live_launch"])
        try FileManager.default.moveItem(at: home.appendingPathComponent("candidate.pid"), to: pidFile)
        wait("only the observed fresh owned process can receive acknowledged settings") {
            model.liveReady && !model.busy && model.localMultiplier(.movementSpeed) == 1.75
        }
        precondition(monitor.targetObservation.processIdentifier == 4321 && model.live?.pid == 4321)
        precondition(!model.backendStatus.requiresTargetRestart && model.canPerformRunAction("addScroll"))
        precondition(!model.infiniteHealthEnabled && model.gameSpeed == 1)
    } else if mode == "scroll-reused" || mode == "scroll-late-launch" {
        wait("the previous scroll must settle before its owner can be checked") {
            !model.busy && requests().last == "live_state:readOnly"
        }
        precondition(requests().suffix(2) == ["live_add_scroll", "live_state:readOnly"])
        if mode == "scroll-reused" {
            precondition(model.live == nil && !model.connected && !model.canPerformRunAction("addScroll"))
            let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
            precondition(card.primaryActionEnabled)
            card.performPrimaryAction()
            wait("manual recheck must not reconnect to a reused PID") {
                !model.busy && model.connectionDetailText.key == "deadcells.status.connectionUnavailable"
            }
            precondition(requests().suffix(2) == ["live_state:readOnly", "live_state:readOnly"])
            precondition(model.live == nil && !model.connected)
        } else {
            precondition(model.liveReady && model.gameSpeed == 0.5)
        }
    } else if mode == "scroll-replaced" {
        precondition(model.live == nil && !model.connected, "stale live receipt attached to the replacement")
    } else if mode == "clean" {
        precondition(model.liveReady && requests().filter { $0 == "live_add_scroll" }.count == 1)
    }
}

if mode == "clean" {
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    let search = DeadCellsGameModule.workbenchSearch(model: model)!
    let actions: [(String, DeadCellsCommand)] = [
        ("gearLevel", .liveGearLevel), ("quality", .liveGearQuality),
        ("setModifier", .liveAffix), ("reforge", .liveReforge),
    ]
    func checkGearAvailability(_ action: (String, DeadCellsCommand), reason key: String?) {
        let reason = model.equipmentUnavailableReason(action.1, item: model.selectedLiveEquipment)
        let result = search.search("", localization).first { $0.id == "deadcells.search.\(action.0)" }!
        precondition(reason?.key == key, "wrong gear control availability for \(action.0): \(String(describing: reason))")
        precondition(result.isAvailable == (key == nil) && result.canNavigate)
        precondition(result.unavailableReason == reason.map { localization.string($0) })
    }
    precondition(model.equipment.selectedEquipmentSlot == .primary)
    model.equipment.selectedEquipmentSlot = DeadCellsEquipmentSlot(rawValue: "not-a-slot")
    for action in actions { checkGearAvailability(action, reason: "deadcells.feature.equipment.chooseSlot") }
    model.equipment.selectedEquipmentSlot = .backpack
    for action in actions { checkGearAvailability(action, reason: "deadcells.feature.equipment.emptySlot") }
    let equipped = model.liveEquipment[0]
    let before = requests()
    model.setLiveGearLevel(5, item: equipped)
    model.reforgeLiveEquipment(equipped)
    precondition(!model.busy && requests() == before, "empty backpack retargeted a gear action")

    model.equipment.selectedEquipmentSlot = .amulet
    checkGearAvailability(actions[0], reason: nil)
    checkGearAvailability(actions[1], reason: "deadcells.feature.equipment.amuletQualityUnavailable")
    checkGearAvailability(actions[2], reason: nil)
    checkGearAvailability(actions[3], reason: "deadcells.feature.equipment.amuletReforgeUnavailable")
    model.equipment.selectedEquipmentSlot = .primary
    for action in actions { checkGearAvailability(action, reason: nil) }
    let start = requests().count
    func compatibleChoices() -> [DeadCellsLiveChoice]? {
        model.selectedLiveEquipment.flatMap(model.compatibleLiveAffixes(for:))
    }
    precondition(compatibleChoices()?.map(\.id) == ["FireDamage"])
    precondition(compatibleChoices()?.first?.names?["zh-CN"] == "测试 FireDamage")
    model.performLiveAffix("add", id: "FireDamage", item: equipped)
    wait("first edit should publish fresh choices") {
        !model.busy && compatibleChoices()?.map(\.id) == ["Pierce"]
    }
    let next = model.selectedLiveEquipment!
    precondition(next.affixes.map(\.id) == ["FireDamage"])
    model.performLiveAffix("add", id: "Pierce", item: next)
    wait("second edit should update the same item") {
        !model.busy && model.selectedLiveEquipment?.affixes.map(\.id) == ["FireDamage", "Pierce"]
    }
    precondition(compatibleChoices()?.isEmpty == true)
    precondition(Array(requests().dropFirst(start)) == ["live_affix", "live_affix"])

    try "77".write(to: home.appendingPathComponent("equipment-token"), atomically: true, encoding: .ascii)
    model.refreshFromHost()
    wait("a new item in the same slot should be observed") {
        !model.busy && model.liveEquipment.first?.token == 77
    }
    precondition(compatibleChoices()?.map(\.id) == ["Pierce"])
    let afterSwap = requests()
    model.performLiveAffix("add", id: "Pierce", item: next)
    precondition(!model.busy && requests() == afterSwap, "old modifier callback reached another item")
}

if mode == "clean" || mode == "unknown" {
    model.disconnectFromHost()
    if mode == "unknown" {
        wait("an unknown reset must close the target trust gate") {
            model.backendStatus.requiresTargetRestart && !model.busy
        }
        checkReadOnlyAfterUnknown()
    } else {
        wait("disconnect must settle after a real clear receipt") { !model.liveReady && !model.busy }
        precondition(model.live?.effectsCleared == true)
        let reads = requests()
        launchGeneration += 1
        monitor.refresh()
        precondition(model.live == nil && !model.connected)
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
        model.setInfiniteHealth(false)
        wait("native jumps alone should not need cleanup") {
            !model.busy && model.live?.hasActiveEffects == false && model.liveValue("extraJumps") == 2
        }
        model.setLiveValue("extraJumps", value: 5)
        wait("the finite jump override alone should trigger cleanup at termination") {
            !model.busy && model.liveValue("extraJumps") == 5
                && model.live?.hasActiveEffects == true && model.live?.effectsCleared == false
        }
    }
}

context.beginTermination()
var terminated = false
context.prepareForTermination { terminated = true }
wait("trainer shutdown should finish after the owned worker settles") { terminated }
let expected: [String]
switch mode {
case "scroll-unknown", "scroll-unknown-card":
    expected = ["live_launch", "live_add_scroll", "live_launch", "live_apply_preferences", "live_disable"]
case "scroll-late-launch":
    expected = ["live_launch", "live_add_scroll", "live_disable"]
case "unknown", "disconnect-late", "disconnect-unknown", "disconnect-eof", "disconnect-refused":
    expected = ["live_launch", "live_disable"]
case "clean":
    expected = ["live_launch", "live_complete_collector", "live_add_scroll", "live_affix", "live_affix",
                "live_disable", "live_set", "live_set", "live_set", "live_disable",
                "live_set", "live_set", "live_set", "live_disable"]
default:
    expected = ["live_launch", "live_add_scroll"]
}
precondition(requests().filter { !$0.hasPrefix("live_state") } == expected, "unexpected game mutations: \(requests())")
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
        for mode in (
            "host-transitions",
            "disconnect-eof", "disconnect-refused", "disconnect-late", "disconnect-unknown",
            "scroll-reused", "scroll-late-launch", "clean", "unknown", "scroll-unknown", "scroll-unknown-card",
            "scroll-replaced",
            "held-reset", "held-profile", "held-newer", "occupied", "transitions",
            "restore-success", "restore-mismatch", "restore-lost", "restore-read-lost", "title-screen",
        ):
            home = temp / mode
            home.mkdir()
            passive = mode in ("host-transitions", "occupied")
            script = worker
            if passive:
                module = json.loads((ROOT / "Modules/deadcells/module.json").read_text())
                script = home / "host-observation.py"
                script.write_text(HOST_OBSERVATION_WORKER.replace("__MODULE_PROTOCOL__", str(module["protocolVersion"])))
            result = launch_fixture(
                [str(binary), FixtureWorker(sys.executable), str(script)],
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
                    **({} if passive else {"MGT_DEADCELLS_FIXTURE_REPO": str(ROOT)}),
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
            if mode == "host-transitions":
                sets = [json.loads(line) for line in (home / "set-requests.jsonl").read_text().splitlines()]
                assert sets == [{"field": "money", "value": 73}], sets
                continue
            if mode == "transitions":
                from deadcells_live_fixture import EDITABLE

                operations = json.loads((home / "native-operations.json").read_text())
                assert [op for op in operations if op[0]] == [[EDITABLE["money"][0], 73]], operations
                continue
            if mode.startswith("restore-"):
                from deadcells_live_fixture import APPLY_PREFERENCES, DISABLE_EFFECTS

                if mode in ("restore-lost", "restore-read-lost"):
                    receipt = json.loads((home / "lost-receipt.json").read_text())
                    assert receipt["ok"], receipt
                    ready = receipt["result"]["live"]
                    speed = next(row["value"] for row in ready["rows"] if row["id"] == "movementSpeed")
                    assert speed == (1.75 if mode == "restore-lost" else 1), ready
                operations = json.loads((home / "native-operations.json").read_text())
                expected = [] if mode == "restore-read-lost" else [APPLY_PREFERENCES]
                if mode == "restore-success":
                    expected.append(DISABLE_EFFECTS)
                assert [op for op, _ in operations if op] == expected, (mode, operations)
                continue
            if mode == "title-screen":
                continue
            if mode == "occupied":
                assert not (home / "live-requests.log").exists()
                continue
            if mode.startswith("scroll-unknown"):
                from deadcells_live_fixture import APPLY_PREFERENCES, DISABLE_EFFECTS

                restored, = [json.loads(line) for line in (home / "restored.jsonl").read_text().splitlines()]
                assert restored == {**DEFAULTS, "movementSpeed": 1.75}
                operations = json.loads((home / "native-operations.json").read_text())
                assert [op for op, _ in operations if op] == [APPLY_PREFERENCES, DISABLE_EFFECTS], operations
            if mode.startswith("held-"):
                committed, = [json.loads(line) for line in (home / "committed.jsonl").read_text().splitlines()]
                restored, = [json.loads(line) for line in (home / "restored.jsonl").read_text().splitlines()]
                assert restored == {**committed, "gameSpeed": 1.5 if mode == "held-newer" else 1}
                continue
            if mode == "clean":
                assert (home / "lost.log").read_text().splitlines() == ["lost"]
                restored = [json.loads(line) for line in (home / "restored.jsonl").read_text().splitlines()]
                assert [(s["infiniteHealth"], s["movementSpeed"], s["gameSpeed"]) for s in restored] == [
                    (True, 1.75, 1), (False, 1, 1), (True, 1.75, 1)
                ], restored
                sets = [
                    json.loads(row) for row in (home / "set-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                assert sets == [
                    {"field": field, "value": True} for field in ("invincible", "unlimitedJumps", "noMalaise", "lifeLock")
                ] + [{"field": "lifeLock", "value": False}, {"field": "extraJumps", "value": 5}], sets
            if mode != "unknown" and not mode.startswith("disconnect-"):
                records = [
                    json.loads(row) for row in (home / "scroll-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                assert len(records) == 1 and records[0]["params"] == {"runId": 12}, records
    print("deadcells_live_lifecycle_test_ok")


if __name__ == "__main__":
    main()
