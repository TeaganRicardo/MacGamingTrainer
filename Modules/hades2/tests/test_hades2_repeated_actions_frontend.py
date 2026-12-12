MGT_PLATFORM = "macos"

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from macos_fixture_policy import launch_fixture, FixtureWorker
from hades2_panels_journey_budgets import JOURNEY_BUDGETS
from swift_test_compiler import compile_swift_test
import json
"""Exercise the Hades input admission seam without starting or attaching to the game."""
import os
import shutil
import subprocess
import sys
import tempfile
import textwrap
from pathlib import Path

if sys.platform != "darwin":
    raise SystemExit("macOS-only Hades repeated-action model test")

ROOT = Path(__file__).resolve().parents[3]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc and python3 required")

worker = r'''
import argparse, json, pathlib, sys, time
parser = argparse.ArgumentParser()
parser.add_argument("--game", required=True)
args = parser.parse_args()
log = pathlib.Path(__file__).with_suffix(".commands.jsonl")
enable_count = 0
world_lease = None
modal_request = None
for line in sys.stdin:
    request = json.loads(line)
    with log.open("a", encoding="utf-8") as file:
        file.write(json.dumps(request, sort_keys=True) + "\n")
    if request["command"] in ("status", "scan"):
        held = log.with_suffix(".hold_refresh")
        if held.exists():
            held.unlink()
            release = log.with_suffix(".release_refresh")
            deadline = time.monotonic() + 5
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(.01)
            assert release.exists(), "fixture did not release Refresh"
            release.unlink()
            print(json.dumps({
                "type": "result", "id": request["id"], "protocolVersion": 6,
                "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game,
                "ok": True, "result": {},
            }), flush=True)
            continue
    # Special reward deliberately exceeds the old fixed 0.26s wait:
    # dispatch logging happens before this delay and before Host completion.
    if request["command"] == "spawn_reward" and request["params"].get("reward") == "SpecialDrop":
        time.sleep(0.45)
    elif request["command"] in ("spawn_reward", "set_desired", "set_boon_rarity_desired"):
        time.sleep(0.16)
    world_mode_path = log.with_suffix(".world_mode")
    world_mode = world_mode_path.read_text(encoding="utf-8").strip() if world_mode_path.exists() else "default"
    outcome_unknown = request["command"] == "apply_world_exit" and world_mode == "unknown_outcome"
    if request["command"] == "apply_world_exit" and not outcome_unknown:
        world_lease = {
            "room": request["params"]["room"],
            "leaseToken": "fixture-lease:" + request["id"],
        }
        if "reward" in request["params"]:
            world_lease["reward"] = request["params"]["reward"]
    elif request["command"] == "cancel_world_exit":
        world_lease = None
    exit_row = {
        "doorToken": "fixture-exit:1",
        "objectId": 1,
        "ordinal": 1,
        "roomName": "F_Combat01",
        "roomKind": "combat",
        "reward": "RoomMoneyDrop",
        "targets": [
            {"kind": "reward", "id": "MaxManaDropBig"},
            {"kind": "roomCategory", "id": "combat", "acceptsReward": True},
            {"kind": "roomCategory", "id": "story"},
        ],
    }
    if world_lease is not None:
        exit_row["activeLease"] = world_lease
    if world_mode == "multi_exits":
        # #832: the game's rules warn and stay selectable; only a probe
        # error refuses.
        exit_row["targets"] = [
            {"kind": "reward", "id": "MaxManaDropBig"},
            {"kind": "reward", "id": "RoomMoneyDrop", "warning": "reward_not_available"},
            {"kind": "reward", "id": "MaxHealthDrop", "enabled": False,
             "reason": "reward_eligibility_probe_error"},
            {"kind": "roomCategory", "id": "combat", "acceptsReward": True,
             "warning": "native_forced_room_present"},
            {"kind": "roomCategory", "id": "story", "warning": "max_creations_this_run"},
            {"kind": "reward", "id": "FutureRewardA"},
            {"kind": "reward", "id": "FutureRewardB"},
            {"kind": "roomCategory", "id": "F_UnmappedWarden98", "acceptsReward": True},
            {"kind": "roomCategory", "id": "F_UnmappedWarden99", "acceptsReward": True},
        ]
        exits_payload = [
            exit_row,
            {
                "doorToken": "fixture-exit:2",
                "objectId": 2,
                "ordinal": 2,
                "roomName": "F_Story01",
                "roomKind": "story",
                "reward": "MetaCardPointsCommonDrop",
                "targets": [
                    {"kind": "reward", "id": "WeaponUpgrade"},
                    {"kind": "roomCategory", "id": "combat", "acceptsReward": True},
                    {"kind": "roomCategory", "id": "story"},
                ],
            },
            {
                "doorToken": "fixture-exit:3",
                "objectId": 3,
                "ordinal": 3,
                "roomName": "F_MiniBoss01",
                "reward": "MaxHealthDrop",
                "targets": [],
            },
        ]
    elif world_mode == "stale_exit":
        exits_payload = [
            {
                "doorToken": "fixture-exit:2",
                "objectId": 2,
                "ordinal": 2,
                "roomName": "F_Story01",
                "roomKind": "story",
                "reward": "MetaCardPointsCommonDrop",
                "targets": [
                    {"kind": "reward", "id": "WeaponUpgrade"},
                    {"kind": "roomCategory", "id": "combat", "acceptsReward": True},
                    {"kind": "roomCategory", "id": "story"},
                ],
            },
        ]
    elif world_mode == "empty_exits":
        exits_payload = []
    else:
        exits_payload = [exit_row]
    observed = {"connected": False, "hasCurrentRuntimeObservations": False, "status": "disconnected"} if world_mode == "disconnected" else {
        "connected": True,
        "capabilities": {
            "spawnReward": True,
            "specialChoice": True,
            "acquireExactReward": True,
            "acquireChaosPair": True,
            "sellTraits": True,
            "worldActions": world_mode != "no_world_cap",
        },
        "occurrenceTargets": [{"id": "shop:Charon", "kind": "shop", "sourceId": "Charon"}],
        "worldActions": {"exits": exits_payload},
    }
    if request["command"] == "apply_world_occurrence":
        observed["worldActions"]["occurrence"] = {
            "target": request["params"]["target"], "leaseToken": request["id"],
        }
    success = True
    if request["command"] == "open_special_choice":
        modal_request = request["id"]
        success = not log.with_suffix(".refuse_modal").exists()
        observed["lastAction"] = {"requestId": modal_request, "command": "open_special_choice",
                                  "outcome": "accepted" if success else "failed"}
    if request["command"] == "status" and modal_request and log.with_suffix(".open_modal").exists():
        observed["lastAction"] = {"requestId": modal_request, "command": "open_special_choice", "outcome": "opened"}
    if request["command"] == "set_desired":
        feature = request["params"]["feature"]
        value = request["params"]["value"]
        observed["desiredFeatures"] = {feature: value}
        if feature == "gameSpeed":
            held = log.with_suffix(".hold_speed")
            if held.exists() and float(held.read_text(encoding="utf-8")) == value:
                held.unlink()
                release = log.with_suffix(".release_speed")
                deadline = time.monotonic() + 5
                while not release.exists() and time.monotonic() < deadline:
                    time.sleep(.01)
                assert release.exists(), "fixture did not release speed acknowledgement"
                release.unlink()
            observed["gameSpeed"] = value
        if feature == "invincibility" and value:
            enable_count += 1
            if enable_count == 3:
                success = False
                observed["desiredFeatures"] = {feature: False}
    if request["command"] == "reset_desired":
        observed["connected"] = False
        observed["desiredFeatures"] = {"invincibility": False}
        observed["gameSpeed"] = 1.0
    if request["command"] == "set_boon_rarity_desired":
        success = request["params"]["target"] == "Rare"
        observed["boonRarity"] = request["params"] if success else {
            "target": "Epic", "multiplier": 100,
            "forceLegendary": False, "forceDuo": False,
        }
    response = {
        "type": "result", "id": request["id"], "protocolVersion": 6,
        "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": success,
        "result" if success else "state": observed,
    }
    if outcome_unknown:
        response = {
            "type": "result", "id": request["id"], "protocolVersion": 6,
            "moduleProtocolVersion": __MGT_MODULE_PROTOCOL__, "gameID": args.game, "ok": False,
            "state": observed,
            "error": {
                "code": "outcome_unknown", "presentation": "hades2.error.worldActionUnavailable",
                "diagnostic": "synthetic lost world-exit reply", "outcomeUnknown": True,
            },
        }
    elif not success:
        response["error"] = {
            "code": "invalid_request", "presentation": "hades2.error.invalidRequest",
            "diagnostic": "synthetic rejected request",
        }
    print(json.dumps(response), flush=True)
'''

harness = r'''
import Foundation
import AppKit
import SwiftUI

func fail(_ detail: String) -> Never {
    fputs("FAIL: \(detail)\n", stderr)
    exit(1)
}
func check(_ value: @autoclosure () -> Bool, _ detail: String) {
    if !value() { fail(detail) }
}
func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}
func loggedCommands(at url: URL) -> [[String: Any]] {
    guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return contents.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}
@MainActor
func waitForIdle(_ model: Hades2TrainerModel, logURL: URL, phase: String) {
    let timeout: TimeInterval = 5.0
    let deadline = Date().addingTimeInterval(timeout)
    while (model.busy || !model.canAcceptRuntimeAction || !model.backendAvailable)
          && Date() < deadline {
        pump(0.02)
    }
    guard !model.busy && model.canAcceptRuntimeAction && model.backendAvailable else {
        let dispatched = loggedCommands(at: logURL).suffix(12).map { row in
            "\(row["command"] as? String ?? "?")#\(row["id"] as? String ?? "?")"
        }.joined(separator: ", ")
        fail("idle gate timeout [\(phase)] after \(timeout)s; busy=\(model.busy) "
             + "admissible=\(model.canAcceptRuntimeAction) backend=\(model.backendAvailable) "
             + "connected=\(model.connected) status=\(model.status) error=\(model.error) "
             + "dispatched=[\(dispatched)]")
    }
}
func makeReward(
    _ id: String, group: String = "pickup", acquisitionMode: String = "",
    rarities: [String] = [], supportsLevel: Bool = false, sourceId: String = "Pickup",
    kind: String = "consumable"
) -> BoonOption {
    BoonOption(
        id: id, name: id, englishName: id, category: "Pickup",
        englishCategory: "Pickup", kind: kind, group: group,
        targetID: id, officialName: true, sectionTitle: sourceId,
        englishSectionTitle: sourceId, sourceId: sourceId,
        sourceName: sourceId, sourceEnglishName: sourceId,
        nativeChoice: false, nativeChoiceTitle: "",
        nativeChoiceEnglishTitle: "", acquisitionMode: acquisitionMode,
        rarities: rarities, supportsLevel: supportsLevel,
        sortSection: 1, sortGroup: 1, sortOrder: 1
    )
}
func textFields(in view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(textFields(in:))
}

@main
struct Main {
    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        check(args.count == 3, "expected python and fake worker paths")
        let workerURL = URL(fileURLWithPath: args[2])
        let logURL = workerURL.deletingPathExtension().appendingPathExtension("commands.jsonl")
        let process = BackendProcess(
            executableURL: URL(fileURLWithPath: args[1]),
            argumentsPrefix: ["-u"],
            forceKillDelay: 0.10
        )
        // Permit an ordinary burst but make saturation deterministic with four presses.
        let session = TrainerBackendSession(client: BackendClient(process: process, maxQueueDepth: 2))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(
                url: workerURL.deletingLastPathComponent().appendingPathComponent("fixture.log")
            ),
            backendScriptURL: workerURL) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: workerURL.deletingLastPathComponent(),
                shortcutDefaults: InMemoryDefaults())
        }

        let startupDeadline = Date().addingTimeInterval(5.0)
        while (!model.backendAvailable || model.busy || !model.canAcceptRuntimeAction)
              && Date() < startupDeadline { pump(0.04) }
        check(model.backendAvailable,
              "fake backend must become available; session.started=\(session.isStarted) running=\(session.isRunning) status=\(model.status) error=\(model.error)")
        pump(0.12)
        try? FileManager.default.removeItem(at: logURL)
        model.connected = true
        model.status = "ready"
        model.scene = "run"
        model.capabilities = ["spawnReward": true, "specialChoice": true, "worldActions": true]
        let reward = makeReward("MaxManaDropBig")
        model.boons = [reward]
        model.selectedPickupReward = reward.id

        check(model.canSpawnReward, "baseline spawn should be available")
        model.spawnBoon(reward.id)
        check(!model.canOpenSpecialChoice,
              "native-choice modal must remain exclusive while drop commands are pending")
        check(model.canSpawnReward,
              "GUI spawn must remain enabled while the first request is pending")
        model.spawnBoon(reward.id)
        model.spawnBoon(reward.id)
        check(model.canSpawnReward,
              "GUI spawn must remain enabled during a queued burst")
        // Disable All cannot overtake outstanding one-shot commands, nor may
        // it be queued behind them: its native GUI already forbids doing so.
        model.performShortcut(.disableAll)
        check(model.canSpawnReward,
              "rejected Disable All must not suppress pending repeatable spawns")
        waitForIdle(model, logURL: logURL, phase: "three GUI spawns")
        let disableRequests = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "disable_all"
        }
        check(disableRequests.isEmpty,
              "Disable All shortcut bypassed the outstanding-spawn barrier: \(disableRequests)")

        let spawned = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "spawn_reward"
        }
        check(spawned.count == 3,
              "the three presses must produce three non-coalesced commands; got \(spawned.count)")
        let ids = spawned.compactMap { $0["id"] as? String }
        check(Set(ids).count == 3, "repeated one-shots must have distinct request IDs")
        check(model.canSpawnReward, "button must be enabled again after the burst")

        // Hotkey actions use the same entrypoint as the Carbon callback.
        // A rapid repeated one-shot must not be dropped by a global busy guard.
        model.performShortcut(.spawnPickup)
        model.performShortcut(.spawnPickup)
        check(model.canSpawnReward, "shortcut burst must not disable GUI spawn")
        waitForIdle(model, logURL: logURL, phase: "two shortcut spawns")
        let repeated = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "spawn_reward"
        }
        check(repeated.count == 5,
              "two repeated shortcut presses must add two commands, got \(repeated.count)")

        // A non-spawn request remains an ordering barrier for GUI spawn.
        // This keeps native modals and unrelated owner changes safe.
        check(model.canEditDesired, "durable shortcuts require backend availability")
        model.performShortcut(.invincibility)
        check(!model.canSpawnReward,
              "unrelated pending desired update must retain the original admission barrier")
        model.performShortcut(.invincibility)
        check(!model.invincibility, "two hotkeys must toggle back before replies")
        let intervalEnd = Date().addingTimeInterval(0.48)
        while Date() < intervalEnd {
            pump(0.012)
            check(!model.invincibility,
                  "older acknowledgement overwrote a later hotkey's pending intent")
        }
        model.performShortcut(.invincibility)
        waitForIdle(model, logURL: logURL, phase: "three durable toggles")
        let toggles = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "set_desired"
        }
        let values = toggles.compactMap {
            ($0["params"] as? [String: Any])?["value"] as? Bool
        }
        check(values == [true, false, true],
              "rapid toggles lost or inverted an intent: \(values)")
        check(model.invincibility, "final desired state did not follow the last shortcut")

        // The backend may reject a later requested state while returning the
        // last authoritative desired value. Optimistic UI must reconcile it.
        model.performShortcut(.invincibility)
        waitForIdle(model, logURL: logURL, phase: "explicit toggle disable")
        check(!model.invincibility, "explicit disable did not settle")
        model.performShortcut(.invincibility)
        waitForIdle(model, logURL: logURL, phase: "rejected feature enable")
        check(!model.invincibility,
              "rejected enable retained an optimistic value against the backend's explicit state")

        model.setBoonRarity(target: model.boonRarityTarget, forceLegendary: true, forceDuo: model.boonForceDuo)
        waitForIdle(model, logURL: logURL, phase: "rejected boon rarity")
        check(!model.boonForceLegendary,
              "failed boon rarity edit retained an optimistic forced legendary value")

        // Speed keys may arrive faster than replies. The first acknowledgement
        // cannot overwrite the newer desired value used by the next key press.
        model.applyBackendPayload(["gameSpeed": 1.0])
        model.performShortcut(.increaseGameSpeed)
        model.performShortcut(.increaseGameSpeed)
        check(abs(model.gameSpeed - 1.2) < 0.0001, "speed shortcut burst did not accumulate")
        let speedReplyWindow = Date().addingTimeInterval(0.40)
        while Date() < speedReplyWindow {
            pump(0.012)
            check(abs(model.gameSpeed - 1.2) < 0.0001,
                  "older speed acknowledgement overwrote the later pending intent")
        }
        waitForIdle(model, logURL: logURL, phase: "two speed increases")
        model.performShortcut(.decreaseGameSpeed)
        waitForIdle(model, logURL: logURL, phase: "one speed decrease")
        check(abs(model.gameSpeed - 1.1) < 0.0001, "speed decrease used stale input")
        func loggedSpeedValues() -> [Double] {
            loggedCommands(at: logURL).compactMap { row in
                guard let params = row["params"] as? [String: Any],
                      params["feature"] as? String == "gameSpeed" else { return nil }
                return params["value"] as? Double
            }
        }
        let speedValues = loggedSpeedValues()
        check(speedValues.count == 3 && abs(speedValues[0] - 1.1) < 0.0001
              && abs(speedValues[1] - 1.2) < 0.0001 && abs(speedValues[2] - 1.1) < 0.0001,
              "speed keys did not preserve the ordered desired values: \(speedValues)")

        // A full queue must reject the latest key without dropping the prior
        // admitted value or its protection from older acknowledgements.
        let holdSpeed = logURL.deletingPathExtension().appendingPathExtension("hold_speed")
        let releaseSpeed = logURL.deletingPathExtension().appendingPathExtension("release_speed")
        try "1.3".write(to: holdSpeed, atomically: true, encoding: .utf8)
        for _ in 0..<4 { model.performShortcut(.increaseGameSpeed) }
        check(model.backendStatus.errorCode == "backend_queue_full", "speed key did not saturate the queue")
        check(abs(model.gameSpeed - 1.4) < 0.0001,
              "queue-full speed shortcut left \(model.gameSpeed) visible instead of 1.4")

        // Queue-full has no reply payload. Do not show a different button
        // state or rarity after Core reports the request was never sent.
        var rejectedToggle: Bool?
        model.feature(.infiniteMana, value: true) { rejectedToggle = $0 }
        check(rejectedToggle == false && !model.infiniteMana && !model.isFeatureActivationPending(.infiniteMana),
              "unsent toggle changed the acknowledged value or left pending state")
        var rejectedRarity: Bool?
        model.setBoonRarity(target: "Common", forceLegendary: true, forceDuo: true) { rejectedRarity = $0 }
        check(rejectedRarity == false && model.boonRarityTarget == "Epic"
              && !model.boonForceLegendary && !model.boonForceDuo,
              "unsent rarity changed one of the acknowledged controls")
        // Multiplier text is only submitted through the completion path,
        // which does not issue the edit while the transport queue is busy.
        let oldMultiplier = model.moneyMultiplier
        let rejectedMultiplier = model.completeTextEdit(.multiplier("moneyMultiplier"),
            text: "9", generation: model.editGeneration)
        check(Double(rejectedMultiplier) == oldMultiplier && model.moneyMultiplier == oldMultiplier,
              "a busy multiplier completion accepted a new value")

        // The first reply arrives and the second dispatch frees a queue slot.
        // Hold that reply so the next key must use the newest queued value.
        let speedDispatchDeadline = Date().addingTimeInterval(5)
        while FileManager.default.fileExists(atPath: holdSpeed.path) && Date() < speedDispatchDeadline {
            pump(0.01)
        }
        check(!FileManager.default.fileExists(atPath: holdSpeed.path), "second speed request did not start")
        check(abs(model.gameSpeed - 1.4) < 0.0001,
              "older speed reply overwrote the last admitted value after queue rejection")
        model.performShortcut(.increaseGameSpeed)
        check(abs(model.gameSpeed - 1.5) < 0.0001, "speed key after queue rejection did not start from 1.4")
        try Data().write(to: releaseSpeed)
        waitForIdle(model, logURL: logURL, phase: "speed keys after queue saturation")
        let saturatedSpeedValues = loggedSpeedValues().dropFirst(speedValues.count)
        check(Array(saturatedSpeedValues) == [1.2, 1.3, 1.4, 1.5],
              "queue-full speed request dispatched or changed the next value: \(saturatedSpeedValues)")

        // Reject newer changes to the same controls while two earlier
        // edits wait in the full queue. Continue showing those earlier
        // admitted values, including the toggle's pending marker.
        let holdIntent = logURL.deletingPathExtension().appendingPathExtension("hold_refresh")
        let releaseIntent = logURL.deletingPathExtension().appendingPathExtension("release_refresh")
        let beforeHeldIntents = loggedCommands(at: logURL).count
        try Data().write(to: holdIntent)
        model.refreshFromHost()
        model.feature(.infiniteMana, value: true)
        model.setBoonRarity(target: "Rare", forceLegendary: true, forceDuo: false)
        rejectedToggle = nil
        rejectedRarity = nil
        model.feature(.infiniteMana, value: false) { rejectedToggle = $0 }
        model.setBoonRarity(target: "Common", forceLegendary: false, forceDuo: true) { rejectedRarity = $0 }
        check(rejectedToggle == false && model.infiniteMana && model.isFeatureActivationPending(.infiniteMana),
              "rejected replacement removed an earlier admitted toggle")
        check(rejectedRarity == false && model.boonRarityTarget == "Rare"
              && model.boonForceLegendary && !model.boonForceDuo,
              "rejected replacement changed an earlier admitted rarity")
        try Data().write(to: releaseIntent)
        waitForIdle(model, logURL: logURL, phase: "held desired edits")
        let heldCommands = Array(loggedCommands(at: logURL).dropFirst(beforeHeldIntents))
        check(heldCommands.map { $0["command"] as? String ?? "" } ==
              ["status", "set_desired", "set_boon_rarity_desired"],
              "rejected desired edits reached the worker")
        check(model.infiniteMana && !model.isFeatureActivationPending(.infiniteMana)
              && model.boonRarityTarget == "Rare" && model.boonForceLegendary && !model.boonForceDuo,
              "admitted desired edits did not settle to their acknowledged values")

        // Row 1 now owns one exact generated exit. Rapid shortcut repetition
        // must not create a second lease while the first Apply is in flight.
        check(model.selectedWorldExit?.doorToken == "fixture-exit:1"
              && model.selectedWorldExitTarget == "combat>" + reward.id,
              "fixture did not project the exact-exit World Action selection")
        check(model.canSelectWorldExitTarget,
              "idle selected exit did not enable local target selection")
        model.performShortcut(.applyWorldExit)
        check(!model.canAcceptRuntimeAction && model.canSelectWorldExitTarget
              && !model.selectedWorldExitActionAvailable,
              "blocking Apply request must keep local target picker enabled while gating Apply")
        check(!model.canAcceptRuntimeAction && model.canSelectWorldOccurrence
              && model.canSelectWorldOccurrenceTarget,
              "blocking Apply request incorrectly disabled the occurrence picker")
        model.performShortcut(.applyWorldExit)
        waitForIdle(model, logURL: logURL, phase: "exact-exit world action")
        let worldExitRequests = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "apply_world_exit"
        }
        check(worldExitRequests.count == 1,
              "rapid hotkey duplicated an exact-exit World Action: \(worldExitRequests.count)")
        check(model.selectedWorldExitLease?.room == "combat"
              && model.selectedWorldExitLease?.reward == reward.id
              && model.selectedWorldExitTarget == "combat>" + reward.id,
              "successful Apply was not latched from the authoritative backend lease")
        let applyParams = worldExitRequests.first?["params"] as? [String: Any]
        check(applyParams?["doorToken"] as? String == "fixture-exit:1"
              && applyParams?["room"] as? String == "combat"
              && applyParams?["reward"] as? String == reward.id
              && applyParams?["kind"] == nil && applyParams?["target"] == nil,
              "Apply did not carry the room type and reward together: \(String(describing: applyParams))")
        check(model.selectedWorldExitWillUndo && model.selectedWorldExitActionAvailable && model.canSelectWorldExitTarget,
              "active exit did not expose Undo and a replacement choice")

        model.selectedWorldExitTarget = "story"
        check(!model.selectedWorldExitWillUndo && model.selectedWorldExitActionAvailable,
              "a different choice did not offer Apply while the prior choice was active")
        model.performShortcut(.applyWorldExit)
        waitForIdle(model, logURL: logURL, phase: "exact-exit replacement")
        check(model.selectedWorldExitLease?.room == "story" && model.selectedWorldExitWillUndo,
              "replacement did not become the active undo owner")

        model.performShortcut(.applyWorldExit)
        waitForIdle(model, logURL: logURL, phase: "exact-exit cancel")
        let worldExitCancels = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "cancel_world_exit"
        }
        check(worldExitCancels.count == 1,
              "second Apply press did not cancel the exact active lease")
        check(model.selectedWorldExitLease == nil && !model.selectedWorldExitWillUndo,
              "backend cancellation observation did not release the pressed state")
        check(model.canSelectWorldExitTarget,
              "native cancellation did not restore target-picker selection")

        // A room can admit the target after the last status. Returning to
        // the trainer must retire the old Cancel action without a manual refresh.
        check(model.toggleNextOccurrence(), "occurrence Apply was not submitted")
        waitForIdle(model, logURL: logURL, phase: "arm occurrence")
        check(model.status == "ready" && model.activeWorldOccurrenceTarget == "shop:Charon",
              "Apply did not arm the occurrence in a ready game")
        let beforeRefocus = loggedCommands(at: logURL).count
        model.hostDidBecomeActive()
        waitForIdle(model, logURL: logURL, phase: "return after occurrence")
        check(model.activeWorldOccurrenceTarget == nil && model.canSelectWorldOccurrenceTarget,
              "returning after native occurrence left the Cancel action armed")
        model.hostDidBecomeActive()
        waitForIdle(model, logURL: logURL, phase: "return after settlement")
        check(loggedCommands(at: logURL).dropFirst(beforeRefocus).map { $0["command"] as? String } == ["status"],
              "returning after settlement polled or replayed the occurrence")

        // Issue #720 model/eligibility regressions: multi-door repair without
        // stale cross-door target carryover, mid-flight target preservation
        // across unrelated blocking requests, empty targets, stale exits,
        // empty exits, and capability/connection revocation.
        let worldModeURL = logURL.deletingPathExtension().appendingPathExtension("world_mode")
        try "multi_exits".write(to: worldModeURL, atomically: true, encoding: .utf8)
        model.refreshFromHost()
        waitForIdle(model, logURL: logURL, phase: "multi_exits refresh")
        check(model.worldActionExits.count == 3 && model.canSelectWorldExit,
              "multi_exits snapshot did not populate exits")
        // The current-door identity stays prominent; its room and reward
        // are secondary visual metadata in both the menu and the closed value.
        do {
            let priorBoons = model.boons
            var describedReward = makeReward("RoomMoneyDrop")
            describedReward.officialDescription = [
                "en": .init(text: "A pouch of Obol.", unavailableValues: false),
                "zh-CN": .init(text: "一袋金币。", unavailableValues: false),
            ]
            model.boons = [describedReward]
            defer { model.boons = priorBoons }
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.finishLaunching()
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix,
                                                    resolver: Hades2GameModule.presentationText)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: Hades2RoomsSection(model: model)
                .frame(width: 760).trainerTheme(.standard).environmentObject(localization))
            window.contentView = host
            defer { window.close() }
            func findPopup(_ view: NSView, by matches: (NSPopUpButton) -> Bool) -> NSPopUpButton? {
                if let button = view as? NSPopUpButton, matches(button) { return button }
                for subview in view.subviews {
                    if let match = findPopup(subview, by: matches) { return match }
                }
                return nil
            }
            func exitPopup(_ view: NSView, id: String) -> NSPopUpButton? {
                findPopup(view) { $0.accessibilityIdentifier() == id }
            }
            func checkLabel(_ label: NSAttributedString?, prefix: String, reward: String) {
                guard let label, label.string.hasPrefix(prefix + " · "), label.string.hasSuffix(" · " + reward),
                      label.length > prefix.utf16.count else { fail("popup summary plus metadata differ: actual=\(label?.string ?? "nil") expected=\(prefix) … \(reward)") }
                let suffixStart = prefix.utf16.count
                let primary = label.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                check(primary != .secondaryLabelColor, "Current Exit door identity was muted")
                for index in suffixStart..<label.length {
                    check(label.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor == .secondaryLabelColor,
                          "Current Exit room/reward was not muted")
                }
            }
            let before = loggedCommands(at: logURL).count
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                model.selectedWorldExitTarget = "combat>RoomMoneyDrop"
                host.layoutSubtreeIfNeeded()
                pump(0.10)
                guard let popup = exitPopup(host, id: "hades2.worldActions.currentExit"), popup.isEnabled, !popup.pullsDown,
                      let first = popup.menu?.items.first(where: { $0.representedObject as? String == "fixture-exit:1" }),
                      let second = popup.menu?.items.first(where: { $0.representedObject as? String == "fixture-exit:2" }),
                      let action = second.action else {
                    fail("Current Exit did not expose native primary/secondary menu styling")
                }
                let name = localization.string("hades2.worldActions.exitNumber", arguments: ["1"])
                let reward = localization.string("hades2.reward.RoomMoneyDrop")
                checkLabel(first.attributedTitle, prefix: name, reward: reward)
                checkLabel((popup.cell as? NSPopUpButtonCell)?.menuItem?.attributedTitle, prefix: name, reward: reward)
                let target = exitPopup(host, id: "hades2.worldActions.target")
                let room = localization.string("hades2.worldActions.route.combat")
                let warning = localization.string("hades2.worldActions.unavailable.reward_not_available")
                let targetTitle = (target?.cell as? NSPopUpButtonCell)?.menuItem?.attributedTitle
                checkLabel(targetTitle, prefix: room, reward: reward + " · ⚠︎ " + warning)
                check(target?.accessibilityValue() as? String == targetTitle?.string,
                      "closed Target lost its complete accessible title")
                check(first.state == .on && popup.accessibilityValue() as? String == first.title,
                      "Current Exit did not preserve selection and accessible full text")
                let description = language == .en ? "A pouch of Obol." : "一袋金币。"
                check(first.accessibilityHelp() == description && popup.accessibilityHelp() == description,
                      "Current Exit did not expose the exact selected reward's description in both places")
                check(second.accessibilityHelp() == nil, "an undescribed reward borrowed another exit's help")
                check(NSApp.sendAction(action, to: second.target, from: second)
                    && model.selectedWorldExitToken == "fixture-exit:2", "native Current Exit choice did not navigate locally")
                host.layoutSubtreeIfNeeded()
                pump(0.10)
                check(exitPopup(host, id: "hades2.worldActions.currentExit")?.accessibilityHelp() == nil, "closed help outlived its selected reward")
                guard let firstAction = first.action else { fail("first Current Exit choice has no action") }
                check(NSApp.sendAction(firstAction, to: first.target, from: first)
                    && model.selectedWorldExitToken == "fixture-exit:1", "first Current Exit choice could not be restored")
                pump(0.10)

                func replacementPopup() -> NSPopUpButton? {
                    exitPopup(host, id: "hades2.worldActions.target")
                }
                guard let targetPopup = replacementPopup() else { fail("replacement picker is missing") }
                let targetLeaves = targetPopup.itemArray.flatMap { $0.submenu?.items ?? [] }
                let fallback = localization.string("hades2.worldActions.unknownReward")
                let restoreTarget = model.selectedWorldExitTarget
                for id in ["FutureRewardA", "FutureRewardB"] {
                    guard let leaf = targetLeaves.first(where: { $0.representedObject as? String == "combat>" + id }),
                          let action = leaf.action else { fail("unmapped reward is not selectable") }
                    check(leaf.title == fallback + " · " + id
                          && (leaf.attributedTitle?.attribute(.foregroundColor, at: fallback.utf16.count,
                                                             effectiveRange: nil) as? NSColor) == .secondaryLabelColor,
                          "unmapped sibling rewards were not distinguished with muted IDs")
                    check(NSApp.sendAction(action, to: leaf.target, from: leaf)
                        && model.selectedWorldExitTarget == "combat>" + id, "unmapped reward lost its exact selection")
                    pump(0.10)
                    let closed = replacementPopup()
                    let title = (closed?.cell as? NSPopUpButtonCell)?.menuItem?.attributedTitle
                    checkLabel(title, prefix: room, reward: fallback + " · " + id)
                    check(closed?.accessibilityValue() as? String == title?.string,
                          "closed selection discarded the unmapped reward's identifier")
                }
                let unnamedRooms = targetPopup.itemArray.filter { item in
                    ["F_UnmappedWarden98", "F_UnmappedWarden99"].contains { item.title.hasSuffix(" · " + $0) }
                }
                check(unnamedRooms.count == 2, "unmapped room choices did not retain distinct summaries")
                model.selectedWorldExitTarget = restoreTarget
            }

            let previousEffects = model.currentRunTraits
            func effect(_ instance: String, id: String, english: String = "", chinese: String = "") -> [String: Any] {
                [
                    "generationId": "fixture-generation", "runId": "fixture-run", "instanceId": instance,
                    "name": id, "englishName": english, "displayName": chinese,
                    "sourceGroup": ["id": "fixture-source", "title": "来源", "englishTitle": "Source"],
                ]
            }
            let unknownA = effect("1", id: "UnmappedEffectA")
            let unknownB = effect("2", id: "UnmappedEffectA")
            let unknownC = effect("3", id: "UnmappedEffectB")
            let known = effect("4", id: "KnownInternalEffect", english: "Native Effect", chinese: "原有效果")
            let varied = Hades2StatePatch(["currentRunTraits": [unknownA, unknownB, unknownC, known]]).currentRunTraits ?? []
            model.currentRunTraits = varied
            let effectsHost = NSHostingView(rootView: Hades2CurrentRunEffectsPanel(model: model)
                .frame(width: 760).trainerTheme(.standard).environmentObject(localization))
            window.contentView = effectsHost
            for (language, knownTitle) in [(TrainerPresentationLanguage.en, "Native Effect"), (.zhCN, "原有效果")] {
                localization.language = language
                effectsHost.layoutSubtreeIfNeeded()
                pump(0.10)
                guard let effects = findPopup(effectsHost, by: {
                    $0.accessibilityLabel() == localization.string("hades2.traits.manager")
                }) else { fail("Current Effects picker is missing") }
                let leaves = effects.itemArray.filter { $0.representedObject is String }
                let generic = localization.string("hades2.spawn.unnamedEffect")
                check(leaves.count == 4 && Set(leaves.map(\.title)).count == 4,
                      "unmapped effects or their same-name instances are indistinguishable")
                for id in ["UnmappedEffectA · 1", "UnmappedEffectA · 2", "UnmappedEffectB"] {
                    guard let leaf = leaves.first(where: { $0.title.hasPrefix(generic + " · " + id + " · ") })
                    else { fail("the collision qualifier is missing for " + id) }
                    check((leaf.attributedTitle?.attribute(.foregroundColor, at: generic.utf16.count,
                                                           effectiveRange: nil) as? NSColor) == .secondaryLabelColor,
                          "unknown effect qualifier is not muted")
                }
                check(leaves.contains { $0.title.hasPrefix(knownTitle) && !$0.title.contains("KnownInternalEffect") },
                      "a known effect acquired a raw ID qualifier")
                model.currentRunTraits = varied.filter { $0.instanceID == "1" }
                pump(0.10)
                check(effects.itemArray.allSatisfy { !$0.title.contains("UnmappedEffectA") },
                      "a solitary unmapped effect acquired an unnecessary qualifier")
                model.currentRunTraits = varied
            }
            model.currentRunTraits = previousEffects
            check(loggedCommands(at: logURL).count == before, "browsing unmapped choices dispatched a gameplay action")
        }

        // #832: warned choices stay selectable; a refused reward does not.
        for (choice, expected) in [
            ("combat>RoomMoneyDrop", true), ("combat", true), ("story", true),
            ("combat>MaxHealthDrop", false), ("story>MaxManaDropBig", false), ("current", false),
        ] {
            model.selectedWorldExitTarget = choice
            check(model.selectedWorldExitActionAvailable == expected,
                  "choice \(choice) availability expected \(expected)")
        }
        model.selectedWorldExitTarget = "combat>RoomMoneyDrop"
        model.selectedWorldExitToken = "fixture-exit:2"
        model.repairWorldActionSelection()
        check(model.selectedWorldExitTarget == "combat>WeaponUpgrade"
              && model.canSelectWorldExitTarget
              && model.selectedWorldExitActionAvailable,
              "switching doors leaked a stale cross-door target or broke eligibility")

        // Route the normal special-reward shortcut through the actual typed
        // backend boundary, and also assert that during a 0.45s blocking
        // request the local target picker stays interactive and preserves an
        // in-flight local target edit while Apply remains safely gated.
        let specialReward = makeReward("SpecialDrop", group: "special")
        model.boons = [reward, specialReward]
        model.selectedSpecialReward = specialReward.id
        check(model.canPerformSelectedSpecialReward, "ordinary special reward should be available")
        let beforeSearchActions = loggedCommands(at: logURL).count
        model.performShortcut(.spawnSpecial)
        check(!model.canAcceptRuntimeAction
              && model.canSelectWorldExit
              && model.canSelectWorldExitTarget
              && !model.selectedWorldExitActionAvailable,
              "unrelated blocking request gated target picker or left Apply enabled")
        let searchLocalization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        searchLocalization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix,
                                                        resolver: Hades2GameModule.presentationText)
        let search = Hades2GameModule.workbenchSearch(model: model)!
        let actionIDs = [ShortcutAction.applyWorldExit, .applyNextOccurrence, .openSellTraits]
        func searchResult(_ action: ShortcutAction) -> TrainerWorkbenchSearchCatalog.Result {
            let entry = Hades2WorkbenchCatalog.entries.first { $0.shortcut == action }!
            return search.search(searchLocalization.string(entry.titleKey), searchLocalization)
                .first { $0.id == entry.id }!
        }
        for action in actionIDs {
            let result = searchResult(action)
            check(!result.isAvailable && result.canNavigate,
                  "search confused a browseable destination with an executable action: \(action)")
            check(result.unavailableReason == searchLocalization.string("hades2.workbench.unavailable"),
                  "search blamed missing live data during an unrelated in-flight request: \(action)")
            result.onNavigate()
        }
        model.selectedWorldExitTarget = "story"
        waitForIdle(model, logURL: logURL, phase: "slow special-reward spawn")
        check(model.selectedWorldExitTarget == "story"
              && model.selectedWorldExitActionAvailable,
              "completion of unrelated blocking request clobbered mid-flight target choice")
        check(actionIDs.allSatisfy { searchResult($0).isAvailable }, "search kept stale disabled status after reply")
        let occurrenceTargets = model.occurrenceTargets
        model.occurrenceTargets = []
        let missingOccurrence = searchResult(.applyNextOccurrence)
        check(!missingOccurrence.isAvailable
              && missingOccurrence.unavailableReason == searchLocalization.string("hades2.worldActions.noTarget"),
              "a missing occurrence must explain why Apply is unavailable")
        model.occurrenceTargets = occurrenceTargets
        check(loggedCommands(at: logURL).dropFirst(beforeSearchActions).compactMap { $0["command"] as? String } == ["spawn_reward"],
              "search navigation sent a runtime command")

        // Exercise the same feedback callback supplied by the Special
        // Rewards hotkey, with a real queued worker reply. The receipt, not
        // transport success, says when the native choice actually opens.
        let nativeChoice = makeReward("Choice", group: "special", sourceId: "Artemis", kind: "native_choice")
        let feedbackDrop = makeReward("FeedbackDrop", group: "special")
        model.boons = [reward, specialReward, nativeChoice, feedbackDrop]
        var specialOutcomes: [Bool] = []
        check(model.performSpecialReward(nativeChoice.id, completion: { specialOutcomes.append($0) }),
              "native special choice was not admitted")
        waitForIdle(model, logURL: logURL, phase: "special choice accepted")
        check(model.noticeText.key == "hades2.receipt.accepted" && specialOutcomes.isEmpty,
              "special choice transport acceptance played its completion feedback")
        let openReceipt = logURL.deletingPathExtension().appendingPathExtension("open_modal")
        try Data().write(to: openReceipt)
        model.refreshFromHost()
        waitForIdle(model, logURL: logURL, phase: "special choice observed opened")
        check(model.noticeText.key == "hades2.receipt.opened" && specialOutcomes.isEmpty,
              "observed menu opening did not use the typed receipt")
        try FileManager.default.removeItem(at: openReceipt)

        let refusal = logURL.deletingPathExtension().appendingPathExtension("refuse_modal")
        try Data().write(to: refusal)
        check(model.performSpecialReward(nativeChoice.id, completion: { specialOutcomes.append($0) }),
              "native special refusal was not dispatched")
        waitForIdle(model, logURL: logURL, phase: "special choice refused")
        check(model.errorText.key == "hades2.receipt.failed" && specialOutcomes == [false],
              "native special refusal lost its rejection feedback")
        try FileManager.default.removeItem(at: refusal)

        check(model.performSpecialReward(feedbackDrop.id, completion: { specialOutcomes.append($0) }),
              "ordinary special drop was not admitted")
        waitForIdle(model, logURL: logURL, phase: "ordinary special drop completed")
        check(specialOutcomes == [false, true], "ordinary special reward lost immediate completion feedback")

        // Empty targets on an otherwise editable exit must disable both target
        // selection and Apply while keeping the current-exit picker interactive.
        model.selectedWorldExitToken = "fixture-exit:3"
        model.repairWorldActionSelection()
        check(model.canSelectWorldExit
              && model.selectedWorldExitTarget.isEmpty
              && !model.canSelectWorldExitTarget
              && !model.selectedWorldExitActionAvailable,
              "empty-target exit did not disable target picker and Apply")

        // A disappeared selected exit repairs cleanly onto a surviving door.
        try "stale_exit".write(to: worldModeURL, atomically: true, encoding: .utf8)
        model.refreshFromHost()
        waitForIdle(model, logURL: logURL, phase: "stale_exit refresh")
        check(model.selectedWorldExitToken == "fixture-exit:2"
              && model.selectedWorldExitTarget == "combat>WeaponUpgrade"
              && model.canSelectWorldExitTarget
              && model.selectedWorldExitActionAvailable,
              "disappeared exit token did not repair to surviving exit and valid target")

        // Empty exits with worldActions capability keeps selection/Apply disabled.
        try "empty_exits".write(to: worldModeURL, atomically: true, encoding: .utf8)
        model.refreshFromHost()
        waitForIdle(model, logURL: logURL, phase: "empty_exits refresh")
        check(model.worldActionExits.isEmpty
              && !model.canSelectWorldExit
              && !model.canSelectWorldExitTarget
              && !model.selectedWorldExitActionAvailable,
              "empty exits did not disable world exit selection and Apply")

        // Revoked worldActions capability disables selection and Apply, then restores cleanly.
        try "no_world_cap".write(to: worldModeURL, atomically: true, encoding: .utf8)
        model.refreshFromHost()
        waitForIdle(model, logURL: logURL, phase: "revoked worldActions refresh")
        check(!model.canSelectWorldExit && !model.canSelectWorldExitTarget && !model.selectedWorldExitActionAvailable,
              "revoked worldActions capability left exit selection/Apply enabled")
        try? FileManager.default.removeItem(at: worldModeURL)
        model.refreshFromHost()
        waitForIdle(model, logURL: logURL, phase: "restored worldActions refresh")
        check(model.canSelectWorldExit && model.canSelectWorldExitTarget && model.selectedWorldExitActionAvailable,
              "restoring worldActions did not re-enable exit controls")

        let specials = loggedCommands(at: logURL).filter {
            guard ($0["command"] as? String) == "spawn_reward",
                  let params = $0["params"] as? [String: Any] else { return false }
            return (params["reward"] as? String) == specialReward.id
        }
        check(specials.count == 1,
              "special-reward shortcut bypassed typed spawn dispatch: \(specials)")

        let exact = makeReward("VisibleExactReward", group: "exact", acquisitionMode: "direct",
                               rarities: ["Rare"], supportsLevel: true)
        let otherExact = makeReward("OtherFilteredReward", group: "exact", acquisitionMode: "direct")
        let forceExact = makeReward("ForceKeepsake", group: "exact", acquisitionMode: "keepsake",
                                    rarities: ["Common", "Heroic"], supportsLevel: false, sourceId: "Keepsake")
        let gameRarityExact = makeReward("GameRarityExact", group: "exact", acquisitionMode: "direct",
                                         rarities: [], supportsLevel: false, sourceId: "GameSource")
        let blessing = makeReward("ChaosBlessing", group: "exact", acquisitionMode: "chaosBlessing",
                                  rarities: ["Rare", "Heroic"], supportsLevel: true)
        let curse = makeReward("ChaosCurse", group: "exact", acquisitionMode: "chaosCurse")
        model.boons += [exact, otherExact, forceExact, gameRarityExact, blessing, curse]
        model.selectedExactBoon = exact.id
        model.selectedChaosBlessing = blessing.id
        model.selectedChaosCurse = curse.id
        model.acquisitionRarity = "Rare"
        check(model.activateAcquisition(.exact), "fixture could not select an exact reward")

        @MainActor func exactRequests(_ rewardID: String = exact.id) -> [[String: Any]] {
            loggedCommands(at: logURL).compactMap { row in
                guard row["command"] as? String == "spawn_reward",
                      let params = row["params"] as? [String: Any],
                      params["reward"] as? String == rewardID else { return nil }
                return params
            }
        }
        @MainActor func chaosRequests() -> [[String: Any]] {
            loggedCommands(at: logURL).compactMap { row in
                guard row["command"] as? String == "acquire_chaos_pair",
                      let params = row["params"] as? [String: Any] else { return nil }
                return params
            }
        }
        model.exactBoonSearch = otherExact.id
        check(model.filteredExactBoonOptions.map(\.id) == [otherExact.id] && model.visibleExactBoon == nil,
              "fixture filter did not hide the selected exact reward")
        check(!model.acquireExactBoon(exact.id), "direct submission accepted the hidden reward")
        model.performShortcut(.acquireExactBoon)
        model.exactBoonSearch = ""
        check(model.visibleExactBoon?.id == exact.id, "clearing the filter did not restore the selected reward")

        // When catalog data is populated, revoking execution capability blocks submission
        // while still allowing catalog selection/settings inspection.
        model.capabilities["acquireExactReward"] = false
        check(model.visibleExactBoon?.id == exact.id
              && model.acquisitionSupportsLevel && model.acquisitionAllowsCallerRarity,
              "revoking execution capability broke offline/scene catalog browsing")
        model.performShortcut(.acquireExactBoon)
        check(!model.acquireExactBoon(exact.id), "direct submission ignored the revoked capability")
        pump(0.20)
        check(exactRequests().isEmpty, "a hidden or unavailable exact reward reached the backend")

        model.capabilities["acquireExactReward"] = true
        model.performShortcut(.acquireExactBoon)
        waitForIdle(model, logURL: logURL, phase: "visible exact shortcut")
        check(exactRequests().count == 1, "the selected exact reward did not recover after clearing the filter")

        // A cross-row request must not send the reset level until reviewed,
        // even when the shortcut is invoked more than once.
        check(model.activateAcquisition(.chaos), "fixture could not activate Chaos settings")
        model.acquisitionLevel = "7"
        model.performShortcut(.acquireExactBoon)
        check(model.acquisitionReviewAction == .exact && model.acquisitionLevel == "1"
              && model.acquisitionRarity == "Rare", "changed level was not projected for review")

        // Pending-review shortcuts must still reject cleanly on invalid parameters or revoked capability.
        model.acquisitionLevel = "0"
        model.performShortcut(.acquireExactBoon)
        check(model.feedbackNotice?.text.key == "hades2.shortcut.unavailable",
              "pending exact review masked invalid-level shortcut rejection: \(model.feedbackNotice?.text.key ?? "nil")")
        model.acquisitionLevel = "1"
        model.capabilities["acquireExactReward"] = false
        model.performShortcut(.acquireExactBoon)
        check(model.feedbackNotice?.text.key == "hades2.shortcut.unavailable",
              "pending exact review masked revoked-capability shortcut rejection: \(model.feedbackNotice?.text.key ?? "nil")")
        model.capabilities["acquireExactReward"] = true

        model.performShortcut(.acquireExactBoon)
        check(model.feedbackNotice?.text.key == "hades2.acquisition.reviewChanged",
              "valid pending exact shortcut did not show review warning: \(model.feedbackNotice?.text.key ?? "nil")")
        check(!model.acquireExactBoon(exact.id), "an ordinary button press bypassed the confirmation state")
        pump(0.20)
        check(exactRequests().count == 1, "the shortcut submitted an unconfirmed level")
        check(model.acquireExactBoon(exact.id, invocation: .confirmation), "the exact reward confirmation did not submit")
        waitForIdle(model, logURL: logURL, phase: "reviewed exact level")

        // Switching between .forceExact and .exact keeps Confirm matched to the triggered row action.
        check(model.activateAcquisition(.chaos), "fixture could not re-activate Chaos before force switch")
        model.acquisitionRarity = "Heroic"
        model.acquisitionLevel = "5"
        model.selectedExactBoon = forceExact.id
        check(!model.acquireExactBoon(forceExact.id, force: true),
              "cross-row Force button bypassed confirmation when rarity/level changed")
        check(model.acquisitionReviewAction == .forceExact, "Force button did not enter .forceExact review")
        model.performShortcut(.acquireExactBoon)
        check(model.acquisitionReviewAction == .exact,
              "exact-boon shortcut left Confirm on Forced Acquisition button")
        check(!model.acquireExactBoon(forceExact.id, force: true),
              "switching back to Force button should move confirmation rather than immediately dispatching")
        check(model.acquisitionReviewAction == .forceExact, "Force button did not reclaim .forceExact review")
        check(model.acquireExactBoon(forceExact.id, force: true, invocation: .confirmation),
              "confirmed Force button did not submit")
        waitForIdle(model, logURL: logURL, phase: "confirmed force exact reward")
        check(exactRequests(forceExact.id).count == 1
              && exactRequests(forceExact.id).first?["force"] as? Bool == true,
              "force exact confirmation did not dispatch with force=true")

        // Reverse transition: .exact (game-controlled rarity, no level) -> .chaos requires review,
        // and the shortcut rejects cleanly if the Chaos capability is revoked.
        model.selectedExactBoon = gameRarityExact.id
        check(model.activateAcquisition(.exact), "fixture could not select game-rarity exact reward")
        check(!model.acquisitionSupportsLevel && !model.acquisitionAllowsCallerRarity,
              "game-rarity reward retained level or caller rarity")
        model.performShortcut(.acquireChaosPair)
        check(model.acquisitionReviewAction == .chaos, "reverse .exact -> .chaos transition skipped review")
        check(model.feedbackNotice?.text.key == "hades2.acquisition.reviewChanged",
              "reverse Chaos shortcut did not present review warning")
        check(!model.acquireChaosPair(blessingReward: blessing.id, curseReward: curse.id),
              "ordinary Chaos button bypassed pending review")
        model.capabilities["acquireChaosPair"] = false
        model.performShortcut(.acquireChaosPair)
        check(model.feedbackNotice?.text.key == "hades2.shortcut.unavailable",
              "pending Chaos review masked revoked capability shortcut rejection: \(model.feedbackNotice?.text.key ?? "nil")")
        model.capabilities["acquireChaosPair"] = true
        pump(0.20)
        check(chaosRequests().isEmpty, "rejected/unconfirmed Chaos shortcut reached the backend")
        check(model.acquireChaosPair(blessingReward: blessing.id, curseReward: curse.id, invocation: .confirmation),
              "confirmed Chaos pair did not submit")
        waitForIdle(model, logURL: logURL, phase: "confirmed chaos pair")
        check(chaosRequests().count == 1 && model.acquisitionReviewAction == nil,
              "confirmed Chaos pair did not clear review action or dispatch")

        // Offscreen SwiftUI Hades2TrainerView verification for Owner Decision #4,
        // placeholder, review notice/confirm labels, onChange resets, and onCommit guards.
        do {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.finishLaunching()
            enableNativeAccessibility()
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            localization.language = .en
            localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix,
                                                    resolver: Hades2GameModule.presentationText)
            model.selectedExactBoon = forceExact.id
            model.exactBoonSearch = ""
            check(model.activateAcquisition(.exact), "could not activate forceExact before view test")
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 2600),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(
                rootView: ScrollView {
                    Hades2TrainerView(model: model)
                }
                .frame(width: 980, height: 2600)
                .trainerTheme(.standard)
                .environmentObject(localization)
            )
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            pump(0.15)
            defer {
                window.contentView = nil
                window.close()
                pump(0.05)
            }


            // Reuse the mounted workbench and existing worker to test observation
            // isolation, not a wall-clock performance budget.
            let refreshGate = logURL.deletingPathExtension().appendingPathExtension("hold_refresh")
            model.applyBackendPayload([
                "gatheringTargets": ["mining": ["available": true, "scopeToken": "fixture-mining"]],
            ])
            func awaitObservation(_ message: String, _ condition: () -> Bool) {
                let deadline = Date().addingTimeInterval(5)
                while !condition() && Date() < deadline { pump(0.02) }
                check(condition(), message)
            }
            check(SectionObservationProbe.counts["Hades2View", default: 0] > 0
                  && SectionObservationProbe.counts["Hades2ValuesSection", default: 0] > 0,
                  "section observation probes never rendered")
            for connected in [false, true] {
                SectionObservationProbe.gatheringStates = []
                model.connected = connected
                awaitObservation("gathering did not render its initial state") {
                    SectionObservationProbe.gatheringStates.last == connected
                }
                SectionObservationProbe.counts = [:]
                SectionObservationProbe.gatheringStates = []
                try Data().write(to: refreshGate)
                model.refreshFromHost()
                awaitObservation("Refresh did not go busy") { model.busy }
                if connected {
                    awaitObservation("connected Refresh did not disable the rendered gathering action") {
                        SectionObservationProbe.gatheringStates.last == false
                    }
                }
                awaitObservation("Refresh did not reach the worker") {
                    !FileManager.default.fileExists(atPath: refreshGate.path)
                }
                try Data().write(to: logURL.deletingPathExtension().appendingPathExtension("release_refresh"))
                waitForIdle(model, logURL: logURL, phase: "section observation refresh")
                if connected {
                    awaitObservation("connected Refresh did not restore the rendered gathering action") {
                        SectionObservationProbe.gatheringStates.last == true
                    }
                }
                pump(0.05)
                check(SectionObservationProbe.counts.isEmpty,
                      "Refresh (connected=\(connected)) redrew unrelated views: \(SectionObservationProbe.counts)")
                if !connected {
                    check(SectionObservationProbe.gatheringStates.isEmpty,
                          "disconnected Refresh redrew the gathering action")
                }
            }
            print("hades2_section_observation_ok")

            // Owner Decision #4: pickers and settings stay editable when catalog exists,
            // even while disconnected or capabilities are false, while execution buttons disable.
            model.selectedExactBoon = exact.id
            pump(0.08)
            model.capabilities["acquireExactReward"] = false
            model.capabilities["acquireChaosPair"] = false
            model.connected = false
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            for pickerKey in ["hades2.spawn.chaosBlessing", "hades2.spawn.chaosCurse",
                              "hades2.spawn.exactSource", "hades2.spawn.exactTarget"] {
                guard let picker = namedNativeControl(host, role: "AXPopUpButton",
                                                    name: localization.string(pickerKey)) else {
                    fail("missing exact-acquisition picker: \(pickerKey)")
                }
                check(picker.enabled, "Owner Decision #4: picker disabled while catalog populated: \(pickerKey)")
            }
            guard let rarityPicker = nativeAccessibilityControls(host).first(where: {
                $0.role == "AXPopUpButton" && $0.identifier == "hades2.acquisition.rarity"
            }) else {
                fail("missing exact-acquisition rarity picker")
            }
            check(rarityPicker.enabled, "Owner Decision #4: acquisitionRarity disabled while catalog populated")
            let levelField = textFields(in: host).first { $0.accessibilityIdentifier() == "hades2.acquisition.level" }
            let encountersField = textFields(in: host).first { $0.accessibilityIdentifier() == "hades2.spawn.chaosEncounters" }
            check(levelField?.isEnabled == true && levelField?.isEditable == true,
                  "Owner Decision #4: acquisitionLevel disabled while catalog populated")
            check(encountersField == nil, "Chaos pair exposed a duration override field")
            let acquireTitle = localization.string("hades2.spawn.acquire")
            let acquireButtons = nativeAccessibilityControls(host).filter {
                $0.role == "AXButton" && $0.label == acquireTitle
            }
            check(acquireButtons.count == 2 && acquireButtons.allSatisfy { !$0.enabled },
                  "Acquire buttons stayed enabled without execution capability")

            // A reward command disappearing must not turn a populated static picker
            // into an unavailable control. Selection is local, including its native
            // menu target, and must never admit the corresponding action.
            let offlinePickup = makeReward("OfflinePickupPreview")
            model.boons.append(offlinePickup)
            pump(0.12)
            func findPopup(_ view: NSView, named label: String) -> NSPopUpButton? {
                if let popup = view as? NSPopUpButton, popup.accessibilityLabel() == label { return popup }
                return view.subviews.lazy.compactMap { findPopup($0, named: label) }.first
            }
            guard let pickup = findPopup(host, named: localization.string("hades2.spawn.pickupRewards")),
                  let menu = pickup.menu,
                  let index = menu.items.firstIndex(where: { $0.representedObject as? String == offlinePickup.id }) else {
                fail("missing offline pickup catalog selector or definition")
            }
            check(pickup.isEnabled && menu.items[index].isEnabled,
                  "populated pickup catalog was disabled with its offline Generate action")
            let beforeOfflineBrowse = loggedCommands(at: logURL).count
            menu.performActionForItem(at: index)
            check(model.selectedPickupReward == offlinePickup.id, "offline native selection did not reach the model")
            model.performShortcut(.spawnPickup)
            pump(0.08)
            check(loggedCommands(at: logURL).count == beforeOfflineBrowse,
                  "detached static selection or shortcut sent a mutation")

            // Restore online state; Force button renders for keepsake and disables when revoked first.
            model.selectedExactBoon = forceExact.id
            model.connected = true
            model.capabilities["acquireExactReward"] = false
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            let forceTitle = localization.string("hades2.spawn.forceEquip")
            guard let disabledForce = namedNativeControl(host, role: "AXButton", name: forceTitle) else {
                fail("Force Equip button missing when keepsake is selected")
            }
            check(!disabledForce.enabled, "Force Equip button enabled without acquireExactReward capability")
            model.capabilities["acquireExactReward"] = true
            model.capabilities["acquireChaosPair"] = true
            host.layoutSubtreeIfNeeded()
            pump(0.10)

            // Hidden selectedExactBoon shows "Choose a reward" and disables Exact Acquire/Force.
            model.exactBoonSearch = otherExact.id
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            let chooseTitle = localization.string("hades2.acquisition.chooseReward")
            guard let targetPicker = namedNativeControl(host, role: "AXPopUpButton",
                                                      name: localization.string("hades2.spawn.exactTarget")) else {
                fail("exactTarget picker missing under filter")
            }
            check(targetPicker.valueText == chooseTitle,
                  "filtered-out selection did not display placeholder '\(chooseTitle)': got '\(targetPicker.valueText ?? "nil")'")
            check(namedNativeControl(host, role: "AXButton", name: forceTitle) == nil,
                  "Force Equip stayed visible when exact selection was filtered out")
            model.exactBoonSearch = ""
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            check(namedNativeControl(host, role: "AXButton", name: forceTitle)?.enabled == true,
                  "clearing search did not restore enabled Force Equip button")

            // Review banner and Confirm button transitions + onChange reset vs preservation.
            model.selectedExactBoon = exact.id
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            check(model.activateAcquisition(.chaos), "view fixture could not activate Chaos row")
            model.acquisitionLevel = "7"
            pump(0.05)
            model.performShortcut(.acquireExactBoon)
            check(model.acquisitionReviewAction == .exact, "view fixture did not enter .exact review")
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            let reviewText = localization.string("hades2.acquisition.reviewChanged")
            check(namedNativeControl(host, role: "AXStaticText", name: reviewText) != nil
                  || nativeAccessibilityControls(host).contains(where: { $0.identifier == "hades2.acquisition.review" }),
                  "review warning notice did not render")
            check(namedNativeControl(host, role: "AXButton",
                                   name: localization.string("hades2.acquisition.confirm"))?.enabled == true,
                  "Confirm button missing during .exact review")
            model.acquisitionLevel = "2"
            host.layoutSubtreeIfNeeded()
            pump(0.08)
            check(model.acquisitionReviewAction == .exact,
                  "adjusting level cleared pending .exact review")
            model.selectedExactBoon = forceExact.id
            host.layoutSubtreeIfNeeded()
            pump(0.08)
            check(model.acquisitionReviewAction == nil,
                  "changing selectedExactBoon did not clear pending review")
            // Re-enter .forceExact review from Chaos and verify Confirm Forced Acquisition label.
            check(model.activateAcquisition(.chaos), "view fixture could not activate Chaos row for force test")
            model.acquisitionRarity = "Heroic"
            model.acquisitionLevel = "5"
            pump(0.08)
            check(!model.acquireExactBoon(forceExact.id, force: true) && model.acquisitionReviewAction == .forceExact,
                  "Force button did not enter .forceExact review in view fixture")
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            check(namedNativeControl(host, role: "AXButton",
                                   name: localization.string("hades2.acquisition.confirmForce"))?.enabled == true,
                  "Confirm Forced Acquisition button missing during .forceExact review")
            try "disconnected".write(to: worldModeURL, atomically: true, encoding: .utf8)
            model.refreshFromHost()
            let disconnectDeadline = Date().addingTimeInterval(5)
            while (model.connected || model.busy) && Date() < disconnectDeadline { pump(0.02) }
            check(!model.connected && model.acquisitionReviewAction == nil,
                  "disconnect observation resetTargetObservation did not clear acquisitionReviewAction")
            try? FileManager.default.removeItem(at: worldModeURL)
            model.refreshFromHost()
            waitForIdle(model, logURL: logURL, phase: "reconnect after disconnect review clear")

            // Restore boons + test onCommit guard completion.changed & trimming in hosted view.
            model.boons += [exact, otherExact, forceExact, blessing, curse]
            model.selectedExactBoon = exact.id
            model.selectedChaosBlessing = blessing.id
            model.selectedChaosCurse = curse.id
            host.layoutSubtreeIfNeeded()
            pump(0.10)
            guard let liveLevelField = textFields(in: host).first(where: {
                $0.accessibilityIdentifier() == "hades2.acquisition.level" && $0.isEditable
            }) else {
                fail("acquisitionLevel text field missing in view fixture")
            }
            check(!textFields(in: host).contains { $0.accessibilityIdentifier() == "hades2.spawn.chaosEncounters" },
                  "connected Chaos pair exposed a duration override field")
            let invalidLevelMessage = localization.string("hades2.acquisition.invalidLevel")
            check(window.makeFirstResponder(liveLevelField), "could not focus acquisitionLevel")
            if let editor = liveLevelField.currentEditor() as? NSTextView {
                editor.selectAll(nil)
                editor.insertText("0", replacementRange: editor.selectedRange())
            }
            window.makeFirstResponder(nil)
            pump(0.08)
            check(liveLevelField.accessibilityHelp() == invalidLevelMessage && model.acquisitionLevel == "0",
                  "invalid level commit did not preserve draft or report validation help: \(liveLevelField.accessibilityHelp() ?? "nil")")
            check(window.makeFirstResponder(liveLevelField), "could not refocus acquisitionLevel")
            window.makeFirstResponder(nil)
            pump(0.08)
            check(liveLevelField.accessibilityHelp() == invalidLevelMessage && model.acquisitionLevel == "0",
                  "unchanged blur altered invalid acquisitionLevel state: \(liveLevelField.accessibilityHelp() ?? "nil")")
            check(window.makeFirstResponder(liveLevelField), "could not refocus acquisitionLevel for trim test")
            if let editor = liveLevelField.currentEditor() as? NSTextView {
                editor.selectAll(nil)
                editor.insertText("  4  ", replacementRange: editor.selectedRange())
            }
            window.makeFirstResponder(nil)
            pump(0.08)
            check(model.acquisitionLevel == "4" && liveLevelField.accessibilityHelp() == nil,
                  "acquisitionLevel did not trim whitespace or clear validation help: '\(model.acquisitionLevel)'")

            // Cold detach has no locally confirmed native definitions. Load a
            // genuine-shaped accepted catalog, then detach via the same payload
            // state reset used in production, rather than setting connected alone.
            model.applyBackendPayload(["connected": false, "hasCurrentRuntimeObservations": false])
            pump(0.10)
            check(model.boons.isEmpty && model.exactBoonOptions.isEmpty
                  && findPopup(host, named: localization.string("hades2.spawn.pickupRewards"))?.isEnabled == false,
                  "cold detach fabricated a browse catalog")
            let rows: [[String: Any]] = [
                ["id": "DefinitionOne", "name": "DefinitionOne", "kind": "consumable", "group": "pickup"],
                ["id": "DefinitionTwo", "name": "DefinitionTwo", "kind": "consumable", "group": "pickup"],
                ["id": "StaticBoon", "name": "StaticBoon", "kind": "trait", "group": "exact",
                 "acquisitionMode": "ordinaryNative"],
                ["id": "trait:ExtendedShopTrait", "name": "ExtendedShopTrait", "kind": "trait", "group": "pickup"],
                ["id": "ArtemisDefinition", "name": "ArtemisDefinition", "kind": "trait", "group": "exact",
                 "acquisitionMode": "direct", "sourceId": "Artemis", "nativeChoice": true,
                 "nativeChoiceTitle": "Artemis", "nativeChoiceEnglishTitle": "Artemis"],
                ["id": "OldTalent", "name": "OldTalent", "kind": "trait", "group": "exact",
                 "acquisitionMode": "seleneTalent"],
                ["id": "OldHammer", "name": "OldHammer", "kind": "trait", "group": "exact",
                 "acquisitionMode": "hammerNative"],
                ["id": "OldEcho", "name": "OldEcho", "kind": "trait", "group": "exact",
                 "acquisitionMode": "echoLastRunExact"],
                ["id": "OldMounted", "name": "OldMounted", "kind": "trait", "group": "exact",
                 "acquisitionMode": "managedObserved"],
            ]
            let rewardCaps = ["spawnReward": true, "acquireExactReward": true, "specialChoice": true]
            model.applyBackendPayload(["connected": true, "catalogGeneration": "fixture-catalog-a",
                                       "capabilities": rewardCaps])
            model.applyBackendPayload(["boons": [], "rewards": rows, "catalogGeneration": "fixture-catalog-a"])
            check(model.boons.count == rows.count && model.exactBoonOptions.count == 6,
                  "loaded live catalog did not expose current native offers")
            model.selectedExactBoon = "OldTalent"
            check(model.canAcquireSelectedExactBoon, "known live selection was disabled before reset")
            model.applyBackendPayload(["connected": false, "hasCurrentRuntimeObservations": false])
            pump(0.11)
            check(model.boons.isEmpty && model.exactBoonOptions.map(\.id) == ["StaticBoon", "ArtemisDefinition"]
                  && model.visibleExactBoon?.id != "OldTalent" && model.worldActionExits.isEmpty,
                  "true detach lost static metadata or kept a stale live row")
            guard let cachedPickup = findPopup(host, named: localization.string("hades2.spawn.pickupRewards")),
                  cachedPickup.isEnabled, let cachedMenu = cachedPickup.menu,
                  let cachedIndex = cachedMenu.items.firstIndex(where: { $0.representedObject as? String == "DefinitionTwo" })
            else { fail("true detach disabled the verified static pickup definitions") }
            check(cachedMenu.items.contains { $0.representedObject as? String == "trait:ExtendedShopTrait" && $0.isEnabled },
                  "a static Well trait definition disappeared from the detached pickup catalog")
            let beforeWarmBrowse = loggedCommands(at: logURL).count
            check(model.specialRewardOptions.contains { $0.id == "native-choice:Artemis" }
                  && !model.performSpecialReward("native-choice:Artemis", completion: nil),
                  "a static choice source became a live offer or disappeared from browsing")
            cachedMenu.performActionForItem(at: cachedIndex)
            check(model.selectedPickupReward == "DefinitionTwo", "cached definition could not change local selection")
            model.selectedExactBoon = "StaticBoon"
            check(model.visibleExactBoon?.id == "StaticBoon"
                  && !model.canAcquireSelectedExactBoon && !model.canSpawnBoon("DefinitionTwo"),
                  "cached definition was either not browsable or acquired authority")
            model.performShortcut(.spawnPickup)
            check(!model.acquireExactBoon("StaticBoon"), "detached cached definition dispatched")
            pump(0.08)
            check(loggedCommands(at: logURL).count == beforeWarmBrowse, "warm detached browse dispatched a request")

            // Ready capabilities arrive before the new generation's separate
            // catalog. Cached choices remain visible but cannot arm one-shots.
            model.applyBackendPayload(["connected": true, "catalogGeneration": "fixture-catalog-b",
                                       "capabilities": rewardCaps])
            model.applyBackendPayload(["boons": [], "rewards": rows, "catalogGeneration": "fixture-catalog-a"])
            check(model.boons.isEmpty && model.visibleExactBoon?.id == "StaticBoon"
                  && !model.canAcquireSelectedExactBoon && !model.canSpawnBoon("DefinitionTwo"),
                  "retired catalog armed an action before the next live snapshot")
            model.performShortcut(.spawnPickup)
            check(!model.acquireExactBoon("StaticBoon")
                    && !model.performSpecialReward("native-choice:Artemis", completion: nil),
                  "ready capabilities let a cached definition dispatch")
            model.applyBackendPayload(["boons": [], "rewards": Array(rows.prefix(5)),
                                       "catalogGeneration": "fixture-catalog-b"])
            check(model.canAcquireSelectedExactBoon && model.canSpawnBoon("DefinitionTwo"),
                  "new live catalog did not restore one-shot availability")
            model.applyBackendPayload(["connected": true, "catalogGeneration": "fixture-catalog-c",
                                       "capabilities": rewardCaps])
            check(model.boons.isEmpty && !model.canSpawnBoon("DefinitionTwo"), "same-target new generation reused live rows")
            model.applyBackendPayload(["boons": [], "rewards": Array(rows.prefix(5)),
                                       "catalogGeneration": "fixture-catalog-c"])
            check(model.canSpawnBoon("DefinitionTwo"), "fresh current-generation catalog did not become actionable")
            print("hades2_static_catalog_browse_ok")

        }

        // The browse fixture above can leave a catalog reply in flight.
        // Verify Disable All from an actually idle state, not after a fixed pump.
        waitForIdle(model, logURL: logURL, phase: "catalog browse before idle Disable All")
        check(model.canAcceptRuntimeAction, "idle Disable All should be admissible")
        model.performShortcut(.disableAll)
        waitForIdle(model, logURL: logURL, phase: "idle Disable All")
        let acceptedDisable = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "disable_all"
        }
        check(acceptedDisable.count == 1,
              "idle Disable All should produce exactly one backend request")

        // Disconnected state revokes both selection and Apply gates, while
        // offline Disable All stays available and resets desired settings via reset_desired.
        model.connected = false
        check(!model.canSelectWorldExit && !model.canSelectWorldExitTarget && !model.selectedWorldExitActionAvailable,
              "disconnected runtime left world exit gates enabled")
        check(model.canDisableAll, "offline Disable All should stay enabled")
        model.performShortcut(.disableAll)
        waitForIdle(model, logURL: logURL, phase: "offline Disable All")
        let offlineResets = loggedCommands(at: logURL).filter { ($0["command"] as? String) == "reset_desired" }
        let totalDisableAlls = loggedCommands(at: logURL).filter { ($0["command"] as? String) == "disable_all" }
        check(offlineResets.count == 1 && totalDisableAlls.count == 1
              && model.noticeText.key == "hades2.disableAllPending",
              "offline Disable All did not send reset_desired or present pending notice")

        // AGENTS.md hard rule 2: a lost Apply reply is an unknown outcome. It is
        // sent once, never replayed, and further changes wait for a restart.
        model.refreshFromHost()
        waitForIdle(model, logURL: logURL, phase: "reconnect before unknown outcome")
        check(model.selectedWorldExitActionAvailable, "fixture exit was not ready before the unknown outcome")
        try "unknown_outcome".write(to: worldModeURL, atomically: true, encoding: .utf8)
        let appliesBeforeUnknown = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "apply_world_exit"
        }.count
        model.performShortcut(.applyWorldExit)
        let unknownDeadline = Date().addingTimeInterval(5)
        while (model.busy || !model.backendStatus.requiresTargetRestart) && Date() < unknownDeadline {
            pump(0.02)
        }
        model.performShortcut(.applyWorldExit)
        pump(0.3)
        let appliesAfterUnknown = loggedCommands(at: logURL).filter {
            ($0["command"] as? String) == "apply_world_exit"
        }.count
        check(appliesAfterUnknown == appliesBeforeUnknown + 1,
              "an unknown world-exit outcome was replayed: \(appliesAfterUnknown - appliesBeforeUnknown) sends")
        check(model.backendStatus.requiresTargetRestart && !model.selectedWorldExitActionAvailable
              && model.selectedWorldExitLease == nil,
              "an unknown world-exit outcome did not block further changes until restart")

        session.stop()
        pump(0.10)
        print("hades2_repeated_actions_frontend_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-hades-repeat-actions-") as td:
    root = Path(td)
    worker_path = root / "fake_worker.py"
    swift_path = root / "main.swift"
    binary_path = root / "repeat_action_harness"
    home_path = root / "home"
    home_path.mkdir()
    worker_path.write_text(textwrap.dedent(worker.replace("__MGT_MODULE_PROTOCOL__", str(json.loads((ROOT / "Modules/hades2/module.json").read_text())["protocolVersion"]))), encoding="utf-8")
    swift_path.write_text(textwrap.dedent(harness), encoding="utf-8")
    probe = root / "SectionObservationProbe.swift"
    probe.write_text("""
@MainActor package enum SectionObservationProbe {
    package static var counts: [String: Int] = [:]
    package static var gatheringStates: [Bool] = []
    package static func record(_ name: String) { counts[name, default: 0] += 1 }
    package static func gathering(_ available: Bool) -> Bool {
        gatheringStates.append(available)
        return available
    }
}
""", encoding="utf-8")
    patched = {}
    body = "    var body: some View {\n"
    for name in ("Hades2View", "Views/Hades2ValuesSection"):
        source = ROOT / f"Modules/hades2/frontend/{name}.swift"
        text = source.read_text(encoding="utf-8")
        assert text.count(body) == 1, source
        patched[source] = root / source.name
        patched[source].write_text(
            text.replace(body, body + f'        let _ = SectionObservationProbe.record("{source.stem}")\n'),
            encoding="utf-8",
        )
    gathering = ROOT / "Modules/hades2/frontend/Views/Hades2GatheringPanel.swift"
    enabled = "canGenerate: model.canGenerateGathering(family),"
    text = gathering.read_text(encoding="utf-8")
    assert text.count(enabled) == 1
    patched[gathering] = root / gathering.name
    patched[gathering].write_text(text.replace(
        enabled,
        "canGenerate: family == .mining ? SectionObservationProbe.gathering(model.canGenerateGathering(family))"
        " : model.canGenerateGathering(family),",
    ), encoding="utf-8")
    compile_swift_test(
        games=("hades2",),
        instrumentation={"Hades2": [probe]},
        patched=patched,
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            swift_path,
        ],
        output=binary_path,
        swiftc=SWIFTC,
        cwd=ROOT,
    )
    env = dict(os.environ)
    env["HOME"] = str(home_path)
    result = launch_fixture(
        [str(binary_path), FixtureWorker(PYTHON), str(worker_path)],
        cwd=ROOT, env=env, capture_output=True, text=True, journey='native.hades2_repeated_actions_frontend', budgets=JOURNEY_BUDGETS,
    )
    if result.returncode:
        print(result.stdout)
        print(result.stderr)
        raise SystemExit(result.returncode)
    print(result.stdout.strip())
