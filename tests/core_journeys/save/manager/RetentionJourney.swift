@testable import TrainerCore

import AppKit
import SwiftUI
import TrainerCore

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs(message + "\n", stderr); exit(1) }
}
private func pump(_ seconds: TimeInterval = 0.08) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}
private func wait(_ description: String, _ condition: () -> Bool) {
    recordPhase("retention.wait: \(description)")
    let deadline = Date().addingTimeInterval(8)
    while !condition() {
        check(Date() < deadline, description)
        pump(0.01)
    }
}
private func fields(in view: NSView) -> [NSTextField] {
    if let field = view as? NSTextField { return [field] }
    return view.subviews.flatMap(fields)
}
private func edit(_ field: NSTextField, in window: NSWindow, text: String, submit: Bool) {
    check(window.makeFirstResponder(field), "could not focus \(field.placeholderString ?? "field")")
    guard let editor = field.currentEditor() as? NSTextView else { check(false, "missing actual field editor"); return }
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    if submit { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    // The native editor has delivered the change. Let SwiftUI render the
    // corresponding controls before inspecting Save or its disabled reason.
    window.contentView?.layoutSubtreeIfNeeded()
}
private func requests(_ command: String, log: URL) -> [[String: Any]] {
    let data = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return data.split(separator: "\n").compactMap {
        (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }.filter { $0["command"] as? String == command }
}
private func press(_ root: Any, title: String) {
    guard let control = namedNativeControl(root, role: "AXButton", name: title) else {
        print(nativeAccessibilityControls(root).map { "\($0.role ?? "?") | \($0.label ?? "") | \($0.text ?? "")" }.joined(separator: "\n"))
        check(false, "missing actual button \(title)"); return
    }
    check(control.enabled && control.press(), "actual button did not press: \(title)")
}
// SwiftUI presents `.alert` as an AppKit alert, whose buttons are real controls.
private func alertButtons(_ view: NSView) -> [NSButton] {
    (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(alertButtons)
}
private func hasText(_ root: Any, _ text: String) -> Bool {
    nativeAccessibilityControls(root).contains { $0.role == "AXStaticText" && $0.text == text }
}
private func hostRect(_ control: NativeAccessibilityControl, in host: NSView, window: NSWindow) -> NSRect {
    host.convert(window.convertFromScreen(control.frame), from: nil)
}

private final class HostSaveStubModel: ObservableObject, TrainerHostModel {
    let connected = false
    let connectionStatus: TrainerConnectionStatus = .disconnected
    let connectionDetailText = TrainerTextToken(key: "host.modules.title")
    let hostActionsEnabled = false
    func connectFromHost(reason: TrainerHostConnectReason) {}
    func disconnectFromHost() {}
    func refreshFromHost() {}
    func prepareForTermination(completion: @escaping () -> Void) { completion() }
}

private struct ManagementProbeView: View {
    @Environment(\.trainerManagementGroups) private var managementGroups
    let onCapture: ([TrainerManagementGroup]) -> Void

    var body: some View {
        TrainerManagementGroups(groups: managementGroups)
            .onAppear { onCapture(managementGroups?.groups ?? []) }
    }
}

private enum HostSaveProbeBridge {
    nonisolated(unsafe) static var captured: [TrainerManagementGroup]?
    nonisolated(unsafe) static var supplySaveOverride = false
    nonisolated(unsafe) static var moduleSaveActionCalls = 0
}

private struct HostUnsupportedSaveModule: FixtureWorkbench {
    static let descriptor = GameModuleDescriptor(
        id: "host-no-save", displayName: "Host No Save",
        targetProcessName: "MGTNoSuchTarget", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1,
        supportsSaveManagement: false
    )
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> HostSaveStubModel { HostSaveStubModel() }
    static func makeManagementCatalog(
        model: HostSaveStubModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        TrainerManagementCatalog(saveManagement: TrainerManagementAction(
            id: "module-save", title: "Module bypass", icon: .controls,
            action: { HostSaveProbeBridge.moduleSaveActionCalls += 1 }
        ))
    }
    static func makeContent(model: HostSaveStubModel) -> some View {
        ManagementProbeView { HostSaveProbeBridge.captured = $0 }
    }
    static let presentationKeyPrefix = "hostNoSaveFixture."
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

private struct HostSupportedSaveModule: FixtureWorkbench {
    static let descriptor = GameModuleDescriptor(
        id: "host-save", displayName: "Host Save",
        targetProcessName: "MGTNoSuchTarget", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1,
        supportsSaveManagement: true
    )
    static let presentation = TrainerGamePresentation()
    static func makeModel(services: TrainerModuleServices) -> HostSaveStubModel { HostSaveStubModel() }
    static func makeManagementCatalog(
        model: HostSaveStubModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        guard HostSaveProbeBridge.supplySaveOverride else { return nil }
        return TrainerManagementCatalog(saveManagement: TrainerManagementAction(
            id: "module-save", title: "Module bypass", icon: .controls,
            action: { HostSaveProbeBridge.moduleSaveActionCalls += 1 }
        ))
    }
    static func makeContent(model: HostSaveStubModel) -> some View {
        ManagementProbeView { HostSaveProbeBridge.captured = $0 }
    }
    static let presentationKeyPrefix = "hostSaveFixture."
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

enum RetentionJourney {
    @MainActor
    static func run(_ args: [String]) throws {
        recordPhase("retention.start")
        check(args.count == 3, "expected Swift worker and module manifest")
        _ = NSApplication.shared
        prepareNativeFixture()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [], forceKillDelay: 0.1)))
        let descriptor = GameModuleDescriptor(id: "reference_fixture", displayName: "Fixture",
            targetProcessName: "", targetBundleIdentifier: "", expectedHostProtocolVersion: 6,
            expectedModuleProtocolVersion: 1, supportsSaveManagement: true)
        try session.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[2]),
                          applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        defer { session.stop(suppressTerminationError: true) }
        let model = TrainerSaveManagerModel(session: session)
        let log = URL(fileURLWithPath: args[2]).deletingLastPathComponent().appendingPathComponent("commands.jsonl")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let tools = TrainerToolWindowStore()
        let window = tools.open(id: "manager", title: localization.localized("host.saveManagement"),
                                localization: localization, theme: .standard) {
            model.windowContent()
        }
        window.setContentSize(NSSize(width: 830, height: 1000))
        let host = window.contentView!
        wait("initial real Save state did not arrive") { !model.busy && model.snapshots.count == 1 }
        check(model.error.isEmpty && model.storageUsage?.automaticCount == 1, "fixture backup was not automatic")
        pump()
        host.layoutSubtreeIfNeeded()
        let initialBytes = ByteCountFormatter.string(fromByteCount: Int64(model.storageUsage!.snapshotBytes), countStyle: .binary)
        let zeroBytes = ByteCountFormatter.string(fromByteCount: 0, countStyle: .binary)
        func hasSingleBackupSummary() -> Bool {
            hasText(host, "1 file") && hasText(host, "1 backup · \(initialBytes) in files")
                && hasText(host, "Automatic retention pool: 1 copy · \(initialBytes); protected pre-edit copies: 0 · \(zeroBytes)")
        }
        check(hasSingleBackupSummary(), "one file, backup or automatic copy used plural English")
        localization.language = .zhCN
        wait("Chinese backup totals did not follow the current language") {
            hasText(host, "1 个文件") && hasText(host, "备份 1 份 · 文件字节数 \(initialBytes)")
                && hasText(host, "自动保留池 1 份 · \(initialBytes)；受保护的编辑前备份 0 份 · \(zeroBytes)")
        }
        localization.language = .en
        wait("English backup totals were not restored") { hasSingleBackupSummary() }
        func openPolicy() -> NSView {
            press(host, title: localization.localized("host.save.retention.title"))
            wait("Automatic Backups did not open its native sheet") { window.attachedSheet?.contentView != nil }
            let view = window.attachedSheet!.contentView!
            wait("retention editor did not mount") {
                let inputs = fields(in: view).filter { $0.isEditable }
                return window.attachedSheet?.isVisible == true && inputs.count == 2 && inputs.allSatisfy { !$0.stringValue.isEmpty }
            }
            return view
        }
        let saveTitle = localization.localized("host.save.retention.save")
        let observed = model.retention
        for gesture in [FixtureSheetGesture.returnKey, .escape, .parentClick] {
            recordPhase("retention.policy.\(gesture)")
            let draft = openPolicy()
            let sheet = window.attachedSheet!
            check(sheet.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
                  "retention sheet does not use the shipped App appearance")
            let count = fields(in: draft).first { $0.placeholderString == localization.localized("host.save.retention.count") }!
            let original = count.stringValue
            edit(count, in: sheet, text: "3", submit: false)
            check(count.currentEditor() != nil, "missing active policy editor")
            recordPhase("retention.policy.\(gesture).send")
            gesture.send(toSheetOf: window)
            switch gesture {
            case .returnKey:
                wait("Return did not commit the field without dismissing the policy") {
                    window.attachedSheet === sheet && count.currentEditor() == nil && count.stringValue == "3"
                }
            case .escape:
                wait("Escape did not cancel only the active field") {
                    window.attachedSheet === sheet && count.currentEditor() == nil && count.stringValue == original
                }
            case .parentClick:
                pump()
                check(window.attachedSheet === sheet && (count.currentEditor()?.string ?? count.stringValue) == "3",
                      "blocked parent click dismissed or discarded the policy draft")
            }
            check(!model.busy && model.retention == observed && requests("core.save.set_retention", log: log).isEmpty,
                  "\(gesture) saved a policy draft")
            if gesture == .escape {
                FixtureSheetGesture.escape.send(toSheetOf: window)
            } else {
                press(draft, title: localization.localized("host.cancel"))
            }
            wait("explicit Cancel did not close the policy") { window.attachedSheet == nil }
            check(model.retention == observed && requests("core.save.set_retention", log: log).isEmpty,
                  "explicit Cancel saved policy")
        }
        let abandonedPolicy = openPolicy()
        let abandonedCount = fields(in: abandonedPolicy).first { $0.placeholderString == localization.localized("host.save.retention.count") }!
        edit(abandonedCount, in: window.attachedSheet!, text: "3", submit: true)
        let abandonedSave = namedNativeControl(abandonedPolicy, role: "AXButton", name: saveTitle)!
        check(abandonedSave.enabled, "policy draft could not be saved")
        press(abandonedPolicy, title: localization.localized("host.cancel"))
        wait("abandoned policy did not close") { window.attachedSheet == nil }
        let sheetContent = openPolicy()
        _ = abandonedSave.press()
        check(!model.busy && requests("core.save.set_retention", log: log).isEmpty,
              "a retired Save Policy button changed the current policy")
        let sheet = window.attachedSheet!
        let count = fields(in: sheetContent).first { $0.placeholderString == localization.localized("host.save.retention.count") }!
        let bytes = fields(in: sheetContent).first { $0.placeholderString == localization.localized("host.save.retention.bytes") }!
        check(count.stringValue == "20" && bytes.stringValue == "256", "initial policy did not render")
        edit(count, in: sheet, text: "0", submit: true)
        pump() // Give an unintended Return submission a chance to reach the Worker.
        let saveButton = namedNativeControl(sheetContent, role: "AXButton", name: saveTitle)
        check(saveButton?.enabled == false,
              "invalid count left the actual Save Policy button enabled")
        let invalidPolicy = localization.localized("host.save.retention.invalid")
        check(saveButton?.help == invalidPolicy,
              "disabled Save Policy button missing invalid policy AXHelp: \(String(describing: saveButton?.help))")
        check(hasText(sheetContent, invalidPolicy), "invalid policy reason is not visible without hover")
        check(requests("core.save.set_retention", log: log).isEmpty, "Return unexpectedly saved invalid policy")
        edit(count, in: sheet, text: "3", submit: true)
        check(count.currentEditor() == nil && count.stringValue == "3", "Return did not commit the native count field")
        edit(bytes, in: sheet, text: "2", submit: false)
        sheet.makeFirstResponder(nil)
        pump()
        check(bytes.currentEditor() == nil && bytes.stringValue == "2", "blur did not commit native byte budget")
        check(requests("core.save.set_retention", log: log).isEmpty, "editing policy dispatched before Save")

        // A real backend observation changes both values while one input owns a draft.
        edit(count, in: sheet, text: "4", submit: false)
        var observationDone = false
        session.send("fixture.observe_policy", operation: "fixture observation", announceSuccess: false,
                     completion: { observationDone = $0 })
        wait("background policy observation did not finish") { observationDone }
        model.refresh()
        wait("Save state refresh did not finish") { !model.busy && model.retention?.maxCount == 9 }
        pump()
        check((count.currentEditor() as? NSTextView)?.string == "4" && count.stringValue == "4",
              "background observation replaced the focused native draft")
        check(bytes.stringValue == "8", "unfocused native value did not refresh from observation")
        check(requests("core.save.set_retention", log: log).isEmpty, "background observation committed the draft")
        press(sheetContent, title: saveTitle)
        pump() // Observe the sheet while the Worker deliberately holds its reply.
        check(model.busy && window.attachedSheet != nil, "Save sheet closed before the backend acknowledgement")
        wait("Save acknowledgement did not close the sheet") { !model.busy && window.attachedSheet == nil }
        check(model.retention?.maxCount == 4 && model.retention?.maxBytes == 8 * 1024 * 1024,
              "actual Save button did not commit focused draft and refreshed byte budget")
        let commits = requests("core.save.set_retention", log: log)
        let params = commits.last?["params"] as? [String: Any]
        check(commits.count == 1 && params?["maxCount"] as? Int == 4 && params?["maxBytes"] as? Int == 8 * 1024 * 1024,
              "native Save dispatched unexpected policy values")
        wait("acknowledged policy feedback was not presented") {
            hasText(host, localization.localized("host.save.notice.retentionSaved"))
        }

        // Worker policies are exact bytes, including partial MiB. Changing
        // only copies must not round a valid budget up or disable Save.
        let partialMiB = 1_048_577
        let largestBudget = 9_007_199_254_740_991
        for original in [partialMiB, largestBudget] {
            let initialBytes = original == partialMiB ? 4 * 1024 * 1024 : original
            model.configureRetention(maxCount: 4, maxBytes: initialBytes)
            wait("byte policy not observed") { !model.busy && model.retention?.maxBytes == initialBytes }
            let policy = openPolicy()
            let policyWindow = window.attachedSheet!
            let copies = fields(in: policy).first { $0.placeholderString == localization.localized("host.save.retention.count") }!
            let budget = fields(in: policy).first { $0.placeholderString == localization.localized("host.save.retention.bytes") }!
            check(budget.stringValue == (original == partialMiB ? "4" : "8589934592"), "incorrect displayed MiB")
            if original == partialMiB {
                edit(budget, in: policyWindow, text: "3", submit: false)
                model.configureRetention(maxCount: 4, maxBytes: partialMiB)
                wait("new byte budget not observed") { !model.busy && model.retention?.maxBytes == partialMiB }
                check(budget.currentEditor()?.string == "3", "refresh replaced the focused budget draft")
                budget.currentEditor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                wait("Escape did not restore the latest budget") { budget.stringValue == "2" }
            }
            edit(copies, in: policyWindow, text: "7", submit: true)
            press(policy, title: saveTitle)
            wait("count-only change was not saved") {
                !model.busy && window.attachedSheet == nil && model.retention?.maxCount == 7
            }
            check(model.retention?.maxBytes == original, "count-only edit rounded the observed bytes")
        }
        let explicitPolicy = openPolicy()
        let explicitBudget = fields(in: explicitPolicy).first { $0.placeholderString == localization.localized("host.save.retention.bytes") }!
        for invalid in ["0", "-1", String(Int.max), String(UInt64.max)] {
            edit(explicitBudget, in: window.attachedSheet!, text: invalid, submit: true)
            check(namedNativeControl(explicitPolicy, role: "AXButton", name: saveTitle)?.enabled == false,
                  "invalid MiB limit left Save enabled")
        }
        edit(explicitBudget, in: window.attachedSheet!, text: "3", submit: true)
        press(explicitPolicy, title: saveTitle)
        wait("explicit whole MiB edit did not reach the Worker") {
            !model.busy && window.attachedSheet == nil && model.retention?.maxBytes == 3 * 1024 * 1024
        }

        // Exercise the actual popup and NSMenuItem target/action. Select
        // only after this menu enters AppKit's tracking loop.
        func popups(_ view: NSView) -> [NSPopUpButton] {
            if let popup = view as? NSPopUpButton { return [popup] }
            return view.subviews.flatMap(popups)
        }
        func openBackupMenu(_ use: @escaping @MainActor (NSMenu) -> Void) {
            check(nativeAccessibilityControls(host).contains {
                $0.role == "AXMenuButton" && $0.help == localization.localized("host.more") && $0.enabled
            }, "missing enabled actual backup overflow control")
            guard let popup = popups(host).first, let menu = popup.menu else {
                check(false, "missing actual backup overflow popup"); return
            }
            var used = false
            let observer = NotificationCenter.default.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main
            ) { notification in
                MainActor.assumeIsolated {
                    guard let tracking = notification.object as? NSMenu else { return }
                    RunLoop.main.perform(inModes: [.eventTracking]) {
                        MainActor.assumeIsolated {
                            use(tracking)
                            used = true
                            tracking.cancelTrackingWithoutAnimation()
                        }
                    }
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            popup.performClick(nil)
            wait("actual backup menu did not open") { used }
        }
        func selectBackupAction(_ title: String) {
            openBackupMenu { menu in
                guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
                    check(false, "missing actual menu item \(title)"); return
                }
                check(menu.items[index].isEnabled, "actual menu item was disabled: \(title)")
                menu.performActionForItem(at: index)
            }
        }
        selectBackupAction(localization.localized("host.save.keepBackup"))
        wait("protection acknowledgement did not refresh") { !model.busy && model.snapshots.first?.protected == true }
        check(model.storageUsage?.automaticCount == 0 && model.storageUsage?.protectedCount == 1,
              "protection did not refresh automatic/protected usage")
        check(requests("core.save.protect", log: log).count == 1,
              "actual protection menu did not dispatch once")
        wait("protection feedback was not presented") {
            hasText(host, localization.localized("host.save.notice.protectionSaved"))
        }
        let usage = model.storageUsage!
        let usageText = localization.localized("host.save.usage.automatic", arguments: ["0",
            ByteCountFormatter.string(fromByteCount: 0, countStyle: .binary), "1",
            ByteCountFormatter.string(fromByteCount: Int64(usage.protectedBytes), countStyle: .binary)])
        check(hasText(host, usageText), "actual automatic/protected usage text did not refresh")
        selectBackupAction(localization.localized("host.save.allowAutomaticCleanup"))
        wait("return-to-cleanup acknowledgement did not refresh") {
            !model.busy && model.snapshots.first?.protected == false
        }
        check(model.storageUsage?.automaticCount == 1 && model.storageUsage?.protectedCount == 0,
              "allowing cleanup did not restore automatic pool usage")
        let protectionRequests = requests("core.save.protect", log: log)
        let protectionParams = protectionRequests.compactMap { $0["params"] as? [String: Any] }
        check(protectionParams.count == 2 && protectionParams[0]["protected"] as? Bool == true &&
              protectionParams[1]["protected"] as? Bool == false,
              "native protection actions did not dispatch their explicit intent")

        func openRestore() -> NSView {
            press(host, title: localization.localized("host.restore"))
            wait("Restore confirmation sheet did not open") { window.attachedSheet?.contentView != nil }
            let view = window.attachedSheet!.contentView!
            wait("Preserve Current checkbox did not mount in restore confirmation sheet") {
                namedNativeControl(view, role: "AXCheckBox", name: localization.localized("host.save.preserveCurrent")) != nil
            }
            return view
        }
        let interruptedReview = openRestore()
        let interruptedAction = namedNativeControl(interruptedReview, role: "AXButton", name: localization.localized("host.restore"))!
        var interrupted = false
        session.send("fixture.interrupted_restore", operation: "fixture interruption", announceSuccess: false,
                     completion: { interrupted = $0 })
        wait("interrupted restore fixture did not complete") { interrupted }
        model.refresh()
        wait("malformed restore claim hid the complete inventory") {
            !model.busy && model.pendingRestore?.indeterminate == true && !model.snapshots.isEmpty
        }
        wait("another interrupted restore left the review actionable") {
            namedNativeControl(interruptedReview, role: "AXButton", name: localization.localized("host.restore"))?.enabled == false
        }
        _ = interruptedAction.press()
        check(!model.busy && requests("core.save.restore", log: log).isEmpty, "an invalidated Restore sent a request")
        FixtureSheetGesture.escape.send(toSheetOf: window)
        wait("interrupted review did not close") { window.attachedSheet == nil }
        check(model.pendingRestore?.snapshotID == nil && model.error.isEmpty,
              "unavailable restore intent was required to display recovery state")
        check(hasText(host, localization.localized("host.save.pendingIndeterminate")),
              "indeterminate pending restore text missing")
        let unresolvedID = model.snapshots[0].id
        check(!model.canDelete(unresolvedID), "missing restore ID exposed backup deletion")
        openBackupMenu { menu in
            let delete = menu.items.first { $0.title == localization.localized("host.delete") }
            check(delete?.isEnabled == false, "unresolved restore left the actual Delete action enabled")
        }
        model.delete(ids: [unresolvedID])
        pump()
        check(!model.busy && requests("core.save.delete", log: log).isEmpty,
              "unresolved restore dispatched a backup deletion")
        press(host, title: localization.localized("host.clearStatus"))
        wait("actual Clear status did not clear the unresolved claim") {
            !model.busy && model.pendingRestore == nil
        }
        check(requests("core.save.cancel_staged", log: log).count == 1,
              "recovery button did not send the explicit cancellation once")
        check(model.canDelete(unresolvedID), "resolved restore still blocked backup deletion")

        // History section, localized snapshot presentation, and header/footer button order.
        check(hasText(host, localization.localized("host.save.history")), "Backup History section title missing")
        check(hasText(host, "Auto Snapshot"), "English localized automatic snapshot name missing")
        check(hasText(host, "Localized detail"), "English localized snapshot detail missing")
        check(hasText(host, "1 file"),
              "snapshot file count missing")

        let refreshBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.refresh"))
        let createBackupBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.save.createBackup"))
        let openFolderBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.save.openFolder"))
        let doneBtn = namedNativeControl(host, role: "AXButton", name: localization.localized("host.done"))
        check(refreshBtn?.enabled == true && createBackupBtn?.enabled == true &&
              openFolderBtn?.enabled == true && doneBtn?.enabled == true,
              "Save Manager header/footer buttons missing or disabled")
        let refreshRect = hostRect(refreshBtn!, in: host, window: window)
        let createBackupRect = hostRect(createBackupBtn!, in: host, window: window)
        let doneRect = hostRect(doneBtn!, in: host, window: window)
        check(refreshRect.maxX <= createBackupRect.minX,
              "Refresh button was not ordered before Create Backup in header")
        check(doneRect.minY > createBackupRect.maxY,
              "Done button was not positioned in footer below header")

        // Overflow menu items + inline rename with optimistic pendingRenameNames.
        openBackupMenu { menu in
            for itemTitle in [
                localization.localized("host.rename"),
                localization.localized("host.showInFinder"),
                localization.localized("host.delete"),
            ] {
                guard let item = menu.items.first(where: { $0.title == itemTitle }), item.isEnabled else {
                    check(false, "overflow menu missing enabled item: \(itemTitle)"); return
                }
            }
        }
        selectBackupAction(localization.localized("host.rename"))
        wait("inline rename editor did not mount") { fields(in: host).contains { $0.isEditable } }
        let renameField = fields(in: host).first { $0.isEditable }!
        edit(renameField, in: window, text: "Renamed Backup", submit: true)
        pump() // The optimistic name must persist across a run-loop turn.
        check(model.busy, "rename completed before optimistic display check")
        check(hasText(host, "Renamed Backup"),
              "optimistic rename name did not render while rename request was in flight")
        wait("rename did not finish") { !model.busy }
        let renameRequests = requests("core.save.rename", log: log)
        check(renameRequests.count == 1 && (renameRequests.last?["params"] as? [String: Any])?["name"] as? String == "Renamed Backup",
              "inline rename did not dispatch expected name")
        check(hasText(host, "Renamed Backup"), "renamed snapshot name missing after reply")
        check(hasText(host, localization.localized("host.save.notice.renamed")),
              "rename confirmation notice missing")

        // Bulk selection control and Delete Selected bar.
        let selection = nativeAccessibilityControls(host).first { $0.identifier?.hasPrefix("trainer.save.select.") == true && $0.enabled }
        check(selection?.press() == true, "bulk selection control did not activate")
        wait("bulk selection bar did not render") {
            hasText(host, localization.localized("host.selectedCount", arguments: ["1"]))
        }
        check(namedNativeControl(host, role: "AXButton", name: localization.localized("host.deleteSelected"))?.enabled == true,
              "Delete Selected action missing or disabled")
        let deselection = nativeAccessibilityControls(host).first { $0.identifier == selection?.identifier }
        check(deselection?.press() == true, "bulk selection control did not deactivate")
        wait("bulk selection bar did not dismiss") {
            namedNativeControl(host, role: "AXButton", name: localization.localized("host.deleteSelected")) == nil
        }

        // Hot backup badge, Restore confirmation sheet, and non-indeterminate staged pending banner.
        var setRunningDone = false
        session.send("fixture.set_running", params: ["running": true], operation: "set running", announceSuccess: false,
                     completion: { setRunningDone = $0 })
        wait("fixture.set_running(true) did not complete") { setRunningDone }
        let backupBefore = requests("core.save.backup", log: log).count
        press(host, title: localization.localized("host.save.createBackup"))
        wait("Create Backup did not add hot snapshot") { !model.busy && model.snapshots.count == 2 }
        let totalBytes = ByteCountFormatter.string(fromByteCount: Int64(model.storageUsage!.snapshotBytes), countStyle: .binary)
        check(hasText(host, "2 backups · \(totalBytes) in files"), "multiple backups lost plural English")
        check(requests("core.save.backup", log: log).count == backupBefore + 1,
              "Create Backup button did not dispatch backup command")
        check(hasText(host, localization.localized("host.save.hotBackup")),
              "Live Backup pill badge missing on hot snapshot")

        // A game whose files are only copied while it is closed says so before the click.
        let closedOnly = TrainerSaveManagerModel(session: session, backupNeedsClosedGame: true)
        check(closedOnly.backupIssue == nil, "a backup was refused before the game was seen")
        closedOnly.observeTarget(running: true)
        check(closedOnly.backupIssue == "host.save.error.targetRunning", "a backup was offered that the Worker refuses")
        closedOnly.observeTarget(running: false)
        model.observeTarget(running: true)
        check(closedOnly.backupIssue == nil && model.backupIssue == nil, "a possible backup was refused")

        let cancelledRestore = openRestore()
        let oldRestore = namedNativeControl(cancelledRestore, role: "AXButton", name: localization.localized("host.restore"))!
        let oldPreserve = namedNativeControl(cancelledRestore, role: "AXCheckBox", name: localization.localized("host.save.preserveCurrent"))!
        let restoreSheet = window.attachedSheet!
        check(restoreSheet.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
              "Restore sheet does not use the shipped App appearance")
        check(restoreSheet.defaultButtonCell?.title != localization.localized("host.cancel"),
              "Cancel retains the native default-button appearance")
        for gesture in [FixtureSheetGesture.returnKey, .parentClick] {
            gesture.send(toSheetOf: window)
            pump()
            check(window.attachedSheet === restoreSheet && !model.busy && requests("core.save.restore", log: log).isEmpty,
                  "\(gesture) dismissed or submitted the Restore review without an explicit decision")
        }
        FixtureSheetGesture.escape.send(toSheetOf: window)
        wait("Escape did not cancel Restore review") { window.attachedSheet == nil }
        _ = oldRestore.press()
        press(openRestore(), title: localization.localized("host.cancel"))
        wait("Restore Cancel button did not close") { window.attachedSheet == nil }
        check(!model.busy, "cancelled Restore dispatched a write")
        let restoreSheetContent = openRestore()
        _ = oldPreserve.press()
        _ = oldRestore.press()
        check(!model.busy && requests("core.save.restore", log: log).isEmpty,
              "a retired Restore submitted the new review")
        check(hasText(restoreSheetContent, localization.localized("host.save.preserveCurrentQueued")),
              "restore sheet did not say that a queued restore always keeps the current save")
        press(restoreSheetContent, title: localization.localized("host.restore"))
        wait("Restore confirmation did not stage restore") {
            window.attachedSheet == nil && !model.busy &&
                model.pendingRestore != nil && model.pendingRestore?.indeterminate == false
        }
        let restoreRequests = requests("core.save.restore", log: log)
        check(restoreRequests.count == 1 && (restoreRequests.last?["params"] as? [String: Any])?["preserveCurrent"] as? Bool == true,
              "Restore confirmation did not dispatch preserveCurrent=true")
        check(namedNativeControl(host, role: "AXButton", name: localization.localized("host.cancel"))?.enabled == true,
              "Cancel button missing on non-indeterminate staged restore")
        check(hasText(host, localization.localized("host.save.pendingWaiting", arguments: ["Auto Snapshot"])),
              "staged pending waiting notice with snapshot name missing")
        press(host, title: localization.localized("host.cancel"))
        wait("Cancel did not clear staged restore") { !model.busy && model.pendingRestore == nil }
        var clearRunningDone = false
        session.send("fixture.set_running", params: ["running": false], operation: "clear running", announceSuccess: false,
                     completion: { clearRunningDone = $0 })
        wait("fixture.set_running(false) did not complete") { clearRunningDone }

        // Recovery paths warning banner + Save error banner.
        var seedRecoveryDone = false
        session.send("fixture.seed_recovery", operation: "seed recovery", announceSuccess: false,
                     completion: { seedRecoveryDone = $0 })
        wait("fixture.seed_recovery did not complete") { seedRecoveryDone }
        model.refresh()
        wait("recovery paths did not populate on refresh") { !model.busy && !model.recoveryPaths.isEmpty }
        check(hasText(host, localization.localized("host.save.recoveryCopiesWarning")),
              "recovery copies warning missing")
        check(hasText(host, model.recoveryPaths.joined(separator: "\n")),
              "recovery paths list missing")
        check(namedNativeControl(host, role: "AXButton", name: localization.localized("host.show"))?.enabled == true,
              "Show button missing or disabled for recovery copies")

        // Simulate a backup disappearing after the Manager observed it.
        for command in ["core.save.restore", "core.save.delete"] {
            model.backup(name: "Vanishing backup")
            wait("temporary backup missing") { !model.busy && model.snapshots.count == 3 }
            let vanishing = model.snapshots.first { $0.name == "Vanishing backup" }!
            var removed = false
            session.send("core.save.delete", params: ["snapshotId": vanishing.id],
                         operation: "remove fixture", announceSuccess: false, requiresTrustedTarget: false,
                         completion: { removed = $0 })
            wait("fixture deletion did not succeed") { removed }
            let writes = requests(command, log: log).count
            let reads = requests("core.save.list", log: log).count
            if command == "core.save.restore" {
                model.restore(id: vanishing.id, preserveCurrent: true)
            } else {
                model.delete(ids: [vanishing.id])
            }
            wait("missing snapshot did not surface error for \(command)") {
                !model.busy && model.error == "host.save.error.notFound"
            }
            check(hasText(host, localization.presentation("host.save.error.notFound")),
                  "error banner did not render localized Save error")
            check(model.snapshots.count == 2 && !model.canDelete(vanishing.id) && !model.canRestore(vanishing),
                  "a vanished backup remained eligible after \(command) failed")
            check(requests(command, log: log).count == writes + 1 &&
                  requests("core.save.list", log: log).count == reads + 1 && model.unconfirmedWrites.isEmpty,
                  "a definite \(command) failure should trigger one read and no replay")
        }
        let priorDeletions = requests("core.save.delete", log: log).count

        // Hold one immutable deletion decision even if assistive technology
        // can still deliver events to the manager behind the native alert.
        model.backup(name: "Removal fixture")
        wait("third backup missing") { !model.busy && model.snapshots.count == 3 }
        pump()
        let selectionPrefix = "trainer.save.select."
        let choices = nativeAccessibilityControls(host).filter { $0.identifier?.hasPrefix(selectionPrefix) == true && $0.enabled }
        check(choices.count >= 2, "backup selection controls missing")
        let intended = String(choices[0].identifier!.dropFirst(selectionPrefix.count))
        check(choices[0].press(), "first backup not selected")
        pump()
        func openDeletion() -> NSButton {
            press(host, title: localization.localized("host.deleteSelected"))
            wait("backup deletion confirmation missing") { window.attachedSheet?.contentView != nil }
            return alertButtons(window.attachedSheet!.contentView!).first {
                $0.title == localization.localized("host.deletePermanently")
            }!
        }
        let changed = openDeletion()
        model.rename(model.snapshots.first { $0.id == intended }!, name: "Changed during confirmation")
        wait("rename did not reach confirmation") {
            !model.busy && model.snapshots.contains { $0.id == intended && $0.name == "Changed during confirmation" }
        }
        changed.performClick(nil)
        wait("stale deletion alert did not dismiss") { window.attachedSheet == nil && !model.busy }
        check(requests("core.save.delete", log: log).count == priorDeletions && model.snapshots.count == 3,
              "confirmation deleted a backup changed since the review")
        let approved = openDeletion()
        let alternate = nativeAccessibilityControls(host).first {
            $0.identifier?.hasPrefix(selectionPrefix) == true && $0.identifier != selectionPrefix + intended
        }
        _ = alternate?.press()
        pump()
        _ = namedNativeControl(host, role: "AXButton", name: localization.localized("host.deleteSelected"))?.press()
        pump()
        approved.performClick(nil)
        wait("approved deletion did not finish") { !model.busy && window.attachedSheet == nil }
        let deletions = Array(requests("core.save.delete", log: log).dropFirst(priorDeletions))
        check(deletions.count == 1 && (deletions[0]["params"] as? [String: Any])?["snapshotId"] as? String == intended
              && model.snapshots.count == 2, "a background selection retargeted an open confirmation")

        model.delete(ids: Set(model.snapshots.map(\.id)))
        wait("batch delete notice did not render") {
            !model.busy && model.notice == "host.save.notice.deletedMany"
        }
        check(hasText(host, localization.presentation("host.save.notice.deletedMany", arguments: ["2"])),
              "notice banner did not render formatted noticeArguments")

        func fixture(_ command: String, params: [String: Any] = [:]) {
            var done = false
            session.send(command, params: params, operation: command, announceSuccess: false, completion: { done = $0 })
            wait("\(command) did not complete") { done }
        }
        // Re-read while the native alert still holds the original item.
        // A missing inventory does not prove that a capture is still idle.
        func observe(_ result: [String: Any]) {
            fixture("fixture.next_listing", params: result)
            model.refresh()
            wait("inventory observation did not complete") { !model.busy }
            host.layoutSubtreeIfNeeded()
        }
        // External editor navigation is non-destructive, byte-exact and
        // scrolls the existing history to a real, previously offscreen row.
        let revealID = "backup-caf\u{e9}"
        let history = (0..<20).map { ["id": "nav-\($0)", "name": "History \($0)", "valid": true] as [String: Any] }
        observe(["snapshots": history + [["id": revealID, "name": "Requested backup", "valid": true]]])
        let beforeRevealWrites = requests("core.save.restore", log: log).count + requests("core.save.delete", log: log).count
        let beforeRevealReads = requests("core.save.list", log: log).count
        model.requestReveal(snapshotID: revealID.decomposedStringWithCanonicalMapping)
        wait("wrong Unicode spelling reported as missing") {
            hasText(host, localization.localized("host.save.backupNotFound", arguments: [revealID.decomposedStringWithCanonicalMapping]))
        }
        model.requestReveal(snapshotID: revealID)
        wait("requested history row did not scroll into view") {
            guard let row = nativeAccessibilityControls(host).first(where: { $0.identifier == selectionPrefix + revealID }) else { return false }
            return host.bounds.intersects(hostRect(row, in: host, window: window))
                && !row.selected && !hasText(host, localization.localized("host.selectedCount", arguments: ["1"]))
        }
        check(model.revealRequest?.byteID == Data(revealID.utf8) && window.attachedSheet == nil
                && requests("core.save.restore", log: log).count + requests("core.save.delete", log: log).count == beforeRevealWrites
                && requests("core.save.list", log: log).count == beforeRevealReads,
              "navigating to a backup selected/restored it or sent an unnecessary command")
        model.requestReveal(snapshotID: nil)

        // A backup can disappear and reappear with the same displayed
        // metadata while a native Restore or Delete confirmation is open.
        let returned: [String: Any] = ["snapshots": [["id": "snap-returned", "name": "Returned", "valid": true]]]
        observe(returned)
        let originalBackup = model.snapshots[0]
        let restoreCount = requests("core.save.restore", log: log).count
        let returnedSheet = openRestore()
        let restoreAction = namedNativeControl(returnedSheet, role: "AXButton", name: localization.localized("host.restore"))!
        observe(["snapshots": []])
        observe(returned)
        _ = restoreAction.press()
        check(!model.busy && !model.isCurrent(originalBackup) && model.canRestore(model.snapshots[0]) &&
              requests("core.save.restore", log: log).count == restoreCount,
              "a retired review restored a reappearing backup")
        press(returnedSheet, title: localization.localized("host.cancel"))
        wait("retired Restore did not close") { window.attachedSheet == nil }
        let returnedSelection = nativeAccessibilityControls(host).first { $0.identifier == selectionPrefix + "snap-returned" }
        check(returnedSelection?.press() == true, "could not select the newly listed backup")
        pump()
        let deleteCount = requests("core.save.delete", log: log).count
        let deleteAction = openDeletion()
        observe(["snapshots": []])
        observe(returned)
        deleteAction.performClick(nil)
        wait("retired deletion alert did not dismiss") { window.attachedSheet == nil }
        check(!model.busy && requests("core.save.delete", log: log).count == deleteCount,
              "a retired review deleted a reappearing backup")

        func capture(_ name: String) -> [String: Any] {
            ["kind": "interruptedCapture", "name": name, "path": "/fixture/" + name, "storageBytes": 10]
        }
        let name = ".snapshot-caf\u{e9}"
        let item = capture(name), decomposed = capture(name.decomposedStringWithCanonicalMapping)
        let listing: [String: Any] = ["snapshots": [], "leftovers": [item]]
        let replacements: [(String, [String: Any], Bool)] = [
            ("omitted", ["snapshots": []], false),
            ("failed", ["snapshots": [], "leftovers": [item], "stateRefreshFailed": true], false),
            ("malformed", ["snapshots": [], "leftovers": "unreadable"], false),
            ("duplicate", ["snapshots": [], "leftovers": [item, ["name": name]]], false),
            ("Unicode twins", ["snapshots": [], "leftovers": [item, decomposed]], false),
            ("different spelling", ["snapshots": [], "leftovers": [decomposed]], true),
            ("reused name", listing, true),
        ]
        for (scenario, replacement, eligible) in replacements {
            observe(listing)
            let original = model.leftovers.first!
            let remove = namedNativeControl(host, role: "AXButton", name: localization.localized("host.delete"))!
            check(remove.enabled && remove.press(), "missing current leftover action")
            wait("missing original leftover alert") { window.attachedSheet?.contentView != nil }
            let alert = alertButtons(window.attachedSheet!.contentView!).first {
                $0.title == localization.localized("host.deletePermanently")
            }!
            observe(replacement)
            alert.performClick(nil)
            wait("stale \(scenario) alert did not close") { window.attachedSheet == nil }
            _ = remove.press()
            pump()
            model.deleteLeftover(original)
            check(!model.busy && window.attachedSheet == nil && requests("core.save.delete_leftover", log: log).isEmpty,
                  "retired \(scenario) action removed a leftover or started a fresh review")
            check(model.leftovers.filter(model.canDeleteLeftover).count == (eligible ? 1 : 0),
                  "wrong leftover eligibility after \(scenario)")
        }
        // Leftovers are named, sized and removed one at a time by the player.
        fixture("fixture.seed_leftovers")
        model.refresh()
        wait("leftovers did not reach Save Management") { !model.busy && model.leftovers.count == 2 }
        check(model.pendingRestore == nil && model.error.isEmpty, "a set-aside restore still looked queued")
        check(hasText(host, localization.localized("host.save.leftover.setAsideRestore")), "set-aside restore was not reported")
        check(hasText(host, localization.localized("host.save.leftover.interruptedCapture")), "interrupted capture was not reported")
        check(hasText(host, localization.localized("host.save.usage.interrupted", arguments: ["1",
            ByteCountFormatter.string(fromByteCount: 10, countStyle: .binary)])), "interrupted capture bytes were not counted")
        for remaining in [1, 0] {
            press(host, title: localization.localized("host.delete"))
            wait("leftover deletion was not confirmed first") { window.attachedSheet != nil }
            check(requests("core.save.delete_leftover", log: log).count == 1 - remaining, "leftover was deleted before confirmation")
            let confirmation = alertButtons(window.attachedSheet!.contentView!)
                .first { $0.title == localization.localized("host.deletePermanently") }
            check(confirmation?.isEnabled == true, "leftover confirmation has no delete button")
            confirmation?.performClick(nil)
            wait("leftover was not deleted") {
                !model.busy && window.attachedSheet == nil && model.leftovers.count == remaining
            }
        }
        check(hasText(host, localization.localized("host.save.notice.leftoverDeleted")), "leftover deletion notice missing")

        // Documents from a later version are named as such and offer nothing that would change them.
        fixture("fixture.seed_later_version")
        model.refresh()
        wait("later-version backup was not observed") { !model.busy && model.snapshots.first?.newerSchemaVersion == "2" }
        check(hasText(host, localization.localized("host.save.newerBackup", arguments: ["2"])), "later backup looked damaged")
        check(!hasText(host, localization.localized("host.save.invalidBackup")), "later backup was reported as failed")
        check(hasText(host, localization.localized("host.save.pendingNewer", arguments: ["2"])), "later queued restore was not reported")
        check(hasText(host, localization.localized("host.save.retention.warning.policy_newer")), "later policy was not reported")
        for title in ["host.cancel", "host.clearStatus"] {
            check(namedNativeControl(host, role: "AXButton", name: localization.localized(title)) == nil,
                  "\(title) was offered for a later version's restore")
        }
        for title in ["host.restore", "host.save.retention.title"] {
            check(namedNativeControl(host, role: "AXButton", name: localization.localized(title))?.enabled == false,
                  "\(title) was available for a later version's document")
        }
        var laterMenu = [String]()
        openBackupMenu { laterMenu = $0.items.map(\.title) }
        check(laterMenu.contains(localization.localized("host.showInFinder")), "later backup could not be located")
        for title in ["host.rename", "host.delete"] {
            check(!laterMenu.contains(localization.localized(title)), "\(title) was offered for a later version's backup")
        }
        fixture("fixture.clear_later_version")
        model.refresh()
        wait("later backup did not leave the Manager") { !model.busy && model.snapshots.isEmpty && model.pendingRestore == nil }

        // AppKit keeps a menu alive while it tracks the user's choice.
        // SwiftUI may rebind that same NSMenuItem to a replacement row.
        let automatic: [String: Any] = ["id": "snap-caf\u{e9}", "name": "Reviewed", "valid": true,
                                        "origin": "automaticPreEdit", "protected": true, "retentionEligible": true]
        func revised(_ key: String, _ value: String) -> [String: Any] {
            ["snapshots": [automatic.merging([key: value]) { _, new in new }]]
        }
        let changes: [(String, [String: Any])] = [
            ("renamed", revised("name", "Replacement")),
            ("Unicode", revised("id", "snap-cafe\u{301}")),
            ("failed", ["snapshots": [automatic], "stateRefreshFailed": true]),
            ("newer", revised("newerSchemaVersion", "2")),
        ]
        for (reason, change) in changes {
            observe(["snapshots": [automatic]])
            let before = requests("core.save.protect", log: log).count
            openBackupMenu { menu in
                let title = localization.localized("host.save.allowAutomaticCleanup")
                guard let action = menu.items.first(where: { $0.title == title }), action.isEnabled else {
                    check(false, "missing cleanup action before \(reason) refresh: \(menu.items.map(\.title))"); return
                }
                observe(change)
                if let index = menu.items.firstIndex(where: { $0 === action }), action.isEnabled {
                    menu.performActionForItem(at: index)
                }
            }
            pump()
            check(!model.busy && requests("core.save.protect", log: log).count == before,
                  "a stale menu item released protection after the \(reason) observation")
        }

        window.close()

        // TrainerHostView + TrainerHostSidebarCard Save Management wiring.
        let fixtureHome = log.deletingLastPathComponent()
        HostSaveProbeBridge.captured = nil
        let unsupportedContext = FixtureGameContext<HostUnsupportedSaveModule>(session: session,
            logSink: TrainerLogSink(gameID: HostUnsupportedSaveModule.descriptor.id, homeDirectory: fixtureHome))
        check(unsupportedContext.resolvedManagementCatalog(localization: localization)?.saveManagement == nil,
              "module override exposed the unsupported Host Save slot")
        let unsupportedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 780),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        unsupportedWindow.isReleasedWhenClosed = false
        let unsupportedHost = NSHostingView(
            rootView: unsupportedContext.content
                .environmentObject(localization)
                .trainerTheme(.standard)
        )
        unsupportedWindow.contentView = unsupportedHost
        unsupportedWindow.orderFront(nil)
        wait("unsupported TrainerHostView did not mount management environment") {
            HostSaveProbeBridge.captured != nil
        }
        check(HostSaveProbeBridge.captured?.flatMap(\.actions).contains(where: { $0.id == "saveManagement" }) == false,
              "supportsSaveManagement=false exposed saveManagement action")
        unsupportedWindow.close()

        HostSaveProbeBridge.captured = nil
        let supportedContext = FixtureGameContext<HostSupportedSaveModule>(session: session,
            logSink: TrainerLogSink(gameID: HostSupportedSaveModule.descriptor.id, homeDirectory: fixtureHome))
        let defaultCatalog = supportedContext.resolvedManagementCatalog(localization: localization)
        check(defaultCatalog?.saveManagement != nil && defaultCatalog?.log != nil &&
                defaultCatalog?.logHistory != nil && defaultCatalog?.clearLogs != nil,
              "nil module catalog omitted Host management capabilities")
        HostSaveProbeBridge.supplySaveOverride = true
        let reservedSaveAction = supportedContext.resolvedManagementCatalog(localization: localization)?.saveManagement
        check(reservedSaveAction?.id == "saveManagement",
              "module override replaced the Host Save action")
        HostSaveProbeBridge.supplySaveOverride = false
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 780),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        let supportedHost = NSHostingView(
            rootView: supportedContext.content
                .environmentObject(localization)
                .trainerTheme(.standard)
        )
        hostWindow.contentView = supportedHost
        hostWindow.orderFront(nil)

        let sidebarWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        sidebarWindow.isReleasedWhenClosed = false
        let sidebarHost = NSHostingView(
            rootView: TrainerHostSidebarCard(context: supportedContext, selected: true, onSelect: {})
                .environmentObject(localization)
                .trainerTheme(.standard)
        )
        sidebarWindow.contentView = sidebarHost
        sidebarWindow.orderFront(nil)
        pump()
        sidebarHost.layoutSubtreeIfNeeded()
        let saveMgmtTitle = localization.localized("host.saveManagement")
        check(!hasText(sidebarHost, saveMgmtTitle) &&
              namedNativeControl(sidebarHost, role: "AXButton", name: saveMgmtTitle) == nil,
              "Host sidebar unexpectedly presented Save Management")

        var capturedSaveAction: TrainerManagementAction? {
            HostSaveProbeBridge.captured?.flatMap(\.actions).first(where: { $0.id == "saveManagement" })
        }
        wait("supported TrainerHostView did not mount management environment") {
            capturedSaveAction != nil
        }
        // Use the tool window's real minimum sizing. A stack of interrupted
        // saves and a bulk selection must still leave the footer in reach.
        let captures = (1...25).map { capture(".snapshot-\($0)") }
        fixture("fixture.next_listing", params: ["snapshots": [automatic], "leftovers": captures])
        let listsBeforeOpen = requests("core.save.list", log: log).count
        capturedSaveAction?.perform()
        wait("Save Management tool window did not open and refresh") {
            requests("core.save.list", log: log).count == listsBeforeOpen + 1 &&
                !supportedContext.saveManager.busy &&
                NSApp.windows.contains(where: {
                    $0.title == saveMgmtTitle &&
                        $0.contentView.map { hasText($0, localization.localized("host.save.history")) } == true
                })
        }
        let manager = NSApp.windows.first { $0.title == saveMgmtTitle && supportedContext.toolWindows.owns($0) }!
        let content = manager.contentView!
        let ownerAction = supportedContext.toolWindows.actions(localization: localization, theme: .standard).saveManagement
        check(ownerAction?.canOpen() == true, "Save Editor cannot reach its own game's manager")
        let expectedBackup = supportedContext.saveManager.snapshots[0]
        ownerAction?.open(expectedBackup.id)
        wait("owner navigation did not reuse its Save Management window") {
            supportedContext.saveManager.revealRequest?.byteID == expectedBackup.byteID
                && manager.isVisible && supportedContext.toolWindows.owns(manager)
        }
        check(requests("core.save.list", log: log).count == listsBeforeOpen + 1 && manager.attachedSheet == nil,
              "context navigation reopened or altered the existing manager")
        let size = NSSize(width: 780, height: 740)
        manager.setContentSize(size)
        let selectionControl = nativeAccessibilityControls(content).first { $0.identifier?.hasPrefix(selectionPrefix) == true }
        check(selectionControl?.press() == true, "backup was unreachable below interrupted saves")
        wait("selection did not appear under interrupted saves") {
            hasText(content, localization.localized("host.selectedCount", arguments: ["1"]))
        }
        let done = namedNativeControl(content, role: "AXButton", name: localization.localized("host.done"))!
        check(supportedContext.saveManager.leftovers.count == captures.count &&
              manager.contentMinSize.height <= size.height && content.bounds.height <= size.height &&
              content.bounds.contains(hostRect(done, in: content, window: manager)),
              "interrupted saves pushed Done outside the manager")
        supportedContext.toolWindows.closeAll()
        pump()
        // The page frame does not redraw for Host state, so the mounted group
        // list must follow it alone.
        var mountedSaveEnabled: Bool? {
            supportedHost.layoutSubtreeIfNeeded()
            return nativeAccessibilityControls(supportedHost)
                .first { $0.identifier == "trainer.management.saveManagement" }?.enabled
        }
        wait("mounted Save Management button did not become available") { mountedSaveEnabled == true }
        supportedContext.beginTermination()
        wait("mounted Save Management button ignored a Host-only change") { mountedSaveEnabled == false }
        let listsBeforeTermination = requests("core.save.list", log: log).count
        check(reservedSaveAction?.isEnabled == false, "captured Host Save action ignored shutdown")
        reservedSaveAction?.perform()
        pump()
        check(requests("core.save.list", log: log).count == listsBeforeTermination &&
                HostSaveProbeBridge.moduleSaveActionCalls == 0,
              "captured reserved action bypassed Host shutdown")
        sidebarWindow.close()
        hostWindow.close()
        print("core_save_retention_controls_ok")
    }
}
