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
from hades_save_editor_ui import WORKER as SAVE_EDITOR_WORKER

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
    if request["command"] == "hello":
        print(json.dumps({"type": "result", "id": request["id"], "protocolVersion": HOST_PROTOCOL_VERSION,
                          "moduleProtocolVersion": MODULE_VERSION, "gameID": args.game, "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": HOST_PROTOCOL_VERSION,
                                     "game": {"id": args.game}}}), flush=True)
        continue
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
                observed = speed_diagnostics in ("observed", "precise")
                check = {"id": "speed", "name": "hades.diagnostics.speed", "ok": observed,
                         "detail": "hades.diagnostics.detail.speedObserved" if observed
                         else "hades.diagnostics.detail.speedDesired",
                         "detailArguments": ["1.125", "8"] if observed else ["1.125"]}
                if not observed:
                    check["status"] = "unknown"
                if state.get("speedDiagnosticCanonical"):
                    factors = [float(value) for value in check["detailArguments"]]
                    if speed_diagnostics == "precise":
                        # Legacy %g raw evidence has fewer significant digits
                        # than the Worker's typed observation.
                        factors[0] = 1.1250001
                    check["detailPresentation"] = {
                        "key": check["detail"] + "Percent",
                        "arguments": [{"kind": "factor", "number": value} for value in factors],
                    }
                checks.append(check)
            report = {"gameID": "hades", "checks": checks, "state": state}
            if state.get("speedDiagnosticCanonical"):
                checks[0]["id"] = "connection"
                report.update(schemaVersion=1, protocolVersion=HOST_PROTOCOL_VERSION,
                              moduleProtocolVersion=MODULE_VERSION, backendVersion="fixture",
                              generatedAt="2026-01-01T00:00:00Z", supportedBuild=None,
                              passed=sum(check["ok"] for check in checks), total=len(checks))
            result["diagnostics"] = report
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


with tempfile.TemporaryDirectory(prefix="mgt-hades-frontend-") as directory:
    folder = Path(directory)
    shutil.copyfile(Path(__file__).parent / "fixtures/HadesFrontend.swift", folder / "main.swift")
    save_editor_source = folder / "HadesSaveEditorUI.swift"
    shutil.copyfile(Path(__file__).parent / "fixtures/HadesSaveEditorUI.swift", save_editor_source)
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
        "resourceCatalog": json.loads((ROOT / "Modules/hades/data/resource_catalog.json").read_text())["items"],
        "traitNames": data["traitNames"],
        "worldRewards": list(world_catalog["rewards"].values()),
        "worldTerms": world_catalog["terms"],
    }
    binary = folder / "frontend"
    build_offline_fixture("hades_frontend",
        games=("hades",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "Sources/Backend/State/BackendLogTail.swift",
            ROOT / "Modules/hades/worker/HadesRunLogWatcher.swift",
            ROOT / "Modules/hades/tests/fixtures/FixtureHadesLifecycle.swift",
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
