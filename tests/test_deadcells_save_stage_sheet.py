"""Player-level Stage admission, rejection, correction and review with an isolated native settings file."""
import json
import os
import sys
import tempfile
from pathlib import Path

from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test, main_actor_entrypoint

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[1]

WORKER = r"""
import sys
import time
from pathlib import Path
sys.path.insert(0, BACKEND_ROOT)
from core import server
from core.adapter import AdapterError

home = Path.home()
assert home.resolve() == Path(__file__).resolve().parent / "home"
original = server.create_adapter
original_router = server.JsonlRequestRouter

class Stopped:
    def build_check(self): return False, "deadcells.live.installMissing", []
    def state(self): return {"phase": "stopped", "rows": []}
    def close(self): pass

def make(game):
    adapter = original(game)
    adapter.live = Stopped()
    dispatch = adapter.dispatch
    def checked(cmd, params, rid):
        if cmd == "save_editor_stage":
            with (home / "stages").open("a") as out:
                print(params["entryId"], params["value"], file=out)
            count = len((home / "stages").read_text().splitlines())
            if count in (1, 4):
                deadline = time.monotonic() + 15
                while not (home / f"release-{count}").exists() and time.monotonic() < deadline:
                    time.sleep(0.01)
                raise AdapterError("fixture_rejection", "deadcells.error.saveFormat")
            if count == 2:
                # A valid-looking success for a different target is not an acknowledgment.
                return {**dispatch(cmd, params, rid), "target": {"rootId": "local", "relativePath": "other.json"}}
        return dispatch(cmd, params, rid)
    adapter.dispatch = checked
    return adapter

server.create_adapter = make
def make_router(adapter):
    router = original_router(adapter, target_running_probe=lambda: False)
    snapshot = adapter.save_service.backup("Stage fixture")
    (home / "snapshot").write_text(snapshot["id"])
    return router

server.JsonlRequestRouter = make_router
server.main()
"""

JOURNEY = r"""
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
enableNativeAccessibility()
let args = CommandLine.arguments
let home = URL(fileURLWithPath: args[3])
let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
    executableURL: URL(fileURLWithPath: args[2]))))
let localization = TrainerLocalizationStore()
let monitor = TrainerTargetProcessMonitor(snapshot: { TrainerTargetObservation(isRunning: false, launchGeneration: 0) })
let context = TrainerGameContext<DeadCellsGameModule>(session: session, backendScriptURL: URL(fileURLWithPath: args[1]),
    logSink: TrainerLogSink(url: home.appendingPathComponent("test.log")), targetMonitor: monitor, localization: localization)

func wait(_ label: String, _ ready: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !ready() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        while let event = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
    }
    guard ready() else {
        let nodes = app.windows.compactMap { $0.contentView }.flatMap(nativeAccessibilityControls)
        let details = nodes.filter { ["AXTextField", "AXStaticText", "AXButton"].contains($0.role) }
            .map { "\($0.role ?? ""):\($0.label ?? ""):\($0.valueText ?? ""):\($0.enabled)" }.joined(separator: ", ")
        let log = try? String(contentsOf: home.appendingPathComponent("test.log"), encoding: .utf8)
        fatalError(label + " AX: " + details + " log: " + (log ?? ""))
    }
}
func stages() -> [String] {
    (try? String(contentsOf: home.appendingPathComponent("stages"), encoding: .utf8))?.components(separatedBy: .newlines).filter { !$0.isEmpty } ?? []
}
func locate(_ window: NSWindow?, _ id: String) -> NativeAccessibilityControl? {
    guard let view = window?.contentView else { return nil }
    return nativeAccessibilityControls(view).first { $0.identifier == id }
}
func named(_ window: NSWindow, _ role: String, _ key: String, args: [String] = []) -> NativeAccessibilityControl? {
    namedNativeControl(window.contentView!, role: role, name: localization.string(key, arguments: args))
}

wait("worker ready") { context.model.backendReady && context.model.hostActionsEnabled }
let action = context.resolvedManagementCatalog(localization: localization)!.saveEditor!
action.perform()
let window = app.windows.first { $0.title == localization.string("deadcells.save.title") }!
let editID = "deadcells.save.edit.assist.revealMap"
let valueID = "deadcells.save.field.value", stageID = "deadcells.save.field.stage"
wait("management opens editable result") { locate(window, editID)?.enabled == true }
precondition(locate(window, editID)!.press())
wait("native edit sheet opens") { locate(window.attachedSheet, valueID) != nil }
let sheet = window.attachedSheet!
precondition(locate(sheet, stageID)?.enabled == false, "unchanged values should not stage")
precondition(locate(sheet, valueID)!.press())
wait("toggle changes draft") { locate(sheet, stageID)?.enabled == true }
precondition(locate(sheet, stageID)!.press())
wait("held request disables repeat submission") {
    stages().count == 1 && window.attachedSheet === sheet && locate(sheet, stageID)?.enabled == false
}
_ = locate(sheet, stageID)!.press() // Even a retained accessibility action must not send a second command.
try Data().write(to: home.appendingPathComponent("release-1"))
wait("rejection and retry appear on the same sheet") {
    window.attachedSheet === sheet && locate(sheet, stageID)?.enabled == true
        && named(sheet, "AXStaticText", "deadcells.error.saveFormat") != nil
}
precondition(stages() == ["assist.revealMap True"])
precondition(locate(sheet, stageID)!.press())
wait("wrong-target reply keeps draft") {
    stages().count == 2 && window.attachedSheet === sheet && locate(sheet, stageID)?.enabled == true
        && named(sheet, "AXStaticText", "host.backend.error.protocolError") != nil
}
precondition(locate(sheet, stageID)!.press())
wait("matching acknowledgment closes sheet and mounts Review") {
    window.attachedSheet == nil && named(window, "AXStaticText", "deadcells.save.staged", args: ["1"]) != nil
        && named(window, "AXButton", "deadcells.save.apply")?.enabled == true
}
precondition(stages() == Array(repeating: "assist.revealMap True", count: 3))
let numericID = "deadcells.save.edit.assist.enemyHealth"
precondition(locate(window, numericID)!.press())
func numberField(_ view: NSView?) -> NSTextField? {
    guard let view else { return nil }
    if let field = view as? NSTextField, field.accessibilityIdentifier() == valueID { return field }
    return view.subviews.lazy.compactMap { numberField($0) }.first
}
wait("native numeric sheet opens") { numberField(window.attachedSheet?.contentView) != nil }
let numberSheet = window.attachedSheet!
let field = numberField(numberSheet.contentView)!
precondition(numberSheet.makeFirstResponder(field))
let fieldEditor = field.currentEditor() as! NSTextView
fieldEditor.selectAll(nil)
fieldEditor.insertText("0.50", replacementRange: fieldEditor.selectedRange())
wait("numeric draft is available to stage") { locate(numberSheet, stageID)?.enabled == true }
precondition(locate(numberSheet, stageID)!.press())
wait("numeric stage held") { stages().count == 4 && locate(numberSheet, stageID)?.enabled == false }
try Data().write(to: home.appendingPathComponent("release-4"))
wait("numeric rejection retains exact draft text") {
    window.attachedSheet === numberSheet && locate(numberSheet, stageID)?.enabled == true
        && field.stringValue == "0.50" && named(numberSheet, "AXStaticText", "deadcells.error.saveFormat") != nil
}
precondition(locate(numberSheet, stageID)!.press())
wait("retry stages numeric value") {
    window.attachedSheet == nil && named(window, "AXStaticText", "deadcells.save.staged", args: ["2"]) != nil
}
precondition(Array(stages().suffix(2)) == ["assist.enemyHealth 0.5", "assist.enemyHealth 0.5"])
window.performClose(nil)

let editor = context.model.makeSaveEditorModel()
editor.refreshInventory()
wait("independent source open") { editor.canEdit }
let earlier = editor.editField("assist.revealMap")!
editor.reload()
wait("replacement workspace") { editor.canEdit && !editor.owns(earlier) }
var failure: TrainerTextToken?
editor.stage(.boolean(true), edit: earlier) { failure = $0 }
precondition(failure?.key == "deadcells.save.staleDraft" && stages().count == 5)
editor.close()

let snapshotID = try String(contentsOf: home.appendingPathComponent("snapshot"), encoding: .utf8)
let backup = context.model.makeSaveEditorModel(snapshotID: snapshotID)
backup.refreshInventory()
wait("managed backup opens without a write target") { backup.canEdit && backup.workspace?.target == nil }
let beforeTargetSelection = backup.editField("assist.revealMap")!
let originalWorkspace = backup.workspace!.workspaceId, originalBaseline = backup.workspace!.baselineGeneration
backup.selectTarget(backup.matchingTargets[0].id)
wait("write target selected without replacing workspace or baseline") {
    backup.canEdit && backup.workspace?.target != nil && backup.workspace?.workspaceId == originalWorkspace
        && backup.workspace?.baselineGeneration == originalBaseline
}
failure = nil
backup.stage(.boolean(true), edit: beforeTargetSelection) { failure = $0 }
precondition(failure?.key == "deadcells.save.staleDraft" && stages().count == 5)
backup.close()
context.beginTermination()
var stopped = false
context.prepareForTermination { stopped = true }
wait("worker shutdown") { stopped && !session.isStarted }
print("deadcells_stage_sheet_ok")
"""


def main():
    if sys.platform != "darwin":
        return
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-stage-") as td:
        root = Path(td)
        home = root / "home"
        save = home / "Library/Application Support/Steam/steamapps/common/Dead Cells/save/dc_options.json"
        save.parent.mkdir(parents=True)
        initial = {"savedAssistMode": {"revealMap": False, "enemyHealth": 1}}
        save.write_text(json.dumps(initial), encoding="utf-8")
        source = root / "main.swift"
        source.write_text("import SwiftUI\nimport AppKit\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        binary = root / "stage-sheet"
        compile_swift_test(games=("deadcells",), harness_sources=[source, ROOT / "tests/fixtures/swift/NativeAccessibility.swift"],
                           output=binary, cwd=ROOT)
        worker = root / "worker.py"
        worker.write_text(f"BACKEND_ROOT = {str(ROOT / 'Backend')!r}\n" + WORKER, encoding="utf-8")
        env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "MGT_MODULE_RESOURCES_ROOT": str(root)}
        result = launch_fixture([str(binary), str(worker), FixtureWorker(sys.executable), str(home)],
                                journey="deadcells.stage_sheet", provisional=True, cwd=ROOT, env=env,
                                capture_output=True, text=True)
        if result.returncode or "deadcells_stage_sheet_ok" not in result.stdout:
            raise SystemExit(result.stdout + result.stderr)
        assert json.loads(save.read_text(encoding="utf-8")) == initial, "Stage should never write the save"
    print("deadcells_stage_sheet_ok")


if __name__ == "__main__":
    main()
