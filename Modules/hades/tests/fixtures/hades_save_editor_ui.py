"""Native AppKit Save Editor case for the Hades frontend suite (#751)."""

WORKER = r'''
import json, pathlib, sys, time

log_path = pathlib.Path(__file__).with_suffix(".commands.jsonl")
state = {
    "baseline": "gen-1",
    "query_count": 0,
    "apply_count": 0,
    "source_sha": "abc123",
    "staged": [],
    "fail_query": False,
    "target": {"rootId": "main", "relativePath": "Profile1.sav"},
}

def make_rows(offset, parent_id=None, domain="resources"):
    baseline = state["baseline"]
    if parent_id == "row:container":
        return [{
            "baselineGeneration": baseline,
            "content": None,
            "id": "row:child",
            "name": "Child Count",
            "englishName": "Child Count",
            "group": "Nested",
            "groupId": "nested",
            "owner": "Profile",
            "ownerId": "profile",
            "valueType": "number",
            "displayValue": "3",
            "typedValue": {"luaType": "number", "value": 3},
            "editable": True,
            "operations": ["set"],
            "hasChildren": False,
            "warning": None,
            "choices": None,
        }]
    return [
        {
            "baselineGeneration": baseline,
            "content": None,
            "id": "row:bool",
            "name": "Boolean Switch",
            "englishName": "Boolean Switch",
            "group": "General",
            "groupId": "general",
            "owner": "Profile",
            "ownerId": "profile",
            "valueType": "boolean",
            "displayValue": "false",
            "typedValue": {"luaType": "boolean", "value": False},
            "editable": True,
            "operations": ["set", "unset"],
            "hasChildren": False,
            "warning": None,
            "choices": None,
        },
        {
            "baselineGeneration": baseline,
            "content": None,
            "id": "row:container",
            "name": "Container Row",
            "englishName": "Container Row",
            "group": "General",
            "groupId": "general",
            "owner": "Profile",
            "ownerId": "profile",
            "valueType": "table",
            "displayValue": "{ 1 entry }",
            "typedValue": {"luaType": "table", "arraySize": 0, "hashSize": 1, "entries": []},
            "editable": True,
            "operations": ["set", "append", "unset"],
            "hasChildren": True,
            "warning": "Table warning",
            "choices": None,
        },
    ]

def review_payload():
    actions = []
    for entry_id, op, val in state["staged"]:
        name = "Boolean Switch" if entry_id == "row:bool" else "Container Row"
        actions.append({
            "id": entry_id,
            "name": "Child Count" if entry_id == "row:child" else name,
            "before": "false" if entry_id == "row:bool" else "{}",
            "after": "true" if op == "set" and val == {"luaType": "boolean", "value": True} else "updated",
            "operation": op,
            "valueType": {"row:bool": "boolean", "row:child": "number"}.get(entry_id, "table"),
            "owner": "Fixture Owner",
            "group": "Fixture Group",
            "operations": ["set", "unset"] if entry_id == "row:bool" else ["set", "append", "unset"],
            "hasChildren": entry_id != "row:bool",
            "typedValue": val,
            "typedKey": None,
            "effects": [{"id": "fx:1", "name": "Linked Effect", "before": "0",
                         "after": "detail" * 30}] if entry_id == "row:bool" else [],
        })
    return {
        "baselineGeneration": state["baseline"],
        "actions": actions,
        "count": len(actions),
        "effectCount": sum(len(item["effects"]) for item in actions),
    }

for raw in sys.stdin:
    req = json.loads(raw)
    if req["command"] == "hello":
        print(json.dumps({"type": "result", "id": req["id"], "protocolVersion": 6,
                          "moduleProtocolVersion": MODULE_VERSION, "gameID": "hades", "ok": True,
                          "result": {"backendVersion": "fixture", "hostProtocolVersion": 6,
                                     "game": {"id": "hades"}}}), flush=True)
        continue
    cmd = req["command"]
    params = req.get("params", {})
    with log_path.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(req, sort_keys=True) + "\n")
    ok = True
    result = {}
    failure = None
    if cmd == "catalog":
        result = {}
    elif cmd == "save_editor_inventory":
        file1 = {"rootId": "main", "relativePath": "Profile1.sav", "profile": "Profile 1", "variant": "main"}
        result = {
            "sources": [file1],
            "targets": [file1, dict(file1, relativePath="Profile2.sav", profile="Profile 2")],
            "defaultSource": {"rootId": "main", "relativePath": "Profile1.sav"},
        }
        if pathlib.Path(__file__).with_suffix(".checkpoint").exists():
            checkpoint = dict(file1, relativePath="Profile1_Temp.sav", variant="_Temp")
            result["sources"].append(checkpoint)
            result["targets"].append(checkpoint)
            result["defaultSource"] = {"rootId": "main", "relativePath": "Profile1_Temp.sav"}
        if pathlib.Path(__file__).with_suffix(".manual-sources").exists():
            result["sources"].append(dict(file1, relativePath="Profile2_Archive.sav", profile="Profile 2"))
            result["defaultSource"] = None
        if params.get("snapshotId") == "damaged-fixture":
            result["defaultSource"] = None
            result["sourceIssues"] = [{"rootId": "main", "relativePath": "Profile3.sav",
                                       "presentation": "hades.saveEditor.error.checksumMismatch"}]
            result["recoveryTargets"] = [dict(file1, relativePath="Profile3.sav", profile="Profile 3")]
    elif cmd == "save_editor_preview_recovery":
        source = dict(params["source"])
        source["kind"] = "managedBackup" if "snapshotId" in params else "currentFile"
        if "snapshotId" in params:
            source["snapshotId"] = params["snapshotId"]
        result = {"source": source, "target": params["target"], "sourceSHA256": "a" * 64,
                  "targetSHA256": "b" * 64, "confirmationId": req["id"]}
        state["repair"] = result
    elif cmd == "save_editor_confirm_recovery":
        plan = state.pop("repair")
        assert plan["confirmationId"] == params["confirmationId"]
        result = dict(plan, recovered=True, verified=True, installedSHA256="a" * 64, previousSnapshotId="pre-restore-1")
        if pathlib.Path(__file__).with_suffix(".recovery-malformed").exists():
            result["installedSHA256"] = "c" * 64
    elif cmd == "save_editor_open":
        source = params["source"]
        if source["relativePath"] == "Profile2_Archive.sav" and pathlib.Path(__file__).with_suffix(".reject-read").exists():
            ok = False
            failure = {"code": "source_missing", "presentation": "hades.saveEditor.error.operationFailed", "arguments": []}
        result = {
            "workspaceId": "ws-1",
            "baselineGeneration": state["baseline"],
            "source": {"kind": "currentFile", "snapshotId": None, **source},
            "sourceSHA256": state["source_sha"],
            "target": params.get("target"),
            "domains": ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history", "advanced"],
            "review": review_payload(),
        }
    elif cmd == "save_editor_target":
        hold = pathlib.Path(__file__).with_suffix(".hold-target")
        deadline = time.monotonic() + 10
        while hold.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        if pathlib.Path(__file__).with_suffix(".refuse-target").exists():
            ok = False
            failure = {"code": "not_found", "presentation": "hades.saveEditor.error.operationFailed", "arguments": []}
        else:
            state["target"] = params["target"]
            result = {
                "workspaceId": "ws-1",
                "baselineGeneration": state["baseline"],
                "source": {"kind": "currentFile", "snapshotId": None, "rootId": "main", "relativePath": "Profile1.sav"},
                "sourceSHA256": state["source_sha"],
                "target": state["target"],
                "domains": ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history", "advanced"],
                "review": review_payload(),
            }
    elif cmd == "save_editor_query":
        state["query_count"] += 1
        if params.get("query") == "fail-query":
            ok = False
            failure = {
                "code": "query_failed",
                "presentation": "hades.saveEditor.invalidResponse",
                "arguments": [],
                "recoveryPath": "/tmp/mgt-fixture-recovery",
            }
        else:
            offset = int(params.get("offset", 0))
            parent_id = params.get("parentId")
            rows = make_rows(offset, parent_id=parent_id, domain=params.get("domain", "resources"))
            if params.get("query") == "catalog-fixture":
                rows.append(dict(rows[0], id="row:second-owner", owner="Second owner", ownerId="second",
                                 name="Second Switch", englishName="Second Switch"))
            crumbs = [{"id": "row:container", "name": "Container Row"}] if parent_id == "row:container" else []
            result = {
                "baselineGeneration": state["baseline"],
                "rows": rows,
                "total": 85 if not parent_id else 1,
                "offset": offset,
                "limit": 40,
                "breadcrumbs": crumbs,
                "parentId": parent_id,
            }
    elif cmd == "save_editor_stage":
        hold = pathlib.Path(__file__).with_suffix(".hold-stage")
        deadline = time.monotonic() + 5
        while hold.exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("native fixture did not release save_editor_stage")
            time.sleep(0.005)
        entry_id = params["entryId"]
        op = params["operation"]
        val = params.get("value")
        state["staged"] = [item for item in state["staged"] if item[0] != entry_id]
        state["staged"].append((entry_id, op, val))
        result = review_payload()
    elif cmd == "save_editor_unstage":
        entry_id = params["entryId"]
        state["staged"] = [item for item in state["staged"] if item[0] != entry_id]
        result = review_payload()
    elif cmd == "save_editor_cancel":
        state["staged"] = []
        result = review_payload()
    elif cmd == "save_editor_detail":
        rows = make_rows(0) + make_rows(0, parent_id="row:container")
        match = next((r for r in rows if r["id"] == params["entryId"]), rows[0])
        result = {"row": match}
    elif cmd == "save_editor_apply" and pathlib.Path(__file__).with_suffix(".running").exists() and not params.get("allowRunning", True):
        ok = False
        failure = {"code": "save_target_running", "presentation": "host.save.error.targetRunning", "arguments": []}
    elif cmd == "save_editor_apply":
        state["apply_count"] += 1
        state["baseline"] = f"gen-{state['apply_count'] + 1}"
        staged_count = len(state["staged"])
        state["staged"] = []
        draft_ids = params.get("draftEntryIds", [])
        installed = "d" * 64
        if state["target"]["relativePath"] == "Profile1.sav":
            state["source_sha"] = installed
        else:
            installed = "f" * 64
        result = {
            "baselineGeneration": state["baseline"],
            "applied": True,
            "verified": True,
            "installedSHA256": installed,
            "source": {"kind": "currentFile", "snapshotId": None, "rootId": "main", "relativePath": "Profile1.sav"},
            "hot": pathlib.Path(__file__).with_suffix(".running").exists(),
            "runtimeReloaded": False,
            "previousSnapshotId": "snap-1",
            "target": state["target"],
            "maintenanceWarning": None,
            "namingWarning": None,
            "continuousDraftEntryIds": [item for item in draft_ids if item != "row:retired"],
            "changeCount": staged_count,
        }
    elif cmd == "save_editor_close":
        result = {"closed": True}
    reply = {
        "type": "result",
        "id": req["id"],
        "protocolVersion": 6,
        "moduleProtocolVersion": MODULE_VERSION,
        "gameID": "hades",
        "ok": ok,
    }
    if ok:
        reply["result"] = result
    else:
        assert failure is not None, "fixture failure must provide an error receipt"
        reply["error"] = failure
    print(json.dumps(reply), flush=True)
'''
