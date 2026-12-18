"""Generic Save Editor refusal, recovery and stale replies without a legacy worker.

These are Host/UI checks, not a replacement for the codec and on-disk round trips
in test_core_generic_save_editor_macos.py. The scripted peer never writes a save.
"""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import source_tree_entries

PEER = r'''
import json
from pathlib import Path
import sys
import time

slots = [{"rootId": "main", "relativePath": f"Slot{n}.json"} for n in (1, 2)]
target = slots[0]
workspace, baseline = "editor", "original"
original, draft = 12, None
attempts = 0


def review():
    actions = [] if draft is None else [
        {"id": "amount", "name": "Amount", "before": str(original), "after": str(draft),
         "operation": "set", "valueType": "integer", "value": draft, "effects": []},
    ]
    return {"baselineGeneration": baseline, "actions": actions,
            "count": len(actions), "effectCount": len(actions)}


for line in sys.stdin:
    request = json.loads(line)
    command = request["command"]
    params = request.get("params", {})
    with Path(__file__).with_name("commands.jsonl").open("a") as log:
        log.write(line)
    reply = {"type": "result", "id": request["id"], "gameID": "offline",
             "protocolVersion": 6, "moduleProtocolVersion": 1, "ok": True}
    if command == "save_editor_inventory":
        result = {"sources": slots, "targets": slots, "defaultSource": slots[0]}
    elif command in ("save_editor_open", "save_editor_target"):
        gate = Path(__file__).with_name("hold-target")
        if command == "save_editor_target":
            until = time.monotonic() + 6
            while gate.exists() and time.monotonic() < until:
                time.sleep(0.005)
            assert not gate.exists()
        target = params["target"]
        result = {"workspaceId": workspace, "baselineGeneration": baseline,
                  "source": dict(slots[0], kind="live"), "sourceSHA256": "a" * 64, "target": target,
                  "domains": [{"id": "general", "title": "General"}], "review": review()}
    elif command == "save_editor_query":
        # The pre-Apply refresh must not replace the current page after Apply invalidates it.
        name = "Obsolete" if params["query"] == "old" else "Amount"
        row = {"id": "amount", "baselineGeneration": baseline, "domain": "general",
               "name": name, "englishName": name, "group": "Group", "groupId": "group",
               "owner": "Owner", "ownerId": "owner", "valueType": "integer", "value": original,
               "displayValue": str(original), "editable": True, "operations": ["set"], "choices": []}
        result = {"baselineGeneration": baseline, "rows": [row], "total": 1,
                  "offset": 0, "limit": params["limit"]}
    elif command == "save_editor_stage":
        assert params["entryId"] == "amount" and params["operation"] == "set"
        draft = params["value"]
        result = review()
    elif command == "save_editor_apply":
        attempts += 1
        if attempts == 1:
            reply.update(ok=False, error={"code": "save_target_changed",
                                          "presentation": "host.saveEditor.targetChanged"})
        elif attempts == 2:
            path = "/fixture/recovery/Slot2"
            reply.update(ok=False, error={"code": "rollback_failed", "recoveryPath": path,
                                          "presentation": "host.save.error.rollbackFailed", "arguments": [path]})
        else:
            original, draft, baseline = draft, None, "verified"
            result = {"baselineGeneration": baseline, "applied": True, "verified": True,
                      "installedSHA256": "b" * 64, "target": target}
    elif command in ("hello", "save_editor_close"):
        result = {}
    else:
        raise ValueError(command)
    if reply["ok"]:
        reply["result"] = result
    print(json.dumps(reply), flush=True)
'''

HARNESS = r'''
import AppKit
import SwiftUI

@MainActor
@main struct OfflineEditor {
    static func ownership(_ model: TrainerSaveEditorModel, _ session: TrainerBackendSession, peer: URL) throws {
        func wait(_ label: String, _ ready: () -> Bool) {
            let end = Date().addingTimeInterval(6)
            while !ready() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            precondition(ready(), "\(label): \(model.failures)")
        }
        let content = model.windowContent()
        model.open(language: .en)
        wait("initial document") { !model.busy && !model.queryLoading && model.rows.first?.name == "Amount" }
        precondition(content.canClose() && content.approveClose(.window) { _ in preconditionFailure() })
        precondition(content.approveClose(.application) { _ in preconditionFailure() })
        let cleanRevision = content.closeRevision()

        // Typing precedes a target click, but its debounce expires before the target reply.
        let hold = peer.deletingLastPathComponent().appendingPathComponent("hold-target")
        try Data().write(to: hold)
        model.search = "old"
        model.searchChanged()
        model.selectTarget("main/Slot2.json", baseline: "original")
        wait("search issued on the old target binding") { model.hasWorkspaceLock && model.queryLoading }
        try FileManager.default.removeItem(at: hold)
        wait("search restored without manual refresh") {
            !model.busy && !model.queryLoading && model.selectedTargetID == "main/Slot2.json"
                && model.search == "old" && model.rows.first?.name == "Obsolete"
        }
        // No stale issued request: this target switch must not fetch the page again.
        model.selectTarget("main/Slot1.json", baseline: "original")
        wait("idle retarget") { !model.busy && model.selectedTargetID == "main/Slot1.json" }

        model.stage("amount", operation: "set", value: 46, workspace: model.workspaceID, baseline: "original")
        var quit: Bool?
        precondition(!content.canClose() && !content.approveClose(.application) { quit = $0 })
        wait("quit sees newly staged edit") { model.confirmingClose && model.review.count == 1 }
        precondition(quit == nil && content.closeRevision() != cleanRevision)
        model.resolveClose(discard: false)
        precondition(quit == false && model.canApply && model.review.actions.first?.value == .int(46))

        var window: Bool?
        quit = nil
        precondition(!content.approveClose(.window) { window = $0 })
        precondition(!content.approveClose(.application) { quit = $0 })
        model.resolveClose(discard: true)
        precondition(quit == true && window == nil && model.workspaceID == "editor")
        content.onClose()
        wait("discard releases only the workspace") { model.workspaceID == nil && !session.currentStatus.busy }
        precondition(model.review.count == 0)
        session.stop()
    }

    static func main() throws {
        let args = CommandLine.arguments
        let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-S"])
        let session = TrainerBackendSession(client: BackendClient(process: process))
        try session.start(
            descriptor: GameModuleDescriptor(
                id: "offline", displayName: "Offline", targetProcessName: "Offline", targetBundleIdentifier: "",
                expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1, supportsSaveManagement: true
            ),
            backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in }, resetGameState: {}, log: { _ in }
        )
        if args.last == "--ownership" {
            try ownership(TrainerSaveEditorModel(session: session), session, peer: URL(fileURLWithPath: args[2]))
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        enableNativeAccessibility()
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let model = TrainerSaveEditorModel(session: session)
        let windows = TrainerToolWindowStore()
        let window = windows.open(id: "offline", title: "Editor", localization: localization, theme: .standard) {
            model.windowContent()
        }
        let root = window.contentView!
        func wait(_ message: String, until ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(6)
            repeat {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                root.layoutSubtreeIfNeeded()
                if ready() { return }
            } while Date() < deadline
            fatalError("\(message); failures: \(model.failures)")
        }
        func field(_ view: NSView) -> NSTextField? {
            if let input = view as? NSTextField, input.accessibilityLabel() == "Amount" { return input }
            return view.subviews.lazy.compactMap(field).first
        }
        func button() -> NativeAccessibilityControl? {
            namedNativeControl(root, role: "AXButton", name: localization.localized("host.saveEditor.apply"))
        }
        func shows(_ key: String, arguments: [String] = []) -> Bool {
            let text = localization.localized(key, arguments: arguments)
            return text != key && namedNativeControl(root, role: "AXStaticText", name: text) != nil
        }
        func edit(_ amount: Int) {
            guard let input = field(root), input.isEnabled, window.makeFirstResponder(input),
                  let editor = input.currentEditor() as? NSTextView else { fatalError("Amount not editable") }
            editor.selectAll(nil)
            editor.insertText(String(amount), replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            window.makeFirstResponder(nil)
            wait("Draft \(amount) not staged") {
                !model.busy && !model.queryLoading && model.review.actions.map(\.value) == [.int(amount)]
            }
        }
        func retarget(_ id: String) {
            model.selectTarget(id, baseline: "original")
            wait("Target \(id) did not release Apply") {
                model.selectedTargetID == id && !model.recoveryUnresolved && model.recoveryPath == nil
                    && model.failures["apply"] == nil && model.canApply && button()?.enabled == true
            }
        }

        wait("Initial amount missing") { field(root)?.stringValue == "12" }
        edit(46)
        wait("Apply unavailable") { button()?.enabled == true }
        let draft = model.review
        // No actor yield: the reply can arrive only after Apply invalidates the query.
        model.search = "old"
        model.query()
        model.search = ""
        model.apply(baseline: "original")
        wait("Target refusal not shown") {
            !model.busy && shows("host.saveEditor.targetChanged") && button()?.enabled == false
        }
        precondition(model.selectedTargetID.isEmpty && model.source?.id == "main/Slot1.json")
        precondition(model.review == draft && model.receipt == nil && model.canSelectTarget)
        precondition(model.rows.first?.name == "Amount" && field(root)?.stringValue == "46")
        precondition(model.failures["query"] == nil && !model.queryLoading)

        retarget("main/Slot2.json")
        precondition(button()?.press() == true)
        let path = "/fixture/recovery/Slot2"
        wait("Recovery evidence missing") {
            !model.busy && shows("host.save.error.rollbackFailed", arguments: [path])
                && shows("host.saveEditor.recovery") && button()?.enabled == false
        }
        precondition(model.review == draft && model.recoveryPath == path && model.receipt == nil)
        precondition(model.recoveryUnresolved && !model.canApply && model.canSelectTarget)
        edit(58)
        precondition(model.recoveryUnresolved && !model.canApply)
        model.apply(baseline: "original")  // Must not dispatch even if called outside the button.
        retarget("main/Slot1.json")
        precondition(model.review.actions.first?.value == .int(58))
        precondition(button()?.press() == true)
        wait("Verified Apply did not reload the draft as the new baseline") {
            !model.busy && !model.queryLoading && model.receipt?.verified == true
                && model.baselineGeneration == "verified" && model.review.count == 0
                && model.rows.first?.value == .int(58) && field(root)?.stringValue == "58"
                && !model.canApply && button()?.enabled != true && shows("host.saveEditor.applied")
        }
        precondition(model.receipt?.target.id == "main/Slot1.json" && model.failures.isEmpty)
        window.performClose(nil)
        wait("Workspace not released") { model.workspaceID == nil && !session.currentStatus.busy }
        session.stop()
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-save-editor-offline-") as directory:
    base = Path(directory).resolve()
    home = base / "home"
    home.mkdir()
    peer = base / "peer.py"
    peer.write_text(PEER)
    harness = base / "main.swift"
    harness.write_text(HARNESS)
    binary = base / "editor"
    # Compile the whole indexed Core without loading game manifests or their Python dependencies.
    core = [p for p in source_tree_entries(ROOT, ROOT / "Sources/Core") if p.suffix == ".swift"]
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, core)],
        harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                         ROOT / "tests/fixtures/swift/NativeAccessibility.swift", harness],
        output=binary, cwd=ROOT,
    )
    owner = base / "ownership"
    owner.mkdir()
    owner_peer = owner / "peer.py"
    owner_peer.write_text(PEER)
    launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(owner_peer), "--ownership"],
        journey="native.core_save_editor_ownership", provisional=True, check=True, cwd=owner,
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(base)),
    )
    commands = [json.loads(line) for line in (owner / "commands.jsonl").read_text().splitlines()]
    assert [r["params"]["query"] for r in commands if r["command"] == "save_editor_query"] == ["", "old", "old", "old"]
    assert [r["command"] for r in commands if r["command"] in {
        "save_editor_target", "save_editor_stage", "save_editor_apply", "save_editor_close",
    }] == ["save_editor_target", "save_editor_target", "save_editor_stage", "save_editor_close"]
    print("core_save_editor_ownership_macos_ok", flush=True)
    shutil.copytree(ROOT / "Resources/Localization/en.lproj", base / "en.lproj")
    launch_fixture(
        [str(binary), FixtureWorker(sys.executable), str(peer)],
        journey="native.core_save_editor_offline", provisional=True, check=True, cwd=base,
        env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(base)),
    )
    commands = [json.loads(line) for line in (base / "commands.jsonl").read_text().splitlines()]
    mutations = [(r["command"], r["params"]) for r in commands
                 if r["command"] in ("save_editor_stage", "save_editor_target", "save_editor_apply")]
    assert all(p["workspaceId"] == "editor" and p["baselineGeneration"] == "original" for _, p in mutations)
    # Two failed attempts and one explicit success, never a second write to the blocked target.
    assert [(name, p.get("value", p.get("target", {}).get("relativePath"))) for name, p in mutations] == [
        ("save_editor_stage", 46), ("save_editor_apply", None), ("save_editor_target", "Slot2.json"),
        ("save_editor_apply", None), ("save_editor_stage", 58), ("save_editor_target", "Slot1.json"),
        ("save_editor_apply", None),
    ]
    first_apply = next(i for i, r in enumerate(commands) if r["command"] == "save_editor_apply")
    pending = commands[first_apply - 1]
    assert pending["command"] == "save_editor_query" and pending["params"]["query"] == "old"
    assert [r["params"]["workspaceId"] for r in commands if r["command"] == "save_editor_close"] == ["editor"]
    print("core_save_editor_offline_macos_ok")
