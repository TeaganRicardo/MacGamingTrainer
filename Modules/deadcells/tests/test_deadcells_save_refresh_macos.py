"""Exercise Dead Cells detached Host state and Save Editor with handwritten replies."""

from itertools import groupby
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
from pathlib import Path
import sys
import time

home = Path.cwd()
slot1 = {"rootId": "local", "relativePath": "user_0.dat"}
slot2 = {"rootId": "local", "relativePath": "user_1.dat"}
domain = {"id": "progression", "title": "Permanent Progression"}
options = {"rootId": "local", "relativePath": "dc_options.json"}
options_domain = {"id": "options", "title": "Options"}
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
    module_window = (home / "module-options").exists()
    if command == "save_editor_inventory":
        sources = [slot1, slot2, options] if module_window else [slot1, slot2]
        result = {"sources": sources, "targets": sources, "defaultSource": options if module_window else slot1}
    elif command == "save_editor_open":
        source = params["source"]
        if module_window:
            assert source == options and params["target"] == options, params
            workspace, initial_domain = "options", options_domain
        else:
            assert source in (slot1, slot2), params
            workspace, initial_domain = ("second" if source == slot2 else "first"), domain
            hold("open")
        opened.add(workspace)
        result = {
            "workspaceId": workspace, "baselineGeneration": generation, "sourceSHA256": "fixture-hash",
            "source": {**source, "kind": "currentFile"}, "target": params.get("target", source),
            "domains": [initial_domain], "review": review(),
        }
    elif command == "save_editor_query" and module_window:
        assert opened == {"options"} and params["workspaceId"] == "options" and params["domain"] == "options", params
        title = "Show the mod selection menu"
        row = {"id": "options.showModsUI", "baselineGeneration": generation, "domain": "options",
               "group": "Options", "groupId": "options", "owner": "Options", "ownerId": "options",
               "name": title, "englishName": title, "valueType": "boolean", "value": False,
               "displayValue": "false", "editable": True, "operations": ["set"], "choices": []}
        result = {"baselineGeneration": generation, "domain": "options", "domains": [options_domain],
                  "rows": [row], "total": 1, "offset": 0, "limit": 1, "nextOffset": 1}
        (home / "queried-options").touch()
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
if args[4] == "detached-preferences" {
    checkDetachedPreferencesRecovery(executable: URL(fileURLWithPath: args[1]),
                                     script: URL(fileURLWithPath: args[2]), home: home)
    return
}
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

// Invoke the actual module action with the fake peer only. No target monitor
// or live/game worker is constructed. The distinct module title also verifies
// that the mounted view resolves the Dead Cells title key, not the Core one.
NSApplication.shared.setActivationPolicy(.accessory)
enableNativeAccessibility()
try mark("module-options")
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
localization.language = .en
let titleKey = "deadcells.saveEditor.title"
let moduleTitle = DeadCellsGameModule.presentationText(key: titleKey, arguments: [], language: .en)
precondition(moduleTitle != titleKey)
let expectedTitle = "Fixture " + moduleTitle
precondition(localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) { key, args, language in
    let translated = DeadCellsGameModule.presentationText(key: key, arguments: args, language: language)
    return key == titleKey ? "Fixture " + translated : translated
})
let services = TrainerModuleServices(
    descriptor: descriptor, session: session, logSink: TrainerLogSink(url: marker("module.log")),
    targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0)
)
let gameModel = DeadCellsModel(services: services, defaults: InMemoryDefaults())
let windows = TrainerToolWindowStore()
defer { windows.closeAll() }
let actions = windows.actions(localization: localization, theme: .standard)
wait("the fake Save Editor peer became available") { gameModel.hostActionsEnabled }
let saveEditor = DeadCellsGameModule.makeManagementCatalog(model: gameModel, localization: localization,
                                                           toolWindows: actions)?.saveEditor
precondition(saveEditor?.id == "saveEditor" && saveEditor?.isEnabled == true)
saveEditor!.perform()
wait("Dead Cells management callback opened the module editor with the default native option row") {
    guard let window = NSApp.windows.first(where: { $0.title == expectedTitle }),
          let content = window.contentView else { return false }
    content.layoutSubtreeIfNeeded()
    let text = nativeAccessibilityControls(content).compactMap(\.text)
    return text.contains(expectedTitle) && text.contains("Show the mod selection menu")
        && FileManager.default.fileExists(atPath: marker("queried-options").path)
}
windows.closeAll()
wait("the native settings document was closed without another write") {
    !session.currentStatus.busy && (try? String(contentsOf: marker("closed-options"), encoding: .utf8)) == "1"
}
print("Dead Cells management callback: module Save Editor rendered the default dc_options.json option")
"""


def main():
    protocol = str(json.loads((ROOT / "Modules/deadcells/module.json").read_bytes())["protocolVersion"])
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-save-refresh-") as temporary:
        home = Path(temporary).resolve()
        worker = home / "worker.py"
        worker.write_text(WORKER.replace("__MODULE_PROTOCOL__", protocol))
        swift = home / "Probe.swift"
        swift.write_text("import AppKit\n" + main_actor_entrypoint(JOURNEY))
        probe = compile_swift_test(
            games=("deadcells",),
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                Path(__file__).with_name("fixtures") / "DetachedPreferencesRecovery.swift",
                swift,
            ],
            output=home / "probe",
            cwd=home,
        )
        launch_fixture([probe, FixtureWorker(sys.executable), worker, home, protocol],
                       journey="deadcells_save_refresh", provisional=True, cwd=home, check=True,
                       env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home)})

        preferences = home / "preferences"
        preferences.mkdir()
        (preferences / "preferences.json").write_text(
            json.dumps({"defaults": DEFAULTS, "protocol": int(protocol)}), encoding="utf-8",
        )
        peer = Path(__file__).with_name("fixtures") / "detached_preferences_worker.py"
        launch_fixture([probe, FixtureWorker(sys.executable), peer, preferences, "detached-preferences"],
                       journey="deadcells_detached_preferences_recovery", provisional=True,
                       cwd=preferences, check=True,
                       env={**os.environ, "HOME": str(preferences), "CFFIXED_USER_HOME": str(preferences),
                            "TMPDIR": str(preferences)})
        acknowledged = {**DEFAULTS, "infiniteHealth": True, "movementSpeed": 1.75}
        lost = [json.loads(line) for line in (preferences / "unacknowledged.jsonl").read_text().splitlines()]
        assert lost == [{**acknowledged, "gameSpeed": 2.75}], lost
        # More than one startup callback may seed the same snapshot.
        restored = (json.loads(line) for line in (preferences / "restored.jsonl").read_text().splitlines())
        transitions = [snapshot for snapshot, _ in groupby(restored)]
        replacements = [acknowledged, DEFAULTS, acknowledged]
        assert transitions in ([DEFAULTS, *replacements], replacements), transitions
        assert json.loads((preferences / "profile.json").read_bytes())["features"] == acknowledged


if __name__ == "__main__":
    main()
