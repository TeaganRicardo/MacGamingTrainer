# mgt-test: macos
"""Exercise Dead Cells' launch-owned lifecycle and repeated player actions through the Host."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))

from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swift_fixture_layout import main_actor_entrypoint  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402


WORKER = r"""
import json
import os
from pathlib import Path
import sys
import time

DEFAULTS = {
    "infiniteHealth": False, "stopGameTime": False, "noMalaise": False, "unlimitedJumps": False,
    "invincible": False, "noSkillCooldowns": False, "noKnockback": False, "unlimitedFlasks": False,
    "oneHitKills": False, "invisible": False, "rapidFire": False, "infiniteGold": False,
    "infiniteCells": False, "infiniteAmmo": False, "freeMovement": False,
    "ignoreDoorConditions": False, "revealHidden": False,
    "gameSpeed": 1.0, "movementSpeed": 1.0, "damageMultiplier": 1.0, "cellsMultiplier": 1,
    "equipmentDropChance": -1, "extraFoodDropChance": -1, "extraGemDropChance": -1,
    "blueprintDropChance": -1,
}
BOOL_FIELDS = (
    "lifeLock", "stopGameTime", "noMalaise", "unlimitedJumps", "invincible",
    "noSkillCooldowns", "noKnockback", "unlimitedFlasks", "oneHitKills", "invisible",
    "rapidFire", "infiniteGold", "infiniteCells", "infiniteAmmo", "freeMovement",
    "ignoreDoorConditions", "revealHidden", "extraJumpsOverridden",
)
NUM_FIELDS = (
    "gameSpeed", "movementSpeed", "damageMultiplier", "cellsMultiplier",
    "equipmentDropChance", "extraFoodDropChance", "extraGemDropChance",
    "blueprintDropChance", "extraJumps", "money",
)
CLEARED = {
    "lifeLock": False, "stopGameTime": False, "gameSpeed": 1, "movementSpeed": 1,
    "damageMultiplier": 1, "blueprintDropChance": -1, "invincible": False,
    "unlimitedJumps": False, "noMalaise": False, "cellsMultiplier": 1,
    "extraJumps": 2, "extraJumpsOverridden": False,
    "equipmentDropChance": -1, "extraFoodDropChance": -1, "extraGemDropChance": -1,
}

home = Path.home()
pid = 1234
mode = os.environ["MGT_DEADCELLS_FIXTURE_MODE"]
desired = dict(DEFAULTS)
effects = {
    "lifeLock": True, "stopGameTime": True, "gameSpeed": 0.25, "movementSpeed": 1.75,
    "damageMultiplier": 2.5, "blueprintDropChance": 20, "cellsMultiplier": 4,
    "equipmentDropChance": 80, "extraFoodDropChance": 50, "extraGemDropChance": 0,
}
if mode.startswith("restore-"):
    effects["movementSpeed"] = 1.0
connected = False
scroll_count = 0
collector_purchased = False
delayed_recheck = False
added = []


def row_value(name):
    if name in effects:
        return effects[name]
    return False if name in BOOL_FIELDS else 7


def ready_payload():
    rows = [{"id": name, "value": row_value(name)} for name in (*BOOL_FIELDS, *NUM_FIELDS)]
    token_file = home / "equipment-token"
    token = int(token_file.read_text(encoding="ascii")) if token_file.exists() else 2
    current = list(added) if token == 2 else []
    compatible = ["FireDamage", "Pierce", None][len(added)] if token == 2 else "Pierce"
    affix_catalog = {
        key: {
            "id": key, "title": key,
            "names": {"en": "Fixture " + key, "zh-CN": "测试 " + key},
            "category": "common",
        }
        for key in ("FireDamage", "Pierce")
    }
    weapon = {
        "slot": "weapon1", "token": token, "itemId": "QuickSword", "title": "Quick Sword",
        "names": {}, "level": 2, "quality": 0, "legendary": False, "canMakeLegendary": True,
        "ranged": False,
        "affixes": [affix_catalog[key] for key in current],
        "inactiveAffixes": [],
        "compatibleAffixes": [compatible] if compatible else [],
    }
    amulet = {
        "slot": "amulet", "token": 3, "itemId": "Amulet", "title": "Amulet",
        "names": {}, "level": 5, "quality": 0, "legendary": False, "canMakeLegendary": False,
        "ranged": False, "affixes": [], "inactiveAffixes": [],
        "compatibleAffixes": ["Pierce"],
    }
    collector = None
    if (home / "collector-open").exists():
        collector = {
            "menuID": 66, "id": "QuickSword", "cost": 20,
            "investedCells": 0 if collector_purchased else 3,
            "unlocked": collector_purchased, "available": not collector_purchased,
            "choice": {"id": "QuickSword", "title": "Quick Sword", "names": {}},
        }
    live = {
        "phase": "ready", "pid": pid, "runId": 12, "rows": rows,
        "equipment": [weapon, amulet],
        "compatibleAffixChoices": affix_catalog,
        "permanentRunes": {"profileGeneration": 7, "grants": []},
    }
    if collector is not None:
        live["collectorSelection"] = collector
    if mode.startswith(("restore-", "held-")) or (mode.startswith("scroll-unknown") and pid == 4321):
        live["preferencesPending"] = not (home / "applied").exists()
    return {"connected": True, "live": live}


def reply(request_id, ok=True, result=None, error=None, scope=None):
    payload = {
        "type": "result", "id": request_id, "protocolVersion": 6, "gameID": "deadcells",
        "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": ok,
        "targetScope": scope or {"kind": "independent"},
    }
    if ok:
        payload["result"] = result if result is not None else {}
    else:
        payload["error"] = error
    return json.dumps(payload)


def log_live(command, params):
    with (home / "live-requests.log").open("a", encoding="ascii") as trace:
        suffix = ":readOnly" if params == {"readOnly": True} else ""
        trace.write(command + suffix + "\n")


for line in sys.stdin:
    request = json.loads(line)
    req_id = request["id"]
    command = request["command"]
    params = request.get("params") or {}
    if command.startswith("live_"):
        log_live(command, params)

    if command == "status":
        out = reply(req_id, result={"connected": connected, "desired": dict(desired)}, scope={"kind": "observation"})
    elif command == "core.save.apply_staged":
        out = reply(req_id, result={})
    elif command == "item_description_catalog":
        out = reply(req_id, result={"itemDescriptions": {}})
    elif command == "set_desired":
        field, value = params["feature"], params["value"]
        if field == "gameSpeed":
            with (home / "speed-desired-requests.log").open("a", encoding="ascii") as trace:
                trace.write(json.dumps(value) + "\n")
        desired[field] = value
        if value == 2.75:
            with (home / "lost.log").open("a", encoding="ascii") as trace:
                trace.write("lost\n")
            os._exit(17)
        out = reply(req_id, result={"desired": dict(desired)})
    elif command == "restore_desired":
        with (home / "restored.jsonl").open("a", encoding="ascii") as trace:
            trace.write(json.dumps(params) + "\n")
        for key, value in params.items():
            if key in desired:
                desired[key] = value
        out = reply(req_id, result={"connected": connected, "desired": dict(desired)}, scope={"kind": "observation"})
    elif command == "disable_all":
        desired = dict(DEFAULTS)
        out = reply(req_id, result={"desired": dict(desired)})
    elif command == "save_profile":
        profiles_file = home / "profiles.json"
        profiles = json.loads(profiles_file.read_text(encoding="utf-8")) if profiles_file.exists() else {}
        profiles[params["name"]] = {"desired": dict(desired), "shortcuts": params.get("shortcuts", {})}
        profiles_file.write_text(json.dumps(profiles), encoding="utf-8")
        out = reply(req_id, result={"profiles": sorted(profiles.keys()), "saved": params["name"]})
    elif command == "load_profile":
        profiles = json.loads((home / "profiles.json").read_text(encoding="utf-8"))
        entry = profiles[params["name"]]
        desired = dict(entry["desired"])
        out = reply(req_id, result={"desired": dict(desired), "shortcuts": entry.get("shortcuts", {})})
    elif command == "live_launch":
        connected = False
        awaiting_observation = mode.startswith("scroll-unknown") and (home / "process-exited").exists()
        pid = 4321 if awaiting_observation else 1234
        (home / ("candidate.pid" if awaiting_observation else "native.pid")).write_text(str(pid), encoding="ascii")
        out = reply(req_id, result={"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False})
    elif command == "live_apply_preferences":
        assert (mode.startswith(("restore-", "held-")) or pid == 4321)
        assert params == {"pid": pid, "runId": 12}, params
        (home / "applied").touch()
        if mode == "restore-lost":
            os._exit(17)
        if mode == "restore-mismatch":
            out = reply(req_id, ok=False, error={"code": "outcome_unknown", "presentation": "deadcells.live.unknownOutcome"},
                        scope={"kind": "process", "pid": pid})
        else:
            effects.update(lifeLock=desired["infiniteHealth"], movementSpeed=desired["movementSpeed"],
                           gameSpeed=desired["gameSpeed"])
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_disable":
        if mode == "disconnect-refused":
            out = reply(
                req_id, ok=False,
                error={"code": "action_unavailable", "presentation": "deadcells.live.actionUnavailable"},
                scope={"kind": "process", "pid": pid},
            )
        elif mode in ("unknown", "disconnect-unknown"):
            out = reply(
                req_id, ok=False,
                error={"code": "outcome_unknown", "presentation": "deadcells.live.unknownOutcome"},
                scope={"kind": "process", "pid": pid},
            )
        else:
            effects.update(CLEARED)
            connected = True
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
        if mode.startswith("disconnect-"):
            (home / "held-disable").touch()
            deadline = time.monotonic() + 8
            while not (home / "release-disable").exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert (home / "release-disable").exists(), "disable"
            if mode == "disconnect-eof":
                os._exit(17)
    elif command == "live_add_scroll":
        scroll_count += 1
        with (home / "scroll-requests.jsonl").open("a", encoding="ascii") as stream:
            stream.write(json.dumps({"id": req_id, "params": params}) + "\n")
        if scroll_count == 1:
            release = home / "release-scroll"
            deadline = time.monotonic() + 8
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert release.exists(), "Host fixture did not release the first scroll receipt"
        connected = True
        if mode.startswith("scroll-unknown"):
            out = reply(req_id, ok=False, error={"code": "outcome_unknown", "presentation": "deadcells.live.unknownOutcome"},
                        scope={"kind": "process", "pid": pid})
        else:
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_complete_collector":
        assert not collector_purchased and (home / "collector-open").exists()
        assert params == {"runId": 12, "profileGeneration": 7, "menuID": 66, "id": "QuickSword"}
        collector_purchased = True
        out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_set":
        with (home / "set-requests.jsonl").open("a", encoding="ascii") as stream:
            stream.write(json.dumps(params) + "\n")
        if mode == "multiplier-feedback":
            marker = home / "hold-multiplier-reply"
            deadline = time.monotonic() + 5
            while marker.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert not marker.exists(), "held live receipt timed out"
            scope = {"kind": "process", "pid": pid}
            if (home / "reject-multiplier").exists():
                out = reply(req_id, ok=False,
                            error={"code": "action_unavailable", "presentation": "deadcells.live.actionUnavailable"},
                            scope=scope)
            elif (home / "unknown-multiplier").exists():
                out = reply(req_id, ok=False, error={
                    "code": "outcome_unknown", "presentation": "deadcells.live.unknownOutcome", "outcomeUnknown": True,
                }, scope=scope)
            else:
                if not (home / "mismatch-multiplier").exists():
                    effects[params["field"]] = params["value"]
                out = reply(req_id, result=ready_payload(), scope=scope)
        else:
            effects[params["field"]] = params["value"]
            if params["field"] == "extraJumps":
                effects["extraJumpsOverridden"] = True
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_affix":
        expected = ["FireDamage", "Pierce"][len(added)]
        assert params == {"runId": 12, "action": "add", "slot": "weapon1", "token": 2, "id": expected}
        added.append(expected)
        out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    elif command == "live_state":
        if mode == "restore-read-lost" and not (home / "lost-read").exists():
            (home / "lost-read").touch()
            os._exit(17)
        if params == {"readOnly": True}:
            if mode in ("scroll-reused", "scroll-reused-overlap"):
                if not delayed_recheck:
                    delayed_recheck = True
                    out = reply(
                        req_id,
                        result={"live": {"phase": "stale", "pid": pid, "runId": 12, "rows": []}, "connected": True},
                        scope={"kind": "process", "pid": pid},
                    )
                else:
                    connected = False
                    out = reply(
                        req_id,
                        result={"live": {"phase": "stopped", "rows": []}, "connected": False},
                        scope={"kind": "observation"},
                    )
            else:
                if mode.startswith("disconnect-"):
                    effects["extraJumps"] = 9
                else:
                    effects["gameSpeed"] = 0.5
                connected = True
                out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
        elif (home / "restart-required").exists():
            out = reply(
                req_id, ok=False,
                error={"code": "restart_required", "presentation": "deadcells.live.unknownOutcome"},
                scope={"kind": "process", "pid": pid},
            )
        elif (home / "title-screen").exists():
            connected = False
            out = reply(
                req_id,
                result={"live": {"phase": "waiting", "pid": pid, "rows": []}, "connected": False},
                scope={"kind": "process", "pid": pid},
            )
        elif (home / "miss-one-status").exists():
            (home / "miss-one-status").unlink()
            out = reply(
                req_id,
                result={"live": {"phase": "stale", "pid": pid, "runId": 12, "rows": []}, "connected": True},
                scope={"kind": "process", "pid": pid},
            )
        else:
            connected = True
            out = reply(req_id, result=ready_payload(), scope={"kind": "process", "pid": pid})
    else:
        raise AssertionError(f"unexpected command: {command}")

    if mode.startswith("held-") and command in ("disable_all", "load_profile"):
        assert not connected
        (home / "committed.jsonl").write_text(json.dumps(desired), encoding="ascii")
        release = home / "release-settings"
        deadline = time.monotonic() + 8
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert release.exists(), "settings receipt not released by Host"

    print(out, flush=True)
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
        argumentsPrefix: ["-I", "-S", "-u"]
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
if mode == "host-transitions" {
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
        model.hostDidBecomeActive()
        wait("missing held read: \(step)") {
            model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("held-" + step).path)
        }
        precondition(model.canAcceptRuntimeAction && model.desiredUnavailableReason == nil,
                     "a foreground read blocked unrelated controls")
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
if mode == "multiplier-feedback" {
    enableNativeAccessibility()
    waitForLaunchAdmission()
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
    wait("disposable multiplier peer is ready") { model.liveReady && !model.busy }
    let specs: [(String, Double, String, DeadCellsModel.ValueEdit)] = [
        ("movementSpeed", 1.25, "125%", .multiplier(.movementSpeed, 1.25)),
        ("damageMultiplier", 1.5, "150%", .multiplier(.damageMultiplier, 1.5)),
        ("cellsMultiplier", 2, "200%", .cellsMultiplier(2)),
    ]
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) {
        DeadCellsGameModule.presentationText(key: $0, arguments: $1, language: $2)
    }
    let feedback = SpeedFeedbackFixture(model.feedbackCenter, localization: localization)
    defer { feedback.window.close() }
    let hold = home.appendingPathComponent("hold-multiplier-reply")
    func mutations() -> Int { requests().filter { $0 == "live_set" }.count }
    for (id, factor, percent, edit) in specs {
        model.feedbackCenter.clearNotice()
        let previous = model.liveValue(id), count = mutations()
        try Data().write(to: hold)
        model.commitValueEdit(edit)
        wait("held live multiplier reply does not publish success for " + id) {
            model.busy && mutations() == count + 1 && model.liveValue(id) == previous
                && model.feedbackCenter.notice?.tone == .information
                && model.feedbackCenter.notice?.text.arguments == ["deadcells.field." + id, percent]
        }
        try FileManager.default.removeItem(at: hold)
        wait("confirmed live multiplier provides its applied percentage: " + id) {
            !model.busy && mutations() == count + 1 && model.liveValue(id) == factor
                && model.feedbackCenter.notice?.tone == .success
                && model.feedbackCenter.notice?.text.key == "deadcells.multiplierReceipt.applied"
                && model.feedbackCenter.notice?.text.arguments == ["deadcells.field." + id, percent]
        }
    }
    for (language, message) in [(TrainerPresentationLanguage.en, "Enemy Cell Drops applied: 200%"),
                                (.zhCN, "敌人掉落细胞倍率已应用：200%")] {
        localization.language = language
        precondition(localization.string("deadcells.multiplierReceipt.applied",
                      arguments: ["deadcells.field.cellsMultiplier", "200%"]) == message,
                     "the live fixture is missing the packaged multiplier copy")
        wait("mounted live feedback resolves in " + language.rawValue) {
            feedback.contains(message)
        }
    }

    // All value edits share one command, so the request name says which value it changes.
    var requestNames: [String] = []
    let nameObserver = session.observeStatus { _, current in
        if current.busy { requestNames.append(current.operation.key) }
    }
    model.commitValueEdit(.value("money", 4321))
    wait("live value edit settles") { !model.busy && model.liveValue("money") == 4321 }
    session.removeStatusObserver(nameObserver)
    precondition(requestNames.contains("deadcells.field.money"), "a value edit lost its name: \(requestNames)")

    let invalidReceipts: [(String, DeadCellsModel.ValueEdit)] = [
        ("reject-multiplier", .multiplier(.movementSpeed, 2)),
        ("mismatch-multiplier", .multiplier(.damageMultiplier, 2)),
        ("unknown-multiplier", .cellsMultiplier(3)),
    ]
    for (flag, edit) in invalidReceipts {
        let marker = home.appendingPathComponent(flag)
        try Data().write(to: marker)
        model.feedbackCenter.clearNotice()
        let before = mutations()
        model.commitValueEdit(edit)
        wait("live multiplier must settle without success: " + flag) {
            !model.busy && mutations() == before + 1 && model.feedbackCenter.notice?.tone != .success
                && model.feedbackCenter.notice?.text.key != "deadcells.multiplierReceipt.waiting"
        }
        try FileManager.default.removeItem(at: marker)
    }
    precondition(model.backendStatus.requiresTargetRestart, "unknown live write did not fence the old owner")
    for (language, name) in [(TrainerPresentationLanguage.en, "Enemy Cell Drops: "), (.zhCN, "敌人掉落细胞倍率：")] {
        localization.language = language
        let warning = localization.string(model.backendStatus.errorText)
        precondition(warning.hasPrefix(name), "unknown result does not name its action: \(warning)")
    }
    let before = requests()
    model.setCellsMultiplier(4)
    precondition(!model.busy && requests() == before, "fenced live edit retried or wrote again")
    session.stop(suppressTerminationError: true)
    print("deadcells_live_multiplier_receipts_bilingual_ok")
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
    } else if ["scroll-reused", "scroll-reused-overlap", "scroll-late-launch"].contains(mode) {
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
    let beforeRecheck = requests()
    let firstRead = beforeRecheck + ["live_state:readOnly"]
    var pressedDuringReceipt = false
    let overlapObserver: UUID? = mode == "scroll-reused-overlap" ? session.observeStatus { previous, current in
        // Core has published idle but not yet applied this stale receipt or run
        // its queued launch reconciliation. The actual enabled card can be
        // clicked here, and its request must remain a read-only recheck.
        guard !pressedDuringReceipt, previous.busy, !current.busy,
              previous.operation.key == "host.refreshStatus", requests() == firstRead else { return }
        pressedDuringReceipt = true
        let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
        precondition(card.primaryActionEnabled && model.live == nil && !model.connected)
        card.performPrimaryAction()
    } : nil
    defer { if let overlapObserver { session.removeStatusObserver(overlapObserver) } }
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
    } else if ["scroll-reused", "scroll-reused-overlap", "scroll-late-launch"].contains(mode) {
        func reconcileOnMainQueue() {
            var reached = false
            DispatchQueue.main.async { reached = true }
            wait("queued Host reconciliation settled") { reached && !model.busy }
        }
        if mode != "scroll-reused-overlap" {
            wait("the previous scroll must settle before its owner can be checked") {
                !model.busy && requests() == firstRead
            }
        }
        if mode == "scroll-late-launch" {
            precondition(model.liveReady && model.gameSpeed == 0.5)
        } else {
            if mode == "scroll-reused" {
                reconcileOnMainQueue()
                precondition(requests() == firstRead)
                precondition(model.live == nil && !model.connected && !model.canPerformRunAction("addScroll"))
                let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
                precondition(card.primaryActionEnabled)
                card.performPrimaryAction()
            } else {
                wait("manual recheck raced the first read-only receipt") { pressedDuringReceipt }
            }
            wait("second read-only recheck settled") {
                !model.busy && requests().count >= firstRead.count + 1
            }
            reconcileOnMainQueue()
            precondition(requests() == firstRead + ["live_state:readOnly"],
                         "manual recheck dispatched something other than a read-only observation: \(requests())")
            precondition(model.live == nil && !model.connected && !model.canPerformRunAction("addScroll")
                         && model.connectionDetailText.key == "deadcells.status.connectionUnavailable",
                         "manual recheck must not reconnect to a reused PID")
            if mode == "scroll-reused-overlap" { print("deadcells_scroll_reused_overlap_read_only_ok") }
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
    // Keep the original row's write binding and drive its production drag
    // reducer. The replacement run may be ready by the time pointer-up arrives.
    let dragGeneration = model.editGeneration
    let speedBinding = DeadCellsGameSpeedRow(model: model).sliderValue(generation: dragGeneration)
    let mapping = TrainerSliderMapping.wholeGameSpeed
    let geometry = TrainerSliderGeometry(width: 200, thumbDiameter: 20)
    let pointer = geometry.x(at: 1)
    let current = mapping.position(for: speedBinding.wrappedValue)
    var drag = TrainerSliderDrag()
    let preview = drag.update(startX: geometry.x(at: current), pointerX: pointer,
                              currentPosition: current, geometry: geometry)
    precondition(drag.isActive && preview == 1, "fixture did not hold a valid drag")
    model.disconnectFromHost()
    if mode == "unknown" {
        wait("an unknown reset must close the target trust gate") {
            model.backendStatus.requiresTargetRestart && !model.busy
        }
        precondition(model.desiredUnavailableReason?.key == "host.backend.admission.targetRestartRequired")
        let desiredSpeedLog = home.appendingPathComponent("speed-desired-requests.log")
        let desiredBeforeRelease = try? Data(contentsOf: desiredSpeedLog)
        let beforeRelease = requests()
        let disabledSpeed = model.gameSpeed
        let released = drag.finish(pointerX: pointer, geometry: geometry)!
        let nextSpeed = mapping.value(at: mapping.settledPosition(released))
        precondition(nextSpeed != disabledSpeed, "stale write would be an uninformative no-op")
        speedBinding.wrappedValue = nextSpeed
        precondition(model.gameSpeed == disabledSpeed, "stale release changed the read-only speed")
        checkReadOnlyAfterUnknown()
        precondition(requests().dropFirst(beforeRelease.count).allSatisfy { $0 == "live_state:readOnly" }
                         && (try? Data(contentsOf: desiredSpeedLog)) == desiredBeforeRelease,
                     "old speed pointer release issued a mutation against a read-only target")
        print("deadcells_speed_disabled_stale_drag_no_write_ok")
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

        precondition(model.editGeneration != dragGeneration, "reconnect reused the old edit generation")
        let beforeRelease = requests()
        let desiredSpeedLog = home.appendingPathComponent("speed-desired-requests.log")
        let desiredBeforeRelease = try? Data(contentsOf: desiredSpeedLog)
        let reconnectedSpeed = model.gameSpeed
        let released = drag.finish(pointerX: pointer, geometry: geometry)!
        let nextSpeed = mapping.value(at: mapping.settledPosition(released))
        precondition(nextSpeed != reconnectedSpeed, "stale write would be an uninformative no-op")
        speedBinding.wrappedValue = nextSpeed
        model.refreshFromHost()
        wait("post-release read must finish") { !model.busy && requests().count > beforeRelease.count }
        precondition(requests().dropFirst(beforeRelease.count).allSatisfy { $0.hasPrefix("live_state") }
                         && (try? Data(contentsOf: desiredSpeedLog)) == desiredBeforeRelease
                         && model.gameSpeed == reconnectedSpeed,
                     "old speed pointer release wrote into the replacement session")
        print("deadcells_speed_reconnect_stale_drag_no_write_ok")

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
    module = json.loads((ROOT / "Modules/deadcells/module.json").read_text(encoding="utf-8"))
    protocol = str(module["protocolVersion"])
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-lifecycle-") as directory:
        temp = Path(directory).resolve()
        harness = temp / "Harness.swift"
        worker = temp / "worker.py"
        binary = temp / "deadcells-lifecycle"
        harness.write_text("import AppKit\nimport Foundation\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        worker.write_text(WORKER.replace("__MODULE_PROTOCOL__", protocol), encoding="utf-8")
        feedback_assets = temp / "multiplier-assets"
        tables = feedback_assets / "Modules/deadcells"
        tables.mkdir(parents=True)
        for table in (ROOT / "Modules/deadcells/frontend/Presentation/Localization").glob("deadcells.*.json"):
            shutil.copyfile(table, tables / table.name)
        for language in ("en", "zh-CN"):
            shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", temp / f"{language}.lproj")
        build_offline_fixture(
            "deadcells_host_lifecycle",
            games=("deadcells",),
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                ROOT / "tests/fixtures/swift/SpeedFeedbackFixture.swift",
                harness,
            ],
            output=binary,
            cwd=temp,
        )
        for mode in (
            "multiplier-feedback",
            "restore-success",
            "restore-mismatch",
            "restore-lost",
            "restore-read-lost",
            "scroll-unknown",
            "scroll-unknown-card",
            "held-profile",
            "held-newer",
            "held-reset",
            "host-transitions",
            "occupied",
            "disconnect-eof",
            "disconnect-refused",
            "disconnect-late",
            "disconnect-unknown",
            "scroll-reused",
            "scroll-reused-overlap",
            "scroll-late-launch",
            "scroll-replaced",
            "clean",
            "unknown",
            "title-screen",
        ):
            home = temp / mode
            home.mkdir()
            passive = mode in ("host-transitions", "occupied")
            script = worker
            if passive:
                script = home / "host-observation.py"
                script.write_text(HOST_OBSERVATION_WORKER.replace("__MODULE_PROTOCOL__", protocol), encoding="utf-8")
            result = launch_fixture(
                [str(binary), FixtureWorker(sys.executable), str(script)],
                journey=f"deadcells.live_lifecycle.{mode}",
                provisional=True,
                diagnostics=[
                    home / "host.log",
                    home / "live-requests.log",
                    home / "scroll-requests.jsonl",
                    home / "set-requests.jsonl",
                ],
                cwd=temp,
                env={
                    **os.environ,
                    "HOME": str(home),
                    "CFFIXED_USER_HOME": str(home),
                    "TMPDIR": str(home),
                    "MGT_DEADCELLS_FIXTURE_MODE": mode,
                    **({"MGT_MODULE_RESOURCES_ROOT": str(feedback_assets)} if mode == "multiplier-feedback" else {}),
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
                (home / "live-requests.log").read_text(encoding="ascii") if (home / "live-requests.log").exists() else "",
            )
            if mode == "multiplier-feedback":
                marker = "deadcells_live_multiplier_receipts_bilingual_ok"
                assert marker in result.stdout.splitlines(), result.stdout
                writes = [json.loads(line) for line in (home / "set-requests.jsonl").read_text().splitlines()]
                assert writes == [
                    {"field": "movementSpeed", "value": 1.25}, {"field": "damageMultiplier", "value": 1.5},
                    {"field": "cellsMultiplier", "value": 2},
                    {"field": "money", "value": 4321}, {"field": "movementSpeed", "value": 2.0},
                    {"field": "damageMultiplier", "value": 2.0}, {"field": "cellsMultiplier", "value": 3},
                ], writes
                assert [type(row["value"]) for row in writes] == [float, float, int, int, float, float, int], writes
                print(marker)
                continue
            if mode == "scroll-reused-overlap":
                marker = "deadcells_scroll_reused_overlap_read_only_ok"
                assert marker in result.stdout.splitlines(), result.stdout
                print(marker)
            if mode.startswith("restore-"):
                assert (home / "applied").exists() == (mode != "restore-read-lost")
                continue
            if mode.startswith("held-"):
                snapshot = json.loads((home / "committed.jsonl").read_text())
                replay = [json.loads(row) for row in (home / "restored.jsonl").read_text().splitlines()]
                assert snapshot["infiniteHealth"] is False and snapshot["gameSpeed"] == 1
                assert snapshot["movementSpeed"] == (1.25 if mode == "held-profile" else 1)
                assert replay == [{**snapshot, "gameSpeed": 1.5 if mode == "held-newer" else 1}]
                assert (home / "applied").exists()
                continue
            if mode == "host-transitions":
                sets = [json.loads(line) for line in (home / "set-requests.jsonl").read_text().splitlines()]
                assert sets == [{"field": "money", "value": 73}], sets
                continue
            if mode == "occupied":
                assert not (home / "live-requests.log").exists()
                continue
            if mode == "title-screen":
                continue
            if mode == "clean":
                assert (home / "lost.log").read_text().splitlines() == ["lost"]
                restored = [json.loads(line) for line in (home / "restored.jsonl").read_text().splitlines()]
                assert [(s["infiniteHealth"], s["movementSpeed"], s["gameSpeed"]) for s in restored] == [
                    (True, 1.75, 1),
                    (False, 1, 1),
                    (True, 1.75, 1),
                ], restored
                sets = [
                    json.loads(row) for row in (home / "set-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                assert sets == [
                    {"field": field, "value": True}
                    for field in ("invincible", "unlimitedJumps", "noMalaise", "lifeLock")
                ] + [{"field": "lifeLock", "value": False}, {"field": "extraJumps", "value": 5}], sets
            if mode == "unknown":
                marker = "deadcells_speed_disabled_stale_drag_no_write_ok"
                assert marker in result.stdout, result.stdout
                print(marker)
            if mode != "unknown" and not mode.startswith("disconnect-"):
                records = [
                    json.loads(row) for row in (home / "scroll-requests.jsonl").read_text(encoding="ascii").splitlines()
                ]
                assert len(records) == 1 and records[0]["params"] == {"runId": 12}, records
    print("deadcells_live_lifecycle_test_ok")


if __name__ == "__main__":
    main()
