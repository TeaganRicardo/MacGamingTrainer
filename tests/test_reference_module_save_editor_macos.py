"""Open the reference module's real Save Editor action and Apply one native edit."""

import json
import os
from pathlib import Path
import sys
import tempfile

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from reference_module_project import MODULE_ID, create_project, stage_project
from swift_test_compiler import compile_swift_test, main_actor_entrypoint
from test_reference_module_save_editor import ORIGINAL, UPDATED

MGT_PLATFORM = "macos"

ROOT = Path(__file__).resolve().parents[1]

# Append only to the isolated checkout. Observe the request whose timeout
# BackendClient schedules, not a second table derived from command metadata.
BUDGET_PROBE = """
extension BackendClient {
    var dispatchedBudget: (String, TimeInterval)? {
        current.map { ($0.command, $0.timeout) }
    }
}
"""

JOURNEY = r"""
func wait(_ message: String, for predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !predicate() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(predicate(), message)
}

func fields(_ view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
}

NSApplication.shared.setActivationPolicy(.accessory)
enableNativeAccessibility()
let args = CommandLine.arguments
let defaults = InMemoryDefaults()
let localization = TrainerLocalizationStore(defaults: defaults)
localization.language = .en
let transport = BackendClient(process:
    BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"]))
let session = TrainerBackendSession(client: transport)
var budgets: [String: TimeInterval] = [:]
session.observeStatus { _, status in
    if status.busy, let (command, timeout) = transport.dispatchedBudget {
        budgets[command] = timeout
    }
}
let context = TrainerGameContext<ReferenceFixtureGameModule>(
    session: session,
    backendScriptURL: URL(fileURLWithPath: args[2]),
    logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3]).appendingPathComponent("trainer.log")),
    localization: localization,
    makeModel: { ReferenceFixtureModel(services: $0, defaults: defaults) }
)
wait("reference module backend unavailable") { context.model.canUseBackend }
let windows = TrainerToolWindowStore()
var editor: NSWindow?
let actions = TrainerToolWindowActions { id, title, content in
    editor = windows.open(id: id, title: title, localization: localization, theme: .standard, content: content)
}
let catalog = ReferenceFixtureGameModule.makeManagementCatalog(
    model: context.model, localization: localization, toolWindows: actions
)
catalog?.saveEditor?.perform()
guard let window = editor, let root = window.contentView else { fatalError("Save Editor action did not open") }
wait("Gold did not load") {
    root.layoutSubtreeIfNeeded()
    return fields(root).contains { $0.accessibilityLabel() == "Gold" && $0.stringValue == "12" }
}
let field = fields(root).first { $0.accessibilityLabel() == "Gold" }!
field.scrollToVisible(field.bounds)
precondition(window.makeFirstResponder(field), "Gold field did not focus")
guard let input = field.currentEditor() as? NSTextView else { fatalError("Gold field editor missing") }
input.selectAll(nil)
input.insertText("46", replacementRange: input.selectedRange())
input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
window.makeFirstResponder(nil)
let applyTitle = localization.localized("host.saveEditor.apply")
wait("Apply was not enabled after editing Gold") {
    root.layoutSubtreeIfNeeded()
    return namedNativeControl(root, role: "AXButton", name: applyTitle)?.enabled == true
}
precondition(namedNativeControl(root, role: "AXButton", name: applyTitle)?.press() == true)
let slot = URL(fileURLWithPath: args[4])
wait("Apply did not write the fixture save") {
    (try? String(contentsOf: slot, encoding: .utf8))?.contains("\"gold\" : 46") == true
}
wait("Apply did not settle") { windows.canCloseAll && !session.currentStatus.busy }
budgets.removeValue(forKey: ReferenceFixtureCommand.saveEditorClose.rawValue)
window.performClose(nil)
wait("Closing the window did not release its workspace") {
    budgets[ReferenceFixtureCommand.saveEditorClose.rawValue] != nil && !session.currentStatus.busy
}
for command: ReferenceFixtureCommand in [.saveEditorOpen, .saveEditorApply, .saveEditorClose] {
    guard let sent = budgets[command.rawValue] else { fatalError("Missing \(command) request") }
    precondition(command.timeout == sent, "\(command): declared \(command.timeout)s, sent \(sent)s")
}
print("reference_module_native_save_editor_ok")
"""


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-reference-native-save-") as td:
        temp = Path(td).resolve()
        checkout = temp / "project"
        module = create_project(checkout)
        with (checkout / "Sources/Core/Runtime/BackendClient.swift").open("a", encoding="utf-8") as client:
            client.write(BUDGET_PROBE)

        home = temp / "home"
        slot = home / "ReferenceFixture/Saves/Slot1.json"
        slot.parent.mkdir(parents=True)
        slot.write_bytes(ORIGINAL)
        manifest_path = module / "module.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest["saveManagement"]["roots"][0]["path"] = str(slot.parent)
        manifest_path.write_text(json.dumps(manifest), encoding="utf-8")

        resources = temp / "Reference.app/Contents/Resources"
        backend = stage_project(checkout, resources)
        worker = backend / "core/server.py"
        assert worker.is_file()

        harness = temp / "main.swift"
        harness.write_text("import AppKit\nimport SwiftUI\n" + main_actor_entrypoint(JOURNEY), encoding="utf-8")
        binary = temp / "reference-save"
        compile_swift_test(
            games=(MODULE_ID,),
            checkout=checkout,
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                harness,
            ],
            output=binary,
            cwd=checkout,
        )
        result = launch_fixture(
            [str(binary), FixtureWorker(sys.executable), str(worker), str(temp), str(slot)],
            journey="native.reference_module_save_editor",
            budgets=JOURNEY_BUDGETS,
            cwd=checkout,
            env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(temp)},
            text=True,
            capture_output=True,
        )
        assert result.returncode == 0 and "reference_module_native_save_editor_ok" in result.stdout, (
            result.stdout, result.stderr, (temp / "trainer.log").read_text(encoding="utf-8")
        )
        assert slot.read_bytes() == UPDATED
    print("reference_module_save_editor_macos_ok")


if __name__ == "__main__":
    main()
