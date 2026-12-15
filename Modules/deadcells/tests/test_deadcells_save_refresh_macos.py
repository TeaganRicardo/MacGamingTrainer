"""Exercise the Dead Cells Save Editor Host with held, handwritten worker replies."""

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
from pathlib import Path
import sys
import time

home = Path.cwd()
slot1 = {"rootId": "local", "relativePath": "user_0.dat"}
slot2 = {"rootId": "local", "relativePath": "user_1.dat"}
domain = {"id": "progression", "title": "Permanent Progression"}
field = "progression.deathCells"
generation = "fixture-baseline"
opened = set()
writes = 0


def hold(name):
    gate = home / f"hold-{name}"
    if not gate.exists():
        return False
    gate.unlink()
    (home / f"waiting-{name}").touch()
    release = home / f"release-{name}"
    deadline = time.monotonic() + 8
    while not release.exists() and time.monotonic() < deadline:
        time.sleep(0.005)
    assert release.exists(), name
    release.unlink()
    return True


def review(*actions):
    return {"baselineGeneration": generation, "actions": actions, "count": len(actions), "effectCount": 0}


for line in sys.stdin:
    request = json.loads(line)
    command, params = request["command"], request["params"]
    if command == "save_editor_inventory":
        result = {"sources": [slot1, slot2], "targets": [slot1, slot2], "defaultSource": slot1}
    elif command == "save_editor_open":
        source = params["source"]
        assert source in (slot1, slot2), params
        workspace = "second" if source == slot2 else "first"
        hold("open")
        opened.add(workspace)
        result = {
            "workspaceId": workspace, "baselineGeneration": generation, "sourceSHA256": "fixture-hash",
            "source": {**source, "kind": "currentFile"}, "target": params.get("target", source),
            "domains": [domain], "review": review(),
        }
    elif command == "save_editor_query":
        workspace = params["workspaceId"]
        assert workspace in opened and params["domain"] == "progression", params
        held = hold("query")
        if not held:
            hold("next")
        # A valid, distinguishable old observation. The two documents
        # deliberately reuse the same baseline string and field ID.
        value = 111 if held else (15 if workspace == "first" else 23)
        row = {
            "id": field, "baselineGeneration": generation, "domain": "progression",
            "name": "Carried cells", "englishName": "Carried cells",
            "group": domain["title"], "groupId": domain["id"], "owner": domain["title"], "ownerId": domain["id"],
            "valueType": "integer", "value": value, "displayValue": str(value), "editable": True,
            "operations": ["set"], "choices": [], "constraints": {"min": 0, "max": 99999},
        }
        result = {"baselineGeneration": generation, "domain": "progression", "domains": [domain],
                  "rows": [row], "total": 1, "offset": 0, "limit": 1, "nextOffset": 1}
    elif command == "save_editor_stage":
        assert writes == 0, request
        assert params == {"workspaceId": "first", "baselineGeneration": generation, "entryId": field,
                          "operation": "set", "value": 77, "language": "en"}, params
        writes += 1
        result = review({"id": field, "name": "Carried cells", "before": "15", "after": "77", "operation": "set",
                         "valueType": "integer", "value": 77, "effects": []})
    elif command == "save_editor_close":
        workspace = params["workspaceId"]
        opened.remove(workspace)
        (home / f"closed-{workspace}").write_text(str(writes))
        result = {}
    else:
        raise AssertionError(request)
    print(json.dumps({"id": request["id"], "type": "result", "gameID": "deadcells", "protocolVersion": 6,
                      "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": True,
                      "result": result, "targetScope": {"kind": "independent"}}), flush=True)
"""

JOURNEY = r"""
let args = CommandLine.arguments
let home = URL(fileURLWithPath: args[3], isDirectory: true)
func marker(_ name: String) -> URL { home.appendingPathComponent(name) }
func mark(_ name: String) throws { try Data().write(to: marker(name)) }
func waiting(_ name: String) -> Bool { FileManager.default.fileExists(atPath: marker("waiting-" + name).path) }
func clearWaiting(_ name: String) throws { try FileManager.default.removeItem(at: marker("waiting-" + name)) }
func wait(_ message: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition(), message)
}

let descriptor = GameModuleDescriptor(
    id: "deadcells", displayName: "Dead Cells", targetProcessName: "Dead Cells", targetBundleIdentifier: "",
    expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: Int(args[4])!,
    supportsSaveManagement: true
)
let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-S", "-u"])
let session = TrainerBackendSession(client: BackendClient(process: process))
defer { session.stop() }
try session.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[2]),
                  applyPayload: { _ in }, resetGameState: {}, log: { print($0) })

// DeadCellsModel.makeSettingsEditor uses this shared production model.
let model = TrainerSaveEditorModel(session: session)
let field = "progression.deathCells"
func shows(_ text: String) -> Bool { model.rows.map(\.id) == [field] && model.rows.first?.displayValue == text }
model.open(language: .en)
wait("first slot open") { !model.busy && !model.queryLoading && model.workspaceID == "first" && shows("15") }
let generation = model.baselineGeneration!
var staged = false
model.stage(field, operation: "set", value: 77, workspace: "first", baseline: generation) { staged = $0 }
wait("77 staged without applying") { staged && !model.queryLoading && model.canApply }
let draft = model.review
precondition(draft.count == 1 && draft.actions.first?.after == "77")

// Gate the next request too, so the assertion is made after delivery of the
// old reply and before the current reply. No wall-clock sleep orders replies.
try mark("hold-query")
model.query()
wait("first refresh reached the worker") { waiting("query") }
model.query()
try mark("hold-next")
try mark("release-query")
wait("fresh query followed the released old response") { waiting("next") }
precondition(shows("15") && model.queryLoading && model.review == draft && model.failures.isEmpty,
             "late refresh replaced a row, ended the current query, or lost the draft")
try mark("release-next")
wait("fresh query finished") { !model.queryLoading && shows("15") }
precondition(model.review == draft)
try clearWaiting("query")

// Switching source retires pending responses as soon as the new read is sent.
// Keep the old source and draft until the read is confirmed, then replace both.
try mark("hold-query")
model.query()
wait("old source query reached the worker") { waiting("query") }
model.selectedSourceID = "local/user_1.dat"
try mark("hold-open")
model.openSelection()
try mark("release-query")
wait("replacement read was sent after the old reply") { waiting("open") }
precondition(model.source?.id == "local/user_0.dat" && shows("15") && model.review == draft,
             "retired refresh leaked while replacement source was loading")
try mark("release-open")
wait("replacement slot opened") { !model.busy && !model.queryLoading && model.workspaceID == "second" && shows("23") }
precondition(model.source?.id == "local/user_1.dat" && model.review.count == 0 && !model.canApply)
precondition(model.baselineGeneration == generation && model.failures.isEmpty)

var retiredAccepted: Bool?
model.stage(field, operation: "set", value: 99, workspace: "first", baseline: generation) { retiredAccepted = $0 }
precondition(retiredAccepted == false && model.review.count == 0 && shows("23"),
             "a retired field mutation was accepted against the replacement slot")
model.close()
wait("both workspaces closed; one stage and no Apply") {
    ["first", "second"].allSatisfy { (try? String(contentsOf: marker("closed-" + $0), encoding: .utf8)) == "1" }
}
print("Dead Cells Save refresh: draft preserved, retired page ignored, replacement slot owns the shared field")
"""


def main():
    protocol = str(json.loads((ROOT / "Modules/deadcells/module.json").read_bytes())["protocolVersion"])
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-save-refresh-") as temporary:
        home = Path(temporary).resolve()
        worker = home / "worker.py"
        worker.write_text(WORKER.replace("__MODULE_PROTOCOL__", protocol))
        swift = home / "Probe.swift"
        swift.write_text("import Foundation\n" + main_actor_entrypoint(JOURNEY))
        probe = compile_swift_test(harness_sources=[swift], output=home / "probe", cwd=home)
        launch_fixture([probe, FixtureWorker(sys.executable), worker, home, protocol],
                       journey="deadcells_save_refresh", provisional=True, cwd=home, check=True,
                       env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home)})


if __name__ == "__main__":
    main()
