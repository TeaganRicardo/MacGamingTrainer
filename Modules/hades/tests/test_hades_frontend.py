# mgt-test: macos hades.speed_transition hades_speed_shortcut_receipt_feedback_bilingual_ok
"""Hades I frontend model, workbench control, and native Save Editor journeys."""


import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools"), str(Path(__file__).parent / "fixtures")]
from manifest_contract import HOST_PROTOCOL_VERSION
from hades_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWatchdogExpired, FixtureWorker, launch_fixture, native_numeric_contract
from swiftpm_offline_fixture import build_offline_fixture
from hades_save_editor_ui import HARNESS as SAVE_EDITOR_UI, WORKER as SAVE_EDITOR_WORKER

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


if sys.platform != "darwin":
    print("hades_frontend_macos_only")
    raise SystemExit(0)

MODULE_PROTOCOL_VERSION = json.loads((ROOT / "Modules/hades/module.json").read_text())["protocolVersion"]


WORKER = r"""
import argparse, json, pathlib, sys, time
parser = argparse.ArgumentParser()
parser.add_argument("--game")
args = parser.parse_args()
folder = pathlib.Path(__file__).parent
workspaces = {}
next_workspace = 0
profiles = [{"id": "fixture", "name": "Fixture", "updatedAt": "Today"}]
files = [{"rootId": "fixture", "relativePath": f"Profile{n}.sav", "profile": f"Profile{n}", "variant": ""} for n in (1, 2)]
values = {
    "resources": 25,
    "progression": False,
    "equipment": 1,
    "relationships": 1,
    "narrative": "Fixture dialogue",
    "statistics": 4.123456789012345,
    "history": 2,
    "shiftA": 11,
    "shiftB": 22,
    "shiftC": 33,
    "narrativeNyx": True,
    "narrativeNyxShared": False,
    "narrativeAchilles": False,
    "advancedScalar": 3,
    "advanced": {
        "luaType": "table",
        "arraySize": 0,
        "hashSize": 1,
        "entries": [{"key": {"luaType": "string", "value": "unknown"}, "value": {"luaType": "number", "value": 3}}],
    },
}

def typed(value):
    if isinstance(value, dict):
        return value
    return {
        "luaType": "boolean" if type(value) is bool else ("number" if isinstance(value, (int, float)) else "string"),
        "value": value,
    }

def entry_domain(identifier, workspace):
    if identifier.startswith("p:"):
        _, baseline, index = identifier.split(":")
        if baseline != workspace["baseline"]:
            raise ValueError("Old physical occurrence")
        return workspace["physical"][int(index)]
    return identifier.split(":")[1]

def save_row(domain, workspace, full=False):
    cn = workspace.get("language") == "zh-CN"
    identifier = (
        ("p:" + workspace["baseline"] + ":" + str(workspace["physical"].index(domain)))
        if domain.startswith("shift")
        else "entry:" + domain
    )
    row = {
        "id": identifier,
        "baselineGeneration": workspace["baseline"],
        "name": {
            "resources": "Gems",
            "progression": "Mirror pair",
            "equipment": "Aspect",
            "statistics": "Gameplay Time",
            "advanced": "Unknown Table",
            "advancedScalar": "Advanced Scalar",
            "shiftA": "Shift A",
            "shiftB": "Shift B",
            "shiftC": "Shift C",
        }.get(domain, domain),
        "englishName": domain,
        "group": "Saved fields",
        "groupId": "fixture-group",
        "owner": "Fixture Owner",
        "ownerId": "fixture-owner",
        "valueType": typed(workspace["values"][domain])["luaType"],
        "displayValue": str(workspace["values"][domain]),
        "typedValue": typed(workspace["values"][domain]),
        "editable": True,
        "operations": ["set", "unset"] + (["append"] if domain == "advanced" else []),
        "hasChildren": domain == "advanced",
    }
    if domain == "equipment":
        row["choices"] = [{"name": "Zagreus", "value": typed(1)}, {"name": "Nemesis", "value": typed(2)}]
    if domain == "advanced":
        row["warning"] = "Unknown native impact"
    if domain.startswith("narrative") and domain != "narrative":
        nyx = domain != "narrativeAchilles"
        row.update(
            name="First Meeting",
            englishName="First Meeting",
            owner=("倪克斯" if cn else "Nyx") if nyx else ("阿喀琉斯" if cn else "Achilles"),
            ownerId="npc:Nyx" if nyx else "npc:Achilles",
            group="TextLinesRecord",
            groupId="scene:" + domain,
            content=[
                {
                    "speaker": ("倪克斯" if cn else "Nyx") if nyx else "Achilles",
                    "text": ("不要绝望，孩子。" if cn else "Do not despair, child.") if nyx else "Your training awaits.",
                }
            ],
        )
    return row

def review(workspace):
    actions = []
    for entry, intent in workspace["pending"].items():
        domain = entry_domain(entry, workspace)
        value = intent.get("value")
        row = save_row(domain, workspace)
        actions.append(
            {
                "id": entry,
                "name": row["name"],
                "before": str(workspace["values"][domain]),
                "after": str(value),
                "operation": intent["operation"],
                "valueType": row["valueType"],
                "typedValue": value.get("value") if intent["operation"] == "append" else value,
                "typedKey": value.get("key") if intent["operation"] == "append" else None,
                "effects": [{"id": "linked:rank", "name": "Linked rank", "before": "0", "after": "1"}]
                if domain == "equipment"
                else [],
            }
        )
    return {
        "baselineGeneration": workspace["baseline"],
        "actions": actions,
        "count": len(actions),
        "effectCount": sum(len(a["effects"]) for a in actions),
    }

def summary(workspace):
    return {
        "workspaceId": workspace["id"],
        "baselineGeneration": workspace["baseline"],
        "source": workspace["source"],
        "sourceSHA256": workspace["sha"],
        "target": workspace.get("target"),
        "domains": ["resources", "progression", "equipment", "relationships", "narrative", "statistics", "history", "advanced"],
        "review": review(workspace),
    }

def fixture_scope(payload):
    pid = payload.get("pid")
    if type(pid) is int or payload.get("connected") is True or "lastRuntimeObservation" in payload:
        return {"kind": "process", "pid": pid if type(pid) is int else None}
    if payload.get("connected") is False:
        return {"kind": "observation"}
    if "recovery" in payload:
        recovery = payload["recovery"]
        if isinstance(recovery, dict) and type(recovery.get("pid")) is int:
            return {"kind": "process", "pid": recovery["pid"]}
        return {"kind": "observation"}
    return {"kind": "independent"}

def emit(reply):
    result = reply.get("result", {})
    payload = reply.get("result", reply.get("state"))
    if payload is not None:
        reply["targetScope"] = fixture_scope(payload)
    event = {key: reply[key] for key in ("id", "ok", "error") if key in reply}
    event.update(command=request["command"], baselineGeneration=result.get("baselineGeneration"))
    with (folder / "replies.jsonl").open("a") as stream:
        stream.write(json.dumps(event) + "\n")
    print(json.dumps(reply), flush=True)

def save_command(command, params, state):
    global next_workspace
    suffix = command.removeprefix("save_editor_")
    if suffix == "inventory":
        return {"sources": files, "targets": files, "defaultSource": {"rootId": "fixture", "relativePath": state.get("activeSave", "Profile1.sav")}}
    if suffix == "open":
        next_workspace += 1
        identifier = "workspace:" + str(next_workspace)
        source = {"kind": "managedBackup" if params.get("snapshotId") else "currentFile", **params.get("source", files[0])}
        if params.get("snapshotId"):
            source["snapshotId"] = params["snapshotId"]
        data = json.loads(json.dumps(values))
        if source["kind"] == "currentFile" and (folder / "installed.json").exists():
            data = json.loads((folder / "installed.json").read_text())
        workspace = {
            "id": identifier,
            "source": source,
            "target": params.get("target"),
            "sha": "d" * 64 if (folder / "installed.json").exists() and source["kind"] == "currentFile" else "original-sha",
            "values": data,
            "pending": {},
            "baseline": "baseline" + str(next_workspace) + "a",
            "baselineVersion": 0,
            "physical": ["shiftA", "shiftB", "shiftC"],
        }
        workspaces[identifier] = workspace
        return summary(workspace)
    workspace = workspaces[params["workspaceId"]]
    workspace["language"] = params.get("language", "en")
    if suffix in ("target", "stage", "unstage", "cancel", "apply") and params.get("baselineGeneration") != workspace["baseline"]:
        raise ValueError("This control belongs to an earlier document baseline. Refresh the editor before editing.")
    if suffix == "target":
        workspace["target"] = params["target"]
        return summary(workspace)
    if suffix == "close":
        del workspaces[params["workspaceId"]]
        return {"closed": True}
    if suffix == "query":
        if state.get("editorHoldQuery"):
            time.sleep(0.3)
        if params["domain"] == "advanced" and state.get("editorShift"):
            rows = [save_row(key, workspace) for key in workspace["physical"]]
        elif params["domain"] == "narrative":
            rows = [save_row(key, workspace) for key in ("narrativeNyx", "narrativeNyxShared", "narrativeAchilles")]
            if params.get("query"):
                def matches(item):
                    text = " ".join([
                        item["name"],
                        item["owner"],
                        *(part for line in item.get("content", []) for part in line.values()),
                        "Nyx 倪克斯 Do not despair, child. 不要绝望，孩子。" if item["ownerId"] == "npc:Nyx" else "Achilles 阿喀琉斯 Your training awaits.",
                    ]).casefold()
                    return all(word.casefold() in text for word in params["query"].split())
                rows = [item for item in rows if matches(item)]
        else:
            row = save_row(params["domain"], workspace)
            rows = [row] + ([save_row("advancedScalar", workspace)] if params["domain"] == "advanced" else [])
        return {
            "baselineGeneration": "old-baseline" if state.get("editorOldQueryReply") else workspace["baseline"],
            "rows": rows,
            "total": len(rows),
            "offset": 0,
            "limit": 40,
            "breadcrumbs": [],
        }
    if suffix == "detail":
        domain = entry_domain(params["entryId"], workspace)
        return {"row": save_row(domain, workspace, full=True)}
    if suffix == "stage":
        if state.get("editorDelayTypedStage"):
            time.sleep(0.2)
        if state.get("editorOldReviewReply"):
            return {**review(workspace), "baselineGeneration": "old-baseline"}
        if params.get("value", {}).get("value") == 999:
            raise ValueError("Fixture rejected this edit; prior changes retained.")
        node = params.get("value", {})
        if params.get("operation") == "append":
            node = node.get("value", {})
        if node.get("luaType") == "table":
            entry_width = 2 if node.get("encoding") == "pairs" else 1
            if len(node["entries"]) % entry_width or node["arraySize"] + node["hashSize"] != len(node["entries"]) // entry_width:
                raise ValueError("hades.saveEditor.error.invalidTypedValue")
        workspace["pending"][params["entryId"]] = {"operation": params["operation"], "value": params.get("value")}
        return review(workspace)
    if suffix == "unstage":
        workspace["pending"].pop(params["entryId"], None)
        return review(workspace)
    if suffix == "cancel":
        workspace["pending"].clear()
        return review(workspace)
    if suffix == "apply":
        if state.get("editorApplyFailure"):
            raise OSError("Fixture recovery required")
        time.sleep(0.05)
        removed = []
        for entry, intent in workspace["pending"].items():
            domain = entry_domain(entry, workspace)
            if intent["operation"] == "unset":
                removed.append(domain)
            else:
                workspace["values"][domain] = intent["value"]
        workspace["physical"] = [item for item in workspace["physical"] if item not in removed]
        workspace["pending"].clear()
        (folder / "installed.json").write_text(json.dumps(workspace["values"]))
        workspace["baselineVersion"] += 1
        workspace["baseline"] = "baseline" + workspace["id"].split(":")[1] + chr(ord("a") + workspace["baselineVersion"])
        if state.pop("editorApplyLostReply", False):
            (folder / "state.json").write_text(json.dumps(state))
            sys.exit(7)
        return {
            "baselineGeneration": workspace["baseline"],
            "applied": True,
            "verified": True,
            "installedSHA256": "d" * 64,
            "source": workspace["source"],
            "hot": False,
            "runtimeReloaded": False,
            "previousSnapshotId": "fixture-prewrite",
            "target": workspace["target"] or files[0],
        }
    raise ValueError("unknown save command")

speed_repeat_receipt = 0
for line in sys.stdin:
    request = json.loads(line)
    request["fixtureGame"] = args.game
    with (folder / "commands.jsonl").open("a") as stream:
        stream.write(json.dumps(request) + "\n")
    state = json.loads((folder / "state.json").read_text())
    command = request["command"]
    params = request.get("params") or {}
    prefix = None
    if command == state.get("holdRuntimeReply"):
        prefix = "post-load" if state.get("holdPostLoad") else "pre-reset"
    if command == "set_feature" and params.get("feature") == "gameSpeed" and state.get("holdSpeedShortcutReceipts"):
        speed_repeat_receipt += 1
        prefix = f"speed-repeat-{speed_repeat_receipt}"
    if prefix:
        (folder / f"{prefix}-receipt-captured").touch()
        deadline = time.monotonic() + 5
        while not (folder / f"release-{prefix}-receipt").exists():
            if time.monotonic() > deadline:
                raise AssertionError("fixture did not release the captured reply")
            time.sleep(0.01)
    if command == "set_feature" and params.get("feature") == "gameSpeed" and state.get("unknownSpeedReceipt"):
        emit({
            "type": "result", "id": request["id"], "protocolVersion": HOST_PROTOCOL_VERSION,
            "moduleProtocolVersion": MODULE_VERSION, "gameID": args.game, "ok": False,
            "error": {"code": "outcome_unknown", "presentation": "hades.error.outcomeUnknown", "outcomeUnknown": True},
        })
        continue
    if command == "set_feature" and state.get("refuseFeature"):
        emit({
            "type": "result", "id": request["id"], "protocolVersion": HOST_PROTOCOL_VERSION,
            "moduleProtocolVersion": MODULE_VERSION, "gameID": args.game, "ok": False,
            "error": {"code": "fixture_refused_feature", "presentation": "hades.input.invalid"},
        })
        continue
    if command == "set_fishing_chance" and state.get("refuseFishingChance"):
        emit({
            "type": "result",
            "id": request["id"],
            "protocolVersion": HOST_PROTOCOL_VERSION,
            "moduleProtocolVersion": MODULE_VERSION,
            "gameID": args.game,
            "ok": False,
            "error": {"code": "fixture_refused_probability", "presentation": "hades.input.invalid"},
        })
        continue
    if command == "connect" and state.get("fixtureSparseRecoveryError"):
        # A superseded worker journals a late unknown status; the replacement
        # cannot publish a first snapshot. Keep the recovery without live data.
        emit({"type": "result", "id": request["id"], "protocolVersion": HOST_PROTOCOL_VERSION,
              "moduleProtocolVersion": MODULE_VERSION, "gameID": args.game, "ok": False,
              "error": {"code": "operation_failed", "presentation": "host.backend.error.operationFailed",
                        "diagnostic": "fixture install metadata unavailable"},
              "state": {"recovery": {"method": "status", "outcome": "unknown", "pid": 42,
                                     "receipt": None, "requestId": None}}})
        continue
    if command.startswith("save_editor_"):
        try:
            emit({
                "type": "result",
                "id": request["id"],
                "protocolVersion": HOST_PROTOCOL_VERSION,
                "moduleProtocolVersion": MODULE_VERSION,
                "gameID": args.game,
                "ok": True,
                "result": save_command(command, params, state),
            })
        except Exception as error:
            failure = {"code": "fixture_save", "presentation": "host.save.error.applyUnconfirmed" if isinstance(error, KeyError) else str(error)}
            if isinstance(error, OSError):
                failure["recoveryPath"] = str(folder / "recovery-copy")
            if isinstance(error, RuntimeError):
                failure["presentation"] = str(error)
            elif not isinstance(error, (ValueError, KeyError)):
                failure["presentation"] = "hades.saveEditor.error.operationFailed"
            emit({"type": "result", "id": request["id"], "protocolVersion": HOST_PROTOCOL_VERSION, "moduleProtocolVersion": MODULE_VERSION, "gameID": args.game, "ok": False, "error": failure})
        continue
    if command == "catalog":
        result = json.loads((folder / "catalog.json").read_text())
    elif command == "load_profile" and state.get("editTransitionFixture"):
        speed = 8.0 if params.get("name") == "Wide Speed" else 2.0
        state["features"].update(damageMultiplier=3, gameSpeed={"desired": speed, "actual": speed, "active": True})
        state.update(fishingChance=30.0, chaosGateChance=25.0)
        (folder / "state.json").write_text(json.dumps(state))
        result = {**state, "profiles": profiles}
    elif command == "save_profile" and params.get("name") == "__detached_pid_attribution_failure__":
        emit({
            "type": "result", "id": request["id"], "protocolVersion": HOST_PROTOCOL_VERSION,
            "moduleProtocolVersion": MODULE_VERSION, "gameID": args.game, "ok": False,
            "error": {"code": "profile_write_failed", "presentation": "hades.error.profileWriteFailed"},
            "state": {**state, "pid": 43},
        })
        continue
    elif command in ("list_profiles", "load_profile", "save_profile", "delete_profile"):
        if command == "save_profile" and params.get("name") == "Closing while saving":
            time.sleep(0.25)
        if command == "save_profile" and params.get("name") != "__error__":
            profiles = [row for row in profiles if row["name"] != params["name"]] + [{"id": params["name"].encode("utf-8").hex(), "name": params["name"], "updatedAt": "Today"}]
        if command == "delete_profile":
            profiles = [row for row in profiles if row["name"] != params["name"]]
        result = {"profiles": profiles}
    elif command == "disconnect" and state.get("holdRuntimeReply") == "disconnect":
        features = {**state["features"], "gameSpeed": {"desired": 1.0, "actual": 1.0, "active": False}}
        result = {**state, "connected": False, "heroReady": False, "resourcesReady": False,
                  "status": "disconnected", "target": None, "features": features}
    elif command in ("diagnostics", "observe_status"):
        result = state.copy()
        if command == "diagnostics" or params.get("diagnostics"):
            checks = [{"name": "hades.diagnostics.connection", "ok": state["connected"], "detail": "42"}]
            speed_diagnostics = state.get("speedDiagnosticFixture")
            if speed_diagnostics is not None:
                observed = speed_diagnostics == "observed"
                check = {"id": "speed", "name": "hades.diagnostics.speed", "ok": observed,
                         "detail": "hades.diagnostics.detail.speedObserved" if observed
                         else "hades.diagnostics.detail.speedDesired",
                         "detailArguments": ["1.125", "8"] if observed else ["1.125"]}
                if not observed:
                    check["status"] = "unknown"
                checks.append(check)
            result["diagnostics"] = {"gameID": "hades", "checks": checks, "state": state}
    else:
        if command in ("spawn_reward", "add_trait") and state.get("slowSpawn"):
            time.sleep(0.25)
        if command in ("spawn_reward", "add_trait") and state.get("failSpawnUnknown"):
            state["spawnUnknownCount"] = state.get("spawnUnknownCount", 0) + 1
            (folder / "state.json").write_text(json.dumps(state))
            if state["spawnUnknownCount"] == 1:
                emit({
                    "type": "result",
                    "id": request["id"],
                    "protocolVersion": HOST_PROTOCOL_VERSION,
                    "moduleProtocolVersion": MODULE_VERSION,
                    "gameID": args.game,
                    "ok": False,
                    "error": {"code": "outcome_unknown", "presentation": "hades.error.outcomeUnknown", "outcomeUnknown": True, "diagnostic": "Simulated unknown spawn outcome"},
                })
                continue
        if command == "set_feature" and state.get("slowFeature"):
            time.sleep(0.25)
        if command == "set_feature":
            feature = params.get("feature")
            if feature == "gameSpeed":
                state["features"]["gameSpeed"] = {"desired": params["value"], "actual": params["value"], "active": True}
            else:
                state["features"][feature] = params["value"]
                if feature == "infiniteMoney" and params["value"]:
                    state["moneyLocked"] = False
                    state["moneyLock"] = None
                if feature == "infiniteRerolls" and params["value"]:
                    state["rerollsLocked"] = False
                    state["rerollsLock"] = None
            (folder / "state.json").write_text(json.dumps(state))
        if command == "set_boon_rarity":
            if state.get("slowBoonRarity"):
                time.sleep(0.25)
            state["boonRarityTarget"] = params["target"]
            state["boonForceLegendary"] = bool(params.get("forceLegendary", False))
            state["boonForceDuo"] = bool(params.get("forceDuo", False))
            (folder / "state.json").write_text(json.dumps(state))
        if command == "set_fishing_chance":
            state["fishingChance"] = params["chance"]
            (folder / "state.json").write_text(json.dumps(state))
        if command == "set_chaos_gate_chance":
            state["chaosGateChance"] = params["chance"]
            (folder / "state.json").write_text(json.dumps(state))
        if command == "disable_all":
            if state.get("editTransitionFixture"):
                state["features"].update(damageMultiplier=1, gameSpeed={"desired": 1.0, "actual": 1.0, "active": False})
            state["boonRarityTarget"] = "Heroic"
            state["boonForceLegendary"] = False
            state["boonForceDuo"] = False
            state["fishingChance"] = None
            state["chaosGateChance"] = None
            state["resourceLocks"] = {}
            (folder / "state.json").write_text(json.dumps(state))
        if command == "lock_vital":
            assert params.get("vital") == "health"
            state["healthLocked"] = bool(params["locked"])
            state["healthLock"] = {"current": state["health"], "max": state["maxHealth"]} if params["locked"] else None
            (folder / "state.json").write_text(json.dumps(state))
        if command == "lock_resource":
            resource = params.get("resource")
            if resource == "Money":
                state["moneyLocked"] = bool(params["locked"])
                state["moneyLock"] = state["money"] if params["locked"] else None
            else:
                locks = dict(state.get("resourceLocks") or {})
                if params["locked"]:
                    locks[resource] = int(state.get("resources", {}).get(resource, 0))
                else:
                    locks.pop(resource, None)
                state["resourceLocks"] = locks
            (folder / "state.json").write_text(json.dumps(state))
        if command == "lock_rerolls":
            state["rerollsLocked"] = bool(params["locked"])
            state["rerollsLock"] = state["rerolls"] if params["locked"] else None
            (folder / "state.json").write_text(json.dumps(state))
        if command == "set_value":
            state[params["field"]] = params["value"]
            if params["field"] in ("health", "maxHealth") and state.get("healthLocked"):
                state["health"] = min(state["health"], state["maxHealth"])
                state["healthLock"] = {"current": state["health"], "max": state["maxHealth"]}
            if params["field"] == "money" and state.get("moneyLocked"):
                state["moneyLock"] = params["value"]
            if params["field"] == "rerolls" and state.get("rerollsLocked"):
                state["rerollsLock"] = params["value"]
            (folder / "state.json").write_text(json.dumps(state))
        if command == "gain_resource":
            resource = params["resource"]
            if resource == "Money":
                state["money"] = state.get("money", 0) + params["amount"]
            else:
                resources = dict(state.get("resources") or {})
                resources[resource] = resources.get(resource, 0) + params["amount"]
                state["resources"] = resources
            (folder / "state.json").write_text(json.dumps(state))
        if command == "set_resource":
            res = params["resource"]
            state["resources"][res] = params["value"]
            locks = dict(state.get("resourceLocks") or {})
            if res in locks:
                locks[res] = int(params["value"])
                state["resourceLocks"] = locks
            (folder / "state.json").write_text(json.dumps(state))
        if command == "set_trait_uses":
            for trait in state["traits"]:
                if trait["instanceId"] == params["instanceId"]:
                    trait["remainingUses"] = params["uses"]
            (folder / "state.json").write_text(json.dumps(state))
        result = state
    if command in ("observe_status", "set_feature") and not state["connected"] and state.get("fixtureFrozen"):
        result = {
            **result, "target": None,
            "lastRuntimeObservation": {
                "heroReady": True, "health": state["health"],
                "resourcesReady": True, "resources": {"Gems": 5},
            },
        }
    time.sleep(0.01)
    reply = {"type": "result", "id": request["id"], "protocolVersion": HOST_PROTOCOL_VERSION, "moduleProtocolVersion": MODULE_VERSION, "gameID": args.game, "ok": True, "result": result}
    if command == "status" and state.get("fixtureError"):
        reply.update(ok=False, error={"code": state.get("fixtureErrorCode", "fixture"), "presentation": state["fixtureError"]}, state=state)
        reply.pop("result")
    emit(reply)
"""

HARNESS = r"""
import AppKit
import Foundation
import Observation
import SwiftUI

private func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #fileID, line: UInt = #line) {
    if !condition() { fatalError(message, file: file, line: line) }
}
private func pump(_ seconds: TimeInterval = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

/// Native layout witnesses are mounted as backgrounds, so they do not
/// propose an extra size to any of the production workbench sections.
private struct HadesSpeedLayoutProbe: NSViewRepresentable {
    let record: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        record(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

@main struct Main {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 4 else { fatalError("expected fixture directory, python and journey") }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let python = URL(fileURLWithPath: CommandLine.arguments[2])
        let journey = CommandLine.arguments[3]
        if let native = HadesSaveEditorJourney(rawValue: journey) {
            try runHadesSaveEditorUI(native, folder: folder, python: python)
            return
        }
        guard ["interlock", "automatic_connect", "model_controls", "hero_readback", "model_workbench", "save_editor", "edit_transition", "speed_transition", "selection_filter", "probability_generate"].contains(journey) else {
            fatalError("unknown frontend journey: " + journey)
        }
        let stateURL = folder.appendingPathComponent("state.json")
        let commandsURL = folder.appendingPathComponent("commands.jsonl")
        func commands() -> [[String: Any]] {
            let text = (try? String(contentsOf: commandsURL, encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        func updateState(hero: String, health: Double) throws {
            var state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            state["health"] = health
            state["target"] = ["heroId": hero]
            state["heroReady"] = true
            try JSONSerialization.data(withJSONObject: state).write(to: stateURL, options: .atomic)
        }
        func updateStateWithoutHero(health: Double) throws {
            var state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            state["health"] = health
            state["heroReady"] = false
            state["heroId"] = ""
            state["target"] = NSNull()
            state["resourcesReady"] = true
            try JSONSerialization.data(withJSONObject: state).write(to: stateURL, options: .atomic)
        }
        func setFixtureError(_ error: String?, code: String = "fixture") throws {
            var state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            state["fixtureError"] = error
            state["fixtureErrorCode"] = code
            try JSONSerialization.data(withJSONObject: state).write(to: stateURL, options: .atomic)
        }
        func setConnection(_ connected: Bool, heroReady: Bool) throws {
            var state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            state["connected"] = connected
            state["heroReady"] = heroReady
            try JSONSerialization.data(withJSONObject: state).write(to: stateURL, options: .atomic)
        }
        func modifyState(_ transform: (inout [String: Any]) -> Void) throws {
            var state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            transform(&state)
            try JSONSerialization.data(withJSONObject: state).write(to: stateURL, options: .atomic)
        }

        let defaults = InMemoryDefaults()
        let client = BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1))
        let session = TrainerBackendSession(client: client)
        var resetFeedback: [TrainerHotkeyFeedback] = []
        // A temporary Hades support folder: journeys write native log lines here.
        let runLogFolder = folder.appendingPathComponent("hades-support", isDirectory: true)
        try FileManager.default.createDirectory(at: runLogFolder, withIntermediateDirectories: true)
        let runLogURL = runLogFolder.appendingPathComponent("Hades.log")
        // Trainer relaunch: the menu is already on disk, and startup status
        // still describes the former run. No new menu line is forthcoming.
        let menuStartup = ["model_controls", "hero_readback"].contains(journey)
        let seed = menuStartup ? "MainMenuScreen.sjson\nidle\n" : "seed\n"
        try Data(seed.utf8).write(to: runLogURL)
        func appendRunLog(_ line: String) throws {
            let handle = try FileHandle(forWritingTo: runLogURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        }
        func makeModel(_ services: TrainerModuleServices) -> HadesModel {
            HadesModel(services: services, defaults: defaults as InMemoryDefaults, runLogDirectoryURL: runLogFolder,
                              hotkeyFeedback: { resetFeedback.append($0) })
        }
        // The reset journey drives the production Context's freshness gate,
        // through a fixed synthetic PID and an isolated fake worker.
        let logSink = menuStartup
            ? TrainerLogSink(gameID: HadesGameModule.descriptor.id, homeDirectory: folder.appendingPathComponent("diagnostics-home"))
            : TrainerLogSink(url: folder.appendingPathComponent("trainer.log"))
        let script = folder.appendingPathComponent("worker.py")
        let context: TrainerGameContext<HadesGameModule>?
        var fixtureTarget = TrainerTargetObservation(isRunning: true, launchGeneration: 0, processIdentifier: 42)
        func stageDetachedTarget(_ pid: Int?) throws {
            try modifyState {
                $0["pid"] = pid
                $0["connected"] = false
                $0["heroReady"] = false
                $0["resourcesReady"] = false
                $0["target"] = nil
                $0["holdRuntimeReply"] = nil
            }
        }
        if journey == "automatic_connect" {
            fixtureTarget = .init(isRunning: false, launchGeneration: 0)
            try stageDetachedTarget(nil)
        }
        let model: HadesModel
        if ["automatic_connect", "model_controls", "hero_readback", "model_workbench", "edit_transition", "speed_transition", "selection_filter", "probability_generate"].contains(journey) {
            context = TrainerGameContext(
                session: session, backendScriptURL: script, logSink: logSink,
                targetMonitor: TrainerTargetProcessMonitor { fixtureTarget },
                makeModel: makeModel
            )
            model = context!.model
        } else {
            context = nil
            model = makeFixtureModel(HadesGameModule.self, session: session, logSink: logSink,
                                     backendScriptURL: script, makeModel: makeModel)
        }
        defer { withExtendedLifetime(context) {} }
        func recordPhase(_ stage: String) {
            try? (String(Date().timeIntervalSince1970) + " " + stage).write(
                to: folder.appendingPathComponent("native-phase.txt"), atomically: true, encoding: .utf8)
        }
        func wait(_ expectation: String, file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) {
            recordPhase("wait: " + expectation)
            let deadline = Date().addingTimeInterval(5)
            while !condition() && Date() < deadline { pump(0.02) }
            if !condition() {
                let tail = commands().suffix(6).compactMap { $0["command"] as? String }.joined(separator: ",")
                fatalError("Timed out after 5s waiting for " + expectation + " (tail=\(tail))", file: file, line: line)
            }
            recordPhase("passed: " + expectation)
        }
        func stopBackend() {
            var complete = false
            model.prepareForTermination {
                session.flushDiagnostics()
                session.stop()
                complete = true
            }
            wait("prepareForTermination: backend shutdown completion") { complete }
        }

        recordPhase("start: " + journey)
        if journey == "automatic_connect" {
            // Drive Host reconciliation, not connectFromHost or a readiness gate in isolation.
            let monitor = context!.targetMonitor
            let captured = folder.appendingPathComponent("pre-reset-receipt-captured")
            let release = folder.appendingPathComponent("release-pre-reset-receipt")
            let readiness = "Done with boot load\nMainMenuScreen.sjson\nMainMenuScreen.sjson"
            func connectCount() -> Int { commands().filter { $0["command"] as? String == "connect" }.count }
            wait("detached startup status and catalog") {
                !model.boons.catalog.isEmpty && model.hostActionsEnabled && !model.connected
            }
            fixtureTarget = .init(isRunning: true, launchGeneration: 1, processIdentifier: 42)
            monitor.refresh()
            wait("automatic launch waiting for its own readiness") {
                model.status == "waiting" && model.scene == "loading" && model.hostActionsEnabled
            }
            check(connectCount() == 0 && !model.canMutate, "launch alone issued Connect or authorized a Hero")
            check(model.primaryConnectionAction == nil, "a normal launch should retain the Host action")

            try modifyState {
                $0["pid"] = 42
                $0["connected"] = true
                $0["holdRuntimeReply"] = "connect"
            }
            try updateState(hero: "run:retired", health: 17)
            try appendRunLog(readiness)
            wait("worker captured the automatic Connect reply") { FileManager.default.fileExists(atPath: captured.path) }
            check(connectCount() == 1 && !model.connected && !model.canMutate && model.target == nil,
                  "duplicate ready events or an unacknowledged Connect granted authority")

            // A late, otherwise successful receipt cannot authorize the next launch.
            try stageDetachedTarget(43)
            fixtureTarget = .init(isRunning: true, launchGeneration: 2, processIdentifier: 43)
            monitor.refresh()
            let replacementGeneration = model.runtimeOwnerGeneration
            try Data().write(to: release)
            wait("replacement still waiting after the retired receipt settled") {
                model.pid == 43 && model.status == "waiting" && model.hostActionsEnabled && !model.connected
            }
            check(connectCount() == 1 && model.runtimeOwnerGeneration == replacementGeneration
                  && !model.canMutate && model.target == nil && model.values.health == nil,
                  "old readiness or a retired Hero crossed launch generations")

            try modifyState { $0["connected"] = true }
            try appendRunLog(readiness)
            wait("current Connect acknowledged without a Hero") { model.connected && model.hostActionsEnabled }
            check(connectCount() == 2 && model.pid == 43 && !model.heroReady && !model.canMutate
                  && model.target == nil && model.values.health == nil, "process readiness was treated as Hero readiness")
            try updateState(hero: "run:current", health: 83)
            model.refreshFromHost()
            wait("old room status while already at the menu") { model.hostActionsEnabled }
            check(model.scene == "main_menu" && !model.canMutate && model.target == nil,
                  "automatic menu connection accepted an unverified Hero")
            try appendRunLog("World::Begin() -> DeathArea\nend of postLoadTask")
            wait("owned status authorizes the current Hero") {
                model.hostActionsEnabled && model.canMutate && model.target?.heroId == "run:current" && model.values.health == 83
            }

            // A replacement while connected gets a reconciliation read first. Its
            // unknown outcome must block the pending launch intent, not safe reads.
            let beforeRestart = commands().count
            try stageDetachedTarget(44)
            try setFixtureError("hades.error.outcomeUnknown", code: "outcome_unknown")
            fixtureTarget = .init(isRunning: true, launchGeneration: 3, processIdentifier: 44)
            monitor.refresh()
            wait("replacement status requires target restart") {
                session.currentStatus.requiresTargetRestart && model.hostActionsEnabled
            }
            try setFixtureError(nil)
            try appendRunLog(readiness)
            model.refreshFromHost()
            wait("read-only refresh settled behind the restart gate") {
                commands().count >= beforeRestart + 2 && model.hostActionsEnabled
            }
            check(commands().dropFirst(beforeRestart).map { $0["command"] as? String } == ["status", "observe_status"]
                  && connectCount() == 2 && session.currentStatus.requiresTargetRestart && model.status == "restart_required"
                  && !model.connected && !model.canMutate && model.target == nil,
                  "an untrusted launch retried Connect, used a live read, or recovered Hero authority")
            guard case .action(let reconnectTitle, true, let reconnectHelp, nil)? = model.primaryConnectionAction else {
                fatalError("restart guidance must keep the Host's manual Connect action")
            }
            check(reconnectTitle.key == "hades.action.retryAfterRestart" && reconnectHelp?.key == "hades.error.restartRequired",
                  "restart-required status still offers ordinary Connect")
            stopBackend()
            print("hades_automatic_connect_ok")
            return
        }
        wait("startup status/catalog replies: connected, catalog populated, trainer idle") {
            model.connected && !model.boons.catalog.isEmpty && !model.busy
        }
        if menuStartup {
            check(model.scene == "main_menu" && !model.heroReady && !model.resourcesReady
                  && model.target == nil && model.rooms.world == nil && model.values.health == nil
                  && model.featurePresentation(.invincibility).phase == .waiting,
                  "Trainer startup at the menu accepted the previous room")
            try appendRunLog("World::Begin() -> DeathArea\nend of postLoadTask")
            wait("first verified room after Trainer startup") { model.canMutate && model.hostActionsEnabled }
        }
        check(model.heroReady && model.values.health == 50, "catalog reply erased runtime observation")

        func tail(_ offset: Int) -> [String] {
            commands().dropFirst(offset).compactMap { $0["command"] as? String }
        }


        if journey == "probability_generate" {
            let app = NSApplication.shared
            _ = app.setActivationPolicy(.prohibited)
            app.finishLaunching()
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            localization.language = .en
            localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix) {
                HadesGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 1050, height: 210), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: HadesGatheringPanel(model: model)
                .environmentObject(localization).trainerTheme(.standard).trainerDismissTextEditingOnClickAway())
            window.contentView = host
            // Route paired NSEvents only through this synthetic window, never
            // post device input or activate another app.
            window.orderBack(nil)
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            enableNativeAccessibility()
            func fields(_ view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
            }
            let label = localization.string("hades.fishing.title") + " " + localization.string("hades.fishing.probability")
            func generateButton() -> NativeAccessibilityControl? {
                host.layoutSubtreeIfNeeded()
                return namedNativeControl(host, role: "AXButton", name: localization.string("hades.generateFishing"))
            }
            wait("fish probability and Generate are native controls") {
                generateButton()?.enabled == true && fields(host).contains { $0.accessibilityLabel() == label && $0.isEnabled }
            }
            let input = fields(host).first { $0.accessibilityLabel() == label }!
            var eventNumber = 0
            func gesture(at point: NSPoint, releaseAt: NSPoint? = nil, beforeRelease: () -> Void = {}) {
                eventNumber += 1
                let now = ProcessInfo.processInfo.systemUptime
                func event(_ type: NSEvent.EventType, at location: NSPoint) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: now,
                        windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1)!
                }
                app.sendEvent(event(.leftMouseDown, at: point))
                beforeRelease()
                if let releaseAt { app.sendEvent(event(.leftMouseDragged, at: releaseAt)) }
                app.sendEvent(event(.leftMouseUp, at: releaseAt ?? point))
                pump()
            }
            func click(_ candidate: NativeAccessibilityControl?, releaseAt: NSPoint? = nil, beforeRelease: () -> Void = {}) {
                guard let control = candidate, control.enabled, !control.frame.isEmpty
                else { fatalError("native Generate unavailable before the click") }
                let point = window.convertPoint(fromScreen: NSPoint(x: control.frame.midX, y: control.frame.midY))
                gesture(at: point, releaseAt: releaseAt, beforeRelease: beforeRelease)
            }
            func clickGenerate() { click(generateButton()) }
            func typeProbability(_ draft: String, in field: NSTextField? = nil) {
                let field = field ?? input
                if field.currentEditor() == nil {
                    check(window.makeFirstResponder(field), "fixture could not focus native probability input")
                }
                guard let editor = field.currentEditor() as? NSTextView else { fatalError("probability editor unavailable") }
                editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                check(editor.string == draft, "probability editor did not receive draft")
                pump()
            }
            func probabilityWire(_ offset: Int) -> [String] {
                tail(offset).filter { $0 == "set_fishing_chance" || $0 == "generate_fishing" }
            }

            // Establish that the real AppKit mouse event reaches the production
            // SwiftUI button in this isolated fixture.
            let controlOffset = commands().count
            clickGenerate()
            wait("ordinary native Generate click reaches the synthetic worker") {
                probabilityWire(controlOffset) == ["generate_fishing"] && !model.busy
            }

            let captured = folder.appendingPathComponent("pre-reset-receipt-captured")
            let release = folder.appendingPathComponent("release-pre-reset-receipt")
            func holdProbabilityReply(refuse: Bool = false) throws {
                for signal in [captured, release] where FileManager.default.fileExists(atPath: signal.path) {
                    try FileManager.default.removeItem(at: signal)
                }
                try modifyState {
                    $0["holdRuntimeReply"] = "set_fishing_chance"
                    $0["refuseFishingChance"] = refuse
                }
            }
            func releaseProbabilityReply() throws {
                try Data().write(to: release)
            }

            try holdProbabilityReply()
            let editedOffset = commands().count
            typeProbability("37")
            clickGenerate()
            wait("changed probability reached the synthetic worker") {
                FileManager.default.fileExists(atPath: captured.path)
            }
            check(probabilityWire(editedOffset) == ["set_fishing_chance"],
                  "Generate crossed the boundary before the new probability was acknowledged")
            wait("native Generate is disabled during its own pending edit") { generateButton()?.enabled == false }
            check(model.settingPause.active && model.rooms.pairedOccurrence == .generateFishing
                  && model.shortcutUnavailableReason(.generateChaosGate, for: .presentation) == nil,
                  "only the paired action should dim for its own edit")
            check(!model.generateChaosGate() && !model.generateFishing(),
                  "a different or duplicate one-shot bypassed the one-followup boundary")
            try releaseProbabilityReply()
            wait("single native click sends the probability edit and then Generate") {
                probabilityWire(editedOffset) == ["set_fishing_chance", "generate_fishing"] && !model.busy
            }
            let written = commands().dropFirst(editedOffset).first { $0["command"] as? String == "set_fishing_chance" }
            check((written?["params"] as? [String: Any])?["chance"] as? Double == 37,
                  "Generate used the wrong completed probability")

            for invalidDraft in ["101", ""] {
                let invalidOffset = commands().count
                typeProbability(invalidDraft)
                clickGenerate()
                pump(0.2)
                check(probabilityWire(invalidOffset).isEmpty, "invalid probability reached the worker or still generated")
                check(input.accessibilityHelp() == localization.string("hades.input.invalid"),
                      "invalid probability did not retain its native validation help")
            }

            let cancelledOffset = commands().count
            typeProbability("39")
            click(generateButton(), releaseAt: NSPoint(x: 5, y: 5))
            check(probabilityWire(cancelledOffset).isEmpty && input.currentEditor()?.string == "39",
                  "a cancelled pointer press committed or generated")
            guard let editor = input.currentEditor() as? NSTextView else { fatalError("cancelled click lost the editor") }
            editor.setMarkedText("40", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            check(editor.hasMarkedText(), "fixture failed to create marked input")
            clickGenerate()
            check(probabilityWire(cancelledOffset).isEmpty && editor.hasMarkedText(),
                  "Generate committed unfinished marked input")
            // Finish this independent IME setup explicitly after proving the
            // Generate click itself did not finish it or write anything.
            editor.unmarkText()
            check(window.makeFirstResponder(nil), "fixture could not leave the completed IME edit")
            wait("IME cleanup settled before the separate owner-turnover case") { !model.busy }

            // A real profile load retires the field (not just its owner)
            // while this pointer press is down. Re-enabled Generate belongs to
            // the new profile, and must not inherit that press.
            try modifyState { $0["editTransitionFixture"] = true }
            let profileOffset = commands().count
            let priorProfile = model.profileDraftGeneration
            typeProbability("44")
            click(generateButton()) {
                model.loadProfile("Fixture")
                wait("profile settled and revoked the pressed field before release") {
                    model.profileDraftGeneration != priorProfile && !model.busy && input.currentEditor() == nil
                        && model.rooms.fishingChance == 30 && generateButton()?.enabled == true
                }
                check(tail(profileOffset) == ["load_profile"], "the old draft crossed the profile change before release")
            }
            check(tail(profileOffset) == ["load_profile"],
                  "old Generate pointer release produced work after the profile retired its field")

            let refocusOffset = commands().count
            let beforeRefocusProfile = model.profileDraftGeneration
            typeProbability("42")
            click(generateButton()) {
                model.loadProfile("Fixture")
                wait("profile settled and revoked original edit before re-focusing") {
                    model.profileDraftGeneration != beforeRefocusProfile && !model.busy && input.currentEditor() == nil
                        && model.rooms.fishingChance == 30 && generateButton()?.enabled == true
                }
                // Actual AppKit field-editor activation in the new profile, as on keyboard
                // or accessibility focus navigation while the earlier mouse press is held.
                typeProbability("48")
                check(input.currentEditor()?.string == "48" && tail(refocusOffset) == ["load_profile"],
                      "replacement editor not active before the old release")
            }
            wait("replacement profile case has settled") { !model.busy }
            pump(0.2)
            check(tail(refocusOffset) == ["load_profile"] && input.currentEditor()?.string == "48",
                  "old mouse release accepted or changed a replacement edit session: " + tail(refocusOffset).joined(separator: ","))
            (input.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            pump()

            // No release is delivered to our app for the first down. Send the
            // next complete native click after that old draft is retired.
            let missedUpOffset = commands().count
            typeProbability("49")
            guard let original = generateButton() else { fatalError("missing original down target") }
            let originalPoint = window.convertPoint(fromScreen: NSPoint(x: original.frame.midX, y: original.frame.midY))
            eventNumber += 1
            app.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: originalPoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: eventNumber, clickCount: 1, pressure: 1)!)
            check(input.currentEditor()?.string == "49", "original pointer-down did not defer active editor")
            let missedUpProfile = model.profileDraftGeneration
            model.loadProfile("Fixture")
            wait("profile retires edit after mouse-down with no delivered mouse-up") {
                model.profileDraftGeneration != missedUpProfile && !model.busy && input.currentEditor() == nil
                   && model.rooms.fishingChance == 30 && generateButton()?.enabled == true
            }
            clickGenerate()
            wait("a later independent pointer click is not mistaken for the missing release") {
                tail(missedUpOffset) == ["load_profile", "generate_fishing"] && !model.busy
            }

            let ownerChangeOffset = commands().count
            let oldOwnerSnapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            var newOwnerSnapshot = oldOwnerSnapshot
            newOwnerSnapshot["target"] = ["heroId": "run:replacement-before-release"]
            typeProbability("41")
            click(generateButton()) {
                model.applyBackendPayload(newOwnerSnapshot)
                pump()
            }
            check(model.target?.heroId == "run:replacement-before-release" && probabilityWire(ownerChangeOffset).isEmpty,
                  "pointer release completed for a different Hero than the focused input")
            // Cancel the retired draft explicitly before the next independent
            // accessibility action; do not let refocusing it imply a blur.
            (input.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            pump()
            check(input.currentEditor() == nil && probabilityWire(ownerChangeOffset).isEmpty,
                  "explicitly cancelling the old draft sent work or retained focus")
            model.applyBackendPayload(oldOwnerSnapshot)
            pump()

            let accessibilityOffset = commands().count
            typeProbability("43")
            check(generateButton()?.press() == true, "native accessibility activation could not press Generate")
            wait("native accessibility activation flushes its own field before Generate") {
                probabilityWire(accessibilityOffset) == ["set_fishing_chance", "generate_fishing"] && !model.busy
            }

            try holdProbabilityReply()
            let outsideOffset = commands().count
            typeProbability("45")
            gesture(at: NSPoint(x: 5, y: 5))
            wait("ordinary click-away sent the standalone edit") { FileManager.default.fileExists(atPath: captured.path) }
            check(!model.generateFishing(), "ordinary click-away incorrectly allowed a concurrent one-shot")
            model.performShortcut(HadesShortcutAction.generateFishing.rawValue)
            try releaseProbabilityReply()
            wait("unrelated mouse click still completes input without Generate") {
                probabilityWire(outsideOffset) == ["set_fishing_chance"] && !model.busy
            }

            // The probe owns only a button capable of performing its action.
            // Clicking an unavailable Generate is still normal click-away for
            // the durable probability, which remains editable.
            try modifyState { snapshot in
                var world = snapshot["world"] as! [String: Any]
                world["canFish"] = false
                snapshot["world"] = world
            }
            model.refreshFromHost()
            wait("unsupported room disables Generate but keeps probability editable") {
                !model.busy && generateButton()?.enabled == false && input.isEnabled
            }
            let disabledOffset = commands().count
            typeProbability("46")
            guard let unavailable = generateButton(), !unavailable.enabled, !unavailable.frame.isEmpty
            else { fatalError("disabled Generate control could not be located") }
            gesture(at: window.convertPoint(fromScreen: NSPoint(x: unavailable.frame.midX, y: unavailable.frame.midY)))
            wait("clicking a disabled Generate only completes the durable probability") {
                probabilityWire(disabledOffset) == ["set_fishing_chance"] && !model.busy
            }
            try modifyState { snapshot in
                var world = snapshot["world"] as! [String: Any]
                world["canFish"] = true
                snapshot["world"] = world
            }
            model.refreshFromHost()
            wait("supported room restores Generate") { !model.busy && generateButton()?.enabled == true }

            try holdProbabilityReply(refuse: true)
            let refusedOffset = commands().count
            typeProbability("47")
            click(generateButton()) {
                // A clean refusal may settle before a slowly released mouse
                // click; the bound write must not even start before activation.
                pump(0.12)
                check(probabilityWire(refusedOffset).isEmpty && input.currentEditor()?.string == "47",
                      "the paired pointer down prematurely finished the edit")
            }
            wait("worker holds the edit that it will refuse") { FileManager.default.fileExists(atPath: captured.path) }
            try releaseProbabilityReply()
            // The backend may be idle one render before the field rolls back.
            // Exercise the next press on the recovered native controls.
            wait("probability refusal restored the acknowledged field and Generate") {
                !model.busy && model.backendStatus.errorCode == "fixture_refused_probability"
                    && generateButton()?.enabled == true && input.currentEditor() == nil && input.stringValue == "46"
            }
            check(probabilityWire(refusedOffset) == ["set_fishing_chance"] && model.rooms.fishingChance == 46,
                  "rejected probability still generated or replaced the acknowledged probability")

            try holdProbabilityReply()
            let replacedOffset = commands().count
            typeProbability("57")
            click(generateButton()) {
                check(input.currentEditor()?.string == "57" && probabilityWire(replacedOffset).isEmpty,
                      "a new press after refusal lost the draft or dispatched before release")
            }
            wait("old target's probability reply is held") { FileManager.default.fileExists(atPath: captured.path) }
            let retried = commands().dropFirst(replacedOffset).first?["params"] as? [String: Any]
            check(probabilityWire(replacedOffset) == ["set_fishing_chance"] && retried?["chance"] as? Double == 57,
                  "Generate did not wait for the replacement edit after refusal")
            fixtureTarget = .init(isRunning: false, launchGeneration: 0)
            context!.targetMonitor.refresh()
            wait("the old target retired while the click was outstanding") { !model.connected && model.pid == nil }
            try releaseProbabilityReply()
            wait("the old probability request finished") { !model.busy }
            try modifyState {
                $0.removeValue(forKey: "holdRuntimeReply")
                $0["pid"] = 43
                $0["target"] = ["heroId": "run:replacement"]
                $0["world"] = ["roomId": "run:replacement:room", "doors": [], "canFish": true, "canChaos": true, "objects": []]
            }
            fixtureTarget = .init(isRunning: true, launchGeneration: 1, processIdentifier: 43)
            context!.targetMonitor.refresh()
            wait("target monitor switched to the replacement PID") { model.pid == 43 }
            model.connectFromHost(reason: .manual)
            wait("the replacement Hero and room are ready") {
                !model.busy && model.connected && model.target?.heroId == "run:replacement"
                    && generateButton()?.enabled == true
            }
            check(probabilityWire(replacedOffset) == ["set_fishing_chance"],
                  "an old Generate crossed into the replacement")
            let replacementOffset = commands().count
            clickGenerate()
            wait("fresh Generate still works on the replacement") {
                probabilityWire(replacementOffset) == ["generate_fishing"] && !model.busy
            }
            let replacement = commands().last?["params"] as? [String: Any]
            check(replacement?["roomId"] as? String == "run:replacement:room"
                      && (replacement?["target"] as? [String: String])?["heroId"] == "run:replacement",
                  "fresh Generate did not carry the replacement's exact Hero and room")

            // The Chaos row owns a distinct command and capability, but uses
            // the same acknowledged-edit continuation, not the fishing one.
            let rooms = NSHostingView(rootView: HadesRoomsPanel(model: model)
                .environmentObject(localization).trainerTheme(.standard).trainerDismissTextEditingOnClickAway())
            window.contentView = rooms
            window.setContentSize(NSSize(width: 1050, height: 620))
            let chaosLabel = localization.string("hades.chaosGate.title") + " " + localization.string("hades.chaosGate.probability")
            func chaosButton() -> NativeAccessibilityControl? {
                rooms.layoutSubtreeIfNeeded()
                return namedNativeControl(rooms, role: "AXButton", name: localization.string("hades.generateChaosGate"))
            }
            wait("Chaos probability and Generate are mounted") {
                chaosButton()?.enabled == true
                    && fields(rooms).contains { $0.accessibilityLabel() == chaosLabel && $0.isEnabled }
            }
            let chaosInput = fields(rooms).first { $0.accessibilityLabel() == chaosLabel }!
            let chaosStart = commands().count
            typeProbability("26", in: chaosInput)
            click(chaosButton())
            wait("one native Chaos click settles its own edit and generation") {
                tail(chaosStart) == ["set_chaos_gate_chance", "generate_chaos_gate"] && !model.busy
            }
            window.close()
            stopBackend()
            print("hades_probability_generate_click_ok")
            return
        }

        if journey == "edit_transition" || journey == "selection_filter" {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            localization.language = .en
            localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix) {
                HadesGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            model.values.numericControlsExpanded = true
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 3200),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: HadesView(model: model)
                .environmentObject(localization).trainerTheme(.standard))
            window.contentView = host

            func fields(_ view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
            }
            func field(_ keys: String...) -> NSTextField {
                let label = keys.map { localization.string($0) }.joined(separator: " ")
                wait("mounted field " + label) {
                    host.layoutSubtreeIfNeeded()
                    return fields(host).contains { $0.accessibilityLabel() == label && $0.isEnabled }
                }
                return fields(host).first { $0.accessibilityLabel() == label && $0.isEnabled }!
            }
            func type(_ draft: String, into field: NSTextField) {
                field.selectText(nil)
                guard let editor = field.currentEditor() as? NSTextView else {
                    fatalError("native field did not acquire its editor")
                }
                editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                check(editor.string == draft, "native field did not receive the draft")
            }
            func finish(_ field: NSTextField) {
                if field.currentEditor() != nil {
                    check(window.makeFirstResponder(nil), "fixture editor would not resign")
                }
            }
            if journey == "selection_filter" {
                enableNativeAccessibility()
                let catalogSearch = localization.string("hades.search")
                func exactButton() -> NativeAccessibilityControl? {
                    nativeAccessibilityControls(host).first { $0.identifier == "hades.acquisition.acquireExact" }
                }
                wait("catalog search rendered after its settings row") {
                    host.layoutSubtreeIfNeeded()
                    _ = exactButton()
                    return fields(host).filter { $0.accessibilityLabel() == catalogSearch }.count == 2
                }
                let query = fields(host).last { $0.accessibilityLabel() == catalogSearch }!
                wait("Targeted Boon renders above Pool of Purging") {
                    host.layoutSubtreeIfNeeded()
                    let target = namedNativeControl(host, role: "AXStaticText", name: localization.string("hades.catalog"))
                    let pool = namedNativeControl(host, role: "AXStaticText", name: localization.string("hades.purgingPool"))
                    return target != nil && pool != nil && target!.frame.midY > pool!.frame.midY
                }
                let selectedID = "ArtemisWeaponTrait"
                model.boons.selectedExactTrait = selectedID
                wait("original exact trait is available") { exactButton()?.enabled == true }

                func search(_ text: String) {
                    type(text, into: query)
                    finish(query)
                    wait("catalog search updates its clear affordance") {
                        host.layoutSubtreeIfNeeded()
                        let clear = namedNativeControl(host, role: "AXButton", name: localization.localized("host.search.clear"))
                        return (clear != nil) == !text.isEmpty
                    }
                }

                func checkBlockedAcquisition(_ reason: String) {
                    let before = commands().count
                    check(exactButton()?.enabled == false && !model.acquireSelectedTrait(),
                          "\(reason) did not block Apply")
                    pump(0.1)
                    check(commands().count == before, "\(reason) crossed the command boundary")
                }

                // Hide the same-source trait, then hide its entire source.
                for filter in ["ArtemisSecondaryTrait", "AmmoBoltTrait"] {
                    search(filter)
                    check(model.boons.selectedExactTrait == selectedID, "filter replaced the explicit selection")
                    checkBlockedAcquisition("hidden selection")
                    search("")
                    wait("clearing the filter restores the exact action") { exactButton()?.enabled == true }
                    check(model.boons.selectedExactTrait == selectedID, "clearing the filter did not restore the original trait")
                }

                let before = commands().count
                for actionID in ["acquireExactBoon", "acquireChaosPair"] { model.performShortcut(actionID) }
                pump(0.10)
                check(commands().count == before, "retired acquisition ID dispatched a gameplay command")
                check(exactButton()?.press() == true, "restored Apply button could not be pressed")
                wait("restored selection reaches the fixture") { tail(before) == ["add_trait"] && !model.busy }
                let wire = commands().last?["params"] as? [String: Any]
                check(wire?["trait"] as? String == selectedID, "restored Apply acquired a different trait")

                var snapshot = try JSONSerialization.jsonObject(
                    with: Data(contentsOf: folder.appendingPathComponent("catalog.json"))
                ) as! [String: Any]
                let entries = snapshot["catalog"] as! [[String: Any]]
                snapshot["catalog"] = entries.filter { $0["id"] as? String != selectedID }
                model.applyBackendPayload(snapshot)
                wait("removed exact selection is unavailable") { exactButton()?.enabled == false }
                checkBlockedAcquisition("retired catalog selection")

                func popups(_ view: NSView) -> [NSPopUpButton] {
                    ((view as? NSPopUpButton).map { [$0] } ?? []) + view.subviews.flatMap(popups)
                }
                func popup(_ key: String) -> NSPopUpButton? {
                    host.layoutSubtreeIfNeeded()
                    return popups(host).first { $0.accessibilityLabel() == localization.string(key) }
                }
                var effects = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
                effects["traits"] = [
                    ["instanceId": "blessing", "name": "ChaosBlessingAlphaStrikeTrait",
                     "level": 1, "rarity": "Common", "canEdit": false, "canRemove": true, "limitation": ""],
                    ["instanceId": "curse", "name": "ChaosCurseAmmoUseDelayTrait",
                     "level": 1, "rarity": "Common", "canEdit": false, "canRemove": true, "limitation": ""],
                ]
                model.applyBackendPayload(effects)
                for (language, chaosTitle) in [(TrainerPresentationLanguage.en, "Chaos"), (.zhCN, "卡俄斯")] {
                    localization.language = language
                    wait("both Chaos effects have one localized source header in " + language.rawValue) {
                        guard let rows = popup("hades.currentTraits")?.itemArray else { return false }
                        let ids = Set(rows.compactMap { $0.representedObject as? String })
                        return ids == ["blessing", "curse"] && rows.filter { $0.title == chaosTitle }.count == 1
                    }
                }

                try setConnection(false, heroReady: false)
                model.refreshFromHost()
                wait("disconnected catalog browsing") { !model.connected && !model.busy }
                let beforeBrowse = commands().count
                for (language, primary, attackTitle, castTitle) in [
                    (TrainerPresentationLanguage.en, "Heart of Stone", "Attack Damage", "Cast Damage"),
                    (.zhCN, "石之心", "普通攻击伤害", "投弹伤害"),
                ] {
                    localization.language = language
                    model.boons.selectedExactTrait = "BouldyBlessing_Attack"
                    wait("detached bilingual Bouldy variants in " + language.rawValue) {
                        guard let selection = popup("hades.selectTrait"),
                              (selection.accessibilityValue() as? String) == "\(primary) · \(attackTitle)"
                        else { return false }
                        let items = selection.itemArray.filter {
                            ($0.representedObject as? String)?.hasPrefix("BouldyBlessing_") == true
                        }
                        return items.count == 7 && Set(items.map(\.title)).count == 7 && items.allSatisfy {
                            $0.title.hasPrefix(primary + " · ") && !$0.isHidden && $0.isEnabled
                                && ($0.accessibilityHelp()?.isEmpty == false)
                                && ($0.attributedTitle?.attribute(.foregroundColor, at: primary.utf16.count,
                                                                   effectiveRange: nil) as? NSColor) == .secondaryLabelColor
                        }
                    }
                    let cast = popup("hades.selectTrait")!.itemArray.first {
                        $0.representedObject as? String == "BouldyBlessing_Ranged"
                    }!
                    check(NSApplication.shared.sendAction(cast.action!, to: cast.target, from: cast),
                          "selecting the Cast variant did not invoke the native menu action")
                    wait("selection preserves the Cast ID and the closed title/help") {
                        model.boons.selectedExactTrait == "BouldyBlessing_Ranged"
                            && (popup("hades.selectTrait")?.accessibilityValue() as? String) == "\(primary) · \(castTitle)"
                            && popup("hades.selectTrait")?.accessibilityHelp() == cast.accessibilityHelp()
                    }
                }
                pump(0.1)
                check(commands().count == beforeBrowse, "detached variant browsing issued a command")
                print("hades_exact_selection_filter_ok")
                window.close()
                stopBackend()
                return
            }

            // Completing an unchanged field is not a request to re-parse it.
            // Keep an existing noncanonical string and do not invent feedback.
            func checkAcquisitionCompletion(_ key: String, value: () -> String) {
                let input = field(key)
                let before = commands().count
                let notice = model.feedback?.id
                check(window.makeFirstResponder(input) && input.currentEditor() != nil, "could not focus acquisition input")
                finish(input)
                pump()
                check(value() == "09" && input.accessibilityHelp() == nil,
                      "an unchanged acquisition field normalized its existing text or added validation feedback")

                type("101", into: input)
                finish(input)
                pump()
                let rejection = localization.string("hades.error.invalidValue")
                check(value() == "101" && input.accessibilityHelp() == rejection, "changed invalid input did not show its error")
                check(window.makeFirstResponder(input) && input.currentEditor() != nil, "could not refocus rejected input")
                finish(input)
                pump()
                check(value() == "101" && input.accessibilityHelp() == rejection,
                      "unchanged rejected input lost its existing validation feedback")
                type("07", into: input)
                finish(input)
                pump()
                check(value() == "7" && input.accessibilityHelp() == nil, "corrected input did not clear validation feedback")
                check(commands().count == before && model.feedback?.id == notice,
                      "an acquisition configuration field dispatched a command or added transient feedback")
            }

            model.boons.selectedExactTrait = "ArtemisWeaponTrait"
            _ = model.boons.activateAcquisition(.exact)
            model.boons.acquisitionLevel = "09"
            checkAcquisitionCompletion("hades.level") { model.boons.acquisitionLevel }

            model.boons.selectedChaosBlessing = "ChaosBlessingAlphaStrikeTrait"
            _ = model.boons.activateAcquisition(.chaos)
            model.boons.acquisitionEncounters = "09"
            checkAcquisitionCompletion("hades.chaosEncounters") { model.boons.acquisitionEncounters }

            enableNativeAccessibility()
            let gaugeTitle = localization.string("hades.fullGodGauge")
            for selected in [true, false] {
                let start = commands().count
                let initial = localization.string(selected ? "host.metricLock.notSelected" : "host.metricLock.selected")
                guard let lock = namedNativeControl(host, role: "AXButton", name: gaugeTitle),
                      lock.valueText == initial, lock.press() else { fatalError("missing God Gauge lock") }
                wait("God Gauge lock shares the Common Controls setting") {
                    !model.busy && model.settings.isEnabled(.fullGodGauge) == selected &&
                    namedNativeControl(host, role: "AXButton", name: gaugeTitle)?.valueText ==
                        localization.string(selected ? "host.metricLock.selected" : "host.metricLock.notSelected")
                }
                let params = commands().last?["params"] as? [String: Any]
                check(tail(start) == ["set_feature"] && params?["feature"] as? String == "fullGodGauge"
                      && params?["value"] as? Bool == selected, "gauge lock wrote a numeric value")
            }
            print("hades_gauge_metric_lock_ok")
            for (value, toggle, input, factor) in [
                (HadesFeature.moneyMultiplier, HadesFeature.moneyMultiplierEnabled, "250", 2.5),
                (.resourceMultiplier, .resourceMultiplierEnabled, "375", 3.75),
            ] {
                let title = value.cheatDefinition.label.resolve(using: localization)
                let inputLabel = localization.localized("host.percent.accessibility", arguments: [title])
                wait("200% gain starts off: " + value.rawValue) {
                    host.layoutSubtreeIfNeeded()
                    return !model.settings.isEnabled(toggle) && fields(host).contains {
                        $0.accessibilityIdentifier() == value.rawValue && $0.accessibilityLabel() == inputLabel
                            && $0.isEnabled && $0.placeholderString == "200" && $0.stringValue == "200"
                    }
                }
                let numberField = fields(host).first { $0.accessibilityIdentifier() == value.rawValue }!
                let editOffset = commands().count
                type(input, into: numberField)
                finish(numberField)
                wait("edited the paired gain while off") { !model.busy && model.settings.number(value) == factor }
                let editParams = commands().last?["params"] as? [String: Any]
                check(tail(editOffset) == ["set_feature"] && editParams?["feature"] as? String == value.rawValue
                    && editParams?["value"] as? Double == factor && !model.settings.isEnabled(toggle),
                    "editing the gain touched the toggle or crossed the paired field")
                for enabled in [true, false, true, false] {
                    let offset = commands().count
                    guard let control = nativeAccessibilityControls(host).first(where: {
                        $0.role == "AXCheckBox" && $0.label == title && $0.enabled
                    }) else { fatalError("paired gain switch not found: " + title) }
                    check(control.press(), "paired gain switch did not accept an AX press")
                    wait("paired gain switch settled") { !model.busy && model.settings.isEnabled(toggle) == enabled }
                    let params = commands().last?["params"] as? [String: Any]
                    check(tail(offset) == ["set_feature"] && params?["feature"] as? String == toggle.rawValue
                        && params?["value"] as? Bool == enabled
                        && model.settings.number(value) == factor && numberField.stringValue == input,
                        "switching the paired gain touched its edited factor or another feature")
                }
            }
            print("hades_gain_pair_preserves_preset_ok")

            try modifyState { $0["editTransitionFixture"] = true }

            var staleWrites: [String] = []
            for (transition, expectedMultiplier, action) in [
                ("load_profile", 3.0, { model.loadProfile("Fixture") }),
                ("disable_all", 1.0, { model.performShortcut(HadesShortcutAction.disableAll.rawValue) }),
            ] {
                let controlStart = commands().count
                let moneyField = field("hades.money")
                let newMoney = (model.values.money ?? 25) + 1
                type(HadesModel.displayText(newMoney), into: moneyField)
                finish(moneyField)
                wait("valid Money completion before " + transition) {
                    !model.busy && model.values.money == newMoney
                }
                action()
                wait("control transition " + transition) {
                    !model.busy && tail(controlStart).count >= 2 && model.settings.number(.damageMultiplier) == expectedMultiplier
                }
                let write = commands()[controlStart]["params"] as? [String: Any]
                check(tail(controlStart) == ["set_value", transition]
                      && (write?["target"] as? [String: Any])?["heroId"] as? String == model.target?.heroId
                      && write?["value"] as? Double == newMoney && model.values.money == newMoney,
                      "normal numeric edit did not reach the original Hero before \(transition)")

                let staleStart = commands().count
                let heldMoney = field("hades.money")
                type("987", into: heldMoney)
                action()
                wait("held Money transition " + transition) { !model.busy && tail(staleStart).contains(transition) }
                finish(heldMoney)
                wait("held Money completion settled") { !model.busy }
                if tail(staleStart) != [transition] || model.values.money != newMoney {
                    staleWrites.append("Money across \(transition): \(tail(staleStart)), money=\(String(describing: model.values.money))")
                }

                let damageLabel = localization.localized("host.percent.accessibility",
                    arguments: [localization.string("hades.damageMultiplier")])
                wait("mounted percent damage editor") {
                    fields(host).contains { $0.accessibilityIdentifier() == "damageMultiplier"
                        && $0.accessibilityLabel() == damageLabel && $0.isEnabled }
                }
                let heldMultiplier = fields(host).first {
                    $0.accessibilityIdentifier() == "damageMultiplier" && $0.accessibilityLabel() == damageLabel
                }!
                let multiplierStart = commands().count
                type("700%", into: heldMultiplier)
                action()
                wait("held multiplier transition " + transition) {
                    !model.busy && tail(multiplierStart).contains(transition)
                }
                finish(heldMultiplier)
                wait("held multiplier completion settled") { !model.busy }
                if tail(multiplierStart) != [transition] || model.settings.number(.damageMultiplier) != expectedMultiplier {
                    staleWrites.append("multiplier across \(transition): \(tail(multiplierStart)), value=\(model.settings.number(.damageMultiplier))")
                }

                for (setting, keyPath, profileValue) in [
                    ("hades.fishing", \HadesModel.rooms.fishingChance, 30.0),
                    ("hades.chaosGate", \HadesModel.rooms.chaosGateChance, 25.0),
                ] {
                    let heldChance = field(setting + ".title", setting + ".probability")
                    let chanceStart = commands().count
                    let expected = transition == "load_profile" ? profileValue : nil
                    type("77", into: heldChance)
                    action()
                    wait("held probability transition " + transition) {
                        !model.busy && tail(chanceStart).contains(transition)
                    }
                    finish(heldChance)
                    wait("held probability completion settled") { !model.busy }
                    if tail(chanceStart) != [transition] || model[keyPath: keyPath] != expected {
                        staleWrites.append("\(setting) across \(transition): \(tail(chanceStart))")
                    }
                }
            }
            check(staleWrites.isEmpty, "Old numeric drafts crossed transitions: " + staleWrites.joined(separator: "; "))
            enableNativeAccessibility()
            let unlockLabels = ["hades.health", "hades.money", "hades.rerolls"].map {
                localization.localized("host.unlockValue", arguments: [localization.string($0)])
            }
            func shownRunLocks() -> [String] {
                unlockLabels.filter { namedNativeControl(host, role: "AXButton", name: $0) != nil }
            }
            let lockSuffix = localization.string("hades.vital.lockedSuffix")
            func popups(_ view: NSView) -> [NSPopUpButton] {
                ((view as? NSPopUpButton).map { [$0] } ?? []) + view.subviews.flatMap(popups)
            }
            func gemsMenuTitles() -> [String] {
                host.layoutSubtreeIfNeeded()
                return popups(host).flatMap { $0.itemArray }.compactMap { item in
                    guard item.representedObject as? String == "Gems" else { return nil }
                    return item.title
                }
            }
            var lockObservation = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            lockObservation["resourcesReady"] = true
            lockObservation["resourceLocks"] = ["Gems": 12]
            lockObservation["healthLocked"] = true
            lockObservation["moneyLocked"] = true
            lockObservation["rerollsLocked"] = true
            model.applyBackendPayload(lockObservation)
            wait("observed Gems lock in resource menu") {
                gemsMenuTitles().contains { $0.contains(lockSuffix) }
            }
            wait("observed run locks in Values") { shownRunLocks().count == unlockLabels.count }
            // A partial refresh can report an old fixed target beside Infinite. Clearing
            // that target is a valid action; it must not re-enable taking a new lock.
            var conflictingCurrency = lockObservation
            conflictingCurrency["features"] = ["infiniteMoney": true, "infiniteRerolls": true]
            model.applyBackendPayload(conflictingCurrency)
            for key in ["hades.money", "hades.rerolls"] {
                let name = localization.localized("host.unlockValue", arguments: [localization.string(key)])
                wait("an observed conflicting target can be cleared: " + name) {
                    host.layoutSubtreeIfNeeded()
                    return namedNativeControl(host, role: "AXButton", name: name)?.enabled == true
                }
                check(field(key).isEditable, "a conflicting lock blocked numeric input: " + key)
            }
            for enabled in [true, false] {
                var currencyObservation = lockObservation
                currencyObservation["features"] = ["infiniteMoney": enabled, "infiniteRerolls": enabled]
                currencyObservation["moneyLocked"] = false
                currencyObservation["rerollsLocked"] = false
                model.applyBackendPayload(currencyObservation)
                for key in ["hades.money", "hades.rerolls"] {
                    let name = localization.localized("host.lockValue", arguments: [localization.string(key)])
                    wait("Infinite should only gate the fixed lock: " + name) {
                        host.layoutSubtreeIfNeeded()
                        return namedNativeControl(host, role: "AXButton", name: name)?.enabled == !enabled
                    }
                    check(field(key).isEditable, "Infinite blocked a numeric edit: " + key)
                }
            }
            model.applyBackendPayload(lockObservation)
            wait("fixed locks shown again before Hero retirement") { shownRunLocks().count == unlockLabels.count }
            lockObservation["heroReady"] = false
            model.applyBackendPayload(lockObservation)
            wait("run locks retire without a Hero") { shownRunLocks().isEmpty }
            check(gemsMenuTitles().contains { $0.contains(lockSuffix) },
                  "Hero retirement removed the still-observed save lock")
            lockObservation["connected"] = false
            lockObservation["resourcesReady"] = false
            model.applyBackendPayload(lockObservation)
            pump(0.1)
            check(model.balances.resourceLocks["Gems"] == 12 && model.balances.resources.isEmpty,
                  "detached fixture lost durable intent or retained live resource counts")
            let detachedTitles = gemsMenuTitles()
            check(!detachedTitles.isEmpty, "detached resource catalog is unavailable")
            let retiredRunLocks = shownRunLocks()
            check(!detachedTitles.contains { $0.contains(lockSuffix) } && retiredRunLocks.isEmpty,
                  "detached controls claimed observed locks: resources=\(detachedTitles), run=\(retiredRunLocks)")
            print("hades_lock_owner_feedback_ok")
            print("hades_profile_disable_all_edit_transition_ok")
            window.close()
            stopBackend()
            return
        }

        if journey == "speed_transition" {
            try modifyState { $0["editTransitionFixture"] = true }
            // Mount the production Hades I control; the peer only echoes
            // canned reads and acknowledged factor writes. No game is opened.
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            enableNativeAccessibility()
            let locale = TrainerLocalizationStore(defaults: InMemoryDefaults())
            locale.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix,
                                               resolver: HadesGameModule.presentationText)
            let theme = TrainerTheme.standard
            var sectionProbes: [String: NSView] = [:]
            func probe(_ name: String) -> HadesSpeedLayoutProbe {
                HadesSpeedLayoutProbe { sectionProbes[name] = $0 }
            }
            // Match the workbench's real neighbors, padding and minimum
            // content width; extra height keeps all three sections measurable.
            let host = NSHostingView(rootView:
                VStack(alignment: .leading, spacing: theme.pageSpacing) {
                    HadesValuesSection(model: model).background { probe("values") }
                    HadesCommonControlsSection(model: model).background { probe("common") }
                    HadesBoonsSection(model: model).background { probe("boons") }
                }
                .padding(.horizontal, theme.pagePadding)
                .frame(width: theme.contentMinWidth, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .environmentObject(locale).trainerTheme(theme))
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: theme.contentMinWidth, height: 2200),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderBack(nil)
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            defer { window.contentView = nil; window.close() }

            func speedField() -> NSTextField? {
                host.layoutSubtreeIfNeeded()
                let label = locale.string("host.percent.accessibility", arguments: [locale.string("hades.gameSpeed")])
                func find(_ view: NSView) -> NSTextField? {
                    if let field = view as? NSTextField, field.accessibilityLabel() == label { return field }
                    return view.subviews.lazy.compactMap(find).first
                }
                return find(host)
            }
            func speedSlider() -> NativeAccessibilityControl? {
                namedNativeControl(host, role: "AXSlider", name: locale.string("hades.gameSpeed"))
            }
            func speedDescription() -> String? {
                speedSlider()?.object.perform(NSSelectorFromString("accessibilityValueDescription"))?.takeUnretainedValue() as? String
            }
            func typeSpeed(_ input: String) -> NSTextView {
                guard let field = speedField(), window.makeFirstResponder(field),
                      let editor = field.currentEditor() as? NSTextView else { fatalError("Could not focus native Hades I speed") }
                editor.insertText(input, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                return editor
            }
            func speedWrites() -> [Double] {
                commands().compactMap { request in
                    guard request["command"] as? String == "set_feature",
                          let params = request["params"] as? [String: Any],
                          params["feature"] as? String == "gameSpeed" else { return nil }
                    return params["value"] as? Double
                }
            }
            // Coordinates are all in the fixture window, not on the user's screen.
            func speedLayout() -> [NSRect]? {
                guard let field = speedField(), let slider = speedSlider(),
                      let values = sectionProbes["values"], let common = sectionProbes["common"],
                      let boons = sectionProbes["boons"] else { return nil }
                let views: [NSView] = [values, common, boons, field]
                let rects = views.map { $0.convert($0.bounds, to: nil) }
                let sliderRect = window.convertFromScreen(slider.frame)
                return (rects + [sliderRect]).allSatisfy { !$0.isEmpty } ? rects + [sliderRect] : nil
            }
            func checkSpeedLayout(_ current: [NSRect], against reference: [NSRect], episode: String) {
                let values = current[0], common = current[1], boons = current[2]
                let field = current[3], slider = current[4]
                check(abs(host.bounds.width - theme.contentMinWidth) < 0.5
                      && abs(common.width - (theme.contentMinWidth - 2 * theme.pagePadding)) < 0.5,
                      "speed layout did not exercise the minimum-width workbench: " + episode)
                check(values.minY >= common.maxY && common.minY >= boons.maxY
                      && common.insetBy(dx: -0.5, dy: -0.5).contains(field)
                      && common.insetBy(dx: -0.5, dy: -0.5).contains(slider)
                      && field.maxX <= slider.minX
                      && max(field.minY, slider.minY) < min(field.maxY, slider.maxY),
                      "speed controls overlap or escaped their row/section: " + episode + " \(current)")
                let unchanged = zip(current, reference).allSatisfy { pair in
                    let (a, b) = pair
                    return [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height]
                        .allSatisfy { abs($0) < 0.5 }
                }
                check(unchanged, "editing speed shifted the neighboring workbench sections: " + episode
                      + " expected \(reference), got \(current)")
            }

            var expectedWrites = speedWrites()
            for (language, label, validation) in [
                (TrainerPresentationLanguage.en, "Game Speed, percent", "Enter a percentage from 0% to 1000%."),
                (.zhCN, "游戏速度，百分比", "请输入 0% 至 1000% 之间的百分比。"),
            ] {
                locale.language = language
                model.loadProfile("Wide Speed")
                wait("old 800% Profile remains readable beyond the positive slider range in " + language.rawValue) {
                    !model.busy && model.settings.number(.gameSpeed) == 8
                        && speedField()?.accessibilityLabel() == label && speedField()?.stringValue == "800"
                        && speedDescription() == "800%" && speedLayout() != nil
                }
                check(speedWrites() == expectedWrites, "passive Profile/localization rewrote speed")
                let reference = speedLayout()!
                model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
                expectedWrites.append(8.1)
                wait("Hades I shortcut extends past the drag ceiling in " + language.rawValue) {
                    !model.busy && model.settings.number(.gameSpeed) == 8.1 && speedDescription() == "810%"
                        && speedWrites() == expectedWrites
                }
                for (input, factor, outside, blocked) in [
                    ("1000%", 10.0, "1001%", HadesShortcutAction.increaseGameSpeed),
                    ("0%", 0.0, "-1%", HadesShortcutAction.decreaseGameSpeed),
                ] {
                    let editor = typeSpeed(input)
                    check(window.firstResponder === editor && speedWrites() == expectedWrites,
                          "focus or uncommitted speed edit unexpectedly submitted")
                    checkSpeedLayout(speedLayout()!, against: reference, episode: "\(language.rawValue) focused \(input)")
                    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                    expectedWrites.append(factor)
                    wait("minimum-width speed confirms \(input) in \(language.rawValue)") {
                        !model.busy && speedDescription() == input && speedWrites() == expectedWrites
                    }
                    checkSpeedLayout(speedLayout()!, against: reference, episode: "\(language.rawValue) committed \(input)")
                    let beforeRejectedInput = commands().count
                    typeSpeed(outside).doCommand(by: #selector(NSResponder.insertNewline(_:)))
                    wait("localized Hades I speed bounds reject \(outside) in \(language.rawValue)") {
                        !model.busy && speedField()?.stringValue == String(input.dropLast())
                            && speedField()?.accessibilityHelp() == validation
                            && speedDescription() == input && model.settings.number(.gameSpeed) == factor
                    }
                    check(tail(beforeRejectedInput).isEmpty && speedWrites() == expectedWrites,
                          "out-of-range speed input sent a request")
                    let feedbackBeforeLimit = resetFeedback.count
                    model.performShortcut(blocked.rawValue)
                    check(resetFeedback.count == feedbackBeforeLimit + 1 && resetFeedback.last.map {
                        if case .rejected = $0 { return true }
                        return false
                    } == true, "speed shortcut did not refuse its limit")
                    check(tail(beforeRejectedInput).isEmpty && speedWrites() == expectedWrites,
                          "out-of-range speed shortcut sent a request")
                    if factor == 0 {
                        model.refreshFromHost()
                        wait("passive pause read remains exactly 0% in " + language.rawValue) {
                            !model.busy && tail(beforeRejectedInput) == ["status"]
                                && speedField()?.stringValue == "0" && speedDescription() == "0%"
                                && model.settings.observedFeature(.gameSpeed)?.actualNumber == 0
                                && speedWrites() == expectedWrites
                        }
                    }
                }
            }
            print("hades_speed_minimum_width_bilingual_ok")
            print("hades_speed_native_bilingual_boundaries_ok")
            let inputs: [(String, Double)] = [("25%", 0.25), ("112.5%", 1.125), ("236%", 2.36),
                                              ("0%", 0), ("1000%", 10), ("100%", 1)]
            for (text, factor) in inputs {
                typeSpeed(text).doCommand(by: #selector(NSResponder.insertNewline(_:)))
                expectedWrites.append(factor)
                wait("native Hades I input keeps exact " + text) {
                    !model.busy && model.settings.number(.gameSpeed) == factor && speedDescription() == text
                        && speedWrites() == expectedWrites
                }
            }
            typeSpeed("236%").doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("cancel restores native Hades I speed without a write") {
                speedField()?.stringValue == "100" && speedDescription() == "100%" && speedWrites() == expectedWrites
            }
            let slider = speedSlider()!.object
            let increment = NSSelectorFromString("accessibilityPerformIncrement")
            typealias Increment = @convention(c) (AnyObject, Selector) -> Bool
            _ = unsafeBitCast(slider.method(for: increment), to: Increment.self)(slider, increment)
            expectedWrites.append(1.1)
            wait("native Hades I slider advances one ten-point step") {
                !model.busy && speedDescription() == "110%" && speedWrites() == expectedWrites
            }
            // Model the callback stream of one held shortcut: deliver the
            // repeat callbacks while the first acknowledgement is blocked.
            // Deliberately do not generate system-wide keyboard events.
            try modifyState { $0["holdSpeedShortcutReceipts"] = true }
            model.feedbackCenter.clearNotice()
            let feedbackView = SpeedFeedbackFixture(model.feedbackCenter, localization: locale)
            defer { feedbackView.window.close() }
            locale.language = .en
            let feedbackStart = resetFeedback.count
            let repeatStart = speedWrites()
            let increaseSpeed = HadesShortcutAction.increaseGameSpeed.rawValue
            let repeatedFactors = [1.2, 1.3, 1.4]
            model.performShortcut(increaseSpeed)
            for (index, observedBeforeReceipt) in [1.1, 1.2, 1.3].enumerated() {
                let stage = index + 1
                let captured = folder.appendingPathComponent("speed-repeat-\(stage)-receipt-captured")
                let release = folder.appendingPathComponent("release-speed-repeat-\(stage)-receipt")
                wait("held shortcut stage \(stage): previous receipt settled, current one still withheld") {
                    FileManager.default.fileExists(atPath: captured.path) && model.busy
                        && speedWrites() == repeatStart + Array(repeatedFactors.prefix(stage))
                        && model.settings.observedFeature(.gameSpeed)?.actualNumber == observedBeforeReceipt
                        && resetFeedback.count == feedbackStart + index
                }
                if index == 0 {
                    model.performShortcut(increaseSpeed)
                    model.performShortcut(increaseSpeed)
                    check(model.settings.pendingGameSpeedIntents.map(\.value) == repeatedFactors
                          && resetFeedback.count == feedbackStart
                          && model.feedback?.text.key != "hades.shortcut.speedApplied",
                          "held shortcut lost a ten-point repeat or confirmed an unacknowledged edit")
                } else if index == 1 {
                    wait("English speed notice must show receipt 120%, not pending 140%") {
                        model.feedback?.text.arguments == ["120%"] && feedbackView.contains("Game speed applied: 120%")
                    }
                    locale.language = .zhCN
                } else {
                    wait("Chinese speed notice must show receipt 130%, not pending 140%") {
                        model.feedback?.text.arguments == ["130%"] && feedbackView.contains("游戏速度已应用：130%")
                    }
                }
                try Data().write(to: release)
            }
            expectedWrites += repeatedFactors
            wait("held shortcut sends each factor exactly once in order") {
                !model.busy && model.settings.pendingGameSpeedIntents.isEmpty
                    && model.settings.observedFeature(.gameSpeed)?.actualNumber == 1.4
                    && speedDescription() == "140%" && speedWrites() == expectedWrites
                    && resetFeedback.count == feedbackStart + 3
            }
            check(resetFeedback.dropFirst(feedbackStart).allSatisfy {
                if case .completed = $0 { return true }
                return false
            }, "held speed shortcut did not acknowledge each confirmed step")
            try modifyState { $0["holdSpeedShortcutReceipts"] = nil }
            wait("last success uses the last independently acknowledged factor") {
                model.feedback?.text.arguments == ["140%"] && feedbackView.contains("游戏速度已应用：140%")
            }
            model.feedbackCenter.clearNotice()
            try modifyState { $0["refuseFeature"] = true }
            var refusedSpeed: Bool?
            model.performShortcut(increaseSpeed, speedReceipt: { refusedSpeed = $0 })
            expectedWrites.append(1.5)
            wait("refused speed must not produce a success notice") {
                !model.busy && refusedSpeed == false && speedWrites() == expectedWrites
                    && model.feedback?.text.key != "hades.shortcut.speedApplied"
                    && model.feedback?.text.key != "hades.shortcut.speedTarget"
            }
            try modifyState { $0["refuseFeature"] = nil }
            print("hades_speed_held_shortcut_callbacks_ok")
            model.disableAll()
            wait("reset returns to 100% and does not submit another speed edit") {
                !model.busy && model.settings.number(.gameSpeed) == 1 && speedDescription() == "100%"
                    && speedWrites() == expectedWrites
            }
            // Hold the production pointer state and the Hades binding a
            // mounted row hands to the slider. Deliver the pending release
            // explicitly, even if the UI would have already cancelled it.
            let mapping = TrainerTimeWarpRow.defaultMapping
            let geometry = TrainerSliderGeometry(width: 200, thumbDiameter: 20)
            func holdDrag(to position: Double) -> () -> Void {
                let binding = HadesCommonControlsSection(model: model).gameSpeedSliderValue
                var drag = TrainerSliderDrag()
                let current = mapping.position(for: model.settings.number(.gameSpeed))
                let pointer = geometry.x(at: position)
                let preview = drag.update(startX: geometry.x(at: current), pointerX: pointer,
                                          currentPosition: current, geometry: geometry)
                check(drag.isActive && preview == position, "fixture did not hold a valid speed preview")
                return {
                    guard let release = drag.finish(pointerX: pointer, geometry: geometry) else {
                        fatalError("the simulated pointer never reached release")
                    }
                    binding.wrappedValue = mapping.value(at: mapping.settledPosition(release))
                }
            }
            var staleWrites: [String] = []

            let controlStart = commands().count
            holdDrag(to: 1)()
            wait("ordinary drag sent one explicit speed change") {
                !model.busy && tail(controlStart) == ["set_feature"] && model.settings.number(.gameSpeed) == 5
            }
            let profileStart = commands().count
            let releaseProfileDrag = holdDrag(to: 0)
            let retiredTextEditor = typeSpeed("236%")
            model.loadProfile("Fixture")
            wait("profile loaded while drag is held") {
                !model.busy && tail(profileStart) == ["load_profile"] && model.settings.number(.gameSpeed) == 2
            }
            releaseProfileDrag()
            retiredTextEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            wait("profile change retires both pointer and text drafts") {
                !model.busy && speedDescription() == "200%" && speedField()?.currentEditor() == nil
            }
            if tail(profileStart) != ["load_profile"] || model.settings.number(.gameSpeed) != 2 {
                staleWrites.append("profile: \(tail(profileStart)), speed=\(model.settings.number(.gameSpeed))")
            }

            // Quarantine the original process with the existing synthetic
            // status-error path before delivering a held pointer's release.
            let sameTarget = model.currentLaunch
            let releaseDisabledDrag = holdDrag(to: 1)
            let disabledStart = commands().count
            try setFixtureError("hades.error.restartRequired", code: "restart_required")
            model.refreshFromHost()
            wait("the speed editor became disabled without replacing its observed process") {
                !model.busy && !model.canEditIntent && speedField()?.isEnabled == false
                    && model.currentLaunch == sameTarget && model.backendStatus.errorCode == "restart_required"
            }
            check(tail(disabledStart) == ["status"], "the synthetic restart-required report was not the only request")
            let disabledSpeed = model.settings.number(.gameSpeed)
            let disabledWrites = speedWrites()
            check(disabledSpeed != 5, "fixture would release the already confirmed factor")
            let disabledReleaseStart = commands().count
            releaseDisabledDrag()
            pump()
            check(tail(disabledReleaseStart).isEmpty && speedWrites() == disabledWrites
                  && model.settings.number(.gameSpeed) == disabledSpeed && speedField()?.isEnabled == false,
                  "disabled Hades I speed accepted its stale pointer release")
            try setFixtureError(nil)
            model.connectFromHost(reason: .manual)
            wait("the original process is explicitly rechecked without replaying speed") {
                !model.busy && model.connected && model.canEditIntent && speedField()?.isEnabled == true
                    && model.currentLaunch == sameTarget && model.settings.number(.gameSpeed) == 2
                    && speedDescription() == "200%" && speedWrites() == disabledWrites
            }
            check(tail(disabledReleaseStart) == ["connect"], "the explicit recheck sent an extra command")
            print("hades_speed_disabled_stale_drag_no_write_ok")

            model.setFeature(.gameSpeed, value: 1.5)
            wait("explicit durable speed before target replacement") { !model.busy && model.settings.number(.gameSpeed) == 1.5 }
            let releaseTargetDrag = holdDrag(to: 1)
            fixtureTarget = .init(isRunning: false, launchGeneration: 0)
            context!.targetMonitor.refresh()
            wait("the old target retired") { !model.connected && model.pid == nil }
            try modifyState {
                $0["pid"] = 43
                $0["target"] = ["heroId": "run:replacement"]
            }
            fixtureTarget = .init(isRunning: true, launchGeneration: 1, processIdentifier: 43)
            context!.targetMonitor.refresh()
            wait("target monitor switched to PID 43") { model.pid == 43 }
            model.connectFromHost(reason: .manual)
            wait("new target owns the explicit durable speed") {
                !model.busy && model.connected && model.target?.heroId == "run:replacement" && model.settings.number(.gameSpeed) == 1.5
            }
            let replacementStart = commands().count
            releaseTargetDrag()
            wait("target-crossing release settled") { !model.busy }
            if tail(replacementStart).contains("set_feature") || model.settings.number(.gameSpeed) != 1.5 {
                staleWrites.append("replacement target: \(tail(replacementStart)), speed=\(model.settings.number(.gameSpeed))")
            }
            check(staleWrites.isEmpty, "Old speed drag crossed transitions: " + staleWrites.joined(separator: "; "))

            // Mount the real diagnostics view with tokens delivered by the
            // synthetic worker. Desired and observed factors deliberately differ.
            do {
                // Production Refresh replaces the report in the same
                // mounted Diagnostics view (the sheet stays presented).
                let diagnosticHost = NSHostingView(rootView: HadesDiagnosticsView(model: model)
                    .environmentObject(locale).trainerTheme(theme))
                let diagnosticWindow = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 620),
                                                styleMask: [.titled], backing: .buffered, defer: false)
                diagnosticWindow.isReleasedWhenClosed = false
                diagnosticWindow.contentView = diagnosticHost
                diagnosticWindow.orderBack(nil)
                diagnosticWindow.setFrameOrigin(NSPoint(x: -10000, y: -10000))
                defer { diagnosticWindow.contentView = nil; diagnosticWindow.close() }

                let readStart = commands().count
                let speedBefore = speedWrites()
                var reportGeometry: [String: [CGFloat]] = [:]
                let cases: [(kind: String, key: String, values: [String], en: String, zh: String)] = [
                    ("observed", "hades.diagnostics.detail.speedObserved", ["1.125", "8"],
                     "Desired 112.5% · Applied 800%", "目标 112.5% · 实测 800%"),
                    ("desired", "hades.diagnostics.detail.speedDesired", ["1.125"],
                     "Desired 112.5% (not attached)", "目标 112.5%（未附加）"),
                ]
                for test in cases {
                    try modifyState { $0["speedDiagnosticFixture"] = test.kind }
                    model.runDiagnostics()
                    wait("diagnostic reply retained its distinct raw factors: " + test.kind) {
                        let speedChecks = model.management.diagnostics.filter { $0.id == "speed" }
                        return !model.busy && speedChecks.count == 1 && speedChecks.first?.detail.key == test.key
                            && speedChecks.first?.detail.arguments == test.values
                            && speedChecks.first?.status == (test.kind == "observed" ? .passed : .unknown)
                    }
                    for (language, expected) in [(TrainerPresentationLanguage.en, test.en), (.zhCN, test.zh)] {
                        locale.language = language
                        let otherLanguage = language == .en ? test.zh : test.en
                        let labels = language == .en
                            ? ["Hades Connection", "Game Speed Observation", "Done"]
                            : ["Hades 连接", "游戏速度观察", "完成"]
                        var lastSpeedTexts: [String]?
                        var geometry: [CGFloat]?
                        wait("native diagnostics speed detail uses whole percent units: " + language.rawValue + " " + test.kind) {
                            diagnosticHost.layoutSubtreeIfNeeded()
                            let controls = nativeAccessibilityControls(diagnosticHost)
                            let visibleText = controls.flatMap { [$0.text, $0.valueText].compactMap { $0 } }
                            let speedTexts = Array(Set(visibleText.filter {
                                $0.contains("%") || $0.contains("Desired") || $0.contains("目标")
                            })).sorted()
                            if speedTexts != lastSpeedTexts {
                                let rendered = locale.string(test.key + "Percent", arguments: test.kind == "observed"
                                    ? ["112.5%", "800%"] : ["112.5%"])
                                let nodes = controls.compactMap { node -> String? in
                                    guard let text = node.text ?? node.valueText, !text.isEmpty else { return nil }
                                    return "\(node.role ?? "?"): \(text)"
                                }
                                let message = "hades_speed_diagnostic_fixture_ax \(language.rawValue) \(test.kind): "
                                    + "\(nodes); production localization: \(rendered)\n"
                                FileHandle.standardError.write(Data(message.utf8))
                                lastSpeedTexts = speedTexts
                            }
                            guard visibleText.contains(expected), !visibleText.contains(otherLanguage),
                                  test.kind == "observed" || !visibleText.contains(where: { $0.contains("800%") })
                            else { return false }
                            let frames = (labels + [expected]).compactMap { label in
                                controls.first {
                                    ($0.text == label || $0.valueText == label) && !$0.frame.isEmpty
                                }?.frame
                            }
                            guard frames.count == 4 else { return false }
                            // Text width may change with the copy, but the row,
                            // text baseline/height and adjacent controls do not.
                            geometry = frames.flatMap { [$0.minX, $0.minY, $0.height] }
                            return true
                        }
                        let current = geometry!
                        if let baseline = reportGeometry[language.rawValue] {
                            check(zip(current, baseline).allSatisfy { abs($0.0 - $0.1) <= 1 },
                                  "updating a speed diagnostic shifted the original sheet layout")
                        } else {
                            reportGeometry[language.rawValue] = current
                        }
                    }
                }
                check(tail(readStart) == ["diagnostics", "diagnostics"] && speedWrites() == speedBefore,
                      "displaying or relocalizing speed diagnostics sent a write or an extra command")
                try modifyState { $0["speedDiagnosticFixture"] = nil }
                print("hades_speed_diagnostics_bilingual_no_write_ok")
            }

            // Begin the profile request after the monitor has found PID 44.
            // The worker still holds a detached error snapshot about PID 43.
            try modifyState {
                $0["connected"] = false
                $0["heroReady"] = false
                $0["status"] = "disconnected"
                $0["target"] = nil
            }
            model.refreshFromHost()
            wait("detached status still identified PID 43") { !model.connected && !model.busy && model.pid == 43 }
            try modifyState { $0["pid"] = 44 }
            fixtureTarget = .init(isRunning: true, launchGeneration: 2, processIdentifier: 44)
            context!.targetMonitor.refresh()
            check(model.pid == 44, "monitor did not install the replacement target")
            var failedProfile: Bool?
            model.saveProfile("__detached_pid_attribution_failure__") { failedProfile = $0 }
            wait("profile refusal settled under PID 44") { failedProfile != nil && !model.busy }
            check(failedProfile == false && model.pid == 44,
                  "an old detached profile error installed PID \(String(describing: model.pid))")
            var freshProfile: Bool?
            model.saveProfile("Independent Profile") { freshProfile = $0 }
            wait("independent profile reply settled") {
                freshProfile == true && model.profileSection.entries.contains { $0.name == "Independent Profile" }
            }
            model.feedbackCenter.clearNotice()
            try modifyState { $0["unknownSpeedReceipt"] = true }
            let writesBeforeUnknown = speedWrites().count
            var unknownSpeed: Bool?
            model.performShortcut(increaseSpeed, speedReceipt: { unknownSpeed = $0 })
            wait("one unknown speed receipt must not produce a success notice") {
                !model.busy && unknownSpeed == false && speedWrites().count == writesBeforeUnknown + 1
                    && model.feedback?.tone != .success
            }
            print("hades_speed_shortcut_receipt_feedback_bilingual_ok")
            print("hades_native_speed_percent_ok")
            print("hades_speed_drag_transition_ok")
            stopBackend()
            return
        }

        if journey == "interlock" {
            let speedKey = HadesFeature.gameSpeed.rawValue
            model.hostTargetLifetimeChanged(observation: .init(isRunning: false, launchGeneration: 1))
            let detachedReply: [String: Any] = [
                "connected": false, "heroReady": false, "pid": NSNull(),
                "features": ["invincibility": false, "damageMultiplier": 3,
                             speedKey: ["desired": 2.5, "actual": 1.0, "active": false]],
                "healthLocked": true, "moneyLocked": true, "rerollsLocked": true,
                "boonRarityTarget": "Epic",
            ]
            model.applyStaleBackendPayload(detachedReply)
            check(!model.settings.isEnabled(.invincibility) && model.settings.number(.damageMultiplier) == 3
                  && model.values.healthLocked && model.values.moneyLocked && model.values.rerollsLocked
                  && model.settings.boonRarityTarget == "Epic" && model.settings.number(.gameSpeed) == 2.5
                  && model.settings.observedFeature(.gameSpeed)?.actualNumber == nil,
                  "late detached reply discarded acknowledged Hades preferences")

            var liveReply = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            liveReply["features"] = ["invincibility": true, "damageMultiplier": 7,
                speedKey: ["desired": 3.5, "actual": 4.5, "active": true,
                           "errorPresentation": "host.timeWarp.error.verifyFailed", "errorArguments": ["4.5"]]]
            liveReply["activeFeatures"] = ["invincibility": true]
            liveReply["dormantFeatures"] = ["infiniteHealth": true]
            liveReply["boonRarityTarget"] = "Common"
            liveReply["invincible"] = true
            model.applyStaleBackendPayload(liveReply)
            check(!model.settings.isEnabled(.invincibility) && model.settings.number(.damageMultiplier) == 3
                  && model.values.healthLocked && model.values.moneyLocked && model.values.rerollsLocked && model.settings.boonRarityTarget == "Epic",
                  "late live reply overwrote Hades preferences with resident state")
            check(model.settings.observedFeature(.gameSpeed) == .gameSpeed(
                desired: 3.5, actual: nil, active: nil, errorPresentation: nil, errorArguments: []
            ), "late live reply lost the desired speed or published the retired process's speed observation")
            check(!model.connected && !model.heroReady && !model.values.invincible && !model.canMutate && model.target == nil
                  && model.values.health == nil && model.balances.resources.isEmpty && model.rooms.world == nil
                  && HadesFeature.allCases.allSatisfy { !model.settings.isActive($0) && !model.settings.isDormant($0) },
                  "late live reply restored the retired hero or its observations")

            model.applyStaleBackendPayload([
                "connected": false, "heroReady": false, "features": [speedKey: ["desired": 4.0]],
                "healthLocked": false, "moneyLocked": true, "rerollsLocked": true, "boonRarityTarget": "Epic",
            ])
            check(!model.settings.isEnabled(.invincibility) && model.settings.number(.damageMultiplier) == 3
                  && !model.values.healthLocked && model.values.moneyLocked && model.values.rerollsLocked && model.settings.number(.gameSpeed) == 4,
                  "partial detached reply erased unreported preferences or dropped its explicit unlock")

            var replacementReply = liveReply
            replacementReply["pid"] = 99
            replacementReply["target"] = ["heroId": "run:hero:replacement"]
            replacementReply["health"] = 75.0
            replacementReply["boonRarityTarget"] = "Rare"
            replacementReply["features"] = ["invincibility": true, "damageMultiplier": 6,
                speedKey: ["desired": 4.0, "actual": 1.0, "active": false,
                           "errorPresentation": "host.timeWarp.error.setFailed", "errorArguments": ["current"]]]
            replacementReply["activeFeatures"] = ["infiniteHealth": true]
            replacementReply["dormantFeatures"] = ["infiniteAmmo": true]
            model.applyBackendPayload(replacementReply)
            model.rejectInvalidValue()
            let currentFeedback = model.feedback?.id
            model.applyStaleBackendPayload(liveReply)
            check(model.connected && model.heroReady && model.values.health == 75 && model.target?.heroId == "run:hero:replacement"
                  && HadesFeature.allCases.filter(model.settings.isActive) == [.infiniteHealth]
                  && HadesFeature.allCases.filter(model.settings.isDormant) == [.infiniteAmmo],
                  "a mismatched PID discarded the verified replacement observation")
            check(model.settings.observedFeature(.gameSpeed) == .gameSpeed(
                desired: 3.5, actual: 1, active: false, errorPresentation: "host.timeWarp.error.setFailed",
                errorArguments: ["current"]
            ), "a mismatched PID discarded current speed evidence or reported retired-process evidence")
            model.applyStaleBackendPayload(detachedReply)
            model.applyStaleBackendPayload(["connected": true, "pid": 42, "heroReady": "malformed"])
            check(model.canMutate && model.target?.heroId == "run:hero:replacement"
                  && model.settings.isEnabled(.invincibility) && model.settings.number(.damageMultiplier) == 6
                  && !model.values.healthLocked && !model.values.moneyLocked && !model.values.rerollsLocked
                  && model.settings.boonRarityTarget == "Rare" && model.settings.number(.gameSpeed) == 2.5
                  && model.observationIssue == nil && model.feedback?.id == currentFeedback,
                  "late detached preferences or malformed stale state replaced current runtime or feedback")

            try updateState(hero: "run:hero:2", health: 50)
            model.refreshFromHost()
            wait("interlock setup: current hero observed") {
                !model.busy && model.canMutate && model.target?.heroId == "run:hero:2"
            }
            for (key, code) in [("hades.error.outcomeUnknown", "outcome_unknown"), ("hades.error.luaInterrupted", "outcome_unknown"),
                                ("hades.error.luaTerminationFailed", "outcome_unknown"), ("hades.error.restartRequired", "restart_required"),
                                ("hades.error.debuggerProtocol", "debugger_protocol"), ("hades.error.debuggerLost", "debugger_lost"),
                                ("host.timeWarp.error.outcomeUnknown", "outcome_unknown"),
                                ("host.timeWarp.error.restartRequired", "restart_required")] {
                try setFixtureError(key, code: code)
                model.refreshFromHost()
                wait("unsafe status error reply: \(key), trainer idle") { !model.busy && model.backendStatus.error == key }
                check(!model.connected && !model.heroReady && model.target == nil && !model.canMutate,
                      "unsafe runtime error retained mutation authority: \(key)")
                let afterFailure = commands().count
                if code == "outcome_unknown" {
                    try setFixtureError(nil)
                    try setConnection(false, heroReady: false)
                    try modifyState { $0["fixtureFrozen"] = true }
                    // Refresh first; a local edit must keep the displayed telemetry without a second read.
                    let beforeReads = afterFailure
                    model.refreshFromHost()
                    wait("read-only refresh after unknown outcome") { !model.busy && commands().count == beforeReads + 1 }
                    check(commands().last?["command"] as? String == "observe_status",
                          "refresh after an unknown outcome was refused or sent a live status")
                    check(model.values.health == 50 && model.balances.resources["Gems"] == 5
                          && model.statusTitle.key == "hades.status.restartRequiredLastObserved",
                          "initial refresh did not show frozen telemetry")
                    check(model.values.editorValue(.health, ready: model.heroReady) == nil
                          && model.values.source(for: [.health], ready: model.heroReady) == .historical("50"),
                          "frozen telemetry did not stay separate from the blank current Hero editor")
                    let newIntent = !model.settings.isEnabled(.invincibility)
                    model.setFeature(.invincibility, value: newIntent)
                    wait("detached desired intent after the read") {
                        !model.busy && commands().count == beforeReads + 2 && model.settings.isEnabled(.invincibility) == newIntent
                    }
                    check(commands().last?["command"] as? String == "set_feature"
                          && session.currentStatus.requiresTargetRestart,
                          "detached desired edit released unresolved runtime trust or requested another refresh")
                    check(model.values.health == 50 && model.balances.resources["Gems"] == 5
                          && model.statusTitle.key == "hades.status.restartRequiredLastObserved",
                          "the durable edit reply erased the displayed last-known observations")
                    model.runDiagnostics()
                    wait("read-only diagnostics after unknown outcome") { !model.busy && commands().count == beforeReads + 3 }
                    check(commands().last?["command"] as? String == "observe_status"
                          && (commands().last?["params"] as? [String: Any])?["diagnostics"] as? Bool == true
                          && !model.management.diagnostics.isEmpty,
                          "diagnostics after an unknown outcome was refused or sent a live request")
                    check(session.currentStatus.requiresTargetRestart, "a read-only observation released runtime trust")
                    check(!model.connected && !model.heroReady && !model.resourcesReady && model.target == nil
                          && !model.canMutate && !model.canMutateResources && model.hostActionsEnabled,
                          "read-only telemetry restored live capabilities or blocked safe management")
                    check(model.values.health == 50 && model.balances.resources["Gems"] == 5 && model.settings.isEnabled(.invincibility) == newIntent
                          && model.statusTitle.key == "hades.status.restartRequiredLastObserved",
                          "detached read did not preserve and identify frozen observations and desired settings")
                    let staleFrozen: [String: Any] = [
                        "connected": false, "heroReady": false, "pid": 41,
                        "lastRuntimeObservation": ["heroReady": true, "health": 1],
                        "diagnostics": ["checks": [[String: Any]]()],
                    ]
                    model.applyStaleBackendPayload(staleFrozen)
                    check(model.values.health == 50 && !model.management.diagnostics.isEmpty,
                          "an old process replaced the current frozen telemetry or diagnostics")
                    let afterOfflineEdit = commands().count
                    model.setValue("health", value: 100, target: HadesHeroTarget(heroId: "run:hero:2")); pump()
                    check(commands().count == afterOfflineEdit, "offline intent enabled a live mutation")
                    model.hostTargetLifetimeChanged(observation: .init(isRunning: false, launchGeneration: 0))
                    check(model.values.health == nil && model.balances.resources.isEmpty
                          && model.statusTitle.key != "hades.status.restartRequiredLastObserved",
                          "target exit retained last-known measurements")
                    session.targetLifetimeChanged()
                    try modifyState { $0["fixtureFrozen"] = nil }
                    try setConnection(true, heroReady: true)
                } else {
                    model.setFeature(.invincibility, value: true)
                    model.setValue("health", value: 100, target: HadesHeroTarget(heroId: "run:hero:2")); pump()
                    check(commands().count == afterFailure, "unsafe runtime error allowed a subsequent mutation: \(key)")
                }
                try setFixtureError(nil)
                model.connectFromHost(reason: .manual)
                wait("explicit reconnect reply after \(key): connected and error cleared") {
                    model.connected && !model.busy && model.backendStatus.error.isEmpty
                }
                check(model.canMutate && model.target?.heroId == "run:hero:2", "explicit reconnect did not restore current-hero authority")
            }

            var malformed = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            malformed.removeValue(forKey: "heroReady")
            try JSONSerialization.data(withJSONObject: malformed).write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("malformed status reply: trainer idle and disconnected") { !model.busy && !model.connected }
            check(!model.canMutate && model.currentIssues.contains { $0.id == "observation" && $0.text.key == "hades.error.protocol" }
                  && model.feedback?.text.key == "hades.error.protocol",
                  "malformed observation retained mutation authority or lacked its current issue")
            malformed["heroReady"] = true
            try JSONSerialization.data(withJSONObject: malformed).write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("well-formed status resolves the protocol issue") {
                !model.busy && model.connected && !model.currentIssues.contains { $0.id == "observation" }
            }

            try updateState(hero: "run:hero:2", health: 30)
            model.refreshFromHost()
            wait("interlock hero ready before repeatable queue unknown-outcome test") { !model.busy && model.canMutate }
            var queuedState = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            queuedState["slowSpawn"] = true
            queuedState["failSpawnUnknown"] = true
            queuedState["spawnUnknownCount"] = 0
            try JSONSerialization.data(withJSONObject: queuedState).write(to: stateURL, options: .atomic)
            let beforeUnknownBurst = commands().filter { $0["command"] as? String == "spawn_reward" }.count
            var burstResults: [Bool] = []
            check(model.spawnReward("ZeusUpgrade", in: .olympian, completion: { burstResults.append($0) }),
                  "first repeatable spawn should be admitted")
            check(model.canSpawnReward && model.canAcquireExactTrait,
                  "repeatable spawn should leave repeatable queue open")
            check(model.spawnReward("PoseidonUpgrade", in: .olympian, completion: { burstResults.append($0) }),
                  "second repeatable spawn should queue")
            wait("outcome_unknown cancels remaining queued repeatable spawns cleanly") {
                burstResults.count == 2 && !model.busy
            }
            check(burstResults == [false, false],
                  "queued spawn should cancel without executing after outcome_unknown: \(burstResults)")
            check(commands().filter { $0["command"] as? String == "spawn_reward" }.count == beforeUnknownBurst + 1,
                  "queued second spawn crossed backend after outcome_unknown")
            check(!model.canSpawnReward && !model.canAcquireExactTrait && model.backendStatus.requiresTargetRestart,
                  "outcome_unknown must lock repeatable spawns until reconnect")
            let warningText = TrainerLocalizationStore(defaults: InMemoryDefaults())
            warningText.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix) {
                HadesGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            for (language, name) in [(TrainerPresentationLanguage.en, "Generate Reward: "), (.zhCN, "生成奖励：")] {
                warningText.language = language
                let warning = warningText.string(model.backendStatus.errorText)
                check(warning.hasPrefix(name) && warning != name, "unknown result does not name its action: \(warning)")
            }
            queuedState["slowSpawn"] = false
            queuedState["failSpawnUnknown"] = false
            try JSONSerialization.data(withJSONObject: queuedState).write(to: stateURL, options: .atomic)
            session.targetLifetimeChanged()
            model.connectFromHost(reason: .manual)
            wait("reconnect after queued unknown-outcome burst") { model.connected && !model.busy && model.canSpawnReward }

            // Search and the management button must agree with command admission.
            let ownershipLocalization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            func disableAllSearch(for model: HadesModel) -> TrainerWorkbenchSearchCatalog.Result? {
                HadesGameModule.workbenchSearch(model: model)?
                    .search("disable", ownershipLocalization).first { $0.id == "shortcut.disableAll" }
            }
            func disableAllAction(for model: HadesModel) -> TrainerManagementAction? {
                HadesManagementCatalog.make(model: model, localization: ownershipLocalization).disableAll
            }
            check(model.canDisableAll && disableAllAction(for: model)?.isEnabled == true
                  && disableAllSearch(for: model)?.isAvailable == true,
                  "the owner lost Disable All")
            var occupiedFeedback: [TrainerHotkeyFeedback] = []
            let occupiedSession = TrainerBackendSession(
                client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1)),
                acquireTargetOwnership: { .occupied(ownerPID: 100) }
            )
            let occupied = makeFixtureModel(HadesGameModule.self, session: occupiedSession,
                logSink: TrainerLogSink(url: folder.appendingPathComponent("occupied.log")),
                backendScriptURL: folder.appendingPathComponent("worker.py")) {
                HadesModel(services: $0, defaults: InMemoryDefaults(), hotkeyFeedback: { occupiedFeedback.append($0) })
            }
            wait("non-owner backend idle") { occupied.backendAvailable && !occupied.busy && occupied.hostActionsEnabled }
            let disableAllSent = { commands().filter { $0["command"] as? String == "disable_all" }.count }
            let beforeOccupied = disableAllSent()
            let occupancy = TrainerTextToken(key: "host.liveSession.occupied")
            // A positive observation from a different PID is not a lease.
            // Clearing that observation must not grant offline reset either.
            for connected in [true, false] {
                occupied.applyBackendPayload(["connected": connected, "pid": 77, "heroReady": false])
                check(occupied.connected == connected && occupied.pid == 77 && occupied.hostActionsEnabled,
                      "the non-owner fixture did not reach idle for the synthetic observation")
                let occupiedAction = disableAllAction(for: occupied)
                check(!occupied.canDisableAll && occupiedAction?.isEnabled == false, "a non-owner offered Disable All")
                for language in TrainerPresentationLanguage.allCases {
                    ownershipLocalization.language = language
                    let reason = ownershipLocalization.string(occupancy)
                    let found = disableAllSearch(for: occupied)
                    check(reason != occupancy.key && found?.isAvailable == false && found?.unavailableReason == reason,
                          "Disable All search failed to explain the missing lease in \(language.rawValue)")
                }
                var occupiedResult: Bool?
                occupiedFeedback.removeAll()
                occupiedAction?.perform()
                occupied.disableAll { occupiedResult = $0 }
                occupied.performShortcut(HadesShortcutAction.disableAll.rawValue)
                pump(0.2)
                check(occupiedResult == false && occupiedFeedback == [.rejected] && disableAllSent() == beforeOccupied,
                      "a non-owner sent or claimed Disable All: \(String(describing: occupiedResult)) \(occupiedFeedback)")
                check(occupied.feedback?.text == occupancy && occupied.feedback?.tone == .warning,
                      "the rejected Disable All shortcut did not explain target ownership")
            }
            occupiedSession.stop()
            stopBackend()
            print("hades_runtime_interlock_journey_ok")
            return
        }

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix,
            resolver: HadesGameModule.presentationText)

        if journey == "model_controls" {
            // The section projects ordinary replies without changing Profile command admission.
            let section = HadesProfileSection()
            section.isPresented = true
            func reply(_ payload: [String: Any]) throws {
                try section.applyReply(payload, applyShortcuts: { _ in .invalidLayoutVersion }, installShortcuts: {
                    fatalError("invalid profile shortcut layout installed")
                })
            }
            try reply(["profiles": [["id": "preset-id", "name": "Preset"], ["name": "Legacy"]]])
            check(section.entries.map(\.id) == ["preset-id", "Legacy"], "Profile rows did not retain legacy IDs")
            do {
                try reply(["profiles": [["id": "missing-name"]], "shortcuts": ["_layoutVersion": "bad"]])
                fatalError("malformed Profile rows did not propagate the original decode error")
            } catch {
                check(section.entries.map(\.name) == ["Preset", "Legacy"] && section.warning == nil,
                      "malformed Profile rows cleared data or applied shortcuts after the failure")
            }
            try reply(["profiles": [], "shortcuts": ["_layoutVersion": "bad"]])
            check(section.entries.isEmpty && section.isPresented && section.warning?.key == "host.hotkeys.profileLayoutInvalid",
                  "empty Profile rows did not clear or a shortcut warning changed presentation")
            var busyStatus = TrainerBackendStatus()
            busyStatus.error = "hades.fixture.profileError"
            busyStatus.errorArguments = ["Preset"]
            let error = HadesProfileSection.Activity(busy: true, status: busyStatus, observationIssue: nil)
            let issue = TrainerTextToken(key: "hades.fixture.otherObservationError")
            check(error.busy && error.error?.arguments == ["Preset"]
                  && HadesProfileSection.Activity(busy: false, status: busyStatus, observationIssue: issue).error == issue,
                  "Profile busy or error precedence changed")

            // Hold a real adapter error envelope at the worker boundary until
            // the Host's process monitor has retired its originating target.
            let stateBeforeExit = try Data(contentsOf: stateURL)
            let captured = folder.appendingPathComponent("pre-reset-receipt-captured")
            let release = folder.appendingPathComponent("release-pre-reset-receipt")
            try setConnection(false, heroReady: false)
            model.refreshFromHost()
            wait("detached before the replacement connect") { !model.connected && !model.busy }
            try modifyState {
                $0["fixtureSparseRecoveryError"] = true
                $0["holdRuntimeReply"] = "connect"
            }
            model.connectFromHost(reason: .manual)
            wait("worker held the sparse old-process error") { FileManager.default.fileExists(atPath: captured.path) }
            fixtureTarget = .init(isRunning: false, launchGeneration: 0)
            context!.targetMonitor.refresh()
            check(!model.connected && model.pid == nil && model.recoveryText == nil,
                  "the Host did not retire the exited synthetic process")
            try modifyState {
                $0["fixtureSparseRecoveryError"] = nil
                $0["holdRuntimeReply"] = nil
                $0["connected"] = false
                $0["heroReady"] = false
                $0["resourcesReady"] = false
                $0["pid"] = nil
                $0["status"] = "not_running"
            }
            @MainActor final class RecoveryProbe { var changed = false }
            let recoveryProbe = RecoveryProbe()
            // The initial value is already nil; any observed transition would
            // mean a stale recovery surfaced, even if it cleared immediately.
            withObservationTracking {
                _ = model.recoveryText
            } onChange: {
                MainActor.assumeIsolated { recoveryProbe.changed = true }
            }
            try Data().write(to: release)
            wait("retired error and the automatic exit refresh settled") { !model.busy }
            check(!recoveryProbe.changed && model.recoveryText == nil,
                  "a recovery-only error from the exited target restored Restart Required")
            try FileManager.default.removeItem(at: captured)
            try FileManager.default.removeItem(at: release)
            try stateBeforeExit.write(to: stateURL, options: .atomic)
            fixtureTarget = .init(isRunning: true, launchGeneration: 1, processIdentifier: 42)
            context!.targetMonitor.refresh()
            model.refreshFromHost()
            wait("fixture connected after the recovery-only error") { model.canMutate && !model.busy }

            // A live diagnostic reports the request's target only; its JSON
            // must never combine that observation with a successor's log scope.
            var exportedDiagnostics: [[String: Any]] = []
            let captureDiagnostics: TrainerDiagnosticsService.ExportSaveHandler = { data, _, finish in
                exportedDiagnostics.append((try! JSONSerialization.jsonObject(with: data)) as! [String: Any])
                finish(.cancelled)
            }
            try modifyState { $0["holdRuntimeReply"] = "diagnostics" }
            model.exportDiagnostics(saveHandler: captureDiagnostics)
            wait("worker captured diagnostics for PID 42") { FileManager.default.fileExists(atPath: captured.path) }
            fixtureTarget = .init(isRunning: true, launchGeneration: 2, processIdentifier: 43)
            context!.targetMonitor.refresh()
            logSink.append("replacement diagnostic scope H1")
            try modifyState { $0["pid"] = 43; $0["holdRuntimeReply"] = nil }
            try Data().write(to: release)
            wait("retired diagnostic report settled") { !model.busy }
            check(model.management.diagnostics.isEmpty && exportedDiagnostics.isEmpty,
                  "diagnostics from a retired PID reached the current sheet or export")
            try FileManager.default.removeItem(at: captured)
            try FileManager.default.removeItem(at: release)
            model.exportDiagnostics(saveHandler: captureDiagnostics)
            wait("current diagnostics exported") { !model.busy && exportedDiagnostics.count == 1 }
            let freshReport = exportedDiagnostics[0]
            check((freshReport["state"] as? [String: Any])?["pid"] as? Int == 43
                  && (freshReport["logs"] as? [String: String])?["host.log"]?.contains("replacement diagnostic scope H1") == true
                  && !model.management.diagnostics.isEmpty,
                  "the current diagnostic omitted its report or matching log scope")
            try stateBeforeExit.write(to: stateURL, options: .atomic)
            fixtureTarget = .init(isRunning: true, launchGeneration: 3, processIdentifier: 42)
            context!.targetMonitor.refresh()
            model.refreshFromHost()
            wait("fixture restored original Hades target") { model.pid == 42 && model.canMutate && !model.busy }

            // 1. Feedback, currentIssues, Hero-less resourcesReady, recovery & scene status titles.
            for connected in [true, false] {
                try setConnection(connected, heroReady: false)
                try modifyState { $0["scene"] = "loading" }
                model.refreshFromHost()
                wait("no-hero resourcesReady check, connected=\(connected)") {
                    !model.busy && model.connected == connected && !model.heroReady
                }
                check(!model.canMutate && model.canMutateResources == connected && (model.balances.resources["Gems"] != nil) == connected,
                      "permanent resources did not follow the loaded save without a Hero (connected=\(connected))")
                if connected {
                    let locks = commands().filter { $0["command"] as? String == "lock_resource" }.count
                    model.lockResource("Gems", locked: true)
                    wait("Hero-less resource lock reply") {
                        !model.busy && commands().filter { $0["command"] as? String == "lock_resource" }.count == locks + 1
                    }
                    let lock = commands().last { $0["command"] as? String == "lock_resource" }
                    check((lock?["params"] as? [String: Any])?["target"] == nil && model.balances.resourceLocks["Gems"] == 12,
                          "a Hero-less resource lock carried a Hero identity or was not observed")
                    model.lockResource("Gems", locked: false)
                    wait("Hero-less resource unlock reply") { !model.busy && model.balances.resourceLocks["Gems"] == nil }
                    var noSave = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
                    noSave["resourcesReady"] = false
                    try JSONSerialization.data(withJSONObject: noSave).write(to: stateURL, options: .atomic)
                    model.refreshFromHost()
                    wait("no-save status reply: resources unowned") { !model.busy && !model.canMutateResources }
                    check(model.connected && model.balances.resources.isEmpty, "resources stayed observed/editable with no save loaded")
                    noSave["resourcesReady"] = true
                    try JSONSerialization.data(withJSONObject: noSave).write(to: stateURL, options: .atomic)
                    model.refreshFromHost()
                    wait("loaded-save status reply: resources owned again") { !model.busy && model.canMutateResources }
                }
                let disabled = commands().filter { $0["command"] as? String == "disable_all" }.count
                model.performShortcut(HadesShortcutAction.disableAll.rawValue)
                wait("no-hero disable_all reply (connected=\(connected))") {
                    !model.busy && commands().filter { $0["command"] as? String == "disable_all" }.count == disabled + 1
                }
                check(model.feedback?.text.key == (connected ? "host.backend.notice.completed" : "hades.disableAllPending"),
                      "Disable All feedback did not distinguish native cleanup from detached desired reset")
                check(resetFeedback.last == (connected ? .disabled : .deferred),
                      "Disable All hotkey sound did not distinguish native cleanup from detached desired reset")
                let noticeID = model.feedback!.id
                model.dismissFeedback(noticeID)
                check(model.feedback == nil, "feedback dismissal did not clear overlay")
            }
            try setConnection(true, heroReady: true)
            try modifyState {
                $0["scene"] = "run"
                var desired = $0["features"] as? [String: Any] ?? [:]
                desired["invincibility"] = true
                desired["gameSpeed"] = ["desired": 1.5, "actual": 1.5, "active": true] as [String: Any]
                $0["features"] = desired
                $0["activeFeatures"] = ["invincibility": true]
            }
            model.refreshFromHost()
            wait("restored hero status") { !model.busy && model.canMutate && model.settings.isActive(.invincibility) }

            // Exercise the actual Hades page's native editors and SwiftUI bindings
            // without presenting a window or waiting for a real game.
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            enableNativeAccessibility()
            model.values.numericControlsExpanded = true
            let draftWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 3000),
                                       styleMask: [.titled], backing: .buffered, defer: false)
            draftWindow.isReleasedWhenClosed = false
            draftWindow.appearance = NSAppearance(named: .darkAqua)
            let draftHost = NSHostingView(rootView: HadesView(model: model)
                .environmentObject(localization).trainerTheme(.standard))
            draftWindow.contentView = draftHost
            // The native switch is dimmed in a background window. Check its
            // phase help and the painted row icon, not just the model's tint.
            func verifyIndicator(_ step: String, waiting: Bool) {
                let name = localization.string("hades.invincibility")
                let help = waiting ? localization.string("host.feature.phase.waiting") : ""
                wait("render Invincibility after \(step)") {
                    draftHost.layoutSubtreeIfNeeded()
                    guard let toggle = namedNativeControl(draftHost, role: "AXCheckBox", name: name),
                          (toggle.help ?? "") == help,
                          let label = namedNativeControl(draftHost, role: "AXStaticText", name: name) else { return false }
                    let rect = draftHost.convert(draftWindow.convertFromScreen(label.frame), from: nil).integral
                    guard !rect.isEmpty, draftHost.bounds.contains(rect),
                          let image = draftHost.bitmapImageRepForCachingDisplay(in: rect) else { return false }
                    draftHost.cacheDisplay(in: rect, to: image)
                    var orange = 0, purple = 0
                    for y in 0..<image.pixelsHigh {
                        for x in 0..<image.pixelsWide {
                            let pixel = image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                            // Ignore the neutral background and title at either display scale.
                            let r = pixel.redComponent, g = pixel.greenComponent, b = pixel.blueComponent
                            if r - g > 0.15 && g - b > 0.15 { orange += 1 }
                            if b - max(r, g) > 0.15 { purple += 1 }
                        }
                    }
                    return waiting ? orange > purple : purple > orange
                }
            }
            verifyIndicator("a ready run", waiting: false)

            // 1b. A native reset, room load or return to the main menu retires the
            // observed Hero, room and loaded save until a status reply verifies them.
            for (logLine, scene) in [("World.cpp:1526 INFO| World::Begin() -> RoomOpening", "loading"),
                                     ("App.cpp:1488 DBG| App.Reset Start", "loading"),
                                     ("UnixFileSystem.cpp:94 ERR| Error opening file: .../Content/Game/MainMenuScreen.sjson", "main_menu")] {
                check(model.canMutate && model.canMutateResources && model.rooms.world?.canFish == true
                      && model.canAcceptRuntimeAction && model.target?.heroId == "run:hero:1",
                      "fixture did not start from a ready Hero, room and loaded save")
                let heroTarget = model.target
                let ownerGeneration = model.runtimeOwnerGeneration
                let sentBefore = commands().count
                let feedbackBefore = resetFeedback.count
                try appendRunLog(logLine)
                wait("native log event withdrew readiness: \(scene)") {
                    model.status == "waiting" && model.scene == scene && !model.heroReady
                }
                check(!model.canMutate && !model.canMutateResources && !model.canOpenSellTraitsAction
                      && !model.canSpawnReward && !model.canAcquireExactTrait,
                      "a native reset left the retired Hero, room or save actionable (\(scene))")
                check(model.settings.isEnabled(.invincibility) && !model.settings.isActive(.invincibility),
                      "a retired Hero's active effect survived or its desired setting was lost (\(scene))")
                var rejections: [TrainerTextToken] = []
                let heroText = model.completeTextEdit(.value(.money), text: "999", changed: true, target: heroTarget,
                                                      runtimeOwnerGeneration: ownerGeneration) {
                    rejections.append($0)
                }
                let resourceText = model.completeTextEdit(.resource("Gems"), text: "99", changed: true, target: heroTarget,
                                                      runtimeOwnerGeneration: ownerGeneration) {
                    rejections.append($0)
                }
                check(heroText.isEmpty && resourceText.isEmpty
                      && rejections == [TrainerTextToken(key: "hades.error.staleHero"), TrainerTextToken(key: "hades.input.unavailable")],
                      "a draft from before the reset was accepted (\(scene))")
                check(!model.generateFishing(), "Generate Fishing stayed available after a reset (\(scene))")
                model.performShortcut(HadesShortcutAction.generateFishing.rawValue)
                pump(0.2)
                check(commands().count == sentBefore && resetFeedback.count == feedbackBefore + 1
                      && resetFeedback.last == .rejected,
                      "a pre-reset control reached the game or claimed success (\(scene))")
                func checkRetired(_ step: String, speed: Double) {
                    let toggle = model.featurePresentation(.invincibility)
                        .trainerControlState(using: .standard, localization: localization)
                    if scene == "main_menu" { verifyIndicator(step, waiting: true) }
                    check(toggle.isOn && toggle.isWarning && toggle.indicatorColor == TrainerTheme.standard.warning,
                          "a waiting preference did not show the warning tint")
                    check(model.connected && model.status == "waiting" && model.scene == scene
                          && model.target == nil && model.rooms.world == nil && model.values.health == nil && model.balances.resources.isEmpty
                          && !model.canMutate && !model.canMutateResources && !model.canSpawnReward
                          && model.featurePresentation(.invincibility).phase == .waiting
                          && model.settings.observedFeature(.gameSpeed)?.actualNumber == speed,
                          "\(step) resurrected a retired owner or lost preferences/Time Warp (\(scene))")
                }
                model.hostDidBecomeActive()
                wait("foreground refresh at \(scene)") { model.hostActionsEnabled && commands().count > sentBefore }
                checkRetired("foreground", speed: 1.5)
                func reportSpeed(_ speed: Double) throws {
                    try modifyState {
                        var features = $0["features"] as! [String: Any]
                        features["gameSpeed"] = ["desired": speed, "actual": speed, "active": true] as [String: Any]
                        $0["features"] = features
                    }
                }
                try reportSpeed(1.75)
                model.refreshFromHost()
                wait("manual refresh at \(scene)") { model.hostActionsEnabled }
                checkRetired("manual refresh", speed: 1.75)
                // Even a different ID on an unrelated setting receipt is not
                // a current-room observation.
                try updateState(hero: "run:setting-reply", health: 37)
                model.setFeature(.damageMultiplier, value: 3)
                wait("durable setting accepted at \(scene)") {
                    model.hostActionsEnabled && model.settings.number(.damageMultiplier) == 3
                }
                checkRetired("setting receipt", speed: 1.75)
                try reportSpeed(1.5)
                try updateState(hero: "run:hero:1", health: 50)
                model.setFeature(.damageMultiplier, value: 2)
                wait("restore multiplier preference") { model.hostActionsEnabled && model.settings.number(.damageMultiplier) == 2 }
                if scene == "main_menu" {
                    try setConnection(false, heroReady: false)
                    model.disconnectFromHost()
                    wait("detached at menu") { !model.connected && model.hostActionsEnabled }
                    try setConnection(true, heroReady: true)
                    model.connectFromHost(reason: .manual)
                    wait("same-process menu reconnect") { model.connected && model.hostActionsEnabled }
                    checkRetired("reconnect", speed: 1.5)
                    // Begin was missed. The completion should still permit
                    // recovery on a fresh read, even with both IDs reused.
                }
                try appendRunLog("World.cpp:1440 DBG| end of postLoadTask")
                wait("verified same Hero and loaded save again (\(scene))") {
                    model.hostActionsEnabled && model.canMutate && model.canMutateResources
                        && model.target == heroTarget && model.featurePresentation(.invincibility).phase == .active
                }
            }
            verifyIndicator("same-Hero recovery", waiting: false)
            // Load while Connect is in flight. Hold the follow-up read too
            // so a transient stale publication cannot hide behind recovery.
            let postLoadCaptured = folder.appendingPathComponent("post-load-receipt-captured")
            let releasePostLoad = folder.appendingPathComponent("release-post-load-receipt")
            try setConnection(false, heroReady: false)
            model.disconnectFromHost()
            wait("detached before held menu connection") { !model.connected && model.hostActionsEnabled }
            try setConnection(true, heroReady: true)
            try modifyState { $0["holdRuntimeReply"] = "connect" }
            let beforeLoad = commands().count
            model.connectFromHost(reason: .manual)
            wait("held initial stale Connect") { FileManager.default.fileExists(atPath: captured.path) }
            try appendRunLog("World::Begin() -> DeathArea\nend of postLoadTask")
            wait("load observed during Connect") { model.scene == "loading" && !model.connected }
            try modifyState {
                $0["holdRuntimeReply"] = "status"
                $0["holdPostLoad"] = true
                $0["health"] = 83
            }
            try Data().write(to: release)
            wait("one fresh read after Connect") { FileManager.default.fileExists(atPath: postLoadCaptured.path) }
            check(model.connected && !model.canMutate && !model.canMutateResources && model.values.health == nil,
                  "Connect published the pre-load Hero before fresh status")
            try modifyState {
                $0["holdRuntimeReply"] = nil
                $0["holdPostLoad"] = nil
                $0["health"] = 50
            }
            try Data().write(to: releasePostLoad)
            wait("fresh read restored current Hero") { model.hostActionsEnabled && model.canMutate && model.values.health == 83 }
            check(tail(beforeLoad) == ["connect", "status"], "load replayed Connect or duplicated its status")
            try FileManager.default.removeItem(at: captured)
            try FileManager.default.removeItem(at: release)
            // If the log missed both markers, a real loading snapshot with
            // neither old owner followed by the same Hero in a hub is enough.
            let playableRun = try Data(contentsOf: stateURL)
            for hub in ["house", "courtyard"] {
                try appendRunLog("MainMenuScreen.sjson")
                wait("menu before \(hub)") { model.scene == "main_menu" && !model.canMutateResources }
                try modifyState {
                    $0["scene"] = "loading"
                    $0["heroReady"] = false
                    $0["target"] = nil
                    $0["world"] = nil
                    $0["resourcesReady"] = true
                }
                model.refreshFromHost()
                wait("independent save while loading \(hub)") {
                    model.hostActionsEnabled && model.scene == "loading" && model.canMutateResources
                }
                check(!model.canMutate && model.featurePresentation(.invincibility).phase == .waiting,
                      "save readiness authorized an absent Hero")
                try modifyState {
                    $0["scene"] = hub
                    $0["target"] = ["heroId": "run:hero:1"]
                    $0["heroReady"] = true
                }
                model.refreshFromHost()
                wait("reused Hero at \(hub) without a world") {
                    model.hostActionsEnabled && model.canMutate && model.scene == hub && model.rooms.world == nil
                }
            }
            try playableRun.write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("run restored after hub visits") { model.hostActionsEnabled && model.rooms.world != nil }
            let pauseGeneration = model.runtimeOwnerGeneration
            try appendRunLog("PauseScreen.sjson\nWorld::Stop()")
            model.hostDidBecomeActive()
            wait("paused status settled") { model.hostActionsEnabled }
            check(model.canMutate && model.settings.isActive(.invincibility) && model.runtimeOwnerGeneration == pauseGeneration,
                  "pause withdrew a valid owner")
            // A missed completion should not stall a genuinely different room;
            // this run reuses the Hero identifier.
            try appendRunLog("World::Begin() -> RoomOpening")
            wait("transition without a completion line") { !model.heroReady }
            try modifyState {
                var world = $0["world"] as! [String: Any]
                world["roomId"] = "run:room:2"
                $0["world"] = world
            }
            model.refreshFromHost()
            wait("changed room verified without postLoad") { model.hostActionsEnabled && model.canMutate }
            check(model.rooms.world?.roomId == "run:room:2", "changed room was not observed")
            try modifyState {
                var world = $0["world"] as! [String: Any]
                world["roomId"] = "run:room:1"
                $0["world"] = world
                var features = $0["features"] as! [String: Any]
                features["gameSpeed"] = nil
                $0["features"] = features
            }
            model.refreshFromHost()
            wait("fixture restored after missed completion") { model.hostActionsEnabled && model.rooms.world?.roomId == "run:room:1" }
            // Capture a known healthy reply before the reset, then make it
            // arrive after the actual log watcher withdrew those owners.
            let statusCaptured = folder.appendingPathComponent("pre-reset-receipt-captured")
            let releaseStatus = folder.appendingPathComponent("release-pre-reset-receipt")
            let retiredTarget = model.target
            let retiredGeneration = model.runtimeOwnerGeneration

            func textFields(in view: NSView) -> [NSTextField] {
                let current = (view as? NSTextField).map { [$0] } ?? []
                return current + view.subviews.flatMap { textFields(in: $0) }
            }
            func draftField(_ description: String, matching matches: (NSTextField) -> Bool) -> NSTextField {
                wait("native Hades draft field: " + description) {
                    draftHost.layoutSubtreeIfNeeded()
                    return textFields(in: draftHost).contains(where: matches)
                }
                return textFields(in: draftHost).first(where: matches)!
            }
            @discardableResult
            func typeDraft(_ text: String, in field: NSTextField) -> NSTextView {
                field.selectText(nil)
                guard let editor = field.currentEditor() as? NSTextView else {
                    fatalError("native Hades draft field did not acquire its editor")
                }
                editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                check(editor.string == text, "the native Hades field did not receive the draft")
                return editor
            }
            let moneyField = draftField("Money") {
                $0.accessibilityLabel() == localization.string("hades.money") && $0.stringValue == "25"
            }
            typeDraft("987", in: moneyField)
            let beforeHeld = commands().count
            try modifyState { $0["holdRuntimeReply"] = "status" }
            model.refreshFromHost()
            wait("worker captured pre-reset ready state") {
                FileManager.default.fileExists(atPath: statusCaptured.path)
            }
            var queuedEdit: Bool?
            session.send("set_resource", params: ["resource": "Gems", "value": 99], operation: "fixture.queuedEdit",
                         completion: { queuedEdit = $0 })
            try appendRunLog("App.cpp:1488 DBG| App.Reset Start")
            wait("native reset while old status is in flight") {
                model.status == "waiting" && model.scene == "loading" && !model.heroReady && !model.resourcesReady
            }
            try modifyState { $0["holdRuntimeReply"] = nil }
            try Data().write(to: releaseStatus)
            wait("in-flight old status and queued edit completed") { !model.busy && queuedEdit != nil }
            check(!model.canMutate && !model.canMutateResources && !model.generateFishing()
                  && queuedEdit == false && commands().count == beforeHeld + 1,
                  "an old observation or a queued native edit crossed the reset")
            try appendRunLog("World.cpp:1440 DBG| end of postLoadTask")
            wait("fresh same-process status after room load restored owners") {
                !model.busy && model.canMutate && model.canMutateResources && model.target == retiredTarget
            }
            wait("native Money editor showed the equal fresh observation, not its retired draft") {
                draftHost.layoutSubtreeIfNeeded()
                guard let field = textFields(in: draftHost).first(where: {
                    $0.accessibilityLabel() == localization.string("hades.money")
                }) else { return false }
                return field.currentEditor() == nil && field.stringValue == "25"
            }
            var staleRejections: [TrainerTextToken] = []
            let moneyAfter = model.completeTextEdit(.value(.money), text: "999", changed: true, target: retiredTarget,
                                                   runtimeOwnerGeneration: retiredGeneration) {
                staleRejections.append($0)
            }
            let gemsAfter = model.completeTextEdit(.resource("Gems"), text: "99", changed: true, target: nil,
                                                  runtimeOwnerGeneration: retiredGeneration) {
                staleRejections.append($0)
            }
            check(moneyAfter == "25" && gemsAfter == "12" && staleRejections.count == 2
                  && commands().count == beforeHeld + 2,
                  "a pre-reset draft became actionable again on a fresh same-Hero observation")

            let resourceField = draftField("Gems") {
                $0.placeholderString == localization.string("host.amount") && $0.stringValue == "12"
            }
            try FileManager.default.removeItem(at: statusCaptured)
            try FileManager.default.removeItem(at: releaseStatus)
            typeDraft("345", in: resourceField)
            let beforeResourceRefresh = commands().count
            try modifyState {
                $0["holdRuntimeReply"] = "status"
                var resources = $0["resources"] as! [String: Any]
                resources["Gems"] = 13
                $0["resources"] = resources
            }
            model.refreshFromHost()
            wait("read captured with an active Gems draft") {
                FileManager.default.fileExists(atPath: statusCaptured.path) && model.busy
            }
            draftHost.layoutSubtreeIfNeeded()
            let blockedDuringRefresh = !resourceField.isEnabled
            try modifyState { $0["holdRuntimeReply"] = nil }
            try Data().write(to: releaseStatus)
            wait("read settled after holding the Gems draft") {
                !model.busy && resourceField.isEnabled && model.balances.resources["Gems"] == 13
            }
            let restoredResourceDraft = resourceField.currentEditor()?.string ?? resourceField.stringValue
            check(blockedDuringRefresh && restoredResourceDraft == "345",
                  "The resource draft did not survive a read: enabled while busy=\(!blockedDuringRefresh), text=\(restoredResourceDraft)")
            check(commands().dropFirst(beforeResourceRefresh).compactMap { $0["command"] as? String } == ["status"],
                  "Refresh committed a resource edit")
            check(draftWindow.makeFirstResponder(resourceField), "Could not refocus the preserved Gems draft")
            check(resourceField.currentEditor()?.string == "345", "Reopened Gems editor lost the paused text")
            check(draftWindow.makeFirstResponder(nil), "Could not complete the preserved Gems edit")
            wait("Preserved Gems draft committed once after the read") {
                !model.busy && model.balances.resources["Gems"] == 345
            }
            check(commands().dropFirst(beforeResourceRefresh).compactMap { $0["command"] as? String }
                    == ["status", "set_resource"], "Preserved Gems edit changed dispatch order")
            // A reply may disable the native editor but must never commit its
            // draft. Reopen it between requests to exercise native suspension.
            func holdUnrelatedEdit(_ command: String, reject: Bool = false, send: () -> Void) throws {
                try FileManager.default.removeItem(at: statusCaptured)
                try FileManager.default.removeItem(at: releaseStatus)
                let before = commands().count
                try modifyState {
                    $0["holdRuntimeReply"] = command
                    $0["refuseFeature"] = reject
                }
                send()
                wait("unrelated \(command) paused the resource editor") {
                    draftHost.layoutSubtreeIfNeeded()
                    return model.busy && !resourceField.isEnabled
                        && FileManager.default.fileExists(atPath: statusCaptured.path)
                }
                check(resourceField.stringValue == "456", "busy editor discarded its amount")
                check(resourceField.accessibilityHelp() == localization.string(HadesModel.workbenchUnavailable),
                      "paused resource draft lost its localized unavailability help")
                try Data().write(to: releaseStatus)
                wait("unrelated \(command) settled") {
                    draftHost.layoutSubtreeIfNeeded()
                    return !model.busy && resourceField.isEnabled
                }
                check(commands().dropFirst(before).compactMap { $0["command"] as? String } == [command]
                      && model.balances.resources["Gems"] == 345, "unrelated command submitted the draft")
                check(draftWindow.makeFirstResponder(resourceField) && resourceField.currentEditor()?.string == "456",
                      "lost the paused draft after \(command), rejected=\(reject)")
            }
            draftHost.layoutSubtreeIfNeeded()
            typeDraft("456", in: resourceField)
            let toggle = HadesShortcutAction.invincibility.rawValue
            try holdUnrelatedEdit("set_feature") { model.performShortcut(toggle) }
            check(!model.settings.isEnabled(.invincibility), "the first shortcut did not settle")
            try holdUnrelatedEdit("set_feature", reject: true) { model.performShortcut(toggle) }
            check(!model.settings.isEnabled(.invincibility) && resetFeedback.last == .rejected,
                  "fixture did not reject the second shortcut")
            try holdUnrelatedEdit("set_feature") { model.performShortcut(toggle) }
            check(model.settings.isEnabled(.invincibility), "the control did not recover after rejection")
            try modifyState {
                var balances = $0["resources"] as! [String: Any]
                balances["LockKeys"] = 9
                $0["resources"] = balances
            }
            try holdUnrelatedEdit("set_boon_rarity") { model.setBoonForceLegendary(true) }
            check(model.balances.resources["LockKeys"] == 9 && model.settings.boonForceLegendary,
                  "the rarity reply did not update the unrelated resource")
            let beforeCommit = commands().count
            check(draftWindow.makeFirstResponder(nil), "could not submit the restored amount")
            wait("one resource edit after unrelated requests") { !model.busy && model.balances.resources["Gems"] == 456 }
            check(commands().dropFirst(beforeCommit).compactMap { $0["command"] as? String } == ["set_resource"],
                  "resuming the draft did not commit exactly once")

            try FileManager.default.removeItem(at: statusCaptured)
            try FileManager.default.removeItem(at: releaseStatus)
            draftHost.layoutSubtreeIfNeeded()
            typeDraft("555", in: resourceField)
            let beforeResourceMutation = commands().count
            try modifyState {
                $0["holdRuntimeReply"] = "set_feature"
                var resources = $0["resources"] as! [String: Any]
                resources["LockKeys"] = nil
                resources["Gems"] = 14
                $0["resources"] = resources
            }
            model.performShortcut("resourceMultiplierEnabled")
            wait("resource mutation shortcut dispatched") {
                draftHost.layoutSubtreeIfNeeded()
                return model.busy && !resourceField.isEnabled
                    && FileManager.default.fileExists(atPath: statusCaptured.path)
            }
            try Data().write(to: releaseStatus)
            wait("resource mutation returned a new observation") {
                draftHost.layoutSubtreeIfNeeded()
                return !model.busy && resourceField.isEnabled && model.balances.resources["Gems"] == 14
            }
            check(draftWindow.makeFirstResponder(resourceField) && draftWindow.makeFirstResponder(nil),
                  "Could not focus and leave the resource field after mutation")
            check(resourceField.stringValue == "14"
                  && commands().dropFirst(beforeResourceMutation).compactMap { $0["command"] as? String } == ["set_feature"],
                  "Mutating shortcut retained or wrote the stale resource draft")

            try modifyState {
                $0["holdRuntimeReply"] = nil
                var resources = $0["resources"] as! [String: Any]
                resources["Gems"] = 12
                $0["resources"] = resources
            }
            model.refreshFromHost()
            wait("Restore observed Gems for owner-retirement control") {
                !model.busy && model.balances.resources["Gems"] == 12
            }
            draftHost.layoutSubtreeIfNeeded()
            let beforeOwnerChanges = commands().count
            typeDraft("789", in: resourceField)
            model.loadProfile("Fixture")
            wait("profile change discarded an unsubmitted amount") {
                draftHost.layoutSubtreeIfNeeded()
                return !model.busy && resourceField.currentEditor() == nil && resourceField.stringValue == "12"
            }
            typeDraft("987", in: resourceField)
            try setConnection(false, heroReady: false)
            model.refreshFromHost()
            wait("loss of target retired the resource editor") {
                draftHost.layoutSubtreeIfNeeded()
                return !model.busy && !model.connected && !resourceField.isEnabled
            }
            try setConnection(true, heroReady: true)
            model.refreshFromHost()
            wait("the restored target did not inherit the draft") {
                draftHost.layoutSubtreeIfNeeded()
                return !model.busy && resourceField.isEnabled && resourceField.stringValue == "12"
            }
            check(commands().dropFirst(beforeOwnerChanges).compactMap { $0["command"] as? String }
                    == ["load_profile", "status", "status"], "a retired draft was submitted")

            let multiplier = model.settings.number(.damageMultiplier) * 100
            let durableField = draftField("Damage Multiplier") {
                $0.accessibilityIdentifier() == "damageMultiplier" && Double($0.stringValue) == multiplier
            }
            let beforeDraftResets = commands().count
            typeDraft("375%", in: durableField)
            model.values.numericControlsExpanded = false
            wait("disclosure suspended the dirty desired-feature draft without completing it") {
                draftHost.layoutSubtreeIfNeeded()
                return !durableField.isEnabled && durableField.currentEditor() == nil && durableField.stringValue == "375%"
            }
            typeDraft("654", in: resourceField)
            try appendRunLog("App.cpp:1488 DBG| App.Reset Start")
            wait("native reset retired the resource draft") {
                model.status == "waiting" && !model.resourcesReady
            }
            try appendRunLog("World.cpp:1440 DBG| end of postLoadTask")
            wait("same resource observation after the reset") {
                !model.busy && model.canMutateResources && model.balances.resources["Gems"] == 12
            }
            wait("native Gems editor showed the equal fresh observation, not its retired draft") {
                draftHost.layoutSubtreeIfNeeded()
                return resourceField.currentEditor() == nil && resourceField.stringValue == "12"
            }
            model.values.numericControlsExpanded = true
            wait("disclosure reopened with the suspended desired-feature draft after reset") {
                draftHost.layoutSubtreeIfNeeded()
                return durableField.isEnabled && durableField.stringValue == "375%"
            }
            durableField.selectText(nil)
            let durableEditor = durableField.currentEditor() as! NSTextView
            try appendRunLog("World.cpp:1526 INFO| World::Begin() -> RoomOpening")
            wait("room transition while a desired feature was being edited") {
                model.status == "waiting" && !model.heroReady
            }
            try appendRunLog("World.cpp:1440 DBG| end of postLoadTask")
            wait("same observation after the room transition") { !model.busy && model.canMutate }
            draftHost.layoutSubtreeIfNeeded()
            check(durableField.currentEditor() === durableEditor && durableEditor.string == "375%",
                  "the native reset discarded or blurred the unrelated desired-feature draft")
            model.values.numericControlsExpanded = false
            wait("disclosure suspended the desired draft again before fixture teardown") {
                draftHost.layoutSubtreeIfNeeded()
                return !durableField.isEnabled && durableField.currentEditor() == nil
            }
            draftWindow.close()
            check(commands().dropFirst(beforeDraftResets).map { $0["command"] as? String } == ["status", "status"],
                  "the retired resource draft or the unrelated feature draft was committed")

            // Dropping stale observation fields does not drop the unknown
            // receipt for the already-issued operation in this OS lifetime.
            try FileManager.default.removeItem(at: statusCaptured)
            try FileManager.default.removeItem(at: releaseStatus)
            let beforeUnknown = commands().count
            try setFixtureError("hades.error.outcomeUnknown", code: "outcome_unknown")
            try modifyState { $0["holdRuntimeReply"] = "status" }
            model.refreshFromHost()
            wait("worker captured pre-reset unknown receipt") {
                FileManager.default.fileExists(atPath: statusCaptured.path)
            }
            try appendRunLog("App.cpp:1488 DBG| App.Reset Start")
            wait("native reset while the unknown receipt was in flight") { !model.heroReady && !model.resourcesReady }
            try setFixtureError(nil)
            try modifyState { $0["holdRuntimeReply"] = nil }
            try Data().write(to: releaseStatus)
            wait("late unknown receipt preserved the same process trust gate") {
                !model.busy && session.currentStatus.requiresTargetRestart
            }
            check(!model.generateFishing() && commands().count == beforeUnknown + 1,
                  "the native reset released uncertainty or replayed the old command")
            session.targetLifetimeChanged()  // The fixture moves to a proved new lifetime.
            model.hostTargetLifetimeChanged(observation: .init(isRunning: false, launchGeneration: 3))
            model.hostTargetLifetimeChanged(observation: fixtureTarget)
            model.refreshFromHost()
            wait("new target lifetime restored the model-control fixture") {
                !model.busy && model.canMutate && model.canMutateResources
            }
            // An explicit Disconnect's receipt is not authority to act on
            // an old Hero; it still has to finish the player's same-process detach.
            try FileManager.default.removeItem(at: statusCaptured)
            try FileManager.default.removeItem(at: releaseStatus)
            try modifyState { $0["holdRuntimeReply"] = "disconnect" }
            model.disconnectFromHost()
            wait("worker captured explicit disconnect") { FileManager.default.fileExists(atPath: statusCaptured.path) }
            try appendRunLog("World.cpp:1526 INFO| World::Begin() -> DeathArea")
            wait("native reset before the disconnect acknowledgment") { !model.heroReady && !model.resourcesReady }
            try modifyState { $0["holdRuntimeReply"] = nil }
            try Data().write(to: releaseStatus)
            wait("explicit disconnect reply completed") { !model.busy }
            check(!model.connected && model.status == "disconnected"
                  && model.settings.observedFeature(.gameSpeed) == .gameSpeed(
                    desired: 1, actual: 1, active: false, errorPresentation: nil, errorArguments: []
                  ),
                  "the native reset discarded the player's verified Disconnect or its reset acknowledgment: " +
                  "connected=\(model.connected), status=\(model.status), " +
                  "speed=\(String(describing: model.settings.observedFeature(.gameSpeed)))")
            model.refreshFromHost()
            wait("same-process stale status after disconnect") { model.hostActionsEnabled }
            check(model.connected && !model.canMutate && !model.canMutateResources,
                  "disconnect forgot the unfinished load")
            try appendRunLog("end of postLoadTask")
            wait("restore model-control fixture after disconnect") { !model.busy && model.canMutate }
            try setFixtureError("host.timeWarp.error.verifyFailed", code: "time_warp_verify_failed")
            model.refreshFromHost()
            wait("known Time Warp verification failure") { !model.busy && model.backendStatus.errorCode == "time_warp_verify_failed" }
            check(model.connected && model.canMutate, "a known verification failure discarded a trusted runtime")
            check(model.feedback?.tone == .warning && model.feedback?.text.key == "host.timeWarp.error.verifyFailed"
                  && model.currentIssues.map(\.id) == ["backend"],
                  "known runtime failure lost warning notice or current issue projection")
            let failureNotice = model.feedback!.id
            model.showFeedbackDetails(for: failureNotice)
            check(model.feedbackDetailsPresented && model.feedbackDetailsNoticeID == failureNotice, "notice details failed to open")
            model.closeFeedbackDetails()
            check(!model.feedbackDetailsPresented && model.feedback?.id == failureNotice && !model.currentIssues.isEmpty,
                  "closing details erased originating notice or issue")

            var speedState = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            var speedFeatures = speedState["features"] as! [String: Any]
            var speedProj = (speedFeatures["gameSpeed"] as? [String: Any]) ?? ["desired": 1.0]
            speedProj["errorPresentation"] = "host.timeWarp.error.setFailed"
            speedProj["errorArguments"] = ["7"]
            speedFeatures["gameSpeed"] = speedProj
            speedState["features"] = speedFeatures
            speedState["fixtureError"] = nil
            try JSONSerialization.data(withJSONObject: speedState).write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("speed failure becomes titled current issue") {
                !model.busy && model.backendStatus.error.isEmpty && model.currentIssues.map(\.id) == ["runtime.gameSpeed"]
            }
            check(model.currentIssues[0].title?.key == "hades.gameSpeed" && model.currentIssues[0].text.arguments == ["7"],
                  "speed failure lost Hades title or Host arguments")
            speedProj.removeValue(forKey: "errorPresentation")
            speedProj.removeValue(forKey: "errorArguments")
            speedFeatures["gameSpeed"] = speedProj
            speedState["features"] = speedFeatures
            try JSONSerialization.data(withJSONObject: speedState).write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("resolved issues retire details") { !model.busy && model.currentIssues.isEmpty && !model.feedbackDetailsPresented }

            model.applyBackendPayload([
                "connected": false, "heroReady": false, "pid": 42, "version": "38284",
                "status": "restart_required", "scene": "unknown",
                "recovery": ["outcome": "unknown", "method": "set_value", "pid": 42],
            ])
            check(model.currentIssues.map(\.id) == ["recovery"]
                  && model.currentIssues.first?.text.key == "hades.error.restartRequired"
                  && model.statusTitle.key == "hades.status.restartRequired"
                  && model.connectionDetailText == TrainerTextToken(key: "hades.status.detailWithPID", arguments: ["38284", "42"]),
                  "unknown recovery payload did not project restartRequired and version/PID detail")
            model.applyBackendPayload(["profiles": []])
            model.backendDidStop()
            check(model.recoveryText?.key == "hades.error.restartRequired" && model.currentIssues.map(\.id) == ["recovery"],
                  "sparse payload or backendDidStop dropped recovery issue")
            model.applyBackendPayload(["connected": false, "heroReady": false, "pid": 42,
                                       "recovery": ["outcome": "confirmed", "method": "add_trait", "pid": 42]])
            check(model.recoveryText?.key == "hades.error.commandResultConnectionLost",
                  "confirmed recovery did not map to commandResultConnectionLost")
            model.applyBackendPayload(["connected": false, "heroReady": false, "pid": 99, "version": "38284",
                                       "status": "disconnected", "recovery": NSNull()])
            check(model.recoveryText == nil && model.statusTitle.key == "hades.status.disconnected"
                  && model.connectionDetailText == TrainerTextToken(key: "hades.status.detailWithPID", arguments: ["38284", "99"]),
                  "explicit null / new PID did not clear recovery and restore disconnected status")
            for (scene, expectedKey) in [("house", "hades.status.house"), ("courtyard", "hades.status.courtyard"), ("run", "hades.status.run")] {
                model.applyBackendPayload(["connected": true, "heroReady": true, "pid": 99, "version": "38284", "status": "ready", "scene": scene])
                check(model.statusTitle.key == expectedKey, "unexpected ready statusTitle for \(scene)")
            }
            for (scene, expectedKey) in [("loading", "hades.status.loading"), ("main_menu", "hades.status.mainMenu")] {
                model.applyBackendPayload(["connected": true, "heroReady": false, "pid": 99, "version": "38284", "status": "waiting", "scene": scene])
                check(model.statusTitle.key == expectedKey, "unexpected waiting statusTitle for \(scene)")
            }
            model.hostTargetLifetimeChanged(observation: .init(isRunning: false, launchGeneration: 2))
            check(model.statusTitle.key == "hades.status.notRunning", "target exit did not update statusTitle to notRunning")
            model.applyBackendPayload(try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any])

            stopBackend()
            print("hades_model_controls_ok")
            return
        }

        // Passive Hero readback runs on its own ready run and watchdog, so the
        // owner/reset sequence of model_controls keeps its own budget.
        if journey == "hero_readback" {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            enableNativeAccessibility()
            model.values.numericControlsExpanded = true
            let draftWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 3000),
                                       styleMask: [.titled], backing: .buffered, defer: false)
            draftWindow.isReleasedWhenClosed = false
            draftWindow.appearance = NSAppearance(named: .darkAqua)
            let draftHost = NSHostingView(rootView: HadesView(model: model)
                .environmentObject(localization).trainerTheme(.standard))
            draftWindow.contentView = draftHost
            func textFields(in view: NSView) -> [NSTextField] {
                let current = (view as? NSTextField).map { [$0] } ?? []
                return current + view.subviews.flatMap { textFields(in: $0) }
            }
            func draftField(_ description: String, matching matches: (NSTextField) -> Bool) -> NSTextField {
                wait("native Hades draft field: " + description) {
                    draftHost.layoutSubtreeIfNeeded()
                    return textFields(in: draftHost).contains(where: matches)
                }
                return textFields(in: draftHost).first(where: matches)!
            }
            func typeDraft(_ text: String, in field: NSTextField) {
                field.selectText(nil)
                guard let editor = field.currentEditor() as? NSTextView else {
                    fatalError("native Hades draft field did not acquire its editor")
                }
                editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                check(editor.string == text, "the native Hades field did not receive the draft")
            }
            // The page shows the fixture's opening Hero before the sample changes it.
            _ = draftField("Money from the opening Hero") {
                $0.accessibilityLabel() == localization.string("hades.money") && $0.stringValue == "25"
            }

            // A new status sample for the same Hero changes the rendered readouts.
            // Incoming samples, including a genuine zero, never become writes.
            func heroWriteCount() -> Int {
                commands().filter {
                    ["set_value", "lock_vital", "lock_resource", "lock_rerolls"].contains($0["command"] as? String ?? "")
                }.count
            }
            func heroField(_ label: String) -> NSTextField? {
                draftHost.layoutSubtreeIfNeeded()
                return textFields(in: draftHost).first(where: { $0.accessibilityLabel() == label })
            }
            let moneyLabel = localization.string("hades.money")
            let rerollsLabel = localization.string("hades.rerolls")
            let healthLabel = localization.localized("host.input.currentValue", arguments: [localization.string("hades.health")])
            wait("idle before the passive Hero sample") { !model.busy && model.canMutate }
            let passiveHero = model.target!.heroId
            let passiveGeneration = model.runtimeOwnerGeneration
            let heroWritesBefore = heroWriteCount()
            let passiveReads = commands().count
            var restoredHeroState: [String: Any] = [:]
            try modifyState { state in
                for key in ["health", "money", "rerolls"] { restoredHeroState[key] = state[key] }
                state["health"] = 44
                state["money"] = 31
                state["rerolls"] = 0
            }
            model.refreshFromHost()
            wait("same-Hero status sample updated the native readouts") {
                !model.busy && heroField(moneyLabel)?.stringValue == "31"
                    && heroField(rerollsLabel)?.stringValue == "0" && heroField(healthLabel)?.stringValue == "44"
            }
            func onlyReads() -> Bool {
                tail(passiveReads).allSatisfy { ["status", "observe_status"].contains($0) }
            }
            let sameOwner = model.target?.heroId == passiveHero && model.runtimeOwnerGeneration == passiveGeneration
            let sampleFields: [[HadesHeroValue]] = [[.money], [.rerolls], [.health, .maxHealth]]
            let labeledSample = sampleFields.allSatisfy {
                model.values.source(for: $0, ready: model.heroReady) == TrainerValueReadback.sample
            }
            check(sameOwner && labeledSample, "a same-Hero sample changed owner or was not labeled as the current game sample")
            check(heroWriteCount() == heroWritesBefore && onlyReads(), "a passive Hero sample sent a write")
            print("hades_passive_hero_sample_ok")

            // The Hero retires while the game stays connected and no reset barrier
            // runs. The focused draft is dropped with its field, not committed.
            let retiringMoney = draftField("Money before retirement") {
                $0.accessibilityLabel() == moneyLabel && $0.stringValue == "31"
            }
            typeDraft("777", in: retiringMoney)
            let feedbackBeforeRetirement = model.feedback?.id
            try updateStateWithoutHero(health: 44)
            model.refreshFromHost()
            wait("connected Hero retirement cleared the focused Money draft") {
                guard !model.busy, model.connected, !model.heroReady, let field = heroField(moneyLabel) else { return false }
                return field.stringValue.isEmpty && field.currentEditor() == nil
                    && (draftWindow.firstResponder as? NSTextView)?.isFieldEditor != true
            }
            let retiredMoney = model.values.source(for: [.money], ready: model.heroReady)
            let retiredBlank = heroField(rerollsLabel)?.stringValue == "" && heroField(healthLabel)?.stringValue == ""
            check(model.runtimeOwnerGeneration == passiveGeneration && model.target == nil
                  && retiredMoney == TrainerValueReadback.unavailable && retiredBlank,
                  "a retired Hero kept a current readout, or the step used the owner reset barrier")
            try modifyState { state in
                state.merge(restoredHeroState) { _, saved in saved }
                state["heroId"] = nil
                state["heroReady"] = true
                state["target"] = ["heroId": passiveHero]
            }
            model.refreshFromHost()
            wait("returning Hero sample replaced the discarded Money draft") {
                guard !model.busy, model.canMutate, let field = heroField(moneyLabel) else { return false }
                let money = (restoredHeroState["money"] as? NSNumber).map { HadesModel.displayText($0.doubleValue) }
                return field.currentEditor() == nil && money != nil && field.stringValue == money
            }
            check(heroWriteCount() == heroWritesBefore && model.feedback?.id == feedbackBeforeRetirement && onlyReads(),
                  "a retired Hero's draft was committed, rejected or written")
            print("hades_retired_hero_discards_draft_ok")

            draftWindow.close()
            stopBackend()
            print("hades_hero_readback_ok")
            return
        }

        // Workbench actions start on their own ready run. Keep the native
        // owner/reset sequence above together, with a separate watchdog.
        if journey == "model_workbench" {
            // 2. Profiles, diagnostics, catalog search, and shortcut store.
            model.listProfiles()
            wait("list_profiles reply") { !model.busy && model.profileSection.entries.count == 1 }
            check(model.connected && model.values.health == 50 && model.profileSection.entries[0].id == "fixture" && model.profileSection.entries[0].name == "Fixture",
                  "profile inventory erased runtime state or failed decode")
            model.runDiagnostics()
            wait("diagnostics reply") { !model.busy && model.management.diagnostics.count == 1 }
            check(model.management.diagnostics[0].ok && model.connected, "diagnostics payload replaced runtime authority")
            model.saveProfile("Fixture")
            wait("save_profile reply") { !model.busy }
            model.loadProfile("Fixture")
            wait("load_profile reply") { !model.busy }
            check((commands().last { $0["command"] as? String == "load_profile" }?["params"] as? [String: Any])?["name"] as? String == "Fixture",
                  "feature profile lost its game-owned command/name")
            check(model.settings.observedFeature(.invincibility) == .boolean(true) && model.settings.observedFeature(.damageMultiplier) == .number(2),
                  "feature decoding failed")
            try modifyState { state in
                var features = state["features"] as! [String: Any]
                features["incomingDamageMultiplier"] = 0.5
                features["moneyMultiplier"] = 2
                features["resourceMultiplier"] = 100
                state["features"] = features
            }
            let passiveOffset = commands().count
            model.refreshFromHost()
            wait("read old factors without rewriting them") {
                !model.busy && model.settings.observedFeature(.resourceMultiplier) == .number(100)
            }
            func checkOldFactors() {
                for (feature, factor, text) in [
                    (HadesFeature.incomingDamageMultiplier, 0.5, "50"),
                    (.moneyMultiplier, 2, "200"), (.resourceMultiplier, 100, "10000"),
                ] {
                    check(model.settings.observedFeature(feature) == .number(factor)
                        && model.completeTextEdit(.feature(feature), text: text, changed: false, target: nil) {
                            _ in fatalError("unchanged factor editing rejected")
                        } == text, "reading the legacy factor rescaled it or changed its percent")
                }
            }
            checkOldFactors()
            model.saveProfile("Fixture")
            wait("save an unchanged factor profile") { !model.busy }
            checkOldFactors()
            try setConnection(false, heroReady: false)
            model.disconnectFromHost()
            wait("detach without writing feature settings") { !model.connected && model.hostActionsEnabled }
            try setConnection(true, heroReady: true)
            model.connectFromHost(reason: .manual)
            wait("reconnect and read original factors") { model.connected && model.hostActionsEnabled }
            checkOldFactors()
            check(tail(passiveOffset) == ["status", "save_profile", "disconnect", "connect"],
                  "reading, saving or reconnecting sent an extra write: " + tail(passiveOffset).joined(separator: ","))
            print("hades_passive_legacy_factors_ok")

            // A previously accepted edit is not a pending intent. A new
            // connection must observe both paired settings without replay.
            let acceptedStart = commands().count
            for (feature, toggle, expected) in [
                (HadesFeature.moneyMultiplier, HadesFeature.moneyMultiplierEnabled, 1.5),
                (.resourceMultiplier, .resourceMultiplierEnabled, 1.5),
            ] {
                let display = model.completeTextEdit(.feature(feature), text: "150%", changed: true, target: nil) {
                    _ in fatalError("valid Hades gain edit was rejected")
                }
                check(display == "150", "gain edit did not preserve the entered percentage")
                wait("gain factor acknowledged: " + feature.rawValue) {
                    !model.busy && model.settings.number(feature) == expected
                }
                model.setFeature(toggle, value: true)
                wait("paired gain switch acknowledged: " + toggle.rawValue) {
                    !model.busy && model.settings.isEnabled(toggle)
                }
            }
            let accepted = commands().dropFirst(acceptedStart)
            let expectedFeatureIDs = ["moneyMultiplier", "moneyMultiplierEnabled", "resourceMultiplier", "resourceMultiplierEnabled"]
            let acceptedParameters = accepted.compactMap { $0["params"] as? [String: Any] }
            check(tail(acceptedStart) == Array(repeating: "set_feature", count: 4)
                && acceptedParameters.compactMap { $0["feature"] as? String } == expectedFeatureIDs
                && acceptedParameters[0]["value"] as? Double == 1.5 && acceptedParameters[1]["value"] as? Bool == true
                && acceptedParameters[2]["value"] as? Double == 1.5 && acceptedParameters[3]["value"] as? Bool == true,
                  "the accepted gain settings did not use their own factor and paired switch")
            let reconnectStart = commands().count
            try setConnection(false, heroReady: false)
            model.disconnectFromHost()
            wait("detach after accepted gain settings") { !model.connected && model.hostActionsEnabled }
            try setConnection(true, heroReady: true)
            model.connectFromHost(reason: .manual)
            wait("reconnect observed accepted gain settings") {
                model.connected && model.hostActionsEnabled
                    && model.settings.observedFeature(.moneyMultiplier) == .number(1.5)
                    && model.settings.observedFeature(.resourceMultiplier) == .number(1.5)
                    && model.settings.isEnabled(.moneyMultiplierEnabled) && model.settings.isEnabled(.resourceMultiplierEnabled)
            }
            for feature in [HadesFeature.moneyMultiplier, .resourceMultiplier] {
                check(model.completeTextEdit(.feature(feature), text: "150", changed: false, target: nil) {
                    _ in fatalError("passive gain readback was rejected")
                } == "150", "reconnect did not display 150% from factor 1.5")
            }
            pump(0.05)
            check(tail(reconnectStart) == ["disconnect", "connect"], "reconnect replayed an accepted gain write")
            print("hades_accepted_gain_no_replay_ok")

            let ammoDuo = model.boons.catalog.first { $0.id == "AmmoBoltTrait" }!
            check(ammoDuo.sourceGroup(language: "en") == "Duo" && ammoDuo.matches("Zeus 闪电"),
                  "Duo group heading or bilingual search failed")
            let nativeTrait = HadesCurrentTrait(instanceId: "special:1", name: "GodModeTrait", rarity: "Common", level: 1,
                canEdit: false, canRemove: false, limitation: "specialOwner")
            check(model.workbenchDisplay.traitName(nativeTrait.name, catalog: model.boons.catalog, language: .en) == "Deus Ex Machina"
                  && model.workbenchDisplay.traitName(nativeTrait.name, catalog: model.boons.catalog, language: .zhCN) == "天外飞仙",
                  "special native effect lost official localized name")
            let unknownTrait = HadesCurrentTrait(instanceId: "special:2", name: "FixtureUnknownTrait", rarity: "Common", level: 1,
                canEdit: false, canRemove: false, limitation: "unknownTrait")
            check(model.workbenchDisplay.traitName(unknownTrait.name, catalog: model.boons.catalog, language: .en) == "Unrecognized Effect",
                  "unknown native ID leaked into effect label")

            defaults.set(1, forKey: "hades.shortcut.heal")
            var store = HadesShortcutStore(defaults: defaults)
            check(defaults.object(forKey: "hades.shortcut.heal") == nil, "retired Heal shortcut preference was not removed")
            let clash = store.chord(.infiniteHealth)
            check(store.set(.invincibility, chord: HotkeyChord(keyCode: clash.keyCode, modifiers: clash.modifiers, keyLabel: "different")) == .conflict(.infiniteHealth),
                  "physical shortcut conflict depended on display label")
            let custom = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.controlModifier | HotkeyChord.commandModifier, keyLabel: "F3")
            check(store.set(.invincibility, chord: custom) == .applied && HadesShortcutStore(defaults: defaults).chord(.invincibility) == custom,
                  "shortcut override failed")
            let panic = TrainerHotkeyLayout.disableAllChord
            check(store.chord(.disableAll) == panic && store.set(.disableAll, chord: custom) == .conflict(.disableAll) && store.set(.disableAll, chord: panic) == .applied,
                  "Disable All panic chord reservation failed")
            let altPanic = HotkeyChord(keyCode: 51, modifiers: panic.modifiers, keyLabel: "Backspace")
            check(store.set(.infiniteHealth, chord: altPanic) == .conflict(.disableAll), "display-label change bypassed panic chord")
            let saved = InMemoryDefaults()
            saved.set(HotkeyChord(keyCode: 98, modifiers: HotkeyChord.commandModifier, keyLabel: "F4").payload, forKey: "hades.shortcut.disableAll")
            saved.set(altPanic.payload, forKey: "hades.shortcut.infiniteHealth")
            saved.set(custom.payload, forKey: "hades.shortcut.invincibility")
            let reloaded = HadesShortcutStore(defaults: saved)
            check(reloaded.chord(.disableAll) == panic && reloaded.chord(.invincibility) == custom
                  && reloaded.chord(.infiniteHealth) == HadesShortcutAction.infiniteHealth.defaultChord
                  && saved.object(forKey: "hades.shortcut.disableAll") == nil && saved.object(forKey: "hades.shortcut.infiniteHealth") == nil,
                  "reloaded Hades I panic/override rules regressed")
            let identities = HadesWorkbenchCatalog.orderedShortcutActions.map { TrainerHotkeyLayout.identity(reloaded.chord($0)) }
            check(Set(identities).count == identities.count, "reloaded Hades I shortcuts collide")
            store.reset()
            check(HadesShortcutStore(defaults: defaults).chord(.invincibility) == HadesShortcutAction.invincibility.defaultChord,
                  "shortcut reset failed")

            // 3. Management context, per-action gates, and post-shutdown lifetime isolation.
            let menuSession = TrainerBackendSession(client: BackendClient(
                process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1)))
            let menuContext = TrainerGameContext<HadesGameModule>(
                session: menuSession,
                backendScriptURL: folder.appendingPathComponent("worker.py"),
                logSink: TrainerLogSink(url: folder.appendingPathComponent("menu.log")),
                targetMonitor: TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) })
            ) {
                HadesModel(services: $0, defaults: InMemoryDefaults())
            }
            let menuModel = menuContext.model
            wait("menu context backend startup") { menuModel.backendAvailable && !menuModel.busy && !menuContext.saveManager.busy }
            let menuCatalog = menuContext.resolvedManagementCatalog(localization: localization)!
            check(menuCatalog.additionalMaintenance.isEmpty && menuCatalog.saveEditor != nil && menuCatalog.saveManagement != nil,
                  "Hades Host-resolved app menu omitted Save Editor or Save Management")
            check(menuContext.managementGroups(localization: localization).flatMap(\.actions).map(\.id) == menuCatalog.groups.flatMap(\.actions).map(\.id),
                  "Hades App menu actions diverged from Management groups")
            menuCatalog.profiles?.perform()
            wait("profile menu routed") { !menuModel.busy && menuModel.profileSection.isPresented && commands().last?["command"] as? String == "list_profiles" }
            menuModel.profileSection.isPresented = false
            menuCatalog.diagnostics?.perform()
            wait("diagnostics menu routed") { !menuModel.busy && menuModel.management.diagnosticsPresented && commands().last?["command"] as? String == "diagnostics" }
            menuModel.management.diagnosticsPresented = false
            var editorOpens = 0
            let docCatalog = HadesManagementCatalog.make(model: model, localization: localization, openSaveEditor: { editorOpens += 1 })
                .resolvingHostDefaults(localization: localization, diagnostics: model.diagnosticsService, saveManagement: menuCatalog.saveManagement)
            docCatalog.saveEditor?.perform()
            check(editorOpens == 1, "Hades Save Editor action lost callback")
            model.saveProfile("Closing while saving")
            wait("slow profile save in flight") { model.busy }
            check(docCatalog.saveEditor?.isEnabled == true && docCatalog.saveManagement?.isEnabled == true
                  && docCatalog.shortcuts?.isEnabled == true && docCatalog.log?.isEnabled == true
                  && docCatalog.refresh?.isEnabled == false && docCatalog.profiles?.isEnabled == false
                  && docCatalog.diagnostics?.isEnabled == false && docCatalog.disableAll?.isEnabled == false
                  && !model.canAcceptRuntimeAction,
                  "per-action gates misclassified in-flight request")
            wait("slow profile save reply") { !model.busy && model.profileSection.entries.contains { $0.name == "Closing while saving" } }
            model.deleteProfile("Closing while saving")
            wait("gate fixture profile removed") { !model.busy && model.profileSection.entries.map(\.name) == ["Fixture"] }
            menuSession.stop()
            model.profileSection.isPresented = false; model.management.diagnosticsPresented = false
            menuModel.profileSection.isPresented = false; menuModel.management.diagnosticsPresented = false
            let afterShutdown = commands().count
            wait("captured Hades commands disabled after backend shutdown") {
                menuCatalog.refresh?.isEnabled == false && menuCatalog.profiles?.isEnabled == false && menuCatalog.diagnostics?.isEnabled == false
            }
            menuCatalog.refresh?.perform(); menuCatalog.profiles?.perform(); menuCatalog.diagnostics?.perform(); pump()
            check(commands().count == afterShutdown && !menuModel.profileSection.isPresented && !menuModel.management.diagnosticsPresented,
                  "captured Hades commands crossed retired backend lifetime")

            // 4. Workbench sections, shortcut catalog order/search, rarity, speed, locks, spawn queue.
            check(HadesWorkbenchSection.visible == [.values, .common, .boons, .resources, .rooms, .management],
                  "workbench order lost native rooms panel")
            check(HadesWorkbenchCatalog.orderedShortcutActions == [.invincibility, .infiniteHealth, .infiniteMoney,
                .infiniteRerolls, .fullGodGauge, .infiniteAmmo, .forceEnableRerolls, .autoFishing, .freezeTightDeadline,
                .decreaseGameSpeed, .increaseGameSpeed,
                .boonRarityEnabled, .openSellTraits,
                .moneyMultiplierEnabled, .resourceMultiplierEnabled, .generateFishing, .applyWorldExit,
                .applyWorldOccurrence, .generateChamberObject, .generateChaosGate, .spawnOlympian, .spawnPickup,
                .spawnSpecial, .disableAll],
                  "shortcut order drifted from visible workbench")
            check(HadesShortcutAction.spawnOlympian.defaultChord.displayText == "⌃⌥A"
                  && HadesShortcutAction.spawnPickup.defaultChord.displayText == "⌃⌥S"
                  && HadesShortcutAction.spawnSpecial.defaultChord.displayText == "⌃⌥D",
                  "Generate row shortcuts drifted")
            func searchFunctions(_ query: String) -> [HadesWorkbenchEntry] {
                HadesWorkbenchCatalog.matches(query, resources: model.workbenchDisplay.resources, worldTerms: model.workbenchDisplay.worldTerms) { key in
                    TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                }
            }
            check(searchFunctions("profile").contains { $0.section == .management && $0.id == "hades.manage.profiles" }
                  && searchFunctions("disable").contains { $0.id == "shortcut.disableAll" }
                  && searchFunctions("无敌").contains { $0.id == "shortcut.invincibility" }
                  && searchFunctions("自动钓鱼").contains { $0.id == "shortcut.autoFishing" && $0.section == .common }
                  && searchFunctions("Tight Deadline").contains { $0.id == "shortcut.freezeTightDeadline" && $0.section == .common }
                  && searchFunctions("gem").contains { $0.section == .resources && $0.resource != nil }
                  && searchFunctions("稀有度").contains { $0.id == "shortcut.boonRarityEnabled" && $0.section == .boons }
                  && searchFunctions("damage").contains { $0.requiresExpandedMetrics && $0.section == .values }
                  && searchFunctions("fishing").contains { $0.section == .resources }
                  && searchFunctions("出口").contains { $0.section == .rooms }
                  && searchFunctions("角色奖励").contains { $0.id == "shortcut.spawnSpecial" && $0.section == .rooms }
                  && searchFunctions("standard drops").contains { $0.id == "hades.spawn.pickupRewards" && $0.section == .rooms }
                  && searchFunctions("存档编辑器").contains { $0.id == "hades.saveEditor.title" },
                  "bilingual Hades workbench discovery missing entries")
            for query in ["获取所选奖励", "Acquire Chaos Pair", "指定祝福"] {
                let actions = searchFunctions(query).filter { $0.section == .boons }
                check(actions.contains { $0.shortcut == nil }, "lost a targeted boon search destination: " + query)
                check(actions.allSatisfy { $0.shortcut == nil }, "targeted boon search advertised a retired shortcut")
            }
            let dynamicResources = [
                HadesResourceDefinition(id: "z-elixir", names: ["en": "Élixir", "zh-CN": "药水"]),
                HadesResourceDefinition(id: "a-elixir", names: ["en": "Elixir", "zh-CN": "药水"]),
            ]
            let dynamicWorld = ["z-door": ["en": "Exit", "zh-CN": "出口"], "a-door": ["en": "Exit", "zh-CN": "出口"]]
            check(HadesWorkbenchCatalog.matches("ELIXIR 药水", resources: dynamicResources, worldTerms: dynamicWorld) { _ in [] }.map(\.id) == ["resource.z-elixir", "resource.a-elixir"]
                  && HadesWorkbenchCatalog.matches("EXIT 出口", resources: dynamicResources, worldTerms: dynamicWorld) { _ in [] }.map(\.id) == ["world.a-door", "world.z-door"],
                  "dynamic resource/world search lost diacritics or order")
            model.workbenchSearch = "Speed"
            model.values.numericControlsExpanded = false
            HadesGameModule.workbenchSections(model: model).first { $0.id == HadesWorkbenchSection.values.id }?.onSelect?()
            check(model.values.numericControlsExpanded && model.workbenchSearch.isEmpty, "selecting Values did not expand metrics or clear search")
            if let searchCatalog = HadesGameModule.workbenchSearch(model: model) {
                model.workbenchSearch = "Life"
                model.values.numericControlsExpanded = false
                searchCatalog.search("Life", localization).first { $0.sectionID == HadesWorkbenchSection.values.id }?.onNavigate()
                check(model.values.numericControlsExpanded && model.workbenchSearch.isEmpty, "navigating Values search did not expand metrics")
            }

            // Boon rarity, game speed, target loss/replacement, vital/money/reroll/resource locks.
            let beforeBoon = commands().filter { $0["command"] as? String == "set_boon_rarity" }.count
            model.performShortcut(HadesShortcutAction.boonRarityEnabled.rawValue)
            wait("boonRarityEnabled shortcut") { !model.busy && model.settings.isEnabled(.boonRarityEnabled) }
            model.setBoonRarityTarget("Epic")
            wait("boonRarityTarget Epic") { !model.busy && model.settings.boonRarityTarget == "Epic" }
            model.setBoonRarity(target: "Epic", forceLegendary: true, forceDuo: true)
            wait("forceLegendary/Duo observed") { !model.busy && model.settings.boonForceLegendary && model.settings.boonForceDuo }
            try modifyState {
                $0["slowBoonRarity"] = true
            }
            model.setBoonForceLegendary(false)
            model.setBoonForceDuo(false)
            wait("rapid consecutive boon rarity toggles settled") {
                !model.busy && !model.settings.boonForceLegendary && !model.settings.boonForceDuo
                    && commands().filter { $0["command"] as? String == "set_boon_rarity" }.count >= beforeBoon + 4
            }
            try modifyState {
                $0["slowBoonRarity"] = false
            }

            let speedBefore = model.settings.number(.gameSpeed)
            model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
            wait("increaseGameSpeed shortcut") { !model.busy && abs(model.settings.number(.gameSpeed) - min(10.0, speedBefore + 0.1)) < 0.0001 }
            let retainedSpeed = model.settings.number(.gameSpeed)
            model.hostTargetLifetimeChanged(observation: .init(isRunning: false, launchGeneration: 1, processIdentifier: nil))
            check(!model.connected && !model.heroReady && model.settings.boonRarityTarget == "Epic"
                  && abs(model.settings.number(.gameSpeed) - retainedSpeed) < 0.0001
                  && model.settings.observedFeature(.gameSpeed)?.actualNumber == nil,
                  "target loss erased desired state or kept speed observation")
            model.hostTargetLifetimeChanged(observation: .init(isRunning: true, launchGeneration: 2, processIdentifier: 42))
            model.refreshFromHost()
            wait("status after target replacement") { model.connected && !model.busy && model.settings.boonRarityTarget == "Epic" }

            model.lockHealth(true)
            wait("lockHealth") { !model.busy && model.values.healthLocked }
            model.setValue("health", value: 42, target: model.target)
            wait("health edit while locked") { !model.busy && model.values.health == 42 && model.values.healthLocked }
            model.lockHealth(false)
            wait("unlockHealth") { !model.busy && !model.values.healthLocked }
            model.lockMoney(true)
            wait("lockMoney") { !model.busy && model.values.moneyLocked }
            model.lockMoney(false)
            wait("unlockMoney") { !model.busy && !model.values.moneyLocked }
            model.lockRerolls(true)
            wait("lockRerolls") { !model.busy && model.values.rerollsLocked }
            model.lockRerolls(false)
            wait("unlockRerolls") { !model.busy && !model.values.rerollsLocked }

            // 5. Feature presentation phases & Hero-less resourceMultiplier vs moneyMultiplier owner split.
            func phase(_ feature: HadesFeature) -> TrainerFeaturePhase { model.featurePresentation(feature).phase }
            check(phase(.infiniteHealth) == .off, "disabled feature did not read as off")
            try modifyState {
                $0["activeFeatures"] = [String: Bool]()
                $0["dormantFeatures"] = [String: Bool]()
                $0["slowFeature"] = true
            }
            model.setFeature(.infiniteHealth, value: true)
            check(model.busy && phase(.infiniteHealth) == .pending, "in-flight feature did not read as pending")
            wait("pending feature mismatch") { !model.busy && phase(.infiniteHealth) == .mismatch }
            try modifyState {
                $0["activeFeatures"] = ["infiniteHealth": true]
                $0["slowFeature"] = false
            }
            model.refreshFromHost()
            wait("active feature phase") { !model.busy && phase(.infiniteHealth) == .active }
            try modifyState {
                $0["activeFeatures"] = [String: Bool]()
                $0["dormantFeatures"] = ["infiniteHealth": true]
            }
            model.refreshFromHost()
            wait("waiting feature phase") { !model.busy && phase(.infiniteHealth) == .waiting }
            model.setFeature(.infiniteHealth, value: false)
            wait("off feature phase") { !model.busy && !model.settings.isEnabled(.infiniteHealth) }
            do {
                let liveSnapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
                defer { model.applyBackendPayload(liveSnapshot) }
                var ownerState = liveSnapshot
                ownerState["features"] = ["resourceMultiplierEnabled": true, "moneyMultiplierEnabled": true]
                ownerState["activeFeatures"] = [String: Bool]()
                ownerState["dormantFeatures"] = [String: Bool]()
                ownerState["heroReady"] = false
                ownerState["resourcesReady"] = true
                ownerState.removeValue(forKey: "target")
                model.applyBackendPayload(ownerState)
                check(phase(.resourceMultiplierEnabled) == .mismatch
                      && model.featureHotkeyFeedback(.resourceMultiplierEnabled, targetEnabled: true) == .unconfirmed
                      && model.featurePresentation(.resourceMultiplier).canActivate
                      && phase(.moneyMultiplierEnabled) == .waiting
                      && model.featureHotkeyFeedback(.moneyMultiplierEnabled, targetEnabled: true) == .deferred,
                      "Hero-less loaded save broke resource vs Hero multiplier ownership")
                ownerState["heroReady"] = true
                ownerState["resourcesReady"] = false
                ownerState["target"] = liveSnapshot["target"]
                model.applyBackendPayload(ownerState)
                check(phase(.resourceMultiplierEnabled) == .waiting
                      && model.featureHotkeyFeedback(.resourceMultiplierEnabled, targetEnabled: true) == .deferred
                      && !model.featurePresentation(.resourceMultiplier).canActivate
                      && phase(.moneyMultiplierEnabled) == .mismatch
                      && model.featureHotkeyFeedback(.moneyMultiplierEnabled, targetEnabled: true) == .unconfirmed,
                      "Hero without save broke resource vs Hero multiplier ownership")
            }

            // 6. World stale room refusal, repeatable spawn queue FIFO, fishing/chaos chance validation, completeTextEdit.
            let beforeStaleRoom = commands().count
            model.worldAction(.spawnReward("ZeusUpgrade"), roomID: "old:room", operation: "hades.spawnReward")
            pump()
            check(commands().count == beforeStaleRoom && model.feedback?.text.key == "hades.error.staleRoom"
                  && model.feedback?.tone == .warning && !model.currentIssues.contains { $0.text.key == "hades.error.staleRoom" },
                  "old-room intent crossed backend or became retained issue")
            model.worldAction(.spawnReward("ZeusUpgrade"), roomID: "run:room:1", operation: "hades.spawnReward")
            wait("current room spawn_reward") { !model.busy && commands().contains { $0["command"] as? String == "spawn_reward" } }
            model.performShortcut(HadesShortcutAction.generateFishing.rawValue)
            wait("generateFishing shortcut") { !model.busy && commands().contains { $0["command"] as? String == "generate_fishing" } }

            model.boons.selectedExactTrait = "AmmoBoltTrait"
            model.boons.activateAcquisition(.exact)
            var queueState = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            queueState["slowSpawn"] = true
            queueState["slowFeature"] = true
            try JSONSerialization.data(withJSONObject: queueState).write(to: stateURL, options: .atomic)
            let beforeQSpawns = commands().filter { $0["command"] as? String == "spawn_reward" }.count
            let beforeQTraits = commands().filter { $0["command"] as? String == "add_trait" }.count
            var qResults: [Bool] = []
            check(model.spawnReward("ZeusUpgrade", in: .olympian, completion: { qResults.append($0) })
                  && model.canSpawnReward && model.canAcquireExactTrait
                  && !model.canAcceptRuntimeAction && !model.hostActionsEnabled
                  && !model.generateFishing() && !model.generateChaosGate()
                  && model.acquireSelectedTrait(completion: { qResults.append($0) }),
                  "repeatable spawn queue / exclusive lock state incorrect")
            wait("repeatable queue completed") {
                !model.busy && qResults == [true, true]
                    && commands().filter { $0["command"] as? String == "spawn_reward" }.count == beforeQSpawns + 1
                    && commands().filter { $0["command"] as? String == "add_trait" }.count == beforeQTraits + 1
            }
            model.setFeature(.invincibility, value: !model.settings.isEnabled(.invincibility))
            check(!model.canAcceptRuntimeAction && !model.canSpawnReward && !model.canAcquireExactTrait,
                  "non-repeatable request left repeatable queue open")
            wait("non-repeatable settled") { !model.busy && model.canSpawnReward }
            try modifyState {
                $0["slowSpawn"] = false
                $0["slowFeature"] = false
            }

            // completeTextEdit: hero target capture, staleHero, resource survival across hero loss, invalid values.
            let liveHero = model.target!
            let beforeVal = commands().filter { $0["command"] as? String == "set_value" }.count
            _ = model.completeTextEdit(.value(.money), text: "77", changed: true, target: liveHero,
                                       runtimeOwnerGeneration: model.runtimeOwnerGeneration) { _ in }
            wait("set money via completeTextEdit") { !model.busy && model.values.money == 77 && commands().filter { $0["command"] as? String == "set_value" }.count == beforeVal + 1 }
            let beforeInvalidDash = commands().count
            check(model.completeTextEdit(.feature(.dashBonus), text: "1.5", changed: true, target: nil) { _ in } == "0"
                  && model.completeTextEdit(.feature(.damageMultiplier), text: "nan", changed: true, target: nil) { _ in } == "200"
                  && model.completeTextEdit(.fishingChance, text: "101", changed: true, target: nil) { _ in } == ""
                  && commands().count == beforeInvalidDash,
                  "invalid dash/multiplier/fishing chance crossed backend")
            var multiplierRejection: TrainerTextToken?
            check(model.completeTextEdit(.feature(.damageMultiplier), text: "2×", changed: true, target: nil) {
                multiplierRejection = $0
            } == "200" && multiplierRejection?.key == "host.percent.legacyFactor"
                  && multiplierRejection?.arguments == ["200"] && commands().count == beforeInvalidDash,
                  "legacy factor must suggest a percent without writing")
            check(model.completeTextEdit(.feature(.damageMultiplier), text: "200%", changed: true, target: nil) { _ in } == "200"
                  && commands().count == beforeInvalidDash, "equivalent percentage submitted another write")
            for (input, encoded) in [("150%", 1.5), ("200", 2.0)] {
                let before = commands().count
                _ = model.completeTextEdit(.feature(.damageMultiplier), text: input, changed: true, target: nil) { _ in }
                wait("completed percent updates the legacy factor") {
                    !model.busy && model.settings.number(.damageMultiplier) == encoded
                        && commands().count == before + 1
                }
                let params = commands().last?["params"] as? [String: Any]
                check(commands().last?["command"] as? String == "set_feature"
                    && params?["feature"] as? String == "damageMultiplier" && params?["value"] as? Double == encoded,
                    "Hades I percent changed the request shape or factor encoding")
            }
            // Reset changes just one numeric factor, not its gain toggle or default preset.
            let gains: [(HadesFeature, HadesFeature, Bool)] = [
                (.moneyMultiplier, .moneyMultiplierEnabled, true),
                (.resourceMultiplier, .resourceMultiplierEnabled, false),
            ]
            for (value, toggle, enabled) in gains {
                check(value.neutralValue == 2, "the gain default preset is not 200%")
                if model.settings.isEnabled(toggle) != enabled {
                    model.setFeature(toggle, value: enabled)
                    wait("fixture gain toggle") { !model.busy && model.settings.isEnabled(toggle) == enabled }
                }
                _ = model.completeTextEdit(.feature(value), text: "250%", changed: true, target: nil) { _ in }
                wait("fixture gain factor") { !model.busy && model.settings.number(value) == 2.5 }
            }
            for value in [HadesFeature.damageMultiplier, .moneyMultiplier, .resourceMultiplier] {
                let before = commands().count
                let editing = model.workbenchMultiplierReset(value, editing: true, localization: localization)!
                check(!editing.enabled, "restoration may not overtake a focused draft")
                editing.action()
                let reset = model.workbenchMultiplierReset(value, editing: false, localization: localization)!
                check(reset.enabled && commands().count == before, "a display or rejected reset wrote unexpectedly")
                reset.action()
                reset.action()
                wait("restore only the numeric factor at 100%") { !model.busy && model.settings.number(value) == 1 }
                reset.action()
                let attempts = commands().dropFirst(before)
                let params = attempts.first?["params"] as? [String: Any]
                check(attempts.count == 1 && attempts.first?["command"] as? String == "set_feature"
                      && params?["feature"] as? String == value.rawValue && params?["value"] as? Double == 1
                      && gains.allSatisfy { model.settings.isEnabled($0.1) == $0.2 }
                      && model.workbenchMultiplierReset(value, editing: false, localization: localization)?.enabled == false,
                      "restoration submitted another write, changed a gain toggle or targeted the wrong field")
            }
            _ = model.completeTextEdit(.fishingChance, text: "37.5", changed: true, target: nil) { _ in }
            wait("fishingChance 37.5") { !model.busy && model.rooms.fishingChance == 37.5 }
            model.setFishingChance(nil)
            wait("fishingChance nil reset") { !model.busy && model.rooms.fishingChance == nil }

            let beforeHeroLossRes = commands().filter { $0["command"] as? String == "set_resource" }.count
            try updateStateWithoutHero(health: model.values.health ?? 50)
            model.refreshFromHost()
            wait("no-hero resourcesReady observed") { !model.busy && !model.heroReady && model.canMutateResources }
            _ = model.completeTextEdit(.resource("Gems"), text: "42", changed: true, target: nil,
                                       runtimeOwnerGeneration: model.runtimeOwnerGeneration) { _ in }
            wait("resource edit succeeds without Hero") { !model.busy && model.balances.resources["Gems"] == 42 }
            check(commands().filter { $0["command"] as? String == "set_resource" }.count == beforeHeroLossRes + 1,
                  "resource edit dropped without Hero")
            let beforeStale = commands().filter { $0["command"] as? String == "set_value" }.count
            check(model.completeTextEdit(.value(.health), text: "80", changed: true, target: liveHero,
                                         runtimeOwnerGeneration: model.runtimeOwnerGeneration) { _ in } == ""
                  && commands().filter { $0["command"] as? String == "set_value" }.count == beforeStale
                  && model.feedback?.text.key == "hades.error.staleHero",
                  "stale Hero value edit did not fail cleanly")
            try updateState(hero: liveHero.heroId, health: 42)
            model.refreshFromHost()
            wait("hero restored after stale check") { !model.busy && model.heroReady }

            // Temporary trait uses, openSellTraits, House/Courtyard warnings vs Keepsake/Companion persistence.
            var traitState = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
            traitState["canOpenSellTraits"] = true
            traitState["traits"] = [[
                "instanceId": "effect:temporary:1", "name": "TemporaryImprovedWeaponTrait",
                "rarity": "Common", "level": 1, "canEdit": true, "canRemove": true, "limitation": "",
                "remainingUses": 3, "canSetUses": true, "canExpire": true,
            ]]
            try JSONSerialization.data(withJSONObject: traitState).write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("temporary trait observed") { !model.busy && model.boons.traits.first?.remainingUses == 3 && model.canOpenSellTraitsAction }
            model.setTraitUses(model.boons.traits[0], uses: 6, target: model.target)
            wait("set_trait_uses observed") { !model.busy && model.boons.traits.first?.remainingUses == 6 }
            let beforePurge = commands().filter { $0["command"] as? String == "open_sell_traits" }.count
            model.performShortcut(HadesShortcutAction.openSellTraits.rawValue)
            wait("open_sell_traits shortcut") {
                !model.busy && commands().filter { $0["command"] as? String == "open_sell_traits" }.count == beforePurge + 1
            }

            let preHouseData = try Data(contentsOf: stateURL)
            var houseState = try JSONSerialization.jsonObject(with: preHouseData) as! [String: Any]
            houseState["scene"] = "house"
            houseState["roomName"] = "DeathArea"
            houseState["world"] = NSNull()
            try JSONSerialization.data(withJSONObject: houseState).write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("House scene observed without world") { !model.busy && model.scene == "house" && model.rooms.world == nil && model.canSpawnReward }
            model.setValue("health", value: 42, target: model.target)
            wait("House Hero health edit warning") { !model.busy && model.feedback?.text.key == "hades.warning.runOwnedReset" }
            check(model.spawnReward(model.rooms.rewards(in: .olympian).first!.id, in: .olympian), "House spawn did not dispatch")
            wait("House reward spawn warning") { !model.busy && model.feedback?.text.key == "hades.warning.spawnedRewardReset" }
            if let noticeID = model.feedback?.id { model.dismissFeedback(noticeID) }
            try modifyState {
                $0["traits"] = [
                    ["instanceId": "keepsake:ReincarnationTrait:1", "name": "ReincarnationTrait",
                     "rarity": "Common", "level": 1, "canEdit": true, "canRemove": true, "limitation": ""],
                    ["instanceId": "companion:FuryAssistTrait:1", "name": "FuryAssistTrait",
                     "rarity": "Common", "level": 1, "canEdit": true, "canRemove": true, "limitation": ""],
                ]
            }
            model.refreshFromHost()
            wait("persistent equipment in House") { !model.busy && model.boons.traits.count == 2 }
            for eq in model.boons.traits {
                let beforeEq = commands().filter { $0["command"] as? String == "update_trait" }.count
                model.updateTrait(eq, rarity: "Common", level: 1, target: model.target)
                wait("equipment update without reset warning") {
                    !model.busy && commands().filter { $0["command"] as? String == "update_trait" }.count == beforeEq + 1
                        && model.feedback?.text.key != "hades.warning.runOwnedReset"
                }
            }
            try preHouseData.write(to: stateURL, options: .atomic)
            model.refreshFromHost()
            wait("restored run state after House") { !model.busy && model.rooms.world != nil }

            // No-hero one-shot shortcuts refuse without crossing backend.
            try setConnection(false, heroReady: false)
            model.refreshFromHost()
            wait("no-hero disconnected for shortcut gating") { !model.busy && !model.connected && !model.heroReady }
            let beforeNoHeroShot = commands().count
            for action in [HadesShortcutAction.generateFishing, .applyWorldExit, .applyWorldOccurrence,
                           .generateChamberObject, .generateChaosGate, .spawnOlympian, .spawnPickup, .spawnSpecial] {
                if let fid = model.feedback?.id { model.dismissFeedback(fid) }
                model.performShortcut(action.rawValue); pump(0.01)
                check(model.feedback?.text.key == "hades.error.notConnected" && model.feedback?.tone == .warning,
                      "shortcut \(action.rawValue) did not explain the detached destination")
            }
            check(commands().count == beforeNoHeroShot, "no-hero shortcuts escaped backend gating")

            // backendWillRestart & prepareForTermination PID-mismatch guard.
            try setConnection(true, heroReady: true)
            model.backendWillRestart()
            check(model.feedback == nil, "backendWillRestart did not clear notice")
            let termSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1)))
            let termLog = TrainerLogSink(url: folder.appendingPathComponent("term.log"))
            let termServices = TrainerModuleServices(
                descriptor: HadesGameModule.descriptor,
                session: termSession,
                logSink: termLog,
                targetObservation: TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 42)
            )
            let termModel = HadesModel(services: termServices, defaults: InMemoryDefaults(), hotkeyFeedback: { _ in })
            try termSession.start(
                descriptor: HadesGameModule.descriptor,
                backendScriptURL: folder.appendingPathComponent("worker.py"),
                applyPayload: { [weak termModel] in termModel?.applyBackendPayload($0) },
                resetGameState: { [weak termModel] in termModel?.backendDidStop() },
                log: { termLog.append($0) },
                backendLog: { termLog.append($0, source: "BACKEND") }
            )
            termModel.backendDidStart()
            wait("termination guard model ready") { termModel.connected && !termModel.busy }
            termModel.beginTerminationFromHost()
            termServices.targetObservation = TrainerTargetObservation(isRunning: true, launchGeneration: 2, processIdentifier: 999)
            var term1 = false, term2 = false
            let disableBeforeMismatch = commands().filter { $0["command"] as? String == "disable_all" }.count
            termModel.prepareForTermination { termSession.stop(); term1 = true }
            termModel.prepareForTermination { term2 = true }
            wait("re-entrant prepareForTermination completed") { term1 && term2 }
            check(commands().filter { $0["command"] as? String == "disable_all" }.count == disableBeforeMismatch,
                  "prepareForTermination sent disable_all to a mismatched PID")

            stopBackend()
            print("hades_model_workbench_ok")
            return
        }

        // journey == "save_editor"
        let precisionCases: [Double] = [0, -0.0, 25, 1.2345678901234567, 123.45678901234567,
                                       .leastNonzeroMagnitude, .leastNormalMagnitude, .greatestFiniteMagnitude]
        for number in precisionCases {
            let text = HadesSaveValue.number(number).scalarText!
            check(Double(text)?.bitPattern == number.bitPattern, "Save Editor numeric text lost precision: " + text)
        }
        check(HadesSaveValue.number(25).scalarText == "25", "integer text lost compact form")
        let negativeZeroWire = HadesSaveValue.number(-0.0).object
        check(negativeZeroWire["encoding"] as? String == "ieee754" && negativeZeroWire["value"] as? String == "0000000000000080",
              "Save Editor encoding lost negative-zero sign")
        check(HadesSaveValue.inputJSON(#"{"luaType":"table","arraySize":0,"hashSize":1,"entries":[{"key":{"luaType":"string","value":"zero"},"value":{"luaType":"number","value":-0.0}}]}"#)
              == .table(arraySize: 0, hashSize: 1, entries: [.init(key: .string("zero"), value: .number(-0.0))]),
              "typed numeric input lost nested negative zero")
        check(HadesGameModule.managedBackupEditor != nil, "verified backups missing Hades editor factory")

        let editor = model.makeSaveEditorModel()
        editor.open(language: .en)
        wait("save_editor opened") { editor.workspaceID != nil && !editor.busy && !editor.queryLoading && !editor.rows.isEmpty }
        check(editor.source?.kind == "currentFile" && editor.source?.relativePath == "Profile1.sav", "editor did not pin Profile1.sav")
        let profile1 = editor.sources.first { $0.relativePath == "Profile1.sav" }!
        let profile2 = editor.sources.first { $0.relativePath == "Profile2.sav" }!
        let firstWorkspace = editor.workspaceID
        editor.requestSourceChange(profile2.id)
        wait("read Profile2") { !editor.busy && !editor.queryLoading && editor.source?.relativePath == "Profile2.sav" && editor.workspaceID != firstWorkspace }
        editor.requestSourceChange(profile1.id)
        wait("read Profile1") { !editor.busy && !editor.queryLoading && editor.source?.relativePath == "Profile1.sav" }
        let pinnedWorkspace = editor.workspaceID
        let pinnedSHA = editor.sourceSHA256
        var saveState = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
        saveState["activeSave"] = "Profile2.sav"
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        editor.refreshInventory()
        wait("inventory refresh preserves pinned workspace") { !editor.busy }
        check(editor.workspaceID == pinnedWorkspace && editor.sourceSHA256 == pinnedSHA && editor.source?.relativePath == "Profile1.sav",
              "active profile switch redirected pinned document")

        editor.selectDomain(.statistics)
        wait("statistics row loaded") { !editor.queryLoading && editor.rows.first?.id == "entry:statistics" }
        let beforeStatsReject = commands().count
        let statsRow = editor.rows.first!
        _ = editor.commit(statsRow, text: "9007199254740993", workspace: pinnedWorkspace)
        check(commands().count == beforeStatsReject && editor.failures["entry:statistics"] != nil,
              "unrepresentable integer was rounded and staged")
        func editStatistic(_ input: String) {
            editor.editingChanged(statsRow.id, baseline: statsRow.baselineGeneration, active: true)
            editor.updateTextDraft(input, for: statsRow.id, baseline: statsRow.baselineGeneration)
            let normalized = editor.commit(statsRow, text: input, workspace: pinnedWorkspace)
            editor.updateTextDraft(normalized, for: statsRow.id, baseline: statsRow.baselineGeneration)
            editor.editingChanged(statsRow.id, baseline: statsRow.baselineGeneration, active: false)
        }
        let appliesBeforeDraft = commands().filter { $0["command"] as? String == "save_editor_apply" }.count
        // Both edits run in the same main-actor turn: the earlier receipt cannot
        // run until after the later binding and validation have been delivered.
        editStatistic("42.0")
        check(editor.busy && editor.canEdit(statsRow), "pending row stopped accepting inline edits")
        editStatistic("oops")
        wait("earlier stage acknowledged") {
            !editor.busy && !editor.queryLoading && editor.review.actions.first?.typedValue == .number(42)
        }
        check(editor.textDrafts[statsRow.id] == "oops" && editor.hasFailedDraft(statsRow) && !editor.canApply
              && editor.failures[statsRow.id]?.key == "hades.saveEditor.invalidValue",
              "older stage retired a newer invalid draft or enabled Apply")
        editor.apply(baseline: statsRow.baselineGeneration)
        editor.unstage(statsRow.id, baseline: statsRow.baselineGeneration)
        editStatistic("still invalid")
        wait("earlier unstage acknowledged") { !editor.busy && !editor.queryLoading && editor.review.count == 0 }
        check(editor.textDrafts[statsRow.id] == "still invalid" && editor.hasFailedDraft(statsRow)
              && commands().filter { $0["command"] as? String == "save_editor_apply" }.count == appliesBeforeDraft,
              "older unstage dropped a newer draft or invalid Apply reached the worker")

        let preciseStatistic = 123.45678901234567
        editStatistic(String(preciseStatistic) + "0")
        wait("precise statistics staged") { !editor.busy && editor.review.count == 1 }
        check(editor.review.actions.first?.typedValue == .number(preciseStatistic), "Changes lost decimal precision")
        check(editor.textDrafts[statsRow.id] == nil && !editor.hasFailedDraft(statsRow) && editor.canApply,
              "current receipt did not retire its own normalized draft and restore Apply")

        saveState["editorOldReviewReply"] = true
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        editor.stage("entry:equipment", operation: "set", value: HadesSaveValue.number(2).object, workspace: pinnedWorkspace, baseline: editor.baselineGeneration!)
        wait("old review reply rejected") { !editor.busy && editor.failures["entry:equipment"] != nil }
        check(editor.review.count == 1 && !editor.canApply, "replayed old-baseline review enabled Apply")
        saveState["editorOldReviewReply"] = false
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        editor.stage("entry:equipment", operation: "set", value: HadesSaveValue.number(2).object, workspace: pinnedWorkspace, baseline: editor.baselineGeneration!)
        wait("linked equipment staged") { !editor.busy && editor.review.count == 2 && editor.review.effectCount == 1 }

        editor.selectDomain(.advanced)
        wait("Advanced row loaded") { !editor.queryLoading && editor.rows.first?.id == "entry:advanced" }
        let advanced = editor.rows.first!
        let beforeInvalidJSON = commands().count
        check(!editor.commitJSON(advanced, text: "3", workspace: pinnedWorkspace)
              && !editor.commitJSON(advanced, text: #"{"luaType":"number","value":9007199254740993}"#, workspace: pinnedWorkspace)
              && commands().count == beforeInvalidJSON,
              "invalid typed JSON crossed backend")
        let rawTable = HadesSaveValue.table(arraySize: 0, hashSize: 2, entries: [
            .init(key: .string("unknown"), value: .number(8)),
            .init(key: .rawString("/wA="), value: .rawNumber("000000000000f87f")),
        ])
        check(editor.commitJSON(advanced, text: rawTable.json, workspace: pinnedWorkspace), "raw table rejected locally")
        wait("raw table staged") { !editor.busy && editor.review.count == 3 }
        check(editor.review.actions.first(where: { $0.id == "entry:advanced" })?.typedValue == rawTable, "raw IEEE table lost precision")
        check(editor.commitJSON(advanced, text: HadesSaveValue.number(9).json,
                                appendKey: HadesSaveValue.string("new-key").json, workspace: pinnedWorkspace),
              "typed append rejected locally")
        wait("typed append staged") {
            !editor.busy && editor.review.actions.first(where: { $0.id == "entry:advanced" })?.operation == "append"
        }
        check(editor.review.actions.first(where: { $0.id == "entry:advanced" })?.typedKey == .string("new-key"),
              "append lost physical key")
        check(editor.commitJSON(advanced, text: rawTable.json, workspace: pinnedWorkspace), "revising append to set failed")
        wait("revised append back to table set") {
            !editor.busy && editor.review.actions.first(where: { $0.id == "entry:advanced" })?.operation == "set"
        }

        let backup = model.makeSaveEditorModel(snapshotID: "verified-fixture")
        backup.open(language: .en)
        wait("backup workspace opened") { backup.workspaceID != nil && !backup.busy && !backup.queryLoading }
        let backupID = backup.workspaceID
        let backupBaseline = backup.baselineGeneration
        check(backup.source?.kind == "managedBackup" && backup.workspaceID != editor.workspaceID, "backup shared active workspace")

        editor.selectDomain(.resources)
        wait("resource row ready before Apply") { !editor.queryLoading && editor.canEditRows }
        let oldResourceRow = editor.rows.first!
        saveState["editorHoldQuery"] = true
        saveState["editorOldQueryReply"] = true
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        editor.selectTarget("fixture/Profile2.sav", baseline: editor.baselineGeneration)
        wait("Profile2 target selected") { !editor.busy && editor.selectedTargetID == "fixture/Profile2.sav" }
        let preApplyBaseline = editor.baselineGeneration!
        editor.apply(baseline: preApplyBaseline)
        wait("Apply receipt observed") { !editor.busy && editor.receipt != nil }
        let countBeforeOldCommit = commands().filter { $0["command"] as? String == "save_editor_stage" }.count
        _ = editor.commit(oldResourceRow, text: "888", workspace: pinnedWorkspace)
        wait("post-Apply old-baseline query rejected") { !editor.queryLoading }
        check(!editor.canEditRows && commands().filter { $0["command"] as? String == "save_editor_stage" }.count == countBeforeOldCommit,
              "old query reply enabled stale mutation")
        saveState["editorHoldQuery"] = false
        saveState["editorOldQueryReply"] = false
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        editor.query()
        wait("fresh post-Apply query editable") { !editor.queryLoading && editor.canEditRows }
        _ = editor.commit(oldResourceRow, text: "889", workspace: pinnedWorkspace); pump()
        check(commands().filter { $0["command"] as? String == "save_editor_stage" }.count == countBeforeOldCommit,
              "stale row adopted fresh baseline")
        check(editor.receipt?.target.relativePath == "Profile2.sav" && editor.receipt?.previousSnapshotId == "fixture-prewrite"
              && backup.workspaceID == backupID && backup.review.count == 0,
              "Apply receipt or independent backup isolation failed")

        saveState["editorShift"] = true
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        let shifted = model.makeSaveEditorModel()
        shifted.open(language: .en)
        wait("shifted document ready") { shifted.canEditRows && !shifted.busy }
        shifted.selectDomain(.advanced)
        wait("shifted physical rows loaded") { !shifted.queryLoading && shifted.rows.count == 3 }
        let oldA = shifted.rows[0], oldB = shifted.rows[1]
        let oldShiftBaseline = shifted.baselineGeneration!
        shifted.stage(oldA.id, operation: "unset", workspace: shifted.workspaceID, baseline: oldA.baselineGeneration)
        wait("shifted unset A staged") { !shifted.busy && !shifted.queryLoading && shifted.review.count == 1 }
        shifted.apply(baseline: oldShiftBaseline)
        wait("shifted Apply completed") { shifted.receipt != nil && !shifted.busy && !shifted.queryLoading && shifted.canEditRows }
        check(shifted.rows.map(\.name) == ["Shift B", "Shift C"] && shifted.rows[1].typedValue == .number(33),
              "deleting A corrupted shifted C")
        var rejectedOldBaseline = false
        session.send("save_editor_stage", params: ["workspaceId": shifted.workspaceID!, "baselineGeneration": oldShiftBaseline,
            "entryId": oldB.id, "operation": "set", "value": HadesSaveValue.number(903).object],
            operation: "hades.saveEditor.title", announceSuccess: false, reply: { rejectedOldBaseline = !$0.success })
        wait("old physical ID rejected by server") { rejectedOldBaseline }
        saveState["editorShift"] = false
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)

        editor.selectDomain(.narrative)
        wait("narrative rows loaded") { !editor.queryLoading && editor.rows.count == 3 }
        check(Set(editor.rows.map(\.ownerId)).count == 2 && Set(editor.rows.map(\.name)).count == 1,
              "narrative merged distinct character owners")
        editor.search = "Nyx"; editor.searchChanged()
        wait("Nyx search filtered") { !editor.queryLoading && editor.rows.count == 2 && editor.rows.allSatisfy { $0.ownerId == "npc:Nyx" } }
        editor.setLanguage(.zhCN)
        wait("Chinese narrative refresh") { !editor.queryLoading && editor.rows.first?.content?.first?.speaker == "倪克斯" }
        check(editor.rows.first?.content?.first?.text == "不要绝望，孩子。" && editor.search == "Nyx",
              "Chinese refresh lost dialogue search")
        editor.setLanguage(.en); editor.search = ""; editor.searchChanged()
        wait("cleared narrative search") { !editor.queryLoading && editor.rows.count == 3 }

        backup.selectDomain(.resources)
        wait("backup resource row") { !backup.queryLoading }
        _ = backup.commit(backup.rows.first!, text: "50", workspace: backup.workspaceID)
        wait("backup staged") { !backup.busy && backup.review.count == 1 }
        saveState["editorApplyFailure"] = true
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        backup.apply(baseline: backupBaseline)
        wait("backup failure recovery path") { !backup.busy && backup.recoveryPath != nil }
        check(backup.review.count == 1 && !backup.canApply && backup.failures["apply"]?.key == "hades.saveEditor.error.operationFailed",
              "failed Apply lost draft or permitted replay")
        check(commands().filter { ($0["command"] as? String)?.hasPrefix("save_editor_") == true }.allSatisfy {
            $0["fixtureGame"] as? String == "hades"
        }, "Save Editor crossed game context")
        backup.close(); editor.close()
        wait("save_editor_close sent") {
            commands().contains { $0["command"] as? String == "save_editor_close"
                && ($0["params"] as? [String: Any])?["workspaceId"] as? String == pinnedWorkspace }
        }

        // session.restart() invalidates open documents; lost Apply receipt is unconfirmed.
        let reused = model.makeSaveEditorModel()
        reused.open(language: .en)
        wait("reusable editor opened") { reused.workspaceID != nil && !reused.busy && !reused.queryLoading && !reused.rows.isEmpty }
        let retainedReceipt = shifted.receipt?.installedSHA256
        let retainedSource = reused.sourceSHA256
        let oldGen = session.lifecycleID
        session.restart()
        wait("worker restarted") { session.currentStatus.backendAvailable && !session.currentStatus.busy && session.lifecycleID != oldGen }
        check(!shifted.canEditRows && !reused.canEditRows && shifted.receipt?.installedSHA256 == retainedReceipt && reused.sourceSHA256 == retainedSource,
              "worker restart left stale doc editable or erased receipt")
        reused.requestReadCurrentSource()
        wait("reopened after restart") { reused.canEditRows && !reused.busy && !reused.rows.isEmpty }
        _ = reused.commit(reused.rows.first!, text: "87", workspace: reused.workspaceID)
        wait("staged before lost Apply") { !reused.busy && reused.review.count == 1 }
        saveState["editorApplyFailure"] = false
        saveState["editorApplyLostReply"] = true
        try JSONSerialization.data(withJSONObject: saveState).write(to: stateURL, options: .atomic)
        reused.apply(baseline: reused.baselineGeneration)
        wait("lost Apply receipt surfaced") {
            !reused.busy && reused.failures["apply"]?.key == "host.save.error.applyUnconfirmed"
                && session.currentStatus.backendAvailable && !session.currentStatus.busy
        }
        check(!reused.canEditRows && reused.review.count == 1 && reused.receipt == nil,
              "lost Apply receipt treated as success or replayable")
        reused.close(); shifted.close()
        stopBackend()
        print("hades_save_editor_native_control_journeys_ok")
    }
}
"""

with tempfile.TemporaryDirectory(prefix="mgt-hades-frontend-") as directory:
    folder = Path(directory)
    (folder / "main.swift").write_text(HARNESS, encoding="utf-8")
    save_editor_source = folder / "HadesSaveEditorUI.swift"
    save_editor_source.write_text(SAVE_EDITOR_UI, encoding="utf-8")
    for language in ("en", "zh-CN"):
        destination = folder / f"{language}.lproj"
        destination.mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj" / "Host.strings", destination / "Host.strings")
    worker_source = (WORKER.replace("HOST_PROTOCOL_VERSION", str(HOST_PROTOCOL_VERSION))
                     .replace("MODULE_VERSION", str(MODULE_PROTOCOL_VERSION)))
    initial_state = {
        "connected": True,
        "scene": "run",
        "pid": 42,
        "heroReady": True,
        "resourcesReady": True,
        "health": 50,
        "maxHealth": 100,
        "money": 25,
        "rerolls": 3,
        "target": {"heroId": "run:hero:1"},
        "healthLocked": False,
        "healthLock": None,
        "moneyLocked": False,
        "moneyLock": None,
        "rerollsLocked": False,
        "rerollsLock": None,
        "features": {"invincibility": True, "damageMultiplier": 2},
        "resources": {"Gems": 12},
        "traits": [],
        "world": {"roomId": "run:room:1", "doors": [], "canFish": True, "canChaos": True, "objects": []},
    }
    data = json.loads((ROOT / "Modules/hades/data/catalog.json").read_text())
    selected = next(row for row in data["entries"] if row["id"] == "AmmoBoltTrait")
    picker_entries = [next(row for row in data["entries"] if row["id"] == name) for name in ("ArtemisWeaponTrait", "ArtemisSecondaryTrait")]
    equipment_entries = [next(row for row in data["entries"] if row["id"] == name) for name in ("ReincarnationTrait", "FuryAssistTrait")]
    chaos_entry = next(row for row in data["entries"] if row["id"] == "ChaosBlessingAlphaStrikeTrait")
    world_catalog = json.loads((ROOT / "Modules/hades/data/world_catalog.json").read_text())
    catalog = {
        "catalog": [selected, *picker_entries, *equipment_entries, chaos_entry],
        "resourceCatalog": json.loads((ROOT / "Modules/hades/data/resource_catalog.json").read_text()),
        "traitNames": data["traitNames"],
        "worldRewards": list(world_catalog["rewards"].values()),
        "worldTerms": world_catalog["terms"],
    }
    binary = folder / "frontend"
    build_offline_fixture("hades_frontend",
        games=("hades",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            ROOT / "tests/fixtures/swift/SpeedFeedbackFixture.swift",
            folder / "main.swift",
            save_editor_source,
        ],
        output=binary,
        cwd=ROOT,
    )

    JOURNEY_IDS = {
        "interlock": "hades.interlock",
        "automatic_connect": "hades.automatic_connect",
        "model_controls": "hades.model_controls",
        "hero_readback": "hades.hero_readback",
        "model_workbench": "hades.model_workbench",
        "edit_transition": "hades.edit_transition",
        "selection_filter": "hades.selection_filter",
        "probability_generate": "hades.probability_generate",
        "speed_transition": "hades.speed_transition",
        "save_editor": "hades.save_editor",
        "native_save_editor": "hades.save_editor_frontend",
        "native_save_inventory": "hades.save_inventory_frontend",
    }
    failures = []
    for journey, completion_marker in (
        ("interlock", "hades_runtime_interlock_journey_ok"),
        ("automatic_connect", "hades_automatic_connect_ok"),
        ("model_controls", "hades_model_controls_ok"),
        ("hero_readback", "hades_hero_readback_ok"),
        ("model_workbench", "hades_model_workbench_ok"),
        ("edit_transition", "hades_profile_disable_all_edit_transition_ok"),
        ("selection_filter", "hades_exact_selection_filter_ok"),
        ("probability_generate", "hades_probability_generate_click_ok"),
        ("speed_transition", "hades_speed_drag_transition_ok"),
        ("save_editor", "hades_save_editor_native_control_journeys_ok"),
        ("native_save_editor", "hades_native_save_editor_ok"),
        ("native_save_inventory", "hades_native_save_inventory_ok"),
    ):
        case_folder = folder / "journeys" / journey
        case_folder.mkdir(parents=True)
        if journey in ("native_save_editor", "native_save_inventory"):
            (case_folder / ".fixture-owned").touch()
            (case_folder / "worker.py").write_text(
                f"MODULE_VERSION = {MODULE_PROTOCOL_VERSION}\n" + SAVE_EDITOR_WORKER, encoding="utf-8")
        else:
            (case_folder / "worker.py").write_text(worker_source, encoding="utf-8")
            (case_folder / "state.json").write_text(json.dumps(initial_state), encoding="utf-8")
            fixture_catalog = catalog
            if journey == "selection_filter":
                variants = [row for row in data["entries"] if row["id"].startswith("BouldyBlessing_")]
                curse = next(row for row in data["entries"] if row["id"] == "ChaosCurseAmmoUseDelayTrait")
                fixture_catalog = {**catalog, "catalog": [*catalog["catalog"], *variants, curse]}
            (case_folder / "catalog.json").write_text(json.dumps(fixture_catalog), encoding="utf-8")
        home = case_folder / "home"
        home.mkdir()
        env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
        print("hades_frontend_launch:" + journey, flush=True)
        try:
            proc = launch_fixture(
                [str(binary), str(case_folder), FixtureWorker(sys.executable), journey],
                journey=JOURNEY_IDS[journey],
                native_completion=NATIVE_NUMERIC_COVERAGE[1]
                if JOURNEY_IDS[journey] == NATIVE_NUMERIC_COVERAGE[0] else None,
                budgets=JOURNEY_BUDGETS,
                phase_file=case_folder / "native-phase.txt",
                diagnostics=(case_folder / "commands.jsonl", case_folder / "replies.jsonl", case_folder / "trainer.log"),
                capture_output=True,
                text=True,
                env=env,
            )
        except FixtureWatchdogExpired:
            failures.append(journey)
            continue
        if proc.returncode or completion_marker not in proc.stdout.splitlines():
            print(proc.stdout)
            print(proc.stderr)
            failures.append(journey)
            continue
        print(proc.stdout.strip())

    if not {"native_save_editor", "native_save_inventory"}.intersection(failures):
        print("hades_save_editor_frontend_ok")
    if failures:
        raise SystemExit("Failed Hades frontend journeys: " + ", ".join(failures))
