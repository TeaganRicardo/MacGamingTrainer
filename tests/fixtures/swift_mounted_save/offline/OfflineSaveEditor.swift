@testable import TrainerCore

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

        let wrongOpen = peer.deletingLastPathComponent().appendingPathComponent("wrong-open")
        try Data().write(to: wrongOpen)
        model.selectedSourceID = "main/Slot2.json"
        model.openSelection()
        wait("open cannot bind another source") { !model.busy && model.failures["open"]?.key == "host.saveEditor.invalidResponse" }
        precondition(model.workspaceID == "editor" && model.selectedSourceID == "main/Slot1.json"
                        && model.selectedTargetID == "main/Slot1.json" && model.canEditRows)
        try FileManager.default.removeItem(at: wrongOpen)

        // Entry IDs are opaque bytes. Two Unicode spellings and the name of
        // the failed Open operation must each own an independent draft error.
        func row(_ id: String) throws -> TrainerSaveEditorRow {
            let json = """
            {"id":"\(id)","baselineGeneration":"original","domain":"general","name":"Value",
             "englishName":"Value","group":"Group","groupId":"group","owner":"Owner","ownerId":"owner",
             "valueType":"json","displayValue":"{}","editable":true,"operations":["set"],"choices":[]}
            """
            return try JSONDecoder().decode(TrainerSaveEditorRow.self, from: Data(json.utf8))
        }
        let composed = try row("caf\u{e9}"), decomposed = try row("cafe\u{301}"), open = try row("open")
        let existing = model.failures.count
        for entry in [composed, decomposed, open] {
            precondition(!model.commitSheet(entry, text: "{", workspace: model.workspaceID))
        }
        precondition(model.failures.count == existing + 3, "Draft and operation errors collided")
        precondition(model.failures[.entry(open.byteID)]?.key == "host.saveEditor.invalidValue")
        precondition(model.failures["open"]?.key == "host.saveEditor.invalidResponse")
        model.discardDraft(decomposed, workspace: model.workspaceID)
        precondition(model.hasFailedDraft(composed) && !model.hasFailedDraft(decomposed))
        precondition(model.failures[.entry(composed.byteID)]?.key == "host.saveEditor.invalidValue")
        precondition(model.failures[.entry(decomposed.byteID)] == nil)
        model.discardDraft(composed, workspace: model.workspaceID)
        model.discardDraft(open, workspace: model.workspaceID)
        precondition(model.failures.count == existing && model.failures["open"]?.key == "host.saveEditor.invalidResponse")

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

        let pinned = model.workspaceID, draft = model.review
        let forged = peer.deletingLastPathComponent().appendingPathComponent("wrong-retarget")
        for field in ["workspace", "target", "source", "review"] {
            try Data(field.utf8).write(to: forged)
            model.selectTarget("main/Slot2.json", baseline: "original")
            wait("wrong retarget " + field) { !model.busy && model.failures["target"]?.key == "host.saveEditor.invalidResponse" }
            precondition(model.workspaceID == pinned && model.selectedTargetID.isEmpty && !model.canApply && model.review == draft)
        }
        try FileManager.default.removeItem(at: forged)
        model.selectTarget("main/Slot1.json", baseline: "original")
        wait("explicit target restores draft") { !model.busy && model.canApply && model.review == draft }

        // A refusal proves the old target remains. An unknown receipt after the peer retargeted does not.
        try Data("definite".utf8).write(to: forged)
        model.selectTarget("main/Slot2.json", baseline: "original")
        wait("definite refusal keeps prior target") {
            !model.busy && model.failures["target"]?.key == "host.saveEditor.targetChanged"
        }
        precondition(model.selectedTargetID == "main/Slot1.json" && model.canApply && model.review == draft)
        try Data("unknown".utf8).write(to: forged)
        model.selectTarget("main/Slot2.json", baseline: "original")
        wait("unconfirmed retarget withdraws write authority") {
            !model.busy && model.failures["target"]?.key == "host.save.error.incomplete"
        }
        precondition(model.workspaceID == pinned && model.selectedTargetID.isEmpty && !model.canApply && model.review == draft)
        model.apply(baseline: "original") // must not dispatch a write to the changed slot
        try FileManager.default.removeItem(at: forged)
        model.selectTarget("main/Slot1.json", baseline: "original")
        wait("explicit target after unknown") { !model.busy && model.canApply && model.review == draft }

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
        let recoveryState = TrainerSaveRecoveryState()
        let model = TrainerSaveEditorModel(session: session, repairState: recoveryState)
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
            if let input = view as? NSTextField, input.identifier?.rawValue == "Amount" { return input }
            return view.subviews.lazy.compactMap(field).first
        }
        func button() -> NativeAccessibilityControl? {
            namedNativeControl(root, role: "AXButton", name: localization.localized("host.saveEditor.applyChanges"))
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
        precondition(!model.canChooseRepair)
        model.beginRepair()
        model.selectRepairSource("main/Slot1.json")
        model.selectRepairTarget("main/Damaged.json")
        model.previewRepair(); model.confirmRepair()
        precondition(model.repairSourceID.isEmpty && model.repairTargetID.isEmpty && !model.canPreviewRepair)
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
        precondition(model.recoveryTargets.map(\.id) == ["main/Damaged.json"] && model.canChooseRepair)
        // The actual Core sheet owns the workflow, including a verified receipt.
        let recoveryTitle = localization.localized("host.saveEditor.recovery.title")
        precondition(namedNativeControl(root, role: "AXButton", name: recoveryTitle)?.press() == true)
        wait("Recovery sheet missing") { window.attachedSheet?.contentView != nil }
        guard let sheet = window.attachedSheet?.contentView else { fatalError("Recovery sheet missing") }
        func recoveryControl(_ suffix: String, role: String = "AXButton") -> NativeAccessibilityControl? {
            sheet.layoutSubtreeIfNeeded()
            return namedNativeControl(sheet, role: role, name: localization.localized("host.saveEditor.recovery." + suffix))
        }
        func pick(_ role: String, _ id: String) {
            // Exercise the actual SwiftUI Picker and its enabled native menu
            // item in AppKit's nested tracking loop, without moving the mouse.
            var selected = false
            let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                   object: nil, queue: .main) { notification in
                MainActor.assumeIsolated {
                    guard let menu = notification.object as? NSMenu else { return }
                    let timer = Timer(timeInterval: 0.10, repeats: false) { _ in
                        MainActor.assumeIsolated {
                            defer { menu.cancelTrackingWithoutAnimation() }
                            guard let index = menu.items.firstIndex(where: { $0.title == id && $0.isEnabled }) else { return }
                            menu.performActionForItem(at: index)
                            selected = true
                        }
                    }
                    RunLoop.main.add(timer, forMode: .common)
                    RunLoop.main.add(timer, forMode: .eventTracking)
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            precondition(recoveryControl(role, role: "AXPopUpButton")?.press() == true)
            wait("native recovery \(role) selection") {
                selected && recoveryControl(role, role: "AXPopUpButton")?.valueText == id
            }
        }
        wait("recovery initially requires both choices") {
            recoveryControl("source", role: "AXPopUpButton")?.enabled == true &&
            recoveryControl("target", role: "AXPopUpButton")?.enabled == true &&
            recoveryControl("preview")?.enabled == false && recoveryControl("confirm") == nil
        }
        pick("source", "main/Slot1.json")
        precondition(model.repairSourceID == "main/Slot1.json" && !model.canPreviewRepair)
        precondition(recoveryControl("preview")?.enabled == false)
        pick("target", "main/Damaged.json")
        wait("preview enabled") { model.canPreviewRepair && recoveryControl("preview")?.enabled == true }
        model.confirmRepair() // No write without a preview receipt, even outside the buttons.
        precondition(model.canPreviewRepair)
        func preview() {
            precondition(recoveryControl("preview")?.press() == true)
            wait("only the reviewed selection can be confirmed") {
                !model.busy && model.repairPlan != nil && recoveryControl("confirm")?.enabled == true
                    && recoveryControl("changeSelection")?.enabled == true && recoveryControl("preview") == nil
            }
        }
        preview()
        precondition(recoveryControl("changeSelection")?.press() == true)
        wait("changing the selection discards the previous confirmation") {
            model.repairPlan == nil && recoveryControl("confirm") == nil && recoveryControl("preview")?.enabled == true
                && recoveryControl("source", role: "AXPopUpButton")?.valueText == "main/Slot1.json"
                && recoveryControl("target", role: "AXPopUpButton")?.valueText == "main/Damaged.json"
        }
        preview()
        precondition(recoveryControl("confirm")?.press() == true)
        wait("Verified recovery receipt") { !model.busy && model.repairReceipt?.previousSnapshotID == "pre-recovery" }
        precondition(model.repairReceipt?.plan.sourceSHA256 == String(repeating: "a", count: 64))
        wait("Recovery Done control") {
            sheet.layoutSubtreeIfNeeded()
            return namedNativeControl(sheet, role: "AXButton", name: localization.localized("host.done"))?.enabled == true
        }
        precondition(namedNativeControl(sheet, role: "AXButton", name: localization.localized("host.done"))?.press() == true)
        wait("Receipt dismissed") { window.attachedSheet == nil && !model.busy }
        model.beginRepair()
        model.selectRepairSource("main/Slot1.json"); model.selectRepairTarget("main/Damaged.json")
        model.previewRepair()
        wait("Fresh recovery preview") { !model.busy && model.repairPlan != nil }
        model.confirmRepair()
        wait("Malformed receipt blocks replays") { !model.busy && model.repairUnconfirmed }
        model.confirmRepair(); model.previewRepair()
        precondition(model.repairReceipt == nil && !model.canPreviewRepair && !model.canApply)
        window.performClose(nil)
        wait("Workspace not released") { model.workspaceID == nil && !session.currentStatus.busy && !window.isVisible }

        // A lost/malformed install receipt belongs to the live save set,
        // not the window which issued the one-use confirmation.
        let omittedDefault = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("omit-default")
        try Data().write(to: omittedDefault)
        let reopened = TrainerSaveEditorModel(session: session, repairState: recoveryState)
        let other = windows.open(id: "offline-recovery-reopened", title: "Editor", localization: localization, theme: .standard) {
            reopened.windowContent()
        }
        let otherRoot = other.contentView!
        wait("Reopened recovery review") {
            otherRoot.layoutSubtreeIfNeeded()
            return reopened.workspaceID == "editor" && reopened.selectedSourceID == "main/Slot1.json"
                && !reopened.busy && !reopened.queryLoading && reopened.repairUnconfirmed && !reopened.canPreviewRepair && !reopened.canApply
                && namedNativeControl(otherRoot, role: "AXButton", name: recoveryTitle)?.enabled == true
        }
        precondition(namedNativeControl(otherRoot, role: "AXButton", name: recoveryTitle)?.press() == true)
        let acknowledge = localization.localized("host.saveEditor.recovery.acknowledgeReview")
        wait("Reopened explicit recovery acknowledgement") {
            guard let sheet = other.attachedSheet?.contentView else { return false }
            sheet.layoutSubtreeIfNeeded()
            return namedNativeControl(sheet, role: "AXButton", name: acknowledge)?.enabled == true
        }
        let review = other.attachedSheet!.contentView!
        precondition(namedNativeControl(review, role: "AXButton", name: acknowledge)?.press() == true)
        wait("Recovery acknowledged") { !reopened.busy && !reopened.repairUnconfirmed }
        precondition(reopened.repairSourceID.isEmpty && reopened.repairTargetID.isEmpty)
        wait("Review cancel control") {
            review.layoutSubtreeIfNeeded()
            return namedNativeControl(review, role: "AXButton", name: localization.localized("host.cancel"))?.enabled == true
        }
        precondition(namedNativeControl(review, role: "AXButton", name: localization.localized("host.cancel"))?.press() == true)
        wait("Review sheet closes") { other.attachedSheet == nil }
        other.performClose(nil)
        wait("Reopened workspace released") { reopened.workspaceID == nil && !session.currentStatus.busy }
        session.stop()
    }
}
