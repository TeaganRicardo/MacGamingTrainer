import AppKit
import Combine
import Foundation
import SwiftUI
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

@MainActor
private func wait(_ message: @autoclosure () -> String, _ ready: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        if ready() { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    fail("timed out: " + message())
}

/// A Core with no game compiled in opens a separately built pack from the
/// Modules folder, shows it, and sends its declared commands.
@main
struct DeclaredPackJourney {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        enableNativeAccessibility()
        let defaults = InMemoryDefaults()
        let localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        localization.language = .en
        var log: [String] = []
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        let library = TrainerPackLibrary(application: application, defaults: defaults) { log.append($0) }
        let installed = BackendDataLayout.home.appendingPathComponent("Library/Application Support/MacGamingTrainer/Modules/reference")
        let blocker = try TrainerBackendSession(packLocation: GamePackLocation.loadStandalonePack(at: installed))
        guard blocker.hasTargetOwnership else { fail("Could not acquire the actual fixture's target lock") }
        library.start()
        guard application.contexts.map(\.id) == ["reference_pack"], application.contexts[0].moduleVersion.hasPrefix("1.0.0-"),
              application.selectedGameID == "reference_pack" else {
            fail("Wrong packs opened: \(log)")
        }
        // Damaged files, the same game twice, and a different game that claims the same text keys.
        guard log.contains(where: { $0.hasPrefix("Game pack damaged refused:") && $0.contains("workbench.json") }),
              library.rows.contains(where: { $0.id == "second-copy" && $0.status == .refused(.init(key: "host.modules.refused.otherCopy")) }),
              log.contains("Game pack same-keys refused: second_pack 1.0.0, presentationPrefix."),
              log.contains(where: { $0.hasPrefix("Game pack invalid-workbench-version refused:") && $0.contains("workbenchVersion must be an integer") }),
              log.contains(where: { $0.hasPrefix("Game pack invalid-locale-version refused:") && $0.contains("unsupported schemaVersion") }),
              log.contains(where: { $0.hasPrefix("Game pack duplicate-locale-key refused:") && $0.contains("Duplicate JSON key") }) else {
            fail("Unusable packs were not explained: \(log)")
        }
        guard let context = application.context(id: "reference_pack")?.typed(as: TrainerPackGame.self) else { fail("No pack context") }
        let model = context.model
        let host = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard).environmentObject(localization).trainerDismissTextEditingOnClickAway())
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)

        func control(_ id: String) -> NativeAccessibilityControl? {
            nativeAccessibilityControls(host).first { $0.identifier == id }
        }
        func press(_ id: String) {
            // The page takes no click during a request or while its last sheet closes.
            wait("a click on \(id)") { control(id).map { $0.enabled && $0.press() } == true }
        }
        func field(_ id: String, in view: NSView) -> NSTextField? {
            // Some native controls identify their field by the displayed title.
            if let field = view as? NSTextField, field.accessibilityIdentifier() == id || field.placeholderString == id { return field }
            return view.subviews.lazy.compactMap { field(id, in: $0) }.first
        }
        func popup(_ id: String, in view: NSView) -> NSPopUpButton? {
            if let popup = view as? NSPopUpButton, popup.accessibilityIdentifier() == id { return popup }
            return view.subviews.lazy.compactMap { popup(id, in: $0) }.first
        }
        func options(_ id: String) -> [NSMenuItem] { popup(id, in: host)?.itemArray.filter { $0.representedObject != nil } ?? [] }
        /// What the closed picker shows.
        func picked(_ id: String) -> String? { (popup(id, in: host)?.cell as? NSPopUpButtonCell)?.menuItem?.title }
        func pick(_ option: String, _ id: String) {
            // An earlier pick can replace the menu; wait for the option itself.
            wait("the option \(option) in \(id)") {
                popup(id, in: host)?.isEnabled == true && options(id).contains { $0.representedObject as? String == option && $0.isEnabled }
            }
            guard let item = options(id).first(where: { $0.representedObject as? String == option }), item.isEnabled,
                  NSApp.sendAction(item.action!, to: item.target, from: item) else { fail("Could not pick \(option) in \(id)") }
        }
        /// Type into the mounted field and leave it, as a click elsewhere does.
        func type(_ text: String, _ id: String) {
            wait("the field \(id)") { field(id, in: host)?.isEnabled == true }
            let target = field(id, in: host)!
            guard window.makeFirstResponder(target), let editor = target.currentEditor() as? NSTextView else { fail("Could not edit \(id)") }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            guard window.makeFirstResponder(nil) else { fail("Could not leave \(id)") }
        }
        func typeSearch(_ query: String, _ id: String) {
            func fields(in view: NSView) -> [NSTextField] {
                (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields(in:))
            }
            func input() -> NSTextField? {
                guard let node = control(id), node.role == "AXTextField", node.enabled else { return nil }
                if let text = field(id, in: host) ?? node.object as? NSTextField { return text }
                // SwiftUI can expose a logical AX node instead of its native
                // NSTextField. Match that specific on-screen control, never
                // the other resource panel's identical localized placeholder.
                let center = NSPoint(x: node.frame.midX, y: node.frame.midY)
                let matching = fields(in: host).filter {
                    !$0.isHiddenOrHasHiddenAncestor && $0.isEditable && $0.isEnabled &&
                        !node.frame.isEmpty && $0.accessibilityFrame().contains(center)
                }
                return matching.count == 1 ? matching[0] : nil
            }
            wait("the identified native resource search \(id)") { input()?.isEnabled == true }
            let target = input()!
            guard window.makeFirstResponder(target), let editor = target.currentEditor() as? NSTextView else {
                fail("Could not edit native resource search \(id)")
            }
            editor.insertText(query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            guard window.makeFirstResponder(nil) else { fail("Could not leave \(id)") }
        }
        func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
        func reason(_ id: String) -> String? {
            TrainerPackGame.workbenchSearch(model: model)!.search("", localization).first { $0.id == "control." + id }?.unavailableReason
        }
        func shows(gold: String, gifts: String) -> Bool {
            field("Gold", in: host)?.stringValue == gold && field("Gifts Received", in: host)?.stringValue == gifts
        }
        func text(_ key: String) -> Bool {
            nativeAccessibilityControls(host).contains { $0.role == "AXStaticText" && $0.text == key }
        }

        wait("the Worker's first report") { shows(gold: "100", gifts: "0") }
        guard text("Sample Switch"), context.connectionStatusCard(onLaunch: nil).connectionMode == .offlineOnly else {
            fail("The declared page was not rendered")
        }

        // The mounted page uses readiness from the actual Worker, not merely
        // the presence of declaration commands. No fake game is launched.
        let readinessTrace = BackendDataLayout.directory(gameID: "reference_pack", home: URL(fileURLWithPath: NSHomeDirectory()))
            .appendingPathComponent("admission-commands.txt")
        func readinessCommands(_ name: String) -> Int {
            ((try? String(contentsOf: readinessTrace, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0 == name }.count
        }
        guard readinessCommands("fixture_observe") > 0, readinessCommands("status") == 0 else {
            fail("An occupied startup used the ordinary live status route")
        }
        // Startup still applies a staged save; a request refused as busy is never sent.
        wait("the startup requests are done") { !context.session.currentStatus.busy }
        // The gold and the power card both show this lock. Only gold's is hidden.
        func featureLocks() -> Int {
            nativeAccessibilityControls(host).filter { $0.role == "AXButton" && $0.identifier == "trainer.lock.enabled" }.count
        }
        let passiveBefore = readinessCommands("fixture_observe"), diagnosticsBefore = readinessCommands("diagnostics")
        model.runDiagnostics()
        wait("passive diagnostics during real ownership conflict") {
            Set(model.management.checks.map(\.id)) == ["session", "profiles"] && readinessCommands("fixture_observe") == passiveBefore + 1 &&
                !context.session.currentStatus.busy
        }
        guard readinessCommands("diagnostics") == diagnosticsBefore else { fail("Locked diagnostics dispatched its live command") }
        // A report that was asked for before the game changed says nothing about the next one.
        model.runDiagnostics()
        context.session.invalidateTargetObservation()
        model.management.checks = []
        wait("the retired passive report") {
            readinessCommands("fixture_observe") >= passiveBefore + 2 && !context.session.currentStatus.busy
        }
        guard model.management.checks.isEmpty else { fail("A retired passive report was shown") }
        let ownedGeneration = model.controlGeneration("enabled")
        guard !context.session.hasTargetOwnership, readinessCommands("fixture_reacquire") == 0 else {
            fail("Startup acquired an occupied session or ran its reacquire handler")
        }
        context.connectionStatusCard(onLaunch: nil).onRefresh()
        guard !context.session.hasTargetOwnership, readinessCommands("fixture_reacquire") == 0 else {
            fail("An unsuccessful ownership attempt sent the reacquire command")
        }
        // This independent blocker has never started a Worker.
        blocker.releaseTargetOwnership()
        context.connectionStatusCard(onLaunch: nil).onRefresh()
        guard model.controlGeneration("enabled") != ownedGeneration else {
            fail("Reacquiring ownership left stale edits authorized")
        }
        wait("actual target ownership reacquisition receipt") {
            context.session.hasTargetOwnership && readinessCommands("fixture_reacquire") == 1 &&
                model.state != nil && !context.session.currentStatus.busy
        }
        let beforeOrdinaryRefresh = readinessCommands("status")
        context.connectionStatusCard(onLaunch: nil).onRefresh()
        wait("ordinary refresh after owning the target") {
            readinessCommands("status") == beforeOrdinaryRefresh + 1 && !context.session.currentStatus.busy
        }
        guard readinessCommands("fixture_reacquire") == 1 else { fail("Ordinary refresh repeated reacquisition") }

        let ordinaryDiagnostics = readinessCommands("diagnostics"), passiveAfter = readinessCommands("fixture_observe")
        model.runDiagnostics()
        wait("normal diagnostics with actual ownership") {
            readinessCommands("diagnostics") == ordinaryDiagnostics + 1 && !context.session.currentStatus.busy
        }
        guard readinessCommands("fixture_observe") == passiveAfter else { fail("Normal diagnostics used the passive route") }

        guard model.hostCurrentIssues == [.init(id: "reference.ready", text: .init(key: "referencePack.error.notRunning"),
                                                title: .init(key: "referencePack.health"))], !model.hostActionsEnabled,
              model.canRefreshFromHost, model.launchActionFromHost == nil, model.primaryConnectionAction == nil else { fail("Observed readiness or current issue was not applied") }
        model.connectFromHost(reason: .manual)
        model.disconnectFromHost()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard readinessCommands("fixture_connect") == 0, readinessCommands("fixture_disconnect") == 0,
              readinessCommands("fixture_launch") == 0 else { fail("Unready session action dispatched") }
        model.send("fixture_readiness", params: ["mode": "launchOwned", "hide": true], operation: "readiness fixture")
        wait("observed owned launch and hidden numeric lock") {
            model.connectionMode == .launchOwned && model.launchActionFromHost != nil &&
            featureLocks() == 1 && model.hostCurrentIssues.isEmpty && !context.session.currentStatus.busy
        }
        model.connectFromHost(reason: .manual)
        model.launchActionFromHost?()
        wait("the admitted launch reached only the fixture Worker") {
            readinessCommands("fixture_launch") == 1 && !context.services.launch.isPending &&
            context.session.currentStatus.errorCode == "fixture_launch_refused"
        }
        guard readinessCommands("fixture_connect") == 0 else { fail("Launch-owned state admitted an attachment") }

        model.send("fixture_readiness", params: ["mode": "attachable", "hide": false], operation: "readiness fixture")
        wait("exact Worker notice, restored single lock, attachable session") {
            model.connectionMode == .attachable && featureLocks() == 2 &&
            context.services.feedback.notice?.text.key == "referencePack.readinessChanged" &&
            context.services.feedback.notice?.tone == .information && !context.session.currentStatus.busy
        }
        model.connectFromHost(reason: .manual)
        wait("actual newly admitted connection request") { readinessCommands("fixture_connect") == 1 && !context.session.currentStatus.busy }
        guard model.launchActionFromHost == nil else { fail("Attachable-only receipt offered launch") }
        model.send("fixture_readiness", params: ["mode": "offlineOnly", "hide": false], operation: "readiness fixture")
        wait("the original offline sample") { model.connectionMode == .offlineOnly && !context.session.currentStatus.busy }
        context.services.feedback.clearNotice()

        // A known native action refusal can be reported by a successful
        // observation or by the structured error state. Neither may turn
        // into a generic completed toast or discard the underlying failure.
        model.send("fixture_readiness", params: ["mode": "offlineOnly", "hide": false, "warning": true], operation: "native warning")
        wait("actual semantic warning survives the success envelope") {
            context.services.feedback.notice?.text.key == "referencePack.readinessChanged" &&
                context.services.feedback.notice?.tone == .warning && !context.session.currentStatus.busy
        }
        context.services.feedback.clearNotice()
        model.send("fixture_readiness", params: ["mode": "offlineOnly", "hide": false, "warning": true, "refuse": true], operation: "native refusal")
        wait("actual failed receipt retains warning and structured error") {
            context.services.feedback.notice?.text.key == "referencePack.readinessChanged" &&
                context.services.feedback.notice?.tone == .warning && context.session.currentStatus.errorCode == "fixture_native_refused" &&
                !context.session.currentStatus.busy
        }
        model.send("fixture_readiness", params: ["mode": "offlineOnly", "hide": false], operation: "native warning clears")
        wait("a subsequent real receipt clears the error") { context.session.currentStatus.errorCode == nil && !context.session.currentStatus.busy }
        context.services.feedback.clearNotice()

        // These reads and edits use the actual installed fixture Worker.
        let resource = model.workbench.resourceEditors.first { $0.id == "resources" }!
        let dynamic = model.workbench.resourceEditors.first { $0.id == "dynamicResources" }!
        let resourceTrace = BackendDataLayout.directory(gameID: "reference_pack", home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
            .appendingPathComponent("admission-commands.txt")
        func resourceCommands(_ command: String) -> Int {
            ((try? String(contentsOf: resourceTrace, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0 == command }.count
        }
        let picker = "trainer.resource.resources.item", amount = "trainer.resource.resources.amount"
        let lock = "trainer.resource.resources.lock", dynamicAmount = "trainer.resource.dynamicResources.amount"
        wait("both catalog observations, each once") {
            field(amount, in: host)?.stringValue == "7" && field(dynamicAmount, in: host)?.stringValue == "3" &&
            !context.session.currentStatus.busy
        }
        // Regaining the target retired the live addresses once, so that list was read again.
        guard resourceCommands("read_static") == 1, resourceCommands("read_dynamic") == 2,
              options(picker).count == 3, options(picker).contains(where: { $0.title.contains("Shell") }) else {
            fail("Resource directories did not open, or were read more than once")
        }
        // The page-wide catalog uses the same bilingual item directory and
        // reveals an individual native picker choice without dispatching.
        let global = TrainerPackGame.workbenchSearch(model: model)!
        let resourceLog = try String(contentsOf: resourceTrace, encoding: .utf8)
        typeSearch("Shell", "trainer.resource.resources.search")
        wait("local filter excludes the unreported item") { options(picker).count == 1 }
        global.query.wrappedValue = "未知 202"
        guard let missing = global.search("未知 202", localization).first(where: { $0.title == "Unknown" }),
              !missing.isAvailable, missing.canNavigate else { fail("Missing individual bilingual global resource result") }
        var revealedSection: String?
        global.reveal(missing) { revealedSection = $0 }
        wait("global navigation clears local search and reveals the native missing item") {
            options(picker).count == 3 && field(amount, in: host)?.stringValue == ""
                && field(amount, in: host)?.isEnabled == false
                && options(picker).contains { $0.state == .on && $0.representedObject as? String == "other/202" }
        }
        guard revealedSection == missing.sectionID, global.query.wrappedValue.isEmpty else { fail("Global resource navigation did not reveal its section") }
        localization.language = .zhCN
        guard let shell = global.search("Shell 201", localization).first(where: { $0.title == "贝壳" }),
              shell.isAvailable, shell.canNavigate else { fail("Other-language global resource lookup missing") }
        global.reveal(shell) { revealedSection = $0 }
        wait("global navigation selected the exact reported resource") {
            field(amount, in: host)?.stringValue == "0" && field(amount, in: host)?.isEnabled == true
                && options(picker).contains { $0.state == .on && $0.representedObject as? String == "other/201" }
        }
        localization.language = .en
        guard try String(contentsOf: resourceTrace, encoding: .utf8) == resourceLog else {
            fail("Individual resource navigation dispatched a Worker request")
        }

        pick("other/202", picker)
        wait("absent resource stays blank and disabled") {
            field(amount, in: host)?.stringValue == "" && field(amount, in: host)?.isEnabled == false
        }
        pick("other/201", picker)
        wait("explicit zero is editable") {
            field(amount, in: host)?.stringValue == "0" && field(amount, in: host)?.isEnabled == true
        }
        guard resourceCommands("set_resource") == 0 else { fail("Selecting a resource wrote a value") }
        type("12", amount)
        wait("the exact typed static item receipt") { field(amount, in: host)?.stringValue == "12" && resourceCommands("set_resource") == 1 }
        press(lock)
        wait("selected item locked") { model.resourceReading(resource, item: "other/201")?.locked == true && resourceCommands("lock_resource") == 1 }
        press(lock)
        wait("selected item unlocked") { model.resourceReading(resource, item: "other/201")?.locked == false && resourceCommands("lock_resource") == 2 }

        // A lock's actual choice/command, not the amount editor's precision,
        // governs its admission. A delayed callback may never invert a newer
        // rendered lock state in either direction.
        model.send("advance_resource", params: ["mode": "precision"], operation: "resource precision")
        wait("unrepresentable amount with independent native lock") {
            model.resourceReading(resource, item: "other/201")?.value == .integer(Int64.max) &&
                model.resourceIssue(resource, item: "other/201") == .precision &&
                model.resourceIssue(resource, item: "other/201", lock: true) == nil &&
                field(amount, in: host)?.isEnabled == false && control(lock)?.enabled == true &&
                !context.session.currentStatus.busy
        }
        let renderedUnlocked = model.resourceLockGeneration(resource, item: "other/201")
        let numericGeneration = model.resourceGeneration(resource, item: "other/201")
        press(lock)
        wait("lock admitted without writable amount") {
            model.resourceReading(resource, item: "other/201")?.locked == true &&
                resourceCommands("lock_resource") == 3 && !context.session.currentStatus.busy
        }
        model.toggleResourceLock(resource, item: "other/201", locked: false, generation: renderedUnlocked)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard resourceCommands("lock_resource") == 3 else { fail("A stale rendered unlock inverted the new lock") }
        press(lock)
        wait("lock independently released") {
            model.resourceReading(resource, item: "other/201")?.locked == false &&
                resourceCommands("lock_resource") == 4 && !context.session.currentStatus.busy
        }
        let beforeLostLock = model.resourceLockGeneration(resource, item: "other/201")
        model.send("advance_resource", params: ["mode": "hideLocks"], operation: "lock receipt absent")
        wait("lock readback absent") { model.resourceReading(resource, item: "other/201")?.locked == nil && !context.session.currentStatus.busy }
        model.send("advance_resource", params: ["mode": "showLocks"], operation: "lock receipt restored")
        wait("same lock value returned") {
            model.resourceReading(resource, item: "other/201")?.locked == false && !context.session.currentStatus.busy
        }
        guard model.resourceGeneration(resource, item: "other/201") == numericGeneration,
              model.resourceLockGeneration(resource, item: "other/201") != beforeLostLock else {
            fail("Lock-only retirement invalidated numeric drafts or reused its old callback")
        }
        model.toggleResourceLock(resource, item: "other/201", locked: false, generation: beforeLostLock)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard resourceCommands("lock_resource") == 4 else { fail("A lost and restored lock accepted an older callback") }
        model.send("advance_resource", params: ["mode": "restoreAmount"], operation: "resource precision reset")
        wait("normal amount after precise lock test") { field(amount, in: host)?.stringValue == "12" && !context.session.currentStatus.busy }

        // A real independent Worker reply that was admitted before a native
        // retirement must not repopulate static OR dynamic readings. Check
        // synchronously at receipt settlement, before the next current read.
        var retiredReceipt = false
        model.send("read_dynamic", params: [:], operation: "retired independent receipt", interaction: .observation,
                   announceSuccess: false, reply: { reply in
            guard reply.success, !context.session.acceptsCurrentReply(reply),
                  model.resourceReading(resource, item: "other/201") == nil,
                  model.resourceReading(dynamic, item: "runtime") == nil,
                  model.resourceCatalog(resource)?.items.count == 3 else {
                fail("A retired independent receipt restored resource authority")
            }
            retiredReceipt = true
        })
        var retiredFailure = false
        model.send("advance_resource", params: ["mode": "staleFailure"], operation: "retired independent failure",
                   interaction: .observation, announceSuccess: false, reply: { reply in
            guard !reply.success, !context.session.acceptsCurrentReply(reply),
                  model.resourceReading(resource, item: "other/201") == nil,
                  model.resourceReading(dynamic, item: "runtime") == nil else {
                fail("A retired independent error state restored resource authority")
            }
            retiredFailure = true
        })
        let priorObservations = resourceCommands("status") + resourceCommands("fixture_observe")
        model.retireReadings()
        guard model.resourceReading(resource, item: "other/201") == nil,
              model.resourceReading(dynamic, item: "runtime") == nil else {
            fail("Static resource readings survived retirement")
        }
        wait("two stale independent receipts and one current resource observation") {
            retiredReceipt && retiredFailure && model.resourceReading(resource, item: "other/201")?.value == .integer(12) &&
                model.resourceReading(dynamic, item: "runtime") != nil && !context.session.currentStatus.busy
        }
        guard resourceCommands("status") + resourceCommands("fixture_observe") == priorObservations + 1 else {
            fail("Multiple stale receipts repeated the owner observation")
        }

        // A Worker cannot change the address behind an already verified
        // directory token within the same owner. A fresh exact match recovers.
        let reusedWrites = resourceCommands("set_resource")
        let originalAddress = model.resourceCatalog(dynamic)?.items.first?.params["item"]
        model.send("advance_resource", params: ["mode": "sameVersion"], operation: "same-version mutation")
        wait("same-version altered catalog rejected") { model.state == nil && !context.session.currentStatus.busy }
        guard model.resourceCatalog(dynamic)?.items.first?.params["item"] == originalAddress else {
            fail("Same-version directory changed the authoritative address")
        }
        model.setResource(dynamic, item: "runtime", to: 9, generation: model.resourceGeneration(dynamic, item: "runtime"))
        guard resourceCommands("set_resource") == reusedWrites else { fail("Rejected directory authorized a write") }
        model.send("advance_resource", params: ["mode": "sameVersionRestore"], operation: "restore matching directory")
        wait("matching catalog recovers resource authority") {
            model.resourceCatalog(dynamic)?.items.first?.params["item"] == originalAddress &&
                model.resourceReading(dynamic, item: "runtime") != nil && !context.session.currentStatus.busy
        }

        // A compact reply with an unlisted item may trigger a new directory
        // read, but it cannot erase this owner's immutable token evidence.
        let beforeCompact = resourceCommands("read_dynamic")
        model.send("advance_resource", params: ["mode": "unknownCompact"], operation: "unknown compact item")
        wait("unknown compact item and altered same-token full directory rejected") {
            model.state == nil && resourceCommands("read_dynamic") == beforeCompact + 1 && !context.session.currentStatus.busy
        }
        guard model.resourceCatalog(dynamic)?.items.first?.params["item"] == originalAddress else {
            fail("A compact miss erased the old directory identity")
        }
        model.send("advance_resource", params: ["mode": "sameVersionRestore"], operation: "compact directory restored")
        wait("identical full directory restores after compact miss") {
            model.resourceReading(dynamic, item: "runtime") != nil && !context.session.currentStatus.busy
        }

        // An intervening version does not let the same owner recycle an
        // earlier token with a different native address.
        model.send("advance_resource", params: ["mode": "visitNextVersion"], operation: "second catalog version")
        wait("second version verified") {
            model.state?.controls[dynamic.id]?.resource?.catalogVersion == "v2" && !context.session.currentStatus.busy
        }
        model.send("advance_resource", params: ["mode": "reuseOldVersion"], operation: "reused old catalog version")
        wait("old version with changed address refused") { model.state == nil && !context.session.currentStatus.busy }
        model.send("advance_resource", params: ["mode": "sameVersionRestore"], operation: "old directory unchanged")
        wait("identical older version revalidated") {
            model.state?.controls[dynamic.id]?.resource?.catalogVersion == "v1" &&
                model.resourceCatalog(dynamic)?.items.first?.params["item"] == originalAddress &&
                model.resourceReading(dynamic, item: "runtime") != nil && !context.session.currentStatus.busy
        }
        guard resourceCommands("set_resource") == reusedWrites else { fail("Rejected version acquired a resource write") }

        // A real, definite refusal retires the save. The failed receipt itself
        // carries the new owner and asks for fresh readings; do not leave both
        // editors permanently busy or read stock ahead of observing that owner.
        let refusedOwner = model.resourceGeneration(resource, item: "other/201")
        let beforeStatus = resourceCommands("status"), beforeStatic = resourceCommands("read_static")
        let beforeDynamic = resourceCommands("read_dynamic"), beforeRefusal = resourceCommands("set_resource")
        type("13", amount)
        wait("a refused item action and exactly one fresh owned observation") {
            model.resourceReading(resource, item: "other/201")?.value == .integer(17) &&
                field(amount, in: host)?.isEnabled == true && !context.session.currentStatus.busy &&
                resourceCommands("status") == beforeStatus + 1 &&
                resourceCommands("read_static") == beforeStatic + 1 &&
                resourceCommands("read_dynamic") == beforeDynamic + 1
        }
        model.setResource(resource, item: "other/201", to: 21, generation: refusedOwner)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard resourceCommands("set_resource") == beforeRefusal + 1,
              resourceCommands("status") == beforeStatus + 1,
              resourceCommands("read_static") == beforeStatic + 1,
              resourceCommands("read_dynamic") == beforeDynamic + 1 else {
            fail("The refused owner dispatched or an observation retried")
        }
        let searchID = "trainer.resource.resources.search"
        wait("the two distinct resource search fields") {
            control(searchID)?.role == "AXTextField" &&
                control("trainer.resource.dynamicResources.search")?.role == "AXTextField"
        }
        typeSearch("贝壳 Shell 201", searchID)
        wait("bilingual tokenized resource search") { options(picker).compactMap { $0.representedObject as? String } == ["other/201"] }
        typeSearch("", searchID)
        wait("resource search cleared") { options(picker).count == 3 }

        model.send("advance_resource", params: ["mode": "unbind"], operation: "version-bound address")
        wait("dynamic address with no opaque binding") {
            model.resourceIssue(dynamic, item: "runtime") == nil &&
                model.state?.controls[dynamic.id]?.binding == nil &&
                model.resourceReading(dynamic, item: "runtime")?.binding == nil && !context.session.currentStatus.busy
        }
        let oldDynamicGeneration = model.resourceGeneration(dynamic, item: "runtime")
        let oldStaticGeneration = model.resourceGeneration(resource, item: "other/201")
        let beforeQueuedEdits = resourceCommands("set_resource")
        model.send("advance_resource", params: ["mode": "normal"], operation: "resource fixture", interaction: .observation)
        guard context.session.currentStatus.busy,
              model.resourceIssue(dynamic, item: "runtime") == nil,
              model.resourceIssue(resource, item: "other/201") == nil else { fail("A valid edit could not queue behind the observation") }
        // These admitted edits must be checked again against the first
        // receipt's new owner/catalog before the actual Worker gets them.
        model.setResource(dynamic, item: "runtime", to: 98, generation: oldDynamicGeneration)
        model.setResource(resource, item: "other/201", to: 99, generation: oldStaticGeneration)
        wait("new version of the same display item") {
            model.state?.controls[dynamic.id]?.resource?.catalogVersion == "v2" &&
            model.resourceCatalog(dynamic)?.items.first?.params["item"] == .integer(302) &&
            field(dynamicAmount, in: host)?.isEnabled == true && !context.session.currentStatus.busy
        }
        let writes = resourceCommands("set_resource")
        guard writes == beforeQueuedEdits else { fail("A queued resource address crossed the new catalog receipt") }
        model.setResource(dynamic, item: "runtime", to: 100, generation: oldDynamicGeneration)
        model.setResource(resource, item: "other/201", to: 100, generation: oldStaticGeneration)
        guard resourceCommands("set_resource") == writes else { fail("Retired resource bindings dispatched") }
        type("8", dynamicAmount)
        wait("new native address received only after catalog refresh") {
            model.resourceReading(dynamic, item: "runtime")?.value == .integer(8) && resourceCommands("set_resource") == writes + 1
        }

        model.send("advance_resource", params: ["mode": "collision"], operation: "resource fixture")
        wait("colliding parameter rejects the selected item") {
            model.state?.controls[dynamic.id]?.resource?.catalogVersion == "v3" &&
            model.resourceIssue(resource, item: "other/201")?.key == "host.workbench.unreadable" && !context.session.currentStatus.busy
        }
        model.setResource(resource, item: "other/201", to: 50, generation: model.resourceGeneration(resource, item: "other/201"))
        guard resourceCommands("set_resource") == writes + 1 else { fail("Binding replaced a native item parameter") }

        let observations = resourceCommands("read_dynamic")
        model.send("advance_resource", params: ["mode": "fail"], operation: "resource fixture")
        wait("one explicit catalog read failed") {
            resourceCommands("read_dynamic") == observations + 1 && !context.session.currentStatus.busy && field(dynamicAmount, in: host)?.isEnabled == false
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        guard resourceCommands("read_dynamic") == observations + 1 else { fail("A failed resource read polled") }
        model.refreshFromHost()
        wait("next eligible status can recover the directory") {
            model.resourceCatalog(dynamic)?.items.first?.params["item"] == .integer(304) &&
            field(dynamicAmount, in: host)?.stringValue == "3" && resourceCommands("read_dynamic") == observations + 2
        }


        // A different Worker deliberately repeats the old version string and
        // immediately reports a reading, but has a different native address.
        // Last-known names may stay visible; its first version-only receipt
        // cannot authorize a write from the old catalog.
        let replacement = resourceTrace.deletingLastPathComponent().appendingPathComponent("resource-replacement")
        try! "4".write(to: replacement, atomically: true, encoding: .utf8)
        let beforeReplacement = resourceCommands("read_dynamic")
        let beforeReplacementEdits = resourceCommands("set_resource")
        wait("Worker can restart") { context.backendRestartAllowed }
        context.restartBackend()
        wait("same-version replacement requires the directory; first read failed") {
            resourceCommands("read_dynamic") == beforeReplacement + 1 &&
            model.state?.controls[dynamic.id]?.resource?.catalogVersion == "v4" &&
            model.resourceReading(dynamic, item: "runtime") == nil &&
            field(dynamicAmount, in: host)?.isEnabled == false && !context.session.currentStatus.busy
        }
        guard model.resourceCatalog(dynamic)?.items.first?.params["item"] == .integer(304) else {
            fail("Detached display directory unexpectedly vanished")
        }
        model.setResource(dynamic, item: "runtime", to: 100, generation: model.resourceGeneration(dynamic, item: "runtime"))
        guard resourceCommands("set_resource") == beforeReplacementEdits else { fail("Unverified old native address dispatched") }
        model.refreshFromHost()
        wait("replacement directory and reading verified") {
            resourceCommands("read_dynamic") == beforeReplacement + 2 &&
            model.resourceCatalog(dynamic)?.items.first?.params["item"] == .integer(1304) &&
            field(dynamicAmount, in: host)?.isEnabled == true
        }
        type("18", dynamicAmount)
        wait("replacement command uses the new native address") {
            model.resourceReading(dynamic, item: "runtime")?.value == .integer(18) &&
            resourceCommands("set_resource") == beforeReplacementEdits + 1
        }
        try! FileManager.default.removeItem(at: replacement)
        // The replacement Worker starts from the fixture's first readiness again.
        model.send("fixture_readiness", params: ["mode": "offlineOnly", "hide": false], operation: "readiness fixture")
        wait("the replacement Worker's offline sample") { model.hostCurrentIssues.isEmpty && !context.session.currentStatus.busy }
        context.services.feedback.clearNotice()

        // The same mounted editor shares five typed inputs and two commands.
        // These cases use the installed Worker's exact owner and parameter checks.
        let choiceEditor = model.workbench.editors.first { $0.id == "editorFixture" }!
        let editorSearch = TrainerPackGame.workbenchSearch(model: model)!
        let editorResults = editorSearch.search("", localization)
        guard let panelEntry = editorResults.first(where: { $0.id == "control." + choiceEditor.id }),
              choiceEditor.inputs.allSatisfy({ input in
                  editorResults.contains { $0.id == "control." + input.id && $0.title == localization.string(input.title)
                      && $0.sectionID == panelEntry.sectionID && $0.canNavigate }
              }) else { fail("Scoped editor input destinations were lost from search") }
        let acquire = choiceEditor.rows.first { $0.id == "editorAcquire" }!
        let remove = choiceEditor.rows.first { $0.id == "editorRemove" }!
        let subjectInput = choiceEditor.inputs.first { $0.id == "editSubject" }!
        let gradeInput = choiceEditor.inputs.first { $0.id == "editGrade" }!
        let levelInput = choiceEditor.inputs.first { $0.id == "editLevel" }!
        let editorTrace = BackendDataLayout.directory(gameID: "reference_pack", home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
            .appendingPathComponent("admission-commands.txt")
        func editorCalls(_ command: String) -> Int {
            ((try? String(contentsOf: editorTrace, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0 == command }.count
        }
        wait("five-field choice editor is mounted") {
            picked("trainer.input.editSource") == "Alpha" && picked("trainer.input.editGrade") == "Rare" &&
                field("trainer.input.editLevel", in: host)?.stringValue == "2"
        }
        guard (model.inputRevisions[levelInput.id] ?? 0) == 0 else { fail("Initial editor observation advanced its input revision") }
        pick("a2", "trainer.input.editSubject")
        wait("a different owner in the same source has exactly one input revision") {
            model.inputRevisions[levelInput.id] == 1 &&
            field("trainer.input.editLevel", in: host)?.isEnabled == true
        }
        let retiredOne = model.inputGeneration(levelInput, in: acquire)
        model.retireEdits()
        guard model.canEdit(levelInput, in: acquire) else { fail("The replacement input should be editable") }
        model.type("5", for: levelInput, in: acquire, generation: retiredOne)
        guard model.drafts[levelInput.id] == nil, model.inputGeneration(levelInput, in: acquire) != retiredOne else {
            fail("A single input revision collided with its owner's next generation")
        }
        wait("the original owner is restored after retirement") { picked("trainer.input.editSubject") == "First owner" }
        let oldLevel = model.inputGeneration(levelInput, in: acquire)
        // Both owners show 2, so nothing visible tells when the field belongs to the restored one.
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        type("4", "trainer.input.editLevel")
        wait("the chosen level remains a local draft") {
            model.value(of: levelInput, in: acquire) == .integer(4)
        }
        let staleRemove = model.actionIntent(remove), staleRemoveGeneration = model.controlGeneration(remove.id)
        model.search("第二对象", for: subjectInput, names: localization)
        wait("search reaches a different source without choosing it") {
            picked("trainer.input.editSource") == "Alpha" && options("trainer.input.editSubject").contains { $0.representedObject as? String == "b" }
        }
        pick("b", "trainer.input.editSubject")
        model.search("", for: subjectInput, names: localization)
        wait("dependent grade adjusted and unsupported level omitted") {
            picked("trainer.input.editGrade") == "Common" && popup("trainer.input.editGrade", in: host)?.isEnabled == false
                && field("trainer.input.editLevel", in: host) == nil && control("trainer.action.editorRemove") == nil
        }
        model.type("5", for: levelInput, in: acquire, generation: oldLevel)
        guard model.drafts[levelInput.id] == nil, editorCalls("editor_acquire") == 0 else { fail("Switching owner wrote or retained a draft") }
        model.perform(remove, intent: staleRemove, generation: staleRemoveGeneration)
        guard editorCalls("editor_remove") == 0 else { fail("Old subject button dispatched") }
        press("trainer.action.editorAcquire")
        wait("the adjusted grade requires explicit review") { model.actionIntent(acquire).button.key == "referencePack.health" }
        guard editorCalls("editor_acquire") == 0 else { fail("The adjusted setting was silently dispatched") }
        press("trainer.action.editorAcquire")
        wait("the Worker accepted only B's typed fields") { value("editorAcquire") == .integer(1) && editorCalls("editor_acquire") == 1 }

        pick("alpha", "trainer.input.editSource")
        pick("a", "trainer.input.editSubject")
        wait("the compatible grade survives and A gets its own level") {
            model.value(of: gradeInput, in: acquire) == .string("common") &&
                field("trainer.input.editLevel", in: host)?.stringValue == "2" &&
                control("trainer.action.editorRemove")?.text == "Remove First"
        }
        model.type("9", for: levelInput, in: acquire, generation: model.inputGeneration(levelInput, in: acquire))
        guard model.unavailableReason(acquire) != nil else { fail("Dynamic upper bound did not refuse a draft") }
        model.perform(acquire, intent: model.actionIntent(acquire), generation: model.controlGeneration(acquire.id))
        guard editorCalls("editor_acquire") == 1 else { fail("Out-of-range level reached Worker") }
        type("3", "trainer.input.editLevel")
        press("trainer.action.editorAcquire")
        wait("actual A acquisition carries its new level") { value("editorAcquire") == .integer(2) && editorCalls("editor_acquire") == 2 }

        pick("rare", "trainer.input.editGrade")
        model.send("editor_narrow", params: [:], operation: "fixture catalog changed")
        wait("same subject loses a selected option") {
            model.value(of: gradeInput, in: acquire) == .string("common") && !context.session.currentStatus.busy
        }
        press("trainer.action.editorAcquire")
        wait("same-subject fallback requires review") { model.actionIntent(acquire).button.key == "referencePack.health" }
        guard editorCalls("editor_acquire") == 2 else { fail("A removed option wrote its automatic fallback") }
        press("trainer.action.editorAcquire")
        wait("the reviewed fallback arrives in the real Worker") { value("editorAcquire") == .integer(3) && editorCalls("editor_acquire") == 3 }

        let oldInput = model.inputGeneration(levelInput, in: acquire)
        model.retireEdits()
        let newInput = model.inputGeneration(levelInput, in: acquire)
        model.type("5", for: levelInput, in: acquire, generation: oldInput)
        guard newInput != oldInput, model.drafts[levelInput.id] == nil else { fail("Retired input callback regained its generation") }

        let expiredIntent = model.actionIntent(acquire), expiredGeneration = model.controlGeneration(acquire.id)
        model.send("editor_advance", params: [:], operation: "editor owner")
        wait("the Worker rotated the owner") { model.controlGeneration(acquire.id) != expiredGeneration }
        model.perform(acquire, intent: expiredIntent, generation: expiredGeneration)
        guard editorCalls("editor_acquire") == 3 else { fail("Expired binding sent a new action") }
        var oldOwnerFailure: BackendFailure?
        context.session.send(commandName: "editor_acquire", connected: false,
            params: ["source": "alpha", "subject": "a", "grade": "common", "level": 3,
                     "mode": "normal", "editorEpoch": 1],
            operation: "retired editor owner", reply: { oldOwnerFailure = $0.failure })
        wait("Worker independently refuses the captured owner") { oldOwnerFailure?.code == "stale_action" }
        guard value("editorAcquire") == .integer(3) else { fail("Stale owner mutated the editor") }

        // Ambiguous or undeclared variant fields cannot authorize UI writes.
        let actualEditorState = model.state!
        // A real scoped variant has an implicit parent even for choices
        // without an explicit group property. Keep its preexisting marker
        // semantics; a global variant freeze cannot override another marker.
        var scopedMarker = actualEditorState
        guard scopedMarker.controls["editSubject"]?.variants?["alpha"]?.choices?.isEmpty == false else {
            fail("Missing the existing scoped Alpha choices")
        }
        scopedMarker.controls["editSubject"]?.variants?["alpha"]?.choices?[0].selected = true
        do { try scopedMarker.check(for: model.workbench) } catch { fail("A real scoped marker was refused") }
        scopedMarker.controls["editSubject"]?.variants?["alpha"]?.inputEnabled = false
        guard (try? scopedMarker.check(for: model.workbench)) == nil else { fail("A scoped freeze ignored another marked choice") }
        for freeze in [false, true] {
            var outside = actualEditorState
            outside.controls["editSubject"]?.inputEnabled = freeze
            guard (try? outside.check(for: model.workbench)) == nil else { fail("A scoped input ignored an outer freeze marker") }
        }
        var brokenEditor = actualEditorState
        brokenEditor.controls["editLevel"]?.variants?["wrongOwner"] = .init(value: .integer(1))
        guard (try? brokenEditor.check(for: model.workbench)) == nil else { fail("Unknown dependent owner accepted") }
        brokenEditor = actualEditorState
        brokenEditor.controls["editGrade"]?.variants?["a"] = .init(omitted: true)
        guard (try? brokenEditor.check(for: model.workbench)) == nil else { fail("Required dependent field omitted") }
        brokenEditor = actualEditorState
        brokenEditor.controls["editGrade"]?.variants = nil
        brokenEditor.controls["editGrade"]?.value = .string("rare")
        guard (try? brokenEditor.check(for: model.workbench)) == nil else { fail("Unscoped dependent field authorized a value") }
        brokenEditor = actualEditorState
        brokenEditor.controls["editorAcquire"]?.allowedSubjects = ["unknown"]
        guard (try? brokenEditor.check(for: model.workbench)) == nil else { fail("Unknown action subject accepted") }

        // An action goes to the Worker, and only its report changes the page. The Worker
        // refuses the live request of this switch, so this one was the offline request.
        press("trainer.toggle.enabled")
        guard model.state?.controls["enabled"]?.value == .bool(false) else { fail("A request became a reading") }
        wait("the switch report") { model.state?.controls["enabled"]?.value == .bool(true) }
        press("trainer.action.addGold")
        wait("the action report") { shows(gold: "125", gifts: "1") }

        // The Worker refuses an action meant for an earlier reading, in the pack's own words.
        var refusal: BackendFailure?
        context.session.send(commandName: "add_gold", connected: false, params: ["amount": 25, "expectedGold": 100],
                             operation: "stale", reply: { refusal = $0.failure })
        wait("the refusal") { refusal != nil }
        guard refusal?.code == "stale_action", shows(gold: "125", gifts: "1"),
              localization.string(refusal!.presentation) == "The gold amount changed. Try again." else {
            fail("A stale action was not refused: \(String(describing: refusal))")
        }

        // The numeric edit uses the same model and native field as the page.
        guard let gold = model.workbench.sections[0].groups.first.flatMap({ group -> GamePackWorkbench.Metric? in
            if case .metrics(let metrics, _, _) = group { metrics.first } else { nil }
        }) else { fail("No gold card") }
        // Change the binding while a native field editor owns an unfinished draft.
        // The Worker lets a command change gold only with the matching binding.
        guard let addGold = model.workbench.sections[1].groups.first.flatMap({ group -> GamePackWorkbench.Row? in
            if case .rows(let rows) = group { return rows.first { $0.id == "addGold" } }
            return nil
        }), let input = field("Gold", in: host), window.makeFirstResponder(input),
              let editor = input.currentEditor() as? NSTextView else { fail("No native gold editor") }
        let staleGeneration = model.controlGeneration(gold.id)
        let unrelatedGeneration = model.controlGeneration("enabled")
        editor.selectAll(nil)
        editor.insertText("777", replacementRange: editor.selectedRange())
        model.perform(addGold, intent: model.actionIntent(addGold), generation: model.controlGeneration(addGold.id))
        wait("a new gold binding") { model.reading(gold) == .integer(150) }
        guard model.controlGeneration(gold.id) != staleGeneration,
              model.controlGeneration("enabled") == unrelatedGeneration else { fail("Control identity changed incorrectly") }
        _ = window.makeFirstResponder(nil)
        wait("the retired draft") { shows(gold: "150", gifts: "2") && !context.session.currentStatus.busy }
        // An old completion must also be rejected if it arrives before SwiftUI
        // applies its native draft cancellation.
        model.set(gold, to: 777, generation: staleGeneration)
        guard !context.session.currentStatus.busy else { fail("A stale edit was dispatched") }

        // The real editable-decimal Worker must return all fractional digits,
        // including small decimal readings the editor must accept a second time.
        guard let gifts = model.workbench.sections[0].groups.first.flatMap({ group -> GamePackWorkbench.Metric? in
            if case .metrics(let metrics, _, _) = group { return metrics.first { $0.id == "gifts" } }
            return nil
        }) else { fail("No real-valued metric") }
        func editGift(_ text: String, value: Double) {
            guard let decimalField = field("Gifts Received", in: host), decimalField.isEnabled,
                  window.makeFirstResponder(decimalField),
                  let decimalEditor = decimalField.currentEditor() as? NSTextView else { fail("No real-valued editor") }
            decimalEditor.selectAll(nil)
            decimalEditor.insertText(text, replacementRange: decimalEditor.selectedRange())
            guard window.makeFirstResponder(nil) else { fail("The decimal edit did not complete") }
            wait("the precise decimal round trip: " + text) {
                shows(gold: "150", gifts: text) && model.reading(gifts) == .real(value)
                    && field("Gifts Received", in: host)?.isEnabled == true
            }
        }
        editGift("1.125", value: 1.125)
        editGift("0.00001", value: 0.00001)
        editGift("0.000001", value: 0.000001)
        guard case .count(let bounds)? = gifts.edit?.bounds,
              bounds.accepts(100.25, capacity: nil, floor: nil, ceiling: .real(100.25)),
              !bounds.accepts(100.251, capacity: nil, floor: nil, ceiling: .real(100.25)) else { fail("The decimal non-presented ceiling changed") }
        model.set(gifts, to: 100.251, generation: model.controlGeneration(gifts.id))
        guard !context.session.currentStatus.busy, model.state?.controls[gifts.id]?.detail?.arguments == ["100.25"] else {
            fail("A value exceeded its independent ceiling or lost its caption")
        }
        model.set(gifts, to: 2, generation: model.controlGeneration(gifts.id))
        wait("the restored reading") { shows(gold: "150", gifts: "2") && !context.session.currentStatus.busy }

        // A choice and a number share a native action row. Applying it installs
        // an owned plan, freezes both inputs, and renders Cancel from the Worker.
        let leaseRow = model.workbench.rows.first { $0.id == "leaseAction" }!
        let epoch = model.controlGeneration(leaseRow.id)
        let commandTrace = BackendDataLayout.directory(gameID: "reference_pack", home: URL(fileURLWithPath: NSHomeDirectory()))
            .appendingPathComponent("admission-commands.txt")
        func sent(_ command: String) -> Int {
            (try! String(contentsOf: commandTrace, encoding: .utf8)).split(separator: "\n").filter { $0 == command }.count
        }
        func leaseCalls() -> Int { sent("change_lease") }
        let beforeLease = leaseCalls()
        wait("a choice and fixed number in the same row") {
            guard let menu = popup("trainer.input.leaseChoice", in: host),
                  let number = field("trainer.input.leaseAmount", in: host) else { return false }
            let menuFrame = menu.convert(menu.bounds, to: host), numberFrame = number.convert(number.bounds, to: host)
            return abs(menuFrame.midY - numberFrame.midY) < 4 && menuFrame.maxX < numberFrame.minX
                && menuFrame.width > numberFrame.width
        }
        pick("beta", "trainer.input.leaseChoice")
        type("7", "trainer.input.leaseAmount")
        wait("the chosen target and amount") {
            picked("trainer.input.leaseChoice") == "Beta"
                && model.value(of: leaseRow.inputs[0], in: leaseRow) == .string("beta")
                && model.value(of: leaseRow.inputs[1], in: leaseRow) == .integer(7)
        }
        guard leaseCalls() == beforeLease, !model.actionIntent(leaseRow).latched, model.unavailableReason(leaseRow) == nil,
              options("trainer.input.leaseChoice").first(where: { $0.representedObject as? String == "refused" })?.isEnabled == false else {
            fail("Selection wrote a plan or admitted a refused choice")
        }
        press("trainer.action.leaseAction")
        wait("the installed, frozen plan") {
            model.actionIntent(leaseRow).latched && model.unavailableReason(leaseRow) == nil
                && popup("trainer.input.leaseChoice", in: host)?.isEnabled == false
                && field("trainer.input.leaseAmount", in: host)?.isEnabled == false
                && control("trainer.action.leaseAction")?.text == "Cancel plan"
                && control("trainer.action.leaseAction")?.enabled == true
        }
        guard leaseCalls() == beforeLease + 1,
              model.value(of: leaseRow.inputs[0], in: leaseRow) == .string("beta"),
              model.value(of: leaseRow.inputs[1], in: leaseRow) == .integer(7) else {
            fail("The cancel action lost its confirmed input")
        }
        let frozen = model.controlGeneration(leaseRow.id)
        model.choose("alpha", for: leaseRow.inputs[0], in: leaseRow, generation: frozen)
        model.type("9", for: leaseRow.inputs[1], in: leaseRow, generation: frozen)
        model.perform(leaseRow, intent: model.actionIntent(leaseRow), generation: epoch)
        guard model.drafts["leaseChoice"] == nil, model.drafts["leaseAmount"] == nil,
              leaseCalls() == beforeLease + 1 else { fail("A frozen input or stale callback changed the plan") }
        var staleLease: BackendFailure?
        context.session.send(commandName: "change_lease", connected: false,
                             params: ["epoch": 0, "choice": "beta", "amount": 7], operation: "stale plan",
                             reply: { staleLease = $0.failure })
        wait("the Worker refused the stale plan") { staleLease != nil && !context.session.currentStatus.busy }
        guard staleLease?.code == "stale_action", model.actionIntent(leaseRow).latched,
              leaseCalls() == beforeLease + 2 else { fail("The stale plan cancelled the current lease") }
        press("trainer.action.leaseAction")
        wait("the same owner cancelled its plan") {
            !model.actionIntent(leaseRow).latched && !context.session.currentStatus.busy
                && popup("trainer.input.leaseChoice", in: host)?.isEnabled == true
                && field("trainer.input.leaseAmount", in: host)?.isEnabled == true
                && control("trainer.action.leaseAction")?.text == "Apply plan"
        }
        guard leaseCalls() == beforeLease + 3 else { fail("Plan application or cancellation was replayed") }
        func apply(_ report: WorkbenchState) {
            let object = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(report))
            model.applyBackendPayload(["workbench": object])
        }
        // With the very same inputs and owner, a receipt can change what a click means.
        // Hold a numeric draft through the changes, then submit it with the current button.
        let beforePresentation = model.state!
        let leaseGeneration = model.controlGeneration(leaseRow.id)
        model.type("6", for: leaseRow.inputs[1], in: leaseRow, generation: leaseGeneration)
        var changed = beforePresentation
        func refusePreviousButton(_ reason: String) {
            let previous = model.actionIntent(leaseRow)
            apply(changed)
            guard model.controlGeneration(leaseRow.id) == leaseGeneration,
                  previous.picks == model.actionIntent(leaseRow).picks, model.unavailableReason(leaseRow) == nil else {
                fail("The owner, selection or availability changed with " + reason)
            }
            var accepted: Bool?
            model.perform(leaseRow, intent: previous, generation: leaseGeneration) { accepted = $0 }
            guard accepted == false, !context.session.currentStatus.busy, leaseCalls() == beforeLease + 3,
                  model.drafts["leaseAmount"] == "6" else { fail("A stale click survived " + reason) }
        }
        changed.controls["leaseAction"]?.button = .init("referencePack.lease.cancel")
        refusePreviousButton("a row label change")
        changed.controls["leaseAction"]?.latched = true
        refusePreviousButton("a row latch change")
        changed.controls["leaseChoice"]?.choices?[0].button = .init("referencePack.lease.apply")
        changed.controls["leaseChoice"]?.choices?[0].destructive = true
        refusePreviousButton("a role change")
        wait("the row title over the chosen title") {
            control("trainer.action.leaseAction")?.text == "Cancel plan" && model.actionIntent(leaseRow).role == .destructive
        }
        changed = beforePresentation
        changed.controls["leaseChoice"]?.choices?[0].latched = true
        apply(changed)
        changed = beforePresentation
        refusePreviousButton("a choice latch change")
        wait("the current apply button") { control("trainer.action.leaseAction")?.text == "Apply plan" }
        // The same renderer also reads a row-wide latch, rather than the
        // chosen option's latch. Apply the reported default plan and cancel it.
        press("trainer.action.leaseAction")
        wait("the row-wide latch") {
            model.state?.controls["leaseAction"]?.latched == true && model.actionIntent(leaseRow).latched
                && model.state?.controls["leaseAmount"]?.value == .integer(6)
                && model.unavailableReason(leaseRow) == nil && !context.session.currentStatus.busy
        }
        press("trainer.action.leaseAction")
        wait("the row-wide cancellation") { !model.actionIntent(leaseRow).latched && !context.session.currentStatus.busy }
        guard leaseCalls() == beforeLease + 5 else { fail("A row-wide latch did not settle exactly once") }

        let search = TrainerPackGame.workbenchSearch(model: model)!
        guard var observed = model.state else { fail("No confirmed workbench") }
        let valueResults = search.search("", localization)
        func searchResult(_ id: String) -> TrainerWorkbenchSearchCatalog.Result? {
            valueResults.first { $0.id == "control." + id }
        }
        guard let maximumResult = searchResult("itemMaximum"), let vitalResult = searchResult("itemVital"),
              let rateResult = searchResult("gain"), let toggleResult = searchResult("enabled"),
              maximumResult.title == localization.string("referencePack.health"), maximumResult.sectionID == vitalResult.sectionID,
              rateResult.title == localization.string("referencePack.power"), rateResult.sectionID == toggleResult.sectionID,
              search.search(localization.string("referencePack.arrows", language: .zhCN), localization)
                .contains(where: { $0.id == maximumResult.id }),
              search.search(localization.string("referencePack.gifts", language: .zhCN), localization)
                .contains(where: { $0.id == rateResult.id }) else { fail("Independent paired value search entries are missing") }
        var unavailablePair = observed
        unavailablePair.controls["itemMaximum"]?.issue = .init("referencePack.error.notRunning")
        unavailablePair.controls["gain"]?.issue = .init("referencePack.error.notRunning")
        apply(unavailablePair)
        guard reason("itemMaximum") == localization.string("referencePack.error.notRunning"),
              reason("gain") == localization.string("referencePack.error.notRunning"),
              reason("itemVital") == vitalResult.unavailableReason, reason("enabled") == toggleResult.unavailableReason else {
            fail("A paired field inherited the wrong search availability")
        }
        apply(observed)
        var noCeiling = observed
        noCeiling.controls["gifts"]?.ceiling = .null
        apply(noCeiling)
        guard model.state?.controls["gifts"]?.ceiling == nil, model.reading("gifts") != nil else {
            fail("A null optional ceiling invalidated the entire report")
        }
        var invalidCeiling = observed
        invalidCeiling.controls["gifts"]?.ceiling = .string("not numeric")
        apply(invalidCeiling)
        guard model.state == nil else { fail("A nonnumeric ceiling was accepted") }
        apply(observed)
        // Core reads the resource directory again after an unreadable report.
        // Its answer would replace the reports that this journey applies below.
        wait("the resource directory after an unreadable report") {
            !context.session.currentStatus.busy && model.state?.controls[dynamic.id]?.resource?.refreshNeeded != true
        }
        guard let settled = model.state else { fail("No workbench after an unreadable report") }
        observed = settled
        // A Worker-owned bilingual suffix has its own muted native label,
        // both on the open menu entry and on the closed retained choice.
        let leasePicker = "trainer.input.leaseChoice"
        let selectedLease = options(leasePicker).first { $0.state == .on }?.representedObject as? String
        var named = observed
        guard let selectedLease, let index = named.controls["leaseChoice"]?.choices?.firstIndex(where: { $0.id == selectedLease }) else {
            fail("No selected native lease option")
        }
        named.controls["leaseChoice"]?.choices?[index].names = ["en": "Route", "zh-CN": "路线"]
        named.controls["leaseChoice"]?.choices?[index].detailNames = ["en": ["Room", "Reward"], "zh-CN": ["房间", "奖励"]]
        let nativeLeaseCount = leaseCalls()
        apply(named)
        func hasMutedSuffix(_ item: NSMenuItem?, primary: String, suffix: String) -> Bool {
            guard let title = item?.attributedTitle, title.string == primary + " · " + suffix else { return false }
            let offset = primary.utf16.count + 3
            guard let color = title.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor else { return false }
            let first = title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            return color == NSColor.secondaryLabelColor && first != color
        }
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = language
            let primary = language == .en ? "Route" : "路线"
            let suffix = language == .en ? "Room · Reward" : "房间 · 奖励"
            wait("bilingual muted menu and retained native label") {
                let option = options(leasePicker).first { $0.representedObject as? String == selectedLease }
                let closed = (popup(leasePicker, in: host)?.cell as? NSPopUpButtonCell)?.menuItem
                return hasMutedSuffix(option, primary: primary, suffix: suffix) && hasMutedSuffix(closed, primary: primary, suffix: suffix)
            }
        }
        localization.language = .en
        // Choices of one place stand in its submenu with their headings; the closed picker names both.
        var nested = observed
        for (id, name, section) in [("alpha", "Any", nil), ("beta", "Zeus", "referencePack.lease.choice")] as [(String, String, String?)] {
            guard let index = nested.controls["leaseChoice"]?.choices?.firstIndex(where: { $0.id == id }) else { fail("No choice " + id) }
            nested.controls["leaseChoice"]?.choices?[index].names = ["en": name, "zh-CN": name + "中"]
            nested.controls["leaseChoice"]?.choices?[index].menu = ["en": "Combat", "zh-CN": "战斗"]
            nested.controls["leaseChoice"]?.choices?[index].section = section.map { .init($0) }
            nested.controls["leaseChoice"]?.choices?[index].warnings = id == "beta" ? [.init("referencePack.readinessChanged")] : nil
        }
        apply(nested)
        model.choose("beta", for: leaseRow.inputs[0], in: leaseRow, generation: model.controlGeneration(leaseRow.id))
        let rule = localization.string("referencePack.readinessChanged"), heading = localization.string("referencePack.lease.choice")
        wait("a submenu and its closed picker") { picked(leasePicker) == "Combat · Zeus · ⚠︎ " + rule }
        guard let top = popup(leasePicker, in: host)?.menu,
              let combat = top.items.first(where: { $0.title == "Combat" }), let places = combat.submenu, combat.isEnabled,
              top.items.allSatisfy({ $0.representedObject as? String != "beta" }),
              places.items.map(\.title) == ["Any", heading, "Zeus · ⚠︎ " + rule],
              let zeus = places.items.last, zeus.isEnabled, zeus.state == .on, let any = places.items.first else {
            fail("The submenu: \(popup(leasePicker, in: host)?.menu?.items.map { [$0.title] + ($0.submenu?.items.map(\.title) ?? []) } ?? [])")
        }
        guard NSApp.sendAction(any.action!, to: any.target, from: any) else { fail("A submenu choice did nothing") }
        wait("a pick inside a submenu") { picked(leasePicker) == "Combat · Any" }
        localization.language = .zhCN
        wait("the submenu in the other language") { picked(leasePicker) == "战斗 · Any中" }
        localization.language = .en
        nested.controls["leaseChoice"]?.choices?[0].menu = ["en": "Combat"]
        guard (try? nested.check(for: model.workbench)) == nil else { fail("A submenu without its Chinese name was accepted") }
        apply(observed)
        guard leaseCalls() == nativeLeaseCount else { fail("Localized popup metadata dispatched a command") }

        // A receipt may change only presentation, with exactly the same
        // values and bindings. Every such update must install, not be dropped
        // by state equality before the mounted control sees it.
        var presentation = observed
        presentation.controls["leaseAction"]?.button = .init("referencePack.lease.cancel")
        apply(presentation)
        wait("a label-only receipt") { control("trainer.action.leaseAction")?.text == "Cancel plan" }
        presentation.controls["leaseAction"]?.latched = true
        apply(presentation)
        guard model.actionIntent(leaseRow).latched else { fail("A latch-only receipt was dropped") }
        presentation.controls["leaseChoice"]?.inputEnabled = false
        apply(presentation)
        wait("a freeze-only receipt") {
            !model.canChoose(leaseRow.inputs[0], in: leaseRow)
                && popup("trainer.input.leaseChoice", in: host)?.isEnabled == false
                && model.unavailableReason(leaseRow) != nil
        }
        apply(observed)
        wait("a presentation-only restoration") {
            !model.actionIntent(leaseRow).latched && control("trainer.action.leaseAction")?.text == "Apply plan"
                && popup("trainer.input.leaseChoice", in: host)?.isEnabled == true
        }

        // The Worker may freeze/unfreeze the same owner. A native callback
        // captured before the freeze cannot mutate the thawed input.
        let thawedGeneration = model.controlGeneration(leaseRow.id)
        model.choose("beta", for: leaseRow.inputs[0], in: leaseRow, generation: thawedGeneration)
        model.type("8", for: leaseRow.inputs[1], in: leaseRow, generation: thawedGeneration)
        var freeze = observed
        freeze.controls["leaseChoice"]?.inputEnabled = false
        freeze.controls["leaseChoice"]?.value = .string("beta")
        freeze.controls["leaseChoice"]?.selected = .string("alpha")
        freeze.controls["leaseAmount"]?.inputEnabled = false
        freeze.controls["leaseAmount"]?.value = .integer(7)
        freeze.controls["leaseAmount"]?.selected = .integer(1)
        apply(freeze)
        guard model.value(of: leaseRow.inputs[0], in: leaseRow) == .string("beta"),
              model.value(of: leaseRow.inputs[1], in: leaseRow) == .integer(7),
              model.startText(leaseRow.inputs[1], in: leaseRow) == "7" else { fail("A suggested default replaced a frozen receipt") }
        // A mere suggestion is not a value acknowledged by the installed
        // plan; the Host must not send it as a replacement cancellation.
        freeze.controls["leaseChoice"]?.value = nil
        freeze.controls["leaseAmount"]?.value = nil
        freeze.controls["leaseAction"]?.latched = true
        apply(freeze)
        guard model.value(of: leaseRow.inputs[0], in: leaseRow) == nil,
              model.value(of: leaseRow.inputs[1], in: leaseRow) == nil,
              model.startText(leaseRow.inputs[1], in: leaseRow).isEmpty, model.unavailableReason(leaseRow) != nil else {
            fail("An unacknowledged frozen value became an actionable suggestion")
        }
        model.perform(leaseRow, intent: model.actionIntent(leaseRow), generation: model.controlGeneration(leaseRow.id))
        // A resource editor may refresh its catalog meanwhile; only this action must stay unsent.
        wait("the requests beside the refused cancellation") { !context.session.currentStatus.busy }
        guard leaseCalls() == beforeLease + 5 else {
            fail("A cancellation with no confirmed input reached the Worker")
        }
        apply(observed)
        model.choose("beta", for: leaseRow.inputs[0], in: leaseRow, generation: thawedGeneration)
        model.type("8", for: leaseRow.inputs[1], in: leaseRow, generation: thawedGeneration)
        guard model.controlGeneration(leaseRow.id) != thawedGeneration, model.drafts.isEmpty,
              leaseCalls() == beforeLease + 5 else { fail("A thaw revived a retired input") }

        // An action whose current lease belongs to just one selectable option
        // (not the entire row) follows the actual pick, not the stale option.
        var chosenLease = observed
        let option = chosenLease.controls["leaseChoice"]!.choices!.firstIndex { $0.id == "beta" }!
        chosenLease.controls["leaseChoice"]?.choices?[option].latched = true
        apply(chosenLease)
        model.choose("beta", for: leaseRow.inputs[0], in: leaseRow, generation: model.controlGeneration(leaseRow.id))
        guard model.actionIntent(leaseRow).latched else { fail("The selected plan did not become reversible") }
        model.choose("alpha", for: leaseRow.inputs[0], in: leaseRow, generation: model.controlGeneration(leaseRow.id))
        guard !model.actionIntent(leaseRow).latched, leaseCalls() == beforeLease + 5 else { fail("An unrelated option took the plan's latch") }
        model.drafts = [:]
        apply(observed)

        // Different groups have different Worker-owned defaults. A group
        // may also report its actual installed choice, not a suggestion.
        let repeatRow = model.workbench.rows.first { $0.id == "repeatTarget" }!
        func repeatCalls() -> Int { sent("repeat_target") }
        let beforeRepeat = repeatCalls()
        guard repeatRow.retainsSelection, model.value(of: repeatRow.inputs[1], in: repeatRow) == .string("a1") else {
            fail("The initial group default was not honored")
        }
        pick("beta", "trainer.input.repeatGroup")
        wait("the explicit default for Beta") {
            picked("trainer.input.repeatChoice") == "Beta 2"
                && model.value(of: repeatRow.inputs[1], in: repeatRow) == .string("b2")
        }
        guard repeatCalls() == beforeRepeat else { fail("Changing a group wrote to the Worker") }
        let previousTarget = model.actionIntent(repeatRow)
        pick("b1", "trainer.input.repeatChoice")
        let repeatGeneration = model.controlGeneration(repeatRow.id)
        guard model.actionIntent(repeatRow) != previousTarget,
              model.value(of: repeatRow.inputs[1], in: repeatRow) == .string("b1") else {
            fail("The native picker did not select Beta 1")
        }
        var acceptedPreviousTarget: Bool?
        model.perform(repeatRow, intent: previousTarget, generation: repeatGeneration) { acceptedPreviousTarget = $0 }
        guard acceptedPreviousTarget == false, repeatCalls() == beforeRepeat, !context.session.currentStatus.busy else {
            fail("The old Beta 2 action reached the Worker")
        }
        // Selecting a menu item updates the model synchronously; the mounted
        // button still owns its previously rendered intent until SwiftUI updates.
        wait("the mounted Beta 1 selection and action") {
            picked("trainer.input.repeatChoice") == "Beta 1"
                && model.actionIntent(repeatRow).picks["repeatChoice"] == "b1"
                && control("trainer.action.repeatTarget")?.enabled == true
        }
        for count in 1...2 {
            press("trainer.action.repeatTarget")
            wait("the repeated target receipt \(count)") {
                value("repeatTarget") == .integer(Int64(count)) && value("repeatChoice") == .string("b1")
                    && value("repeatGroup") == .string("beta") && !context.session.currentStatus.busy
            }
            guard model.controlGeneration(repeatRow.id) == repeatGeneration,
                  model.drafts["repeatGroup"] == "beta", model.drafts["repeatChoice"] == "b1",
                  repeatCalls() == beforeRepeat + count else { fail("A valid repeat selection was lost or replayed") }
        }
        // The exact same target ID can appear under two doors. Its display
        // and action follow the selected group; only same-group duplicates
        // or an ambiguous flat list are invalid.
        pick("alpha", "trainer.input.repeatGroup")
        wait("the same target under Alpha") { picked("trainer.input.repeatChoice") == "Alpha Shared" }
        let alphaShared = model.choices(repeatRow.inputs[1], in: repeatRow).first { $0.id == "b1" }!.identity
        guard let alphaItem = options("trainer.input.repeatChoice").first(where: { $0.representedObject as? String == "b1" }),
              let alphaTarget = alphaItem.target, let alphaAction = alphaItem.action else { fail("No original native Alpha item") }
        pick("beta", "trainer.input.repeatGroup")
        wait("the same target under Beta") { picked("trainer.input.repeatChoice") == "Beta 1" }
        pick("b2", "trainer.input.repeatChoice")
        wait("the current Beta choice") { picked("trainer.input.repeatChoice") == "Beta 2" }
        // Invoke the actual obsolete AppKit item, through its retained
        // target/action, not just the model's independently correct guard.
        guard NSApp.sendAction(alphaAction, to: alphaTarget, from: alphaItem),
              model.drafts["repeatChoice"] == "b2", repeatCalls() == beforeRepeat + 2 else {
            fail("An obsolete native Alpha item retargeted the current Beta selection")
        }
        model.choose(alphaShared, for: repeatRow.inputs[1], in: repeatRow, generation: model.controlGeneration(repeatRow.id))
        guard model.drafts["repeatChoice"] == "b2" else { fail("A stale target menu crossed its displayed group") }
        model.search("Alpha Shared", for: repeatRow.inputs[1], names: localization)
        guard model.choices(repeatRow.inputs[1], in: repeatRow).isEmpty else { fail("A search match escaped its group") }
        model.search("", for: repeatRow.inputs[1], names: localization)
        wait("the restored Beta catalog") { options("trainer.input.repeatChoice").contains { $0.representedObject as? String == "b1" } }
        pick("b1", "trainer.input.repeatChoice")
        let retained = model.state!
        do { try retained.check(for: model.workbench) } catch { fail("A shared group ID was refused: " + String(describing: error)) }
        var duplicate = retained
        let sharedChoices = retained.controls["repeatChoice"]!.choices!
        let betaShared = sharedChoices.first { $0.id == "b1" && $0.group == "beta" }!
        duplicate.controls["repeatChoice"]?.choices?.append(betaShared)
        guard (try? duplicate.check(for: model.workbench)) == nil else { fail("A duplicate within one group was admitted") }
        duplicate = retained
        duplicate.controls["repeatChoice"]?.choices?.append(.init(id: "b1", title: .init("referencePack.gold")))
        guard (try? duplicate.check(for: model.workbench)) == nil else { fail("A grouped/flat duplicate was admitted") }
        duplicate = retained
        duplicate.controls["repeatGroup"]?.choices?.append(.init(id: "alpha", title: .init("referencePack.gold"), group: "other"))
        guard (try? duplicate.check(for: model.workbench)) == nil else { fail("A duplicate leader was admitted") }
        var shared = retained
        shared.lists = (shared.lists ?? [:]).merging(["targets": sharedChoices]) { $1 }
        shared.controls["repeatChoice"]?.choices = nil
        shared.controls["repeatChoice"]?.list = "targets"
        do { try shared.check(for: model.workbench) } catch { fail("A shared list dropped the group identity") }
        shared.controls["repeatGroup"]?.choices = nil
        shared.controls["repeatGroup"]?.list = "targets"
        guard (try? shared.check(for: model.workbench)) == nil else { fail("A flat consumer admitted ambiguous IDs from a shared list") }

        // A choice-level default/freeze has meaning only in an actual
        // dependent group. Reject both markers even on unique raw IDs.
        for mark in [WorkbenchState.Choice(id: "unsupported", title: .init("referencePack.gold"), selected: true),
                     .init(id: "unsupported", title: .init("referencePack.gold"), inputEnabled: false)] {
            for id in ["repeatGroup", "slot", "repeatChoice"] {
                var invalid = retained
                var misplaced = mark
                if id == "repeatGroup" { misplaced.group = "alpha" }
                invalid.controls[id]?.choices = [misplaced]
                invalid.controls[id]?.list = nil
                guard (try? invalid.check(for: model.workbench)) == nil else {
                    fail("An ignored group marker was accepted by " + id)
                }
            }
            var list = retained
            var marked = mark
            marked.group = "alpha"
            list.lists = (list.lists ?? [:]).merging(["marker": [marked]]) { $1 }
            list.controls["repeatChoice"]?.choices = nil
            list.controls["repeatChoice"]?.list = "marker"
            do { try list.check(for: model.workbench) } catch { fail("A real group marker was refused") }
            list.controls["slot"]?.choices = nil
            list.controls["slot"]?.list = "marker"
            guard (try? list.check(for: model.workbench)) == nil else { fail("A flat list consumer ignored a group marker") }
        }
        var globalFrozen = retained
        globalFrozen.controls["repeatChoice"]?.value = .string("b1")
        globalFrozen.controls["repeatChoice"]?.inputEnabled = false
        guard (try? globalFrozen.check(for: model.workbench)) == nil else { fail("A global freeze admitted a shared group ID") }
        globalFrozen.controls["repeatChoice"]?.choices = nil
        globalFrozen.lists = (globalFrozen.lists ?? [:]).merging(["frozenTargets": sharedChoices]) { $1 }
        globalFrozen.controls["repeatChoice"]?.list = "frozenTargets"
        guard (try? globalFrozen.check(for: model.workbench)) == nil else { fail("A global freeze admitted a grouped list") }
        guard repeatCalls() == beforeRepeat + 2 else { fail("Group navigation sent an action") }
        let previousRepeat = model.actionIntent(repeatRow)
        var staleRepeat: BackendFailure?
        context.session.send(commandName: "repeat_target", connected: false,
                             params: ["owner": 41, "group": "beta", "target": "b1"], operation: "stale repeat",
                             reply: { staleRepeat = $0.failure })
        wait("the old repeat owner was rejected") { staleRepeat != nil && !context.session.currentStatus.busy }
        guard staleRepeat?.code == "stale_action", value("repeatTarget") == .integer(2),
              repeatCalls() == beforeRepeat + 3 else { fail("A repeated action crossed its owner") }

        // Only the installed group is frozen. Its explicit default would
        // be Locked 1, and must never replace confirmed Locked 2.
        pick("locked", "trainer.input.repeatGroup")
        wait("the installed group freezes only its dependent picker") {
            picked("trainer.input.repeatChoice") == "Locked 2"
                && model.value(of: repeatRow.inputs[1], in: repeatRow) == .string("c2")
                && popup("trainer.input.repeatGroup", in: host)?.isEnabled == true
                && popup("trainer.input.repeatChoice", in: host)?.isEnabled == false
                && control("trainer.action.repeatTarget")?.text == "Cancel plan"
                && control("trainer.action.repeatTarget")?.enabled == true
        }
        let beforeThaw = model.controlGeneration(repeatRow.id)
        let installedIntent = model.actionIntent(repeatRow)
        model.choose("c1", for: repeatRow.inputs[1], in: repeatRow, generation: beforeThaw)
        guard model.drafts["repeatChoice"] == nil, repeatCalls() == beforeRepeat + 3 else {
            fail("A frozen group accepted a draft")
        }
        pick("alpha", "trainer.input.repeatGroup")
        // The installed group's freeze retired the dependent draft above.
        // Unlike the earlier retained b1 selection, Alpha now uses the
        // Worker's explicit a1 default, not the last Beta receipt's b1.
        guard model.drafts["repeatChoice"] == nil,
              model.value(of: repeatRow.inputs[1], in: repeatRow) == .string("a1"),
              !model.actionIntent(repeatRow).latched,
              repeatCalls() == beforeRepeat + 3 else {
            fail("A frozen group overrode another group's reported default")
        }
        wait("another group remains independent") {
            popup("trainer.input.repeatChoice", in: host)?.isEnabled == true
                && picked("trainer.input.repeatChoice") == "Alpha 1"
                && control("trainer.action.repeatTarget")?.text == "Generate"
        }
        pick("locked", "trainer.input.repeatGroup")
        wait("the group cancellation is drawn again") {
            picked("trainer.input.repeatChoice") == "Locked 2" && control("trainer.action.repeatTarget")?.text == "Cancel plan"
        }
        press("trainer.action.repeatTarget")
        wait("the real Worker cancels the installed choice") {
            value("repeatTarget") == .integer(3) && value("repeatChoice") == .string("c2")
                && !model.actionIntent(repeatRow).latched && !context.session.currentStatus.busy
                && popup("trainer.input.repeatChoice", in: host)?.isEnabled == true
        }
        guard repeatCalls() == beforeRepeat + 4, model.drafts["repeatGroup"] == "locked",
              model.controlGeneration(repeatRow.id) != beforeThaw else {
            fail("Group thaw lost the selected leader or did not retire its generation")
        }
        model.choose("c1", for: repeatRow.inputs[1], in: repeatRow, generation: beforeThaw)
        model.perform(repeatRow, intent: installedIntent, generation: beforeThaw)
        guard model.drafts["repeatChoice"] == nil, repeatCalls() == beforeRepeat + 4 else {
            fail("An earlier frozen callback survived thaw")
        }

        // Retention belongs to the exact row owner. A changed owner drops
        // the group and item; it may not revive old callbacks after returning.
        let repeated = model.state!
        var changedRepeat = repeated
        changedRepeat.controls["repeatTarget"]?.binding?["owner"] = .integer(43)
        apply(changedRepeat)
        apply(repeated)
        guard model.drafts.isEmpty, model.controlGeneration(repeatRow.id) != repeatGeneration else {
            fail("A retained selection crossed a changed owner")
        }
        model.perform(repeatRow, intent: previousRepeat, generation: repeatGeneration)
        guard repeatCalls() == beforeRepeat + 4 else { fail("The stale retained action was sent") }

        // No default, multiple defaults, and a disabled default must leave
        // Beta without a submitted choice. Do not silently choose its first item.
        var missingDefault = repeated
        missingDefault.controls["repeatChoice"]?.value = nil
        let beta1 = missingDefault.controls["repeatChoice"]!.choices!.firstIndex { $0.id == "b1" && $0.group == "beta" }!
        let beta2 = missingDefault.controls["repeatChoice"]!.choices!.firstIndex { $0.id == "b2" }!
        let beta3 = missingDefault.controls["repeatChoice"]!.choices!.firstIndex { $0.id == "b3" }!
        for selection in [[], [beta1, beta2], [beta3]] {
            var invalid = missingDefault
            for index in [beta1, beta2, beta3] {
                invalid.controls["repeatChoice"]?.choices?[index].selected = selection.contains(index)
            }
            apply(invalid)
            model.choose("beta", for: repeatRow.inputs[0], in: repeatRow, generation: model.controlGeneration(repeatRow.id))
            guard model.value(of: repeatRow.inputs[1], in: repeatRow) == nil,
                  model.unavailableReason(repeatRow) != nil else { fail("An invalid group acquired a default") }
            model.perform(repeatRow, intent: model.actionIntent(repeatRow), generation: model.controlGeneration(repeatRow.id))
            guard repeatCalls() == beforeRepeat + 4 else { fail("An invalid group default reached the Worker") }
        }
        // Search cannot make a different default unique or replace a hidden
        // confirmed choice. Ambiguous and disabled confirmations cannot send.
        apply(missingDefault)
        model.choose("beta", for: repeatRow.inputs[0], in: repeatRow, generation: model.controlGeneration(repeatRow.id))
        model.search("Beta 1", for: repeatRow.inputs[1], names: localization)
        guard model.value(of: repeatRow.inputs[1], in: repeatRow) == nil else { fail("Search replaced a hidden default") }
        model.perform(repeatRow, intent: model.actionIntent(repeatRow), generation: model.controlGeneration(repeatRow.id))
        model.searches["repeatChoice"] = nil
        var malformedFrozen = retained
        let locked1 = malformedFrozen.controls["repeatChoice"]!.choices!.firstIndex { $0.id == "c1" }!
        let locked2 = malformedFrozen.controls["repeatChoice"]!.choices!.firstIndex { $0.id == "c2" }!
        for mode in ["ambiguous", "disabled", "hidden"] {
            malformedFrozen = retained
            if mode == "ambiguous" { malformedFrozen.controls["repeatChoice"]?.choices?[locked1].inputEnabled = false }
            if mode == "disabled" { malformedFrozen.controls["repeatChoice"]?.choices?[locked2].enabled = false }
            apply(malformedFrozen)
            model.choose("locked", for: repeatRow.inputs[0], in: repeatRow, generation: model.controlGeneration(repeatRow.id))
            if mode == "hidden" { model.search("Locked 1", for: repeatRow.inputs[1], names: localization) }
            guard !model.canChoose(repeatRow.inputs[1], in: repeatRow), model.value(of: repeatRow.inputs[1], in: repeatRow) == nil,
                  model.unavailableReason(repeatRow) != nil else { fail("An invalid confirmed group was accepted: " + mode) }
            model.perform(repeatRow, intent: model.actionIntent(repeatRow), generation: model.controlGeneration(repeatRow.id))
            model.searches["repeatChoice"] = nil
        }
        guard repeatCalls() == beforeRepeat + 4 else { fail("An invalid group marker was sent") }

        // Both menus have identical raw IDs, labels, enabled state and
        // selected item. Only their native group (or later row owner) differs.
        var identicalMenu = repeated
        identicalMenu.controls["repeatGroup"]?.value = nil
        identicalMenu.controls["repeatGroup"]?.selected = .string("alpha")
        identicalMenu.controls["repeatChoice"]?.value = nil
        identicalMenu.controls["repeatChoice"]?.selected = nil
        identicalMenu.controls["repeatChoice"]?.choices = ["alpha", "beta"].flatMap { group in
            [WorkbenchState.Choice(id: "b1", names: ["en": "Shared target", "zh-CN": "共享目标"], group: group),
             .init(id: "b2", names: ["en": "Other target", "zh-CN": "其他目标"], group: group, selected: true)]
        }
        model.drafts = [:]
        apply(identicalMenu)
        wait("the identical Alpha menu") { picked("trainer.input.repeatChoice") == "Other target" }
        guard let formerItem = options("trainer.input.repeatChoice").first(where: { $0.representedObject as? String == "b1" }),
              let formerTarget = formerItem.target, let formerAction = formerItem.action else { fail("No identical Alpha item") }
        pick("beta", "trainer.input.repeatGroup")
        wait("the identical-looking menu was replaced for Beta") {
            picked("trainer.input.repeatGroup") == "Beta" && picked("trainer.input.repeatChoice") == "Other target"
                && options("trainer.input.repeatChoice").contains { $0.representedObject as? String == "b1" && $0 !== formerItem }
        }
        guard NSApp.sendAction(formerAction, to: formerTarget, from: formerItem),
              model.value(of: repeatRow.inputs[1], in: repeatRow) == .string("b2"),
              model.drafts["repeatChoice"] == nil, repeatCalls() == beforeRepeat + 4 else {
            fail("An identical-looking old group menu was accepted")
        }
        guard let oldOwnerItem = options("trainer.input.repeatChoice").first(where: { $0.representedObject as? String == "b1" }),
              let oldOwnerTarget = oldOwnerItem.target, let oldOwnerAction = oldOwnerItem.action else { fail("No menu for the original row owner") }
        var nextMenu = identicalMenu
        nextMenu.controls["repeatGroup"]?.selected = .string("beta")
        nextMenu.controls["repeatTarget"]?.binding?["owner"] = .integer(43)
        apply(nextMenu)
        wait("the identical-looking menu was replaced for the new owner") {
            picked("trainer.input.repeatGroup") == "Beta" && picked("trainer.input.repeatChoice") == "Other target"
                && options("trainer.input.repeatChoice").contains { $0.representedObject as? String == "b1" && $0 !== oldOwnerItem }
        }
        guard NSApp.sendAction(oldOwnerAction, to: oldOwnerTarget, from: oldOwnerItem),
              model.value(of: repeatRow.inputs[1], in: repeatRow) == .string("b2"),
              model.drafts["repeatChoice"] == nil, repeatCalls() == beforeRepeat + 4 else {
            fail("An identical-looking old owner menu was accepted")
        }
        pick("b1", "trainer.input.repeatChoice")
        guard model.drafts["repeatChoice"] == "b1" else { fail("The current native item was not usable") }

        // Reject an actual malformed report before an ambiguous global
        // freeze can install even if the raw value belongs to both groups.
        apply(globalFrozen)
        guard model.state == nil, model.hostCurrentIssues.contains(where: {
            $0.id == "workbench.state" && $0.text.key == "host.workbench.unreadable"
        }) else { fail("An ambiguous grouped freeze installed a state") }
        model.perform(repeatRow, intent: model.actionIntent(repeatRow), generation: model.controlGeneration(repeatRow.id))
        guard repeatCalls() == beforeRepeat + 4 else { fail("A malformed global freeze dispatched") }
        model.drafts = [:]
        // The three successful repeat actions changed the real Worker. Keep
        // that complete confirmed report as the baseline after synthetic
        // rejection cases, rather than comparing future native receipts to
        // the state from before those actions.
        guard repeated.controls["repeatTarget"]?.value == .integer(3),
              repeated.controls["repeatGroup"]?.value == .string("locked"),
              repeated.controls["repeatChoice"]?.value == .string("c2") else {
            fail("The repeat baseline is not the confirmed final target")
        }
        observed = repeated
        apply(observed)

        // The actual Worker runs delayed one-shots on the existing serial
        // queue. Select two different rewards before the first receipt; the
        // captured requests must execute in order, while a modal/ordinary
        // action cannot join this lane.
        model.send("fixture_readiness", params: ["mode": "attachable", "hide": false, "connected": true], operation: "repeat fixture live")
        wait("repeatable fixture has a live owner") { model.connected && !context.session.currentStatus.busy }
        func repeatedChoices() -> [String] {
            ((try? String(contentsOf: readinessTrace, encoding: .utf8)) ?? "").split(separator: "\n")
                .filter { $0.hasPrefix("repeat:") }.map(String.init)
        }
        func chooseRepeat(_ group: String, _ target: String) {
            model.choose(group, for: repeatRow.inputs[0], in: repeatRow, generation: model.controlGeneration(repeatRow.id))
            model.choose(target, for: repeatRow.inputs[1], in: repeatRow, generation: model.controlGeneration(repeatRow.id))
        }
        func repeatAction() {
            model.perform(repeatRow, intent: model.actionIntent(repeatRow), generation: model.controlGeneration(repeatRow.id))
        }
        let liveRepeatBefore = repeatCalls()
        let liveTraceBefore = repeatedChoices().count
        chooseRepeat("alpha", "a1")
        repeatAction()
        guard context.session.currentStatus.busy, context.session.currentStatus.interaction == .repeatableAction else {
            fail("The first actual repeatable request did not reserve its lane")
        }
        chooseRepeat("alpha", "a2")
        guard model.unavailableReason(repeatRow) == nil else { fail("The next confirmed reward cannot join FIFO") }
        repeatAction()
        chooseRepeat("locked", "c1")
        guard model.unavailableReason(repeatRow) == .busy, model.unavailableReason(leaseRow) == .busy else {
            fail("A modal or ordinary action could join the repeatable queue")
        }
        repeatAction()
        model.perform(leaseRow, intent: model.actionIntent(leaseRow), generation: model.controlGeneration(leaseRow.id))
        wait("two captured repeatable requests reached the Worker in order") {
            repeatedChoices().count == liveTraceBefore + 2 && !context.session.currentStatus.busy && repeatCalls() == liveRepeatBefore + 2
        }
        guard Array(repeatedChoices().suffix(2)) == ["repeat:alpha:a1", "repeat:alpha:a2"] else {
            fail("A queued action replaced its captured selection")
        }

        chooseRepeat("locked", "c1")
        repeatAction()
        guard context.session.currentStatus.interaction == .barrier else { fail("A modal was classified repeatable") }
        chooseRepeat("alpha", "a1")
        guard model.unavailableReason(repeatRow) == .busy else { fail("A reward queued behind a modal") }
        repeatAction()
        wait("the one ordinary modal receipt") {
            !context.session.currentStatus.busy && repeatCalls() == liveRepeatBefore + 3
        }

        chooseRepeat("alpha", "a1")
        repeatAction()
        chooseRepeat("alpha", "a2")
        repeatAction()
        wait("the first request reached its original native owner") { repeatCalls() == liveRepeatBefore + 4 && context.session.currentStatus.busy }
        model.retireReadings()
        wait("one in-flight receipt settles and queued stale intent is cancelled") { !context.session.currentStatus.busy && !context.session.currentStatus.hasRepeatableActions }
        guard repeatCalls() == liveRepeatBefore + 4,
              repeatedChoices().last == "repeat:alpha:a1" else {
            fail("An unsent repeatable request crossed its retired native owner")
        }
        model.send("fixture_readiness", params: ["mode": "offlineOnly", "hide": false, "connected": false], operation: "repeat fixture detach")
        wait("repeat fixture detaches again") {
            !model.connected && model.connectionMode == .offlineOnly && !context.session.currentStatus.busy
                && value("repeatTarget") == .integer(7) && value("repeatGroup") == .string("alpha")
                && value("repeatChoice") == .string("a1")
        }
        // Four more real actions settled during the live FIFO journey.
        // The full detached receipt, not the earlier synthetic snapshot,
        // is the baseline for later restores and fresh observations.
        guard let confirmedAfterFIFO = model.state, repeatCalls() == liveRepeatBefore + 4 else {
            fail("FIFO baseline is not the confirmed detached report")
        }
        observed = confirmedAfterFIFO
        /// A resource list is read again by itself, so it is no part of what an edit restores.
        func besideResources(_ report: WorkbenchState?) -> WorkbenchState? {
            var report = report
            for editor in model.workbench.resourceEditors { report?.controls[editor.id] = nil }
            return report
        }

        func unavailable(_ id: String, reason: String) -> Bool {
            let result = search.search("", localization).first { $0.id == "control." + id }
            return result?.isAvailable == false && result?.unavailableReason == localization.string(reason)
        }
        // Exercise the real receipt token decoder, with a real zero in both
        // the displayed value and a nested owner binding.
        func zero(_ token: String) {
            let json = """
            {"result":{"workbench":{"connected":false,"connectionMode":"offlineOnly","controls":{
              "gold":{"value":150,"binding":{"expectedGold":150,"owner":[\(token)]}},
              "gifts":{"value":\(token)}}}}}
            """
            let receipt = try! TrainerJSON.receipt(with: Data(json.utf8))!
            model.applyBackendPayload(receipt.object("result")!)
        }
        zero("0.0")
        let plusGeneration = model.controlGeneration(gold.id)
        zero("-0.0")
        guard model.readingText(gifts) == "-0", model.controlGeneration(gold.id) != plusGeneration else {
            fail("Signed-zero reading or binding was collapsed")
        }
        model.set(gold, to: 777, generation: plusGeneration)
        guard !context.session.currentStatus.busy else { fail("A signed-zero binding change admitted an old draft") }
        zero("0.0")
        guard model.readingText(gifts) == "0", model.controlGeneration(gold.id) != plusGeneration else {
            fail("A returning binding revived a retired draft")
        }
        model.set(gold, to: 777, generation: plusGeneration)
        guard !context.session.currentStatus.busy else { fail("A returned binding admitted a retired draft") }
        apply(observed)

        // An exact integer exceeding binary64 precision is observed, not
        // rounded or offered as an editable value. Signed and unsigned
        // wire forms both keep their digits.
        var wide = observed
        wide.controls["gold"]?.value = .integer(9_007_199_254_740_993)
        wide.controls["gifts"]?.value = .unsigned(UInt64.max)
        apply(wide)
        wait("exact wide integers") {
            shows(gold: "9007199254740993", gifts: "18446744073709551615")
                && field("Gold", in: host)?.isEnabled == false && field("Gifts Received", in: host)?.isEnabled == false
        }
        guard unavailable("gold", reason: "host.workbench.precision"),
              unavailable("gifts", reason: "host.workbench.precision") else { fail("An inexact edit became available") }
        model.set(gold, to: 1, generation: model.controlGeneration(gold.id))
        model.set(gifts, to: 1, generation: model.controlGeneration(gifts.id))
        guard !context.session.currentStatus.busy else { fail("An inexact numeric edit was dispatched") }
        apply(observed)

        // The same rules hold for a row and its inputs. A pick belongs to the item it was made for.
        func row(_ id: String) -> GamePackWorkbench.Row { model.workbench.rows.first { $0.id == id }! }
        let quality = row("setQuality"), takeItem = row("takeItem")
        func pickFine(_ generation: UInt64) { model.choose("fine", for: quality.inputs[0], in: quality, generation: generation) }
        let drawn = model.controlGeneration(quality.id)
        pickFine(drawn)
        guard model.drafts == ["quality": "fine"] else { fail("A pick was lost") }
        var otherItem = observed
        otherItem.controls["setQuality"]?.binding = ["slot": .string("side")]
        apply(otherItem)
        apply(observed)
        guard model.drafts.isEmpty else { fail("A returned binding kept a pick") }
        pickFine(drawn)
        guard model.drafts.isEmpty else { fail("A pick for the earlier item was accepted") }
        pickFine(model.controlGeneration(quality.id))
        model.perform(quality, intent: model.actionIntent(quality), generation: drawn)
        guard model.drafts == ["quality": "fine"], !context.session.currentStatus.busy else { fail("A stale button was dispatched") }
        // A button does only what it showed. A pick made since is not sent by an earlier click.
        let changeCharm = row("changeCharm")
        func choose(_ choice: String, in row: GamePackWorkbench.Row) {
            model.choose(choice, for: row.inputs.last!, in: row, generation: model.controlGeneration(row.id))
        }
        func refusesEarlierClick(_ row: GamePackWorkbench.Row, _ earlier: String, then later: String) {
            choose(earlier, in: row)
            let drawn = (intent: model.actionIntent(row), generation: model.controlGeneration(row.id))
            choose(later, in: row)
            guard drawn.intent.picks[row.inputs.last!.id] == earlier, model.actionIntent(row).picks[row.inputs.last!.id] == later,
                  model.controlGeneration(row.id) == drawn.generation, model.unavailableReason(row) == nil else {
                fail("Wrong picks for \(row.id): \(model.actionIntent(row).picks)")
            }
            var performed: Bool?
            model.perform(row, intent: drawn.intent, generation: drawn.generation) { performed = $0 }
            guard performed == false, !context.session.currentStatus.busy, model.drafts[row.inputs.last!.id] == later else {
                fail("A click for \(earlier) sent \(later)")
            }
        }
        refusesEarlierClick(changeCharm, "add:frost", then: "remove:ember")
        refusesEarlierClick(takeItem, "bow", then: "sword")
        // Another count or name is still the same pick.
        let removing = model.actionIntent(changeCharm)
        var counted = observed
        counted.controls["charm"]!.choices![0].count = 7
        counted.controls["charm"]!.choices![0].title = .init("referencePack.charm.echo")
        apply(counted)
        guard model.actionIntent(changeCharm) == removing, removing.destructive else { fail("A count changed what was picked") }
        apply(observed)
        // Only one picker of an ordinary action can say what its button does.
        let act = WorkbenchState.Text("referencePack.charm.add")
        for (place, change) in [
            ("both pickers of an action", { $0.controls["skillGroup"]!.choices![1].button = act; $0.controls["skill"]!.choices![0].destructive = true }),
            ("a select row", { $0.controls["slot"]!.choices![0].destructive = true }),
            ("a panel", { $0.controls["item"]!.choices![0].button = act }),
            ("a panel through a shared list", { $0.lists!["qualities"]![0].destructive = true }),
            ("a number", { $0.controls["level"]!.choices = [.init(id: "1", destructive: true)] }),
            ("a number through a shared list", {
                $0.lists!["levels"] = [.init(id: "1", button: act)]
                $0.controls["level"]!.list = "levels"
            }),
            ("a switch", { $0.controls["enabled"]!.choices = [.init(id: "on", button: act)] }),
            ("an action itself", { $0.controls["addGold"]!.choices = [.init(id: "more", button: act)] }),
            ("the subject of a card", { $0.controls["gold"]!.subject = .init(id: "vault") }),
            ("the subject of a switch", {
                $0.controls["enabled"]!.subject = .init(id: "vault")
                $0.controls["enabled"]!.binding = ["vault": .integer(1)]
            }),
            ("the subject of an action with a number", { $0.controls["setLevel"]!.subject = .init(id: "vault") }),
            ("the subject of an action with a picker", { $0.controls["changeCharm"]!.subject = .init(id: "vault") }),
            ("the subject of a panel", { $0.controls["takeItem"]!.subject = .init(id: "vault") }),
            ("the subject of an input", { $0.controls["charm"]!.subject = .init(id: "vault"); $0.controls["charm"]!.issue = act }),
        ] as [(String, (inout WorkbenchState) -> Void)] {
            var report = observed
            change(&report)
            apply(report)
            guard model.state == nil, model.hostCurrentIssues.map(\.id) == ["workbench.state"] else { fail("Core showed \(place)") }
        }
        var second = observed
        second.controls["skill"]!.choices![0].destructive = true
        apply(second)
        choose("strike", in: row("learnSkill"))
        guard model.actionIntent(row("learnSkill")).destructive else { fail("The second picker did not change the button") }
        apply(observed)
        model.drafts = [:]
        pickFine(model.controlGeneration(quality.id))
        var collidingInput = observed
        collidingInput.controls["setQuality"]?.binding?["quality"] = .string("plain")
        apply(collidingInput)
        guard unavailable("setQuality", reason: "host.workbench.unreadable") else { fail("An input replaced a bound parameter") }
        /// A resource editor may read its list again meanwhile; only an action or an edit counts.
        func idle(_ what: String) {
            let status = context.session.currentStatus
            if status.busy, status.interaction != .observation { fail("\(what) was dispatched") }
        }
        guard case .metrics(let metrics, _, _) = model.workbench.sections[0].groups[0],
              let itemVital = metrics.first(where: { $0.id == "itemVital" }),
              let maximum = itemVital.maximumEdit, let lock = itemVital.lock else { fail("Missing independent metric controls") }
        apply(observed)
        wait("feature-linked count and percentage locks") {
            nativeAccessibilityControls(host).filter { $0.role == "AXButton" && $0.identifier == "trainer.lock.enabled" }.count >= 2
        }
        var noInteger = observed
        noInteger.controls[maximum.id]?.minimum = .real(100.2)
        apply(noInteger)
        guard model.maximumIssue(maximum) == .capacityTooLow else { fail("A whole editor had no valid integer") }
        model.set(maximum, to: 100.5, title: itemVital.title, generation: model.controlGeneration(maximum.id))
        idle("An integer maximum with no whole number")
        apply(observed)
        model.set(maximum, to: 6.5, title: itemVital.title, generation: model.controlGeneration(maximum.id))
        idle("A fractional integer maximum")
        guard maximum.count.accepts(6, capacity: nil, floor: .real(5.5)) else { fail("The first valid integer was refused") }
        let oldMax = model.controlGeneration(maximum.id), oldLock = model.controlGeneration(lock.id)
        var rebound = observed
        rebound.controls[maximum.id]?.binding = ["slot": .string("side")]
        rebound.controls[lock.id]?.binding = ["slot": .string("side")]
        apply(rebound)
        model.set(maximum, to: 31, title: itemVital.title, generation: oldMax)
        model.toggle(lock, title: itemVital.title, generation: oldLock)
        idle("An edit for another item")
        var absent = observed
        absent.controls.removeValue(forKey: maximum.id)
        absent.controls.removeValue(forKey: lock.id)
        apply(absent)
        guard model.maximumIssue(maximum) != nil, !model.lockPresentation(lock).supported,
              model.reading(itemVital) == .integer(5) else { fail("Missing controls stole or synthesized a reading") }
        var wideMaximum = observed
        wideMaximum.controls[maximum.id]?.value = .unsigned(.max)
        apply(wideMaximum)
        guard model.reading(maximum.id)?.numberText == String(UInt64.max),
              model.maximumIssue(maximum) == .precision else { fail("A maximum lost digits or stayed writable") }
        apply(observed)
        var fractionFloor = observed
        fractionFloor.controls["power"]?.minimum = .real(1.125)
        apply(fractionFloor)
        if case .metrics(let cards, _, _) = model.workbench.sections[0].groups[0],
           let power = cards.first(where: { $0.id == "power" }), case .percent(let percent)? = power.edit?.bounds {
            guard (try? percent.parse("110", floor: .real(1.125))) == nil,
                  (try? percent.parse("113", floor: .real(1.125))) == 1.13 else { fail("Factor floor compared in display units") }
            model.set(power, to: 1.1, generation: model.controlGeneration(power.id))
            idle("A percentage below the live floor")
        } else { fail("Missing percent card") }
        // These synthetic reports change the owner's generation synchronously.
        // Wait for the mounted field to retire and adopt the restored owner;
        // a still-enabled NSTextField from the earlier owner is not an edit target.
        let maximumField = "Equipped Item.maximum"
        apply(absent)
        wait("the maximum editor without an owner") { field(maximumField, in: host)?.isEnabled == false }
        apply(observed)
        wait("the maximum editor for the restored owner") {
            field(maximumField, in: host)?.isEnabled == true && field(maximumField, in: host)?.stringValue == "20"
        }
        let metricTrace = BackendDataLayout.directory(gameID: "reference_pack", home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)).appendingPathComponent("admission-commands.txt")
        func maximumWrites() -> Int {
            (try! String(contentsOf: metricTrace, encoding: .utf8)).split(separator: "\n").filter { $0 == "set_item_maximum" }.count
        }
        let priorMaximumWrites = maximumWrites()
        type("5", maximumField)
        wait("the native fractional-floor rejection") { field(maximumField, in: host)?.stringValue == "5" }
        idle("A maximum below the Worker's fractional floor")
        guard maximumWrites() == priorMaximumWrites else { fail("A rejected maximum reached the Worker") }
        type("31", maximumField)
        guard context.session.currentStatus.busy || model.reading(maximum.id) == .integer(31) else {
            fail("Mounted maximum did not commit: \(field(maximumField, in: host)?.toolTip ?? "nil")")
        }
        wait("independent maximum receipt") {
            model.reading(maximum.id) == .integer(31) && maximumWrites() == priorMaximumWrites + 1 && !context.session.currentStatus.busy
        }
        guard model.reading(itemVital) == .integer(5) else { fail("Setting a maximum changed current") }
        press("trainer.lock.itemLock")
        wait("independent lock receipt") { model.state?.controls[lock.id]?.value == .bool(true) && !context.session.currentStatus.busy }
        guard model.state?.controls[lock.id]?.active == false, model.reading(maximum.id) == .integer(31) else { fail("Lock replaced a numeric reading") }
        press("trainer.lock.itemLock")
        wait("released independent lock") { model.state?.controls[lock.id]?.value == .bool(false) && !context.session.currentStatus.busy }
        type("20", "Equipped Item.maximum")
        wait("restored maximum") {
            besideResources(model.state) == besideResources(observed) && maximumWrites() == priorMaximumWrites + 2
                && field(maximumField, in: host)?.stringValue == "20" && !context.session.currentStatus.busy
        }
        // A number that an editor would round shows every digit, and is neither edited nor sent.
        let luck = row("luck"), setLevel = row("setLevel")
        guard let power = model.workbench.sections[0].groups.first.flatMap({ group -> GamePackWorkbench.Metric? in
            if case .metrics(let metrics, _, _) = group { metrics.first { $0.id == "power" } } else { nil }
        }) else { fail("No percentage card") }
        for (value, points, factor) in [
            (BackendValue.integer(9_007_199_254_740_993), "9007199254740993", "900719925474099300"),
            (.unsigned(.max), "18446744073709551615", "1844674407370955161500"),
            (.real(1e200), TrainerJSONNumericInput.plainNumberText(1e200), TrainerJSONNumericInput.plainNumberText(1e200) + "00"),
            (.real(1e-130), "0." + String(repeating: "0", count: 129) + "1", "0." + String(repeating: "0", count: 127) + "1"),
        ] {
            var wideRows = observed
            for id in ["luck", "power", "speed", "level"] { wideRows.controls[id]?.value = value }
            wideRows.controls["takeLevel"]?.selected = value
            wideRows.controls["item"]?.selected = .string("bow")
            apply(wideRows)
            wait("every digit of \(points)") {
                field("trainer.percent.luck.field", in: host)?.stringValue == points && field("trainer.metric.power", in: host)?.stringValue == factor
                    && field("trainer.speed.speed.field", in: host)?.stringValue == factor
                    && field("trainer.input.level", in: host)?.stringValue == points && field("trainer.input.takeLevel", in: host)?.stringValue == points
            }
            for id in ["trainer.percent.luck.field", "trainer.metric.power", "trainer.speed.speed.field", "trainer.input.level", "trainer.input.takeLevel"]
            where field(id, in: host)?.isEnabled != false { fail("\(id) can be edited at \(points)") }
            for id in ["luck", "power", "speed", "setLevel", "takeItem"] where !unavailable(id, reason: "host.workbench.precision") {
                fail("\(id) is available at \(points)")
            }
            model.set(luck, to: 40, generation: model.controlGeneration("luck"))
            model.set(power, to: 1.5, generation: model.controlGeneration("power"))
            model.set(row("speed"), to: 0.5, generation: model.controlGeneration("speed"))
            model.type("7", for: setLevel.inputs[0], in: setLevel, generation: model.controlGeneration("setLevel"))
            model.perform(setLevel, intent: model.actionIntent(setLevel), generation: model.controlGeneration("setLevel"))
            model.perform(takeItem, intent: model.actionIntent(takeItem), generation: model.controlGeneration("takeItem"))
            guard model.drafts.isEmpty else { fail("A number without an exact text was edited") }
            idle("A rounded number")
        }
        // What the Worker suggests has to pass the declared bounds like what the player types.
        var outside = observed
        outside.controls["takeLevel"]?.selected = .integer(51)
        outside.controls["item"]?.selected = .string("bow")
        apply(outside)
        guard model.unavailableReason(takeItem)?.key == "host.count.range", model.value(of: takeItem.inputs[0], in: takeItem) == nil else {
            fail("A level outside its bounds can be sent")
        }
        model.perform(takeItem, intent: model.actionIntent(takeItem), generation: model.controlGeneration("takeItem"))
        idle("A level outside its bounds")
        model.type("50", for: takeItem.inputs[0], in: takeItem, generation: model.controlGeneration("takeItem"))
        guard model.unavailableReason(takeItem) == nil else { fail("A usable level was refused") }
        apply(observed)
        model.drafts = [:]

        // An option that is hidden or refused is neither shown as picked nor sent, also when the Worker suggests it.
        var suggested = observed
        suggested.controls["item"]?.selected = .string("bow")
        apply(suggested)
        wait("the suggested item") { picked("trainer.input.item") == "Bow" && control("trainer.action.takeItem")?.enabled == true }
        typeSearch("sword", "trainer.input.item.search")
        wait("the hidden suggestion") { picked("trainer.input.item") == "host.workbench.choose" && control("trainer.action.takeItem")?.enabled == false }
        guard unavailable("takeItem", reason: "host.workbench.chooseFirst") else { fail("A hidden item can be taken") }
        model.perform(takeItem, intent: model.actionIntent(takeItem), generation: model.controlGeneration("takeItem"))
        idle("A hidden item")
        typeSearch("", "trainer.input.item.search")
        wait("the shown suggestion") { picked("trainer.input.item") == "Bow" && control("trainer.action.takeItem")?.enabled == true }
        var refused = observed
        for index in refused.lists!["qualities"]!.indices where refused.lists!["qualities"]![index].id == "plain" {
            refused.lists!["qualities"]![index].enabled = false
        }
        apply(refused)
        model.choose("bow", for: takeItem.inputs[2], in: takeItem, generation: model.controlGeneration("takeItem"))
        guard model.drafts == ["item": "bow"], model.value(of: takeItem.inputs[1], in: takeItem) == nil,
              unavailable("takeItem", reason: "host.workbench.chooseFirst"), unavailable("setQuality", reason: "host.workbench.chooseFirst") else {
            fail("A refused quality can be sent")
        }
        wait("no picked quality") { picked("trainer.input.takeQuality") == "host.workbench.choose" }
        model.perform(takeItem, intent: model.actionIntent(takeItem), generation: model.controlGeneration("takeItem"))
        idle("A refused quality")
        apply(observed)
        model.drafts = [:]

        // An input that goes and comes back may belong to another item. Its action and open edits end with it.
        let earlier = model.controlGeneration("setLevel")
        model.type("9", for: takeItem.inputs[0], in: takeItem, generation: model.controlGeneration("takeItem"))
        guard let level = field("trainer.input.level", in: host), window.makeFirstResponder(level),
              let levelEditor = level.currentEditor() as? NSTextView else { fail("No level editor") }
        levelEditor.insertText("7", replacementRange: NSRange(location: 0, length: levelEditor.string.utf16.count))
        guard model.drafts["level"] == "7" else { fail("The typed level was lost") }
        var without = observed
        without.controls["level"] = nil
        apply(without)
        apply(observed)
        guard model.controlGeneration("setLevel") != earlier, model.drafts == ["takeLevel": "9"] else { fail("An input kept its owner: \(model.drafts)") }
        _ = window.makeFirstResponder(nil)
        model.type("7", for: setLevel.inputs[0], in: setLevel, generation: earlier)
        model.perform(setLevel, intent: model.actionIntent(setLevel), generation: earlier)
        wait("the reported level") { field("trainer.input.level", in: host)?.stringValue == "1" }
        guard model.drafts == ["takeLevel": "9"] else { fail("An earlier edit reached the new input: \(model.drafts)") }
        idle("An earlier level")
        model.drafts = [:]
        // Only the row's binding is sent, so an input that reports one is a mistake of the Worker.
        var bound = observed
        bound.controls["level"]?.binding = ["slot": .string("main")]
        apply(bound)
        guard model.state == nil, model.hostCurrentIssues.map(\.id) == ["workbench.state"] else { fail("The binding of an input was ignored") }
        apply(observed)
        // A capacity below the lowest number leaves nothing to set.
        guard let health = model.workbench.sections[0].groups.first.flatMap({ group -> GamePackWorkbench.Metric? in
            if case .metrics(let metrics, _, _) = group { metrics.first { $0.id == "health" } } else { nil }
        }), case .count(let healthCount)? = health.edit?.bounds, healthCount.minimum == 1 else { fail("No card that starts at 1") }
        var empty = observed
        empty.controls["health"]?.capacity = 0
        apply(empty)
        guard unavailable("health", reason: "host.workbench.capacityTooLow"), (try? healthCount.parse("1", capacity: 0)) == nil else {
            fail("A number above its capacity can be set")
        }
        wait("the closed card") { field("Health.current", in: host)?.isEnabled == false }
        model.set(health, to: 1, generation: model.controlGeneration("health"))
        idle("A number above its capacity")
        // No `Double` holds this capacity. The number above it is refused, and the one below can still be sent.
        guard let arrows = model.workbench.sections[0].groups.first.flatMap({ group -> GamePackWorkbench.Metric? in
            if case .metrics(let metrics, _, _) = group { metrics.first { $0.id == "arrows" } } else { nil }
        }), case .count(let arrowCount)? = arrows.edit?.bounds else { fail("No card with a capacity") }
        for (capacity, below, above) in [(9_007_199_254_740_995, 9_007_199_254_740_994, "9007199254740996"),
                                         (9_007_199_254_740_994, 9_007_199_254_740_994, "9007199254740996")] {
            var quiver = observed
            quiver.controls["arrows"]?.capacity = capacity
            apply(quiver)
            wait("every digit of the capacity \(capacity)") { text("/ \(capacity)") }
            type(above, "Arrows")
            guard field("Arrows", in: host)?.toolTip == "host.count.range" else { fail("\(above) was accepted for \(capacity)") }
            model.set(arrows, to: Double(above)!, generation: model.controlGeneration("arrows"))
            idle("\(above) for a capacity of \(capacity)")
            guard (try? arrowCount.parse(String(below), capacity: capacity)) == Double(below) else { fail("\(below) was refused for \(capacity)") }
        }
        guard arrowCount.bounds(capacity: .max)!.upperBound == arrowCount.maximum else { fail("A wide capacity lowered the maximum") }
        // The reference Worker has its own range, so it refuses the greatest number that Core lets through.
        type("9007199254740994", "Arrows")
        guard context.session.currentStatus.busy else { fail("The greatest number within the capacity was not sent") }
        wait("the Worker's answer") { !context.session.currentStatus.busy }
        apply(observed)
        // The maximum of a vital keeps its digits too, and its neighbour is another reading.
        for maximum in [BackendValue.integer(9_007_199_254_740_992), .integer(9_007_199_254_740_993), .unsigned(.max)] {
            var vital = observed
            vital.controls["health"]?.maximum = maximum
            apply(vital)
            wait("the maximum \(maximum)") { model.state?.controls["health"]?.maximum == maximum && text(maximum.numberText!) }
        }
        var unnamed = observed
        unnamed.controls["health"]?.maximum = .string("120")
        apply(unnamed)
        guard model.state == nil, model.hostCurrentIssues.map(\.id) == ["workbench.state"] else { fail("A maximum that is not a number was shown") }
        apply(observed)
        // A report can change only what a control shows beside its value.
        var beside = observed
        beside.controls["arrows"]?.capacity = 30
        beside.controls["health"]?.maximum = .integer(120)
        beside.controls["item"]?.choices?.removeLast()
        beside.controls["takeQuality"]?.selected = .string("rare")
        apply(beside)
        guard model.state?.controls["arrows"]?.capacity == 30, model.state?.controls["health"]?.maximum == .integer(120),
              model.choices("item").count == 2,
              model.value(of: takeItem.inputs[1], in: takeItem) == .string("rare") else { fail("A changed report was not shown") }
        apply(observed)

        let enabled = model.workbench.toggles[0]
        for wrong in [nil, .string("not a reading")] as [BackendValue?] {
            var report = observed
            report.controls["gold"]?.value = wrong
            report.controls["enabled"]?.value = wrong
            apply(report)
            guard model.reading(gold) == nil, !model.togglePresentation(enabled).supported,
                  unavailable("gold", reason: "host.workbench.notReported"),
                  unavailable("enabled", reason: "host.workbench.notReported"),
                  search.search("", localization).first(where: { $0.id == "control.addGold" })?.isAvailable == true else {
                fail("Search, numeric fields and switches disagree about missing or mistyped readings")
            }
        }
        var conflicting = observed
        conflicting.controls["gold"]?.binding?["value"] = .integer(12)
        conflicting.controls["addGold"]?.binding?["amount"] = .integer(12)
        apply(conflicting)
        guard unavailable("gold", reason: "host.workbench.unreadable"),
              unavailable("addGold", reason: "host.workbench.unreadable"),
              model.unavailableReason(gold)?.key == "host.workbench.unreadable",
              model.unavailableReason(addGold)?.key == "host.workbench.unreadable" else { fail("A colliding binding was accepted") }
        model.set(gold, to: 12, generation: model.controlGeneration(gold.id))
        model.perform(addGold, intent: model.actionIntent(addGold), generation: model.controlGeneration(addGold.id))
        guard !context.session.currentStatus.busy else { fail("A colliding binding was dispatched") }
        model.refreshFromHost()
        wait("the real report after refused writes") {
            shows(gold: "150", gifts: "2") && model.state == observed && !context.session.currentStatus.busy
        }
        model.set(gold, to: 9999, generation: model.controlGeneration(gold.id))
        wait("the edited value") { shows(gold: "9999", gifts: "2") }
        wait("the limit") { control("trainer.action.addGold")?.enabled == false }
        let results = search.search("增加", localization)
        guard results.map(\.id) == ["control.addGold"], results[0].title == "Add Gold", !results[0].isAvailable,
              results[0].unavailableReason == "Gold is already at its limit of 9999." else {
            fail("Search and its control disagree: \(results)")
        }

        // Other words find a control in both languages, and only the control that declares them.
        for (query, id) in [("cash", "control.gold"), ("货币", "control.gold"), ("practice", "control.learnSkill"), ("练习", "control.learnSkill")] {
            guard search.search(query, localization).map(\.id) == [id] else { fail("\(query) finds \(search.search(query, localization).map(\.id))") }
        }

        // This program has no Host string table, so Host texts show as their keys.
        // Every number goes through its own card or row, in the unit the pack declared.
        type("50", "Health.current")
        wait("the health report") { value("health") == .integer(50) && field("Health.current", in: host)?.stringValue == "50" }
        guard text("100"), text("/ 20") else { fail("A maximum or a capacity is missing") }
        type("21", "Arrows")
        guard value("arrows") == .integer(5), field("Arrows", in: host)?.toolTip == "host.count.range" else {
            fail("More than the capacity was accepted")
        }
        var powerFeedback: [TrainerFeedbackNotice] = []
        let feedbackObserver = context.feedback.$notice.compactMap { $0 }.sink {
            if $0.text.key.hasPrefix("referencePack.power.") { powerFeedback.append($0) }
        }
        defer { feedbackObserver.cancel() }
        let holdPower = metricTrace.deletingLastPathComponent().appendingPathComponent("hold-power-receipt")
        try Data().write(to: holdPower)
        type("150%", "trainer.metric.power")
        wait("the actual request is pending before the Worker releases its receipt") {
            context.session.currentStatus.busy && powerFeedback.count == 1
                && powerFeedback[0].tone == .information
                && powerFeedback[0].text == .init(key: "referencePack.power.waiting", arguments: ["referencePack.power", "150%"])
        }
        try FileManager.default.removeItem(at: holdPower)
        wait("the factor and exactly acknowledged feedback") {
            value("power") == .real(1.5) && field("trainer.metric.power", in: host)?.stringValue == "150"
                && powerFeedback.count == 2 && powerFeedback[1].tone == .success
                && powerFeedback[1].text == .init(key: "referencePack.power.saved", arguments: ["referencePack.power", "150%"])
                && !context.session.currentStatus.busy
        }
        let missingMark = powerFeedback.count
        type("160%", "trainer.metric.power")
        wait("transport success without a typed workbench is not a confirmed multiplier") {
            !context.session.currentStatus.busy && model.hostCurrentIssues.contains { $0.text.key == "host.workbench.unreadable" }
        }
        guard powerFeedback.count == missingMark + 1 && powerFeedback.last?.tone == .information
                 && context.feedback.notice?.text.key != "referencePack.power.waiting" else {
            fail("Missing workbench receipt produced a success notice or retained pending feedback")
        }
        model.refreshFromHost()
        wait("the current explicit observation can report the previous write") {
            value("power") == .real(1.6) && model.hostCurrentIssues.isEmpty && !context.session.currentStatus.busy
        }
        guard powerFeedback.count == missingMark + 1 else { fail("A passive observation fabricated a multiplier receipt") }
        type("", "trainer.metric.power")
        wait("the reset multiplier") { value("power") == .integer(1) && field("trainer.metric.power", in: host)?.stringValue == "100" }
        guard field("trainer.percent.luck.field", in: host)?.stringValue == "", control("host.percent.restoreNative") == nil else {
            fail("The game's own percentage was shown as the player's")
        }
        type("40", "trainer.percent.luck.field")
        wait("the percentage") { value("luck") == .integer(40) && control("host.percent.restoreNative")?.enabled == true }
        press("host.percent.restoreNative")
        wait("the game's own percentage") { value("luck") == .null && field("trainer.percent.luck.field", in: host)?.stringValue == "" }
        type("0", "trainer.percent.luck.field")
        wait("explicit zero chance") { value("luck") == .integer(0) && control("host.percent.restoreNative")?.enabled == true }
        type("", "trainer.percent.luck.field")
        wait("blank restores native chance") { value("luck") == .null }
        // Port the old Hades II native pointer, validation and IME checks here:
        // the independently built reference Worker owns the actual setter and
        // generation trace, and the same shared native row handles the gesture.
        let probability = field("trainer.percent.luck.field", in: host)!
        probability.scrollToVisible(probability.bounds)
        func enterProbability(_ text: String) -> NSTextView {
            // Focusing the field again would first commit the draft it still holds.
            guard probability.currentEditor() != nil || window.makeFirstResponder(probability),
                  let editor = probability.currentEditor() as? NSTextView else { fail("No paired probability field") }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            guard editor.string == text else { fail("The native paired draft was not retained") }
            return editor
        }
        var pairedEventNumber = 0
        func clickProbability(releaseOutside: Bool = false) {
            host.layoutSubtreeIfNeeded()
            guard let button = control("trainer.percent.luck.action"), button.enabled, !button.frame.isEmpty else {
                fail("Generate missing from the native Pack row")
            }
            pairedEventNumber += 1
            let start = window.convertPoint(fromScreen: NSPoint(x: button.frame.midX, y: button.frame.midY))
            let now = ProcessInfo.processInfo.systemUptime
            func send(_ type: NSEvent.EventType, _ point: CGPoint) {
                NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: now,
                    windowNumber: window.windowNumber, context: nil, eventNumber: pairedEventNumber, clickCount: 1, pressure: 1)!)
            }
            send(.leftMouseDown, start)
            let end = releaseOutside ? NSPoint(x: 2, y: 2) : start
            if releaseOutside { send(.leftMouseDragged, end) }
            send(.leftMouseUp, end)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let beforeProbability = sent("set_value"), beforeGeneration = sent("generate_luck")
        _ = enterProbability("101")
        clickProbability()
        guard !context.session.currentStatus.busy, sent("set_value") == beforeProbability,
              sent("generate_luck") == beforeGeneration,
              probability.toolTip == localization.localized("host.percent.wholeRange", arguments: ["0", "100"]) else {
            fail("Invalid paired input dispatched or lost validation")
        }
        let cancelled = enterProbability("27")
        clickProbability(releaseOutside: true)
        guard !context.session.currentStatus.busy, sent("set_value") == beforeProbability,
              sent("generate_luck") == beforeGeneration, cancelled.string == "27",
              probability.currentEditor() === cancelled else { fail("Cancelled Generate lost or submitted its draft") }
        cancelled.setMarkedText("28", selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: 0, length: cancelled.string.utf16.count))
        guard cancelled.hasMarkedText() else { fail("Could not begin native composition") }
        clickProbability()
        guard !context.session.currentStatus.busy, sent("set_value") == beforeProbability,
              sent("generate_luck") == beforeGeneration, cancelled.hasMarkedText() else {
            fail("Generate interrupted or submitted native composition")
        }
        cancelled.unmarkText()
        _ = enterProbability("12")
        guard value("luck") == .null, value("generateLuck") == .integer(0) else { fail("A paired draft reached the Worker early") }
        clickProbability()
        wait("the successful paired action") { value("luck") == .integer(12) && value("generateLuck") == .integer(1) && !context.session.currentStatus.busy }
        guard sent("set_value") == beforeProbability + 1, sent("generate_luck") == beforeGeneration + 1 else { fail("One click did not set and generate exactly once") }
        let probabilityRow = row("luck"), pair = probabilityRow.pairedAction!
        let otherPair = row("luckOther").pairedAction!
        let pairTitles = model.shortcuts.entries.filter { [pair.id, otherPair.id].contains($0.action.rawValue) }.map(\.title)
        guard pair.button == otherPair.button, pairTitles == ["referencePack.health", "referencePack.power"] else {
            fail("Two identical Generate buttons lost their different shortcut labels")
        }
        func submitPaired(_ target: Int64) {
            model.commitPairedProbability(probabilityRow, value: .integer(target), generation: model.controlGeneration(probabilityRow.id),
                                          actionGeneration: model.controlGeneration(pair.id), page: nil)
        }
        submitPaired(13)
        wait("the refused paired setting") { !context.session.currentStatus.busy }
        guard value("generateLuck") == .integer(1), value("luck") == .integer(12) else { fail("A refused setting ran its trailing action") }
        submitPaired(15)
        wait("the mismatched paired setting") { value("luck") == .integer(14) && !context.session.currentStatus.busy }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        guard value("generateLuck") == .integer(1) else { fail("A different receipt ran the trailing action") }
        // Both requests are admitted before the main run loop delivers the first
        // receipt. The following numeric edit must win its own FIFO position;
        // the trailing Generate may not inherit the wrong accepted probability.
        submitPaired(16)
        model.set(probabilityRow, to:17, generation:model.controlGeneration(probabilityRow.id))
        wait("the competing probability receipt") { value("luck") == .integer(17) && !context.session.currentStatus.busy }
        guard value("generateLuck") == .integer(1) else { fail("A paired follow ran behind a competing edit") }
        submitPaired(18)
        wait("the fresh paired action") { value("luck") == .integer(18) && value("generateLuck") == .integer(2) && !context.session.currentStatus.busy }
        model.performShortcut(pair.id)
        wait("the paired shortcut") { value("generateLuck") == .integer(3) && !context.session.currentStatus.busy }
        model.set(probabilityRow,to:19,generation:model.controlGeneration(probabilityRow.id))
        wait("the malformed-receipt request is armed") { value("luck") == .integer(19) && !context.session.currentStatus.busy }
        var malformedShortcutSounds: [TrainerHotkeyFeedback] = []
        model.performShortcut(pair.id, play: { malformedShortcutSounds.append($0) })
        wait("the malformed completed report is rejected") { model.state == nil && !context.session.currentStatus.busy && !malformedShortcutSounds.isEmpty }
        guard malformedShortcutSounds.count == 1, case .unconfirmed? = malformedShortcutSounds.first else { fail("A rejected full report played a successful shortcut") }
        model.refreshFromHost()
        wait("an actual complete observation re-establishes the state") { value("generateLuck") == .integer(4) && !context.session.currentStatus.busy }
        // The page still shows 19 while an edit to 20 is on its way. Generate must not use the 20.
        model.set(probabilityRow, to: 20, generation: model.controlGeneration(probabilityRow.id))
        submitPaired(19)
        // Untouched native button and shortcut entry points must use the same fence.
        var directPaired: Bool?
        model.performPaired(pair, generation: model.controlGeneration(pair.id), completion: { directPaired = $0 })
        model.performShortcut(pair.id)
        guard directPaired == false else { fail("A direct Generate was queued behind a competing edit") }
        wait("the edit beside an unchanged paired value") { value("luck") == .integer(20) && !context.session.currentStatus.busy }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        guard value("generateLuck") == .integer(4), !context.session.currentStatus.busy else { fail("An unchanged paired value ran behind a competing edit") }
        submitPaired(20)
        wait("the unchanged paired value once nothing is on its way") { value("luck") == .integer(20) && value("generateLuck") == .integer(5) && !context.session.currentStatus.busy }
        model.resetNative(probabilityRow, generation: model.controlGeneration(probabilityRow.id))
        wait("the restored native chance") { value("luck") == .null && !context.session.currentStatus.busy }
        // The same for the game's own chance.
        model.set(probabilityRow, to: 20, generation: model.controlGeneration(probabilityRow.id))
        model.commitPairedProbability(probabilityRow, value: .null, generation: model.controlGeneration(probabilityRow.id),
                                      actionGeneration: model.controlGeneration(pair.id), page: nil)
        wait("the edit beside the game's own paired chance") { value("luck") == .integer(20) && !context.session.currentStatus.busy }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        guard value("generateLuck") == .integer(5), !context.session.currentStatus.busy else { fail("The game's own paired chance ran behind a competing edit") }
        model.resetNative(probabilityRow, generation: model.controlGeneration(probabilityRow.id))
        wait("the native chance again") { value("luck") == .null && context.session.hasNothingPending }
        // The actual untouched Generate button works once this same native reading owns an idle queue.
        let beforeNativeGenerate = sent("generate_luck"), beforeNativeSetter = sent("set_value")
        press("trainer.percent.luck.action")
        wait("native Generate uses the confirmed idle chance") {
            value("luck") == .null && value("generateLuck") == .integer(6) && context.session.hasNothingPending
        }
        guard sent("generate_luck") == beforeNativeGenerate + 1, sent("set_value") == beforeNativeSetter else {
            fail("An idle native Generate did not use exactly its confirmed chance")
        }
        // Native compact option row: each subcontrol retains its own receipt and availability.
        let rarity = row("rarityEnabled"), forceOne = row("forceOne"), forceTwo = row("forceTwo")
        let selector = row("rarityChoice")
        guard rarity.options?.map(\.id) == [forceOne.id, forceTwo.id, selector.id],
              value(rarity.id) == .bool(false), value(forceOne.id) == .bool(false) else { fail("Missing compact option row") }
        press("trainer.option.forceOne")
        wait("the independent first option") { value(forceOne.id) == .bool(true) && value(rarity.id) == .bool(false) && !context.session.currentStatus.busy }
        press("trainer.option.forceTwo")
        wait("the independent second option") { value(forceTwo.id) == .bool(true) && !context.session.currentStatus.busy }
        pick("fine", "trainer.select.rarityChoice")
        wait("the compact picker receipt") { value(selector.id) == .string("fine") && !context.session.currentStatus.busy }
        model.performShortcut(rarity.id)
        wait("the main feature's shortcut") { value(rarity.id) == .bool(true) && !context.session.currentStatus.busy }
        guard value(forceOne.id) == .bool(true), value(forceTwo.id) == .bool(true), value(selector.id) == .string("fine") else {
            fail("The main switch changed an independent option")
        }
        let optionReport = model.state!
        var refusedOption = optionReport
        refusedOption.controls[forceOne.id]?.issue = .init("referencePack.error.choice")
        apply(refusedOption)
        model.toggle(forceOne, generation: model.controlGeneration(forceOne.id))
        idle("A refused option")
        guard value(forceOne.id) == .bool(true), model.unavailableReason(forceOne) != nil,
              model.unavailableReason(forceTwo) == nil, model.unavailableReason(selector) == nil else { fail("An option's admission changed its neighbor") }
        apply(optionReport)

        let priorGainToggle = value("enabled")
        type("250.125", "gain")
        wait("the independent multiplier") { value("gain") == .real(2.50125) && value("enabled") == priorGainToggle }
        type("200", "gain")
        wait("restored gain") { value("gain") == .integer(2) }
        type("02:34", "trainer.metric.clock")
        wait("clock conversion") { value("clock") == .integer(154) }
        type("01:05", "trainer.metric.clock")
        wait("restored clock") { value("clock") == .integer(65) }
        type("123.125", "trainer.metric.relative")
        wait("relative target and independent measurement") {
            value("relative") == .real(123.125) && model.state?.controls["relative"]?.readback?.value == .integer(85)
        }
        guard let relative = metrics.first(where: { $0.id == "relative" })?.relative else { fail("No relative control") }
        let confirm = row("confirmFixture"), confirmID = "trainer.action.confirmFixture"
        let confirmTitle = localization.string(model.actionIntent(confirm).button)
        model.perform(confirm, intent: model.actionIntent(confirm), generation: model.controlGeneration(confirm.id))
        idle("An unconfirmed action")
        guard value("relative") == .real(123.125) else { fail("An unconfirmed action changed a value") }
        model.clear(relative, title: "referencePack.speed", generation: model.controlGeneration(relative.clear.id))
        wait("the independent clear receipt") { value("relative") == .integer(100) }
        type("125", "trainer.metric.relative")
        wait("the changed target before confirmation") { value("relative") == .integer(125) }
        let beforeConfirm = sent("clear_relative")

        // Exercise the actual mounted ordinary row and its native alert. A
        // late affirmative callback carries its original presentation ID.
        press(confirmID)
        wait("the ordinary confirmation") { alertButton(confirmTitle) != nil && alertButton("host.cancel") != nil }
        let canceledAction = model.actionQuestion!
        answer("host.cancel")
        wait("canceled ordinary question") { model.actionQuestion == nil && window.attachedSheet == nil }
        model.answerActionQuestion(canceledAction.id, approved: true)
        idle("A canceled ordinary affirmative")
        guard sent("clear_relative") == beforeConfirm, value("relative") == .integer(125) else {
            fail("A canceled ordinary question changed the native value")
        }

        let confirmGeneration = model.controlGeneration(confirm.id), confirmIntent = model.actionIntent(confirm)
        model.askAction(confirm, intent: confirmIntent, generation: confirmGeneration)
        let replacedAction = model.actionQuestion!
        model.askAction(confirm, intent: confirmIntent, generation: confirmGeneration)
        let hiddenAction = model.actionQuestion!
        model.answerActionQuestion(replacedAction.id, approved: true)
        model.answerActionQuestion(replacedAction.id, approved: false)
        guard replacedAction.id != hiddenAction.id, model.actionQuestion?.id == hiddenAction.id else {
            fail("A replaced ordinary question consumed its successor")
        }
        wait("the replacement ordinary question") { alertButton(confirmTitle) != nil }
        context.pageVisibility.setVisible(false)
        wait("hidden ordinary question") { model.actionQuestion == nil && window.attachedSheet == nil }
        context.pageVisibility.setVisible(true)
        model.answerActionQuestion(hiddenAction.id, approved: true)
        idle("A hidden ordinary affirmative")
        guard sent("clear_relative") == beforeConfirm else { fail("A hidden ordinary question executed") }

        let beforeOwner = model.state!
        var otherOwner = beforeOwner
        otherOwner.controls[confirm.id]?.binding = ["fixtureOwner": .string("other")]
        press(confirmID)
        wait("an ordinary question for the old owner") { alertButton(confirmTitle) != nil }
        let retiredAction = model.actionQuestion!
        apply(otherOwner)
        guard model.actionQuestion == nil else { fail("The ordinary question survived its retired owner") }
        apply(beforeOwner)
        wait("the retired ordinary sheet") { window.attachedSheet == nil }
        model.answerActionQuestion(retiredAction.id, approved: true)
        idle("An ordinary retired-owner affirmative")
        guard sent("clear_relative") == beforeConfirm else { fail("An old ordinary owner executed") }

        press(confirmID)
        wait("the current ordinary question") { alertButton(confirmTitle) != nil }
        let acceptedAction = model.actionQuestion!
        answer(confirmTitle)
        wait("the confirmed action receipt") {
            value("relative") == .integer(100) && !context.session.currentStatus.busy &&
                window.attachedSheet == nil && model.actionQuestion == nil
        }
        type("125", "trainer.metric.relative")
        wait("a new value with the same admissible ordinary control") {
            value("relative") == .integer(125) && !context.session.currentStatus.busy
        }
        guard model.controlGeneration(confirm.id) == acceptedAction.generation, model.unavailableReason(confirm) == nil else {
            fail("The repeated ordinary callback did not have an eligible control")
        }
        model.answerActionQuestion(acceptedAction.id, approved: true)
        idle("A second ordinary affirmative")
        guard sent("clear_relative") == beforeConfirm + 1, value("relative") == .integer(125) else {
            fail("Ordinary confirmation was not consumed exactly once")
        }
        type("100", "trainer.metric.relative")
        wait("the restored relative measurement") { value("relative") == .integer(100) && !context.session.currentStatus.busy }
        type("50", "trainer.speed.speed.field")
        wait("the game speed") { value("speed") == .real(0.5) && field("trainer.speed.speed.field", in: host)?.stringValue == "50" }

        let speedRow = row("speed")
        type("993.125", "trainer.speed.speed.field")
        wait("the configured speed separately from its live coefficient") {
            value("speed") == .real(9.93125) && model.speedReadback(speedRow) == .configured(reportedCoefficient: "75%")
        }
        model.performShortcut("increaseGameSpeed")
        wait("the declared upper limit") { value("speed") == .integer(10) && !context.session.currentStatus.busy }
        model.set(speedRow, to: 10.1, generation: model.controlGeneration("speed"))
        idle("An out-of-range speed")
        func valueWrites() -> Int {
            (try! String(contentsOf: metricTrace, encoding: .utf8)).split(separator: "\n").filter { $0 == "set_value" }.count
        }
        let rejectedSpeedWrites = valueWrites()
        type("1001%", "trainer.speed.speed.field")
        wait("invalid speed restores confirmed text while retaining the rejection tooltip") {
            field("trainer.speed.speed.field", in: host)?.stringValue == "1000"
                && field("trainer.speed.speed.field", in: host)?.toolTip == "host.percent.range"
        }
        idle("An invalid native speed edit")
        guard value("speed") == .integer(10), valueWrites() == rejectedSpeedWrites else {
            fail("Invalid speed edit reached the Worker or replaced the confirmed text")
        }
        type("", "trainer.speed.speed.field")
        wait("the declared reset") { value("speed") == .integer(1) && !context.session.currentStatus.busy }
        type("0", "trainer.speed.speed.field")
        wait("the declared lower limit") { value("speed") == .integer(0) }
        type("50", "trainer.speed.speed.field")
        wait("the restored game speed") { value("speed") == .real(0.5) }
        guard let speedReport = model.state else { fail("No speed receipt") }
        for (tag, presentation): (WorkbenchState.Readback, TrainerValueReadback) in [
            (.init(kind: .setting), .setting), (.init(kind: .previous), .previous), (.init(kind: .coefficient), .coefficient),
            (.init(kind: .unavailable), .unavailable), (.init(kind: .configured), .configured(reportedCoefficient: nil)),
        ] {
            var changed = speedReport
            changed.controls["speed"]?.readback = tag
            apply(changed)
            guard value("speed") == .real(0.5), model.speedReadback(speedRow) == presentation else {
                fail("The reported coefficient replaced the configured speed")
            }
        }
        apply(speedReport)

        // An input shows the reading and sends nothing until its action is pressed.
        guard field("trainer.input.level", in: host)?.stringValue == "1", control("trainer.action.setLevel")?.enabled == false,
              control("trainer.action.setLevel")?.help == reason("setLevel"), reason("setLevel") == "host.workbench.unchanged" else {
            fail("An unchanged level can be applied")
        }
        type("7", "trainer.input.level")
        guard value("level") == .integer(1) else { fail("A draft became a reading") }
        wait("the changed level") { control("trainer.action.setLevel")?.enabled == true && reason("setLevel") == nil }
        press("trainer.action.setLevel")
        wait("the new level") { value("level") == .integer(7) && model.drafts.isEmpty && picked("trainer.select.slot") == "Sword · Level 7 · Plain" }

        // A pick for one item is never applied to another.
        pick("fine", "trainer.input.quality")
        wait("the quality pick") { picked("trainer.input.quality") == "Fine" && control("trainer.action.setQuality")?.enabled == true }
        pick("side", "trainer.select.slot")
        guard value("slot") == .string("main") else { fail("A requested item became a reading") }
        wait("the other item") { value("slot") == .string("side") && picked("trainer.input.quality") == "Plain" }
        guard model.drafts.isEmpty, control("trainer.action.setQuality")?.enabled == false else { fail("A pick moved to another item") }
        pick("rare", "trainer.input.quality")
        wait("the second quality pick") { control("trainer.action.setQuality")?.enabled == true }
        press("trainer.action.setQuality")
        wait("the new quality") { value("quality") == .string("rare") && picked("trainer.select.slot") == "Bow · Level 1 · Rare" }

        // The second of two choices follows the first, and an option that is gone is not sent.
        guard options("trainer.input.skill").map(\.title) == ["Heavy Strike", "Volley"], reason("learnSkill") == "host.workbench.chooseFirst" else {
            fail("Wrong skills: \(options("trainer.input.skill").map(\.title))")
        }
        pick("strike", "trainer.input.skill")
        pick("defense", "trainer.input.skillGroup")
        wait("the other group") { options("trainer.input.skill").map(\.title) == ["Block"] }
        guard model.drafts["skill"] == nil else { fail("A hidden skill stayed picked") }
        pick("block", "trainer.input.skill")
        wait("the picked skill") { control("trainer.action.learnSkill")?.enabled == true }
        press("trainer.action.learnSkill")
        wait("the learned skill") { model.state?.choices("skill").last?.enabled == false && model.drafts.isEmpty }
        pick("defense", "trainer.input.skillGroup")
        wait("the learned skill's note") {
            options("trainer.input.skill").map(\.title) == ["Block · Learned"] && options("trainer.input.skill")[0].isEnabled == false
        }

        // Work on the stopped game asks first, does nothing until the player agrees, and shows what is left to do.
        let forget = model.workbench.management!.maintenance[0], forgetID = "trainer.management.maintenance.forgetSkills"
        func alertButton(_ title: String) -> NSButton? {
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == title { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.attachedSheet?.contentView.flatMap(find)
        }
        func answer(_ title: String) { alertButton(title)!.performClick(nil) }
        func knows(_ skill: String) -> Bool { model.state?.choices("skill").first { $0.id == skill }?.enabled == false }
        press(forgetID)
        wait("the question") { alertButton("Forget Skills") != nil && alertButton("host.cancel") != nil }
        guard nativeAccessibilityControls(window.attachedSheet!.contentView!).contains(where: { $0.text == "Every learned skill can be learned again." }) else {
            fail("The question does not say what happens")
        }
        let canceled = model.management.confirming!, beforeForget = sent("forget_skills")
        answer("host.cancel")
        wait("the refused question") { window.attachedSheet == nil && model.management.confirming == nil }
        model.answerMaintenance(canceled.id, approved: true)
        idle("A refused question")
        guard knows("block") else { fail("A refused question was sent") }

        // Canceling or replacing the very same question must not transfer its approval.
        let owner = model.controlGeneration(forget.id)
        model.ask(forget, generation: owner)
        let replaced = model.management.confirming!
        model.ask(forget, generation: owner)
        let current = model.management.confirming!
        model.answerMaintenance(replaced.id, approved: true)
        model.answerMaintenance(replaced.id, approved: false)
        guard current.id != replaced.id, model.management.confirming?.id == current.id else { fail("A replaced question answered its successor") }
        wait("the replacement question") { alertButton("Forget Skills") != nil }
        context.pageVisibility.setVisible(false)
        wait("the hidden page's question to close") { model.management.confirming == nil && window.attachedSheet == nil }
        context.pageVisibility.setVisible(true)
        model.answerMaintenance(current.id, approved: true)
        idle("A hidden question")
        guard sent("forget_skills") == beforeForget else { fail("A stale answer reached the Worker") }

        // A question about earlier readings disappears with them, and its answer is not sent.
        press(forgetID)
        wait("the second question") { alertButton("Forget Skills") != nil }
        let asked = model.management.confirming!
        model.retireEdits()
        wait("the retired question") { window.attachedSheet == nil }
        model.answerMaintenance(asked.id, approved: true)
        idle("A retired question")
        // Replacing only the owner of a maintenance command retires its question
        // and any menu item that was drawn for the previous owner.
        let oldMenu = context.resolvedManagementCatalog(localization: localization)!.additionalMaintenance
            .first { $0.id == "maintenance." + forget.id }!
        let originalOwner = model.state!
        var newOwner = originalOwner
        newOwner.controls[forget.id]?.binding = ["slot": .string("other")]
        press(forgetID)
        wait("a question for the old slot") { alertButton("Forget Skills") != nil }
        let oldQuestion = model.management.confirming!
        apply(newOwner)
        guard model.management.confirming == nil else { fail("The old slot's question remained open") }
        apply(originalOwner)
        wait("the retired slot's sheet") { window.attachedSheet == nil }
        oldMenu.perform()
        model.answerMaintenance(oldQuestion.id, approved: true)
        guard model.management.confirming == nil, knows("block") else { fail("An old maintenance action revived") }
        idle("An old maintenance action")
        press(forgetID)
        wait("the current question") { alertButton("Forget Skills") != nil }
        let accepted = model.management.confirming!
        answer("Forget Skills")
        wait("the forgotten skills") { !knows("block") && window.attachedSheet == nil && control(forgetID)?.enabled == false }
        let forgotten = model.state!
        apply(originalOwner)
        guard model.unavailableReason(forget) == nil, model.controlGeneration(forget.id) == accepted.generation else {
            fail("The repeated approval did not have an eligible control")
        }
        model.answerMaintenance(accepted.id, approved: true)
        idle("A second approval")
        guard sent("forget_skills") == beforeForget + 1 else { fail("The command was not sent exactly once") }
        apply(forgotten)
        guard model.unavailableReason(forget)?.key == "referencePack.issue.noSkills" else { fail("Nothing to do is not explained") }
        let managed = context.resolvedWorkbenchSearch(localization: localization)!.search("遗忘", localization)
        guard managed.map(\.id) == ["management.maintenance.forgetSkills"], managed[0].unavailableReason == "No skill has been learned." else {
            fail("Search does not find the work on the stopped game: \(managed)")
        }

        // One picker with headings, counts and names in order. The pick decides what its button says and does.
        func menu(_ id: String) -> [String] { popup(id, in: host)?.itemArray.map(\.title).filter { !$0.isEmpty } ?? [] }
        func button(_ id: String) -> String? { control("trainer.action.\(id)")?.label }
        guard menu("trainer.input.charm").suffix(5) == ["On This Item", "Ember ×2", "Available", "Echo", "Frost"],
              button("changeCharm") == "Change", model.actionIntent(changeCharm).picks.isEmpty, model.actionIntent(changeCharm).role == nil else {
            fail("Wrong charms: \(menu("trainer.input.charm")), \(String(describing: button("changeCharm")))")
        }
        pick("remove:ember", "trainer.input.charm")
        wait("the removing button") { button("changeCharm") == "Remove" && model.actionIntent(changeCharm).role == .destructive }
        press("trainer.action.changeCharm")
        wait("one charm less") { menu("trainer.input.charm").contains("Ember") && button("changeCharm") == "Change" }
        pick("add:frost", "trainer.input.charm")
        wait("the adding button") { button("changeCharm") == "Add" && model.actionIntent(changeCharm).role == nil }
        press("trainer.action.changeCharm")
        wait("one charm more") { menu("trainer.input.charm").suffix(5) == ["On This Item", "Ember", "Frost", "Available", "Echo"] }

        // A panel filters by either language, sends its settings and stays ready for the next item.
        guard options("trainer.input.item").map(\.title) == ["Bomb", "Bow", "Sword"],
              options("trainer.input.takeQuality").map(\.title) == ["Plain", "Fine", "Rare"] else {
            fail("Only the items are declared to be sorted by name")
        }
        type("9", "trainer.input.takeLevel")
        pick("fine", "trainer.input.takeQuality")
        typeSearch("炸", "trainer.input.item.search")
        wait("the found item") { options("trainer.input.item").map(\.title) == ["Bomb"] }
        pick("bomb", "trainer.input.item")
        wait("the picked item") { control("trainer.action.takeItem")?.enabled == true }
        press("trainer.action.takeItem")
        wait("the new item") { picked("trainer.select.slot") == "Bomb · Level 9 · Fine" }
        guard ["takeLevel": "9", "takeQuality": "fine", "item": "bomb"].allSatisfy({ model.drafts[$0] == $1 }) else { fail("The panel lost its settings: \(model.drafts)") }
        typeSearch("sword", "trainer.input.item.search")
        wait("the hidden item") { model.drafts["item"] == nil && control("trainer.action.takeItem")?.enabled == false }

        // Shortcuts follow the page order, keep their own store and give the control's reason.
        guard text("⌃⌥1"), text("⌃⌥2"), text("⌃⌥−"), text("⌃⌥+"), model.shortcutText("disableAll") == "⌃⌥⌫" else {
            fail("The default shortcuts are not shown")
        }
        model.performShortcut("addGold")
        guard context.services.feedback.notice?.text.key == model.state?.controls["addGold"]?.issue?.key else {
            fail("A shortcut and its control disagree")
        }
        model.performShortcut("increaseGameSpeed")
        wait("the faster game") { value("speed") == .real(0.6) }
        guard context.services.feedback.notice?.text == .init(key: "host.hotkeys.speedTarget", arguments: ["60%"]) else {
            fail("The speed shortcut did not name its result")
        }
        guard model.setShortcut("addGold", chord: .controlOptionDigit(1)!) == .conflict(actionID: "enabled"),
              model.setShortcut("addGold", chord: .controlOptionDigit(9)!) == .applied,
              TrainerPackShortcuts(model.workbench, gameID: "reference_pack", defaults: defaults).store.overrides.map(\.key.rawValue) == ["addGold"] else {
            fail("A changed shortcut was not stored")
        }
        wait("the changed shortcut") { text("⌃⌥9") && !text("⌃⌥2") }
        press("trainer.management.shortcuts")
        wait("the shortcut settings") { window.attachedSheet != nil }
        model.performShortcut("disableAll")
        guard value("speed") == .real(0.6), !context.session.currentStatus.busy else { fail("A shortcut acted behind its settings") }
        context.pageVisibility.setVisible(false)
        wait("the hidden page's shortcut settings to close") { !model.shortcutSettingsPresented && window.attachedSheet == nil }
        context.pageVisibility.setVisible(true)
        var late: [TrainerHotkeyFeedback] = []
        model.performShortcut("increaseGameSpeed", play: { late.append($0) })
        guard context.session.currentStatus.busy else { fail("The speed shortcut was not sent") }
        context.session.invalidateTargetObservation()
        wait("the reply to an ended observation") { !context.session.currentStatus.busy }
        guard late.isEmpty else { fail("An ended observation was announced: \(late)") }
        model.performShortcut("disableAll")
        wait("Disable All") { value("speed") == .integer(1) && value("enabled") == .bool(false) }

        // A profile keeps the Worker's settings together with Core's shortcuts.
        func shortcut(_ digit: Int) { if model.setShortcut("addGold", chord: .controlOptionDigit(digit)!) != .applied { fail("No shortcut \(digit)") } }
        var heard: [TrainerHotkeyFeedback] = []
        model.performShortcut("enabled", play: { heard.append($0) })
        wait("the acknowledged detached shortcut") { value("enabled") == .bool(true) && !context.session.currentStatus.busy && heard.count == 1 }
        guard case .deferred? = heard.last else { fail("A durable offline setting was announced as active") }
        type("50", "trainer.speed.speed.field")
        wait("the settings to save") { value("enabled") == .bool(true) && value("speed") == .real(0.5) }
        press("trainer.management.profiles")
        wait("the profile sheet") { window.attachedSheet != nil && !context.session.currentStatus.busy }
        guard model.management.profiles.isEmpty, model.connectionMode == .offlineOnly else { fail("Unexpected profiles or readiness") }
        let beforeProfileRefresh = sent("list_profiles")
        wait("the usable offline-only profile refresh") {
            guard let sheet = window.attachedSheet?.contentView else { return false }
            return nativeAccessibilityControls(sheet).first {
                $0.role == "AXButton" && $0.text == localization.string("host.refresh")
            }.map { $0.enabled && $0.press() } == true
        }
        wait("the actual offline-only profile refresh") {
            sent("list_profiles") == beforeProfileRefresh + 1 && !context.session.currentStatus.busy
        }
        func save(_ name: String) -> Bool {
            var saved: Bool?
            model.saveProfile(name) { saved = $0 }
            wait("the answer for \(name)") { saved != nil }
            return saved!
        }
        guard save("Fast"), model.management.profiles.map(\.name) == ["Fast"] else { fail("The profile was not saved") }
        guard !save("a/b"), context.session.currentStatus.error == "referencePack.error.profileName" else {
            fail("An unusable name was not explained: \(context.session.currentStatus.error)")
        }
        shortcut(8)
        model.disableAll()
        wait("other settings") { value("enabled") == .bool(false) && value("speed") == .integer(1) }
        // Its settings replace the ones that a typed level, a captured action and a held key started from.
        func typeLevel() { model.type("3", for: setLevel.inputs[0], in: setLevel, generation: model.controlGeneration("setLevel")) }
        guard let faster = model.shortcuts.entries.first(where: { $0.action.rawValue == "increaseGameSpeed" }).flatMap(model.held),
              let hold = faster.owner() else { fail("No held speed shortcut") }
        let captured = (model.controlGeneration("setLevel"), model.controlGeneration(gold.id)), binding = model.state?.controls["setLevel"]?.binding
        typeLevel()
        guard model.drafts["level"] == "3" else { fail("No level to replace: \(model.drafts)") }
        model.loadProfile("Fast")
        wait("the loaded profile") { value("enabled") == .bool(true) && value("speed") == .real(0.5) && !context.session.currentStatus.busy }
        guard model.shortcutText("addGold") == "⌃⌥9", model.management.profileWarning == nil, value("gold") == .integer(9999) else {
            fail("The profile did not bring its shortcuts, or changed more than its settings")
        }
        guard binding != nil, model.state?.controls["setLevel"]?.binding == binding, model.drafts.isEmpty, faster.owner() != hold else {
            fail("An edit or a held key outlived its profile: \(model.drafts)")
        }
        typeLevel()
        model.perform(setLevel, intent: model.actionIntent(setLevel), generation: captured.0)
        model.set(gold, to: 1, generation: captured.1)
        idle("An action captured before the profile")
        // The Worker committed the durable profile before its game replay failed.
        shortcut(7)
        guard save("Partial") else { fail("The partial profile was not saved") }
        shortcut(8)
        model.disableAll()
        wait("the different settings before partial profile") { value("enabled") == .bool(false) && value("speed") == .integer(1) }
        typeLevel()
        let partialOwner = model.controlGeneration("setLevel")
        guard let partialHeld = faster.owner() else { fail("No held shortcut before partial profile") }
        model.loadProfile("Partial")
        wait("the committed profile with failed native replay") {
            context.session.currentStatus.errorCode == "fixture_profile_replay_failed" &&
                value("enabled") == .bool(true) && value("speed") == .real(0.5) &&
                model.shortcutText("addGold") == "⌃⌥7" && !context.session.currentStatus.busy
        }
        guard model.drafts["level"] == nil, model.controlGeneration("setLevel") != partialOwner, faster.owner() != partialHeld else {
            fail("A committed profile's failed replay retained old edits or held keys")
        }
        model.deleteProfile("Partial")
        wait("only the original profile remains") { model.management.profiles.map(\.name) == ["Fast"] && !context.session.currentStatus.busy }
        // Only a loaded profile brings shortcuts. The same object in another reply changes neither keys nor edits.
        shortcut(8)
        typeLevel()
        model.set(probabilityRow, to: 22, generation: model.controlGeneration(probabilityRow.id))
        wait("the edit whose reply carries shortcuts") { value("luck") == .integer(22) && !context.session.currentStatus.busy }
        guard model.shortcutText("addGold") == "⌃⌥8", model.drafts["level"] == "3" else {
            fail("The reply to an edit replaced the shortcuts or a draft")
        }
        model.loadProfile("Fast")
        wait("the original profile restored") { model.shortcutText("addGold") == "⌃⌥9" && !context.session.currentStatus.busy }
        typeLevel()
        // A newer profile is listed, refused and left alone. One that was cut off is kept beside the new one.
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let profiles = BackendDataLayout.directory(gameID: "reference_pack", home: home).appendingPathComponent("profiles")
        guard let saved = try FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "json" }) else {
            fail("No profile file")
        }
        let original = try String(contentsOf: saved, encoding: .utf8)
        let newer = original.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2")
        guard newer != original else { fail("Unexpected profile format: \(original)") }
        try newer.write(to: saved, atomically: true, encoding: .utf8)
        let kept = (model.controlGeneration("setLevel"), faster.owner())
        model.loadProfile("Fast")
        wait("the refused newer profile") { context.session.currentStatus.error == "referencePack.error.profileNewer" }
        guard model.controlGeneration("setLevel") == kept.0, faster.owner() == kept.1, model.drafts["level"] == "3" else {
            fail("A refused profile ended an edit")
        }
        model.drafts = [:]
        model.listProfiles()
        wait("the newer profile") { model.management.profiles.map(\.newerSchemaVersion) == ["2"] }
        guard try String(contentsOf: saved, encoding: .utf8) == newer, value("speed") == .real(0.5) else { fail("A newer profile was used") }
        try String(original.dropLast()).write(to: saved, atomically: true, encoding: .utf8)
        guard save("Fast"), model.management.profileWarning?.key == "host.profile.damagedCopy",
              model.management.profiles.map(\.newerSchemaVersion) == [nil] else {
            fail("A damaged profile was not kept: \(model.management)")
        }
        model.deleteProfile("Fast")
        wait("the deleted profile") { model.management.profiles.isEmpty && !context.session.currentStatus.busy }
        model.management.profilesPresented = false
        wait("the closed profiles") { window.attachedSheet == nil }

        // The Worker's checks show in the pack's words, and the same reply is what the player exports.
        press("trainer.management.diagnostics")
        wait("the checks") { model.management.checks.count == 2 && window.attachedSheet != nil }
        func sheetText(_ text: String) -> Bool {
            window.attachedSheet?.contentView.map { nativeAccessibilityControls($0).contains { $0.text?.contains(text) == true } } ?? false
        }
        wait("the readable checks") { sheetText("Saved Profiles") && sheetText("Readable profiles: 0.") }
        var exported: Data?
        model.exportDiagnostics { data, _, done in exported = data; done(.cancelled) }
        wait("the export") { exported != nil && !context.session.currentStatus.busy }
        guard let report = String(data: exported!, encoding: .utf8), report.contains("reference_pack"), report.contains("profiles") else {
            fail("The export is empty")
        }
        model.management.diagnosticsPresented = false
        wait("the closed diagnostics") { window.attachedSheet == nil }

        // The Save Editor is Core's own. The Worker reads and writes only the format.
        press("trainer.management.saveEditor")
        wait("the Save Editor") {
            NSApp.windows.contains { tool in
                tool !== window && tool.contentView.map { view in
                    ["Purse", "Gold"].allSatisfy { name in nativeAccessibilityControls(view).contains { $0.text == name } }
                } == true
            }
        }
        wait("the idle editor") { !context.session.currentStatus.busy }
        // The Worker names a damaged save, but the pack declares no command that replaces one.
        guard !NSApp.windows.contains(where: { tool in
            tool.contentView.map { nativeAccessibilityControls($0).contains { $0.text == "host.saveEditor.recovery.title" } } == true
        }) else { fail("A recovery was offered that the pack does not declare") }
        context.toolWindows.closeAll()
        wait("the closed editor") { !context.toolWindows.hasOpenWindows && !context.session.currentStatus.busy }
        // Opening the pack's offline tool needs neither a game nor an edit; cancelling the window sends no data.
        press("trainer.management.file-transform")
        wait("the declared file tool in the Core-only app") { context.toolWindows.hasOpenWindows }
        context.toolWindows.closeAll()
        wait("closed file tool without a source") { !context.toolWindows.hasOpenWindows && !context.session.currentStatus.busy }
        guard let fileTool = model.workbench.management?.fileTransform else { fail("File tool was not declared") }
        let transform = model.makeFileTransform(fileTool)
        let inputFile = home.appendingPathComponent("file-tool-original")
        try "91".write(to: inputFile, atomically: true, encoding: .utf8)
        transform.read(inputFile)
        wait("refused catalog for a different path") { !transform.busy && transform.failure != nil && transform.catalog == nil }
        transform.export(URL(fileURLWithPath: inputFile.path + "-other"), home, ["count": .integer(29)])
        guard !transform.busy, !FileManager.default.fileExists(atPath: home.appendingPathComponent("fixture-export").path) else {
            fail("A catalog response authorized export of a different file")
        }
        try "17".write(to: inputFile, atomically: true, encoding: .utf8)
        transform.read(inputFile)
        wait("real file catalog") { transform.catalog?.sourcePath == inputFile.path && !transform.busy }
        let edits: [String: TrainerFileTransformValue] = ["count": .integer(29)]
        transform.previewEdits(inputFile, edits)
        wait("real preview, no write") { transform.preview?.report.examples["count"]?.after == "29" && !transform.busy }
        guard try String(contentsOf: inputFile, encoding: .utf8) == "17" else { fail("Preview edited its input") }
        transform.export(inputFile, home, edits)
        wait("offline export receipt") { transform.receipt?.ruleCount == 1 && !transform.busy }
        let outputFile = home.appendingPathComponent("fixture-export/count")
        guard try String(contentsOf: outputFile, encoding: .utf8) == "29", try String(contentsOf: inputFile, encoding: .utf8) == "17" else {
            fail("Export changed its source or missed the separate destination")
        }
        transform.export(inputFile, home, edits)
        wait("export collision is a failure, not a previous receipt") { !transform.busy && transform.failure != nil && transform.receipt == nil }
        guard context.backupEditor(localization: localization) != nil else { fail("A backup cannot be opened in the declared editor") }
        let editing = TrainerSaveEditorModel(session: context.session)
        editing.open(language: .en)
        wait("the save's gold") { !editing.busy && !editing.queryLoading && editing.rows.map(\.id) == ["gold"] }
        guard editing.rows[0].value == .int(100), editing.recoveryTargets.map(\.id) == ["main/Slot2.sav"] else {
            fail("Wrong gold or damaged save: \(editing.rows) \(editing.recoveryTargets)")
        }
        _ = editing.commitText(editing.rows[0], text: "250", workspace: editing.workspaceID)
        wait("the staged gold") { editing.review.count == 1 && editing.canApply }
        editing.apply(baseline: editing.baselineGeneration)
        wait("the written save") { editing.receipt != nil && !editing.busy }
        guard try String(contentsOf: home.appendingPathComponent("ReferencePack/Saves/Slot1.sav"), encoding: .utf8) == "name=Hero\ngold=250\n" else { fail("The save was not written as expected") }
        editing.close()
        wait("the released editor") { !context.session.currentStatus.busy }
        guard value("gold") == .integer(9999) else { fail("Another command changed the page") }
        model.disableAll()
        wait("the settings before the profiles") { value("enabled") == .bool(false) && value("speed") == .integer(1) }

        // What an action is about shows before its button, and a switch without anything to act on waits.
        var shown = model.state!
        shown.connected = true
        shown.connectionMode = .attachable
        shown.controls["enabled"] = .init(value: .bool(true), active: false, dormant: true)
        shown.controls["addGold"]?.subject = .init(id: "vault", names: ["en": "Vault", "zh-CN": "金库"], count: 3)
        model.applyBackendPayload(["workbench": try JSONSerialization.jsonObject(with: JSONEncoder().encode(shown))])
        wait("the subject of an action") { text("Vault ×3") }
        guard model.togglePresentation(enabled).helpToken?.key == "host.feature.phase.waiting" else { fail("A dormant switch does not wait") }
        shown.controls["enabled"]?.dormant = nil
        model.applyBackendPayload(["workbench": try JSONSerialization.jsonObject(with: JSONEncoder().encode(shown))])
        guard model.togglePresentation(enabled).helpToken?.key == "host.feature.phase.mismatch" else { fail("A switch without effect looks well") }
        // A button drawn for one subject does not act on the next, even with the same name and binding.
        shown.controls["addGold"]?.issue = nil
        shown.controls["addGold"]?.binding = ["expectedGold": .integer(1)]
        apply(shown)
        let forVault = model.controlGeneration("addGold")
        shown.controls["addGold"]?.subject?.count = 4
        apply(shown)
        guard model.controlGeneration("addGold") == forVault, model.unavailableReason(addGold) == nil else { fail("A count changed the subject") }
        shown.controls["addGold"]?.subject?.id = "chest"
        apply(shown)
        var opened: Bool?
        model.perform(addGold, intent: model.actionIntent(addGold), generation: forVault) { opened = $0 }
        guard opened == false, !context.session.currentStatus.busy else { fail("A button acted on another subject") }
        opened = nil
        // The page's error may already belong to a later request, such as a resource list's own read.
        var subjectRefusal: BackendFailure?
        model.perform(addGold, intent: model.actionIntent(addGold), generation: model.controlGeneration("addGold"),
                      reply: { subjectRefusal = $0.failure }, completion: { opened = $0 })
        wait("the action on the current subject") { opened != nil }
        guard subjectRefusal?.presentation == "referencePack.error.changed" else { fail("The action on the current subject was not sent") }
        // Without a binding the Worker could not tell the subjects apart. A subject that cannot be acted on needs none.
        shown.controls["addGold"]?.binding = nil
        apply(shown)
        guard model.state == nil, model.hostCurrentIssues.map(\.id) == ["workbench.state"] else { fail("A subject without a binding was shown") }
        shown.controls["addGold"]?.issue = .init("referencePack.issue.full", arguments: ["1"])
        apply(shown)
        guard model.state != nil, model.unavailableReason(addGold)?.key == "referencePack.issue.full" else { fail("An unavailable subject was refused") }
        model.refreshFromHost()
        wait("the real report after the shown one") { !model.connected && value("enabled") == .bool(false) }

        // While the game is connected the switch sends its live request, and no earlier pick is sent.
        model.drafts["quality"] = "plain"
        var live = model.state!
        live.connected = true
        live.connectionMode = .attachable
        model.applyBackendPayload(["workbench": try JSONSerialization.jsonObject(with: JSONEncoder().encode(live))])
        guard model.connected, model.drafts.isEmpty else { fail("A pick outlived its connection") }
        var toggled: Bool?
        model.toggle(enabled, generation: model.controlGeneration(enabled.id)) { toggled = $0 }
        wait("the refused live request") { toggled != nil }
        guard toggled == false, context.session.currentStatus.error == "referencePack.error.notRunning" else {
            fail("The connected switch sent its offline request: \(context.session.currentStatus.error)")
        }
        // After an unknown outcome, everything of Core that this pack ties to the trusted game says why it waits.
        // The commands that only touch files stay.
        func catalog() -> TrainerManagementCatalog { context.resolvedManagementCatalog(localization: localization)! }
        func tied() -> [TrainerManagementAction?] { [catalog().profiles, catalog().diagnostics, catalog().saveEditor] }
        guard tied().allSatisfy({ $0?.isEnabled == true && $0?.searchUnavailableReason == nil }) else { fail("A management action is missing") }
        context.session.requireTargetRestart()
        let locked = "host.backend.admission.targetRestartRequired"
        let stillTied = [catalog().profiles, catalog().saveEditor]
        guard stillTied.allSatisfy({ $0?.isEnabled == false && $0?.searchUnavailableReason?.key == locked }),
              catalog().refresh?.isEnabled == true, catalog().diagnostics?.isEnabled == true,
              model.issue("diagnostics", afterBarrier: true)?.key == locked else {
            fail("Only the declared passive reads should remain available to the locked session")
        }
        for id in ["profiles", "saveEditor"] {
            wait("the closed action \(id)") { control("trainer.management." + id)?.enabled == false }
        }
        stillTied.forEach { $0?.perform() }
        model.openProfiles()
        let lockedPassive = readinessCommands("fixture_observe"), lockedLive = readinessCommands("diagnostics")
        press("trainer.management.diagnostics")
        wait("passive diagnostics sheet while last report is connected") {
            model.management.diagnosticsPresented && window.attachedSheet != nil && model.management.checks.count == 2 &&
                readinessCommands("fixture_observe") == lockedPassive + 1 && !context.session.currentStatus.busy
        }
        var passiveExport: Data?
        model.exportDiagnostics { data, _, done in passiveExport = data; done(.cancelled) }
        wait("export the actual passive diagnostic report") { passiveExport != nil && !context.session.currentStatus.busy }
        guard readinessCommands("fixture_observe") == lockedPassive + 2 && readinessCommands("diagnostics") == lockedLive,
              let passiveExport, String(data: passiveExport, encoding: .utf8)?.contains("reference_pack") == true else {
            fail("Export used the rejected live diagnostics route")
        }
        model.management.diagnosticsPresented = false
        wait("the passive diagnostics sheet closes") { window.attachedSheet == nil }
        idle("Other management actions are still refused")
        guard !model.management.profilesPresented, !model.management.diagnosticsPresented, !context.toolWindows.hasOpenWindows,
              Set(model.profileIssues.keys) == [.listProfiles, .loadProfile, .manageNewerProfile],
              model.profileIssues.values.allSatisfy({ $0.key == locked }) else {
            fail("The sheets and the session disagree: \(model.profileIssues)")
        }
        guard save("Kept") else { fail("A command that only writes a file was refused") }

        // The same declared command may be admitted detached but refused live.
        // Count actual Worker invocations, including the workspace close.
        guard let keptProfile = model.management.profiles.first, let manage = model.profileActions.manageNewer else {
            fail("Missing opaque profile action")
        }
        let keptFile = profiles.appendingPathComponent(keptProfile.id + ".json")
        let originalKept = try String(contentsOf: keptFile, encoding: .utf8)
        let newerKept = originalKept.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2")
        guard newerKept != originalKept else { fail("Missing profile schema") }
        try newerKept.write(to: keptFile, atomically: true, encoding: .utf8)
        let manageBefore = sent("manage_newer_profile")
        var liveExport: Bool?
        manage(.export, keptProfile.id, nil) { _, ok in liveExport = ok }
        guard liveExport == false, sent("manage_newer_profile") == manageBefore else { fail("A locked live export was dispatched") }

        // Save Management may open an editor to explain a current refusal.
        context.saveManager.refresh()
        wait("the existing pre-apply backup") { !context.saveManager.busy && context.saveManager.snapshots.contains(where: \.valid) }
        guard let backup = context.backupEditor(localization: localization),
              let snapshot = context.saveManager.snapshots.first(where: \.valid) else { fail("No backup editor") }
        let inventoryBefore = sent("save_editor_inventory")
        let refusedWindow = context.toolWindows.open(id: "locked-backup-editor", title: "Backup editor",
                                                     localization: localization, theme: .standard) {
            backup(snapshot)
        }
        func visibleIssue(in tool: NSWindow, key: String) -> Bool {
            tool.contentView.map { view in
                nativeAccessibilityControls(view).contains { $0.text?.contains(localization.string(key)) == true }
            } ?? false
        }
        wait("the backup editor's admission refusal") { visibleIssue(in: refusedWindow, key: locked) }
        guard sent("save_editor_inventory") == inventoryBefore else { fail("A refused backup inventory reached the Worker") }
        context.toolWindows.closeAll()
        wait("the refused backup editor closes") { !context.toolWindows.hasOpenWindows }

        // The last page report is still connected, but requiring a restart
        // sends the declared passive observation without issuing another Connect.
        let beforeLockedRead = readinessCommands("fixture_observe"), beforeLockedStatus = readinessCommands("status")
        model.refreshFromHost()
        wait("actual passive refresh of locked connected page") {
            readinessCommands("fixture_observe") == beforeLockedRead + 1 && !context.session.currentStatus.busy && !model.connected
        }
        guard readinessCommands("status") == beforeLockedStatus && context.session.currentStatus.requiresTargetRestart else {
            fail("Passive refresh used the live route or cleared the restart barrier")
        }
        model.applyBackendPayload(["workbench": try JSONSerialization.jsonObject(with: JSONEncoder().encode(live))])

        // Create the editor while connected, then change the report. The
        // connection intent belongs to each request, not the opening moment.
        let detachedEditor = model.makeSaveEditorModel()
        live.connected = false
        live.connectionMode = .offlineOnly
        model.applyBackendPayload(["workbench": try JSONSerialization.jsonObject(with: JSONEncoder().encode(live))])
        guard !model.connected, context.session.currentStatus.requiresTargetRestart,
              model.profileIssues[.manageNewerProfile] == nil,
              model.profileIssues[.loadProfile]?.key == locked, catalog().saveEditor?.isEnabled == true else {
            fail("The detached pack computed the wrong command admission")
        }
        model.openProfiles()
        wait("the detached profile sheet") {
            model.management.profiles.map(\.newerSchemaVersion) == ["2"] && window.attachedSheet != nil && !context.session.currentStatus.busy
        }
        func profileButton(_ key: String) -> NativeAccessibilityControl? {
            window.attachedSheet?.contentView.flatMap { view in
                nativeAccessibilityControls(view).first { $0.role == "AXButton" && $0.text == localization.string(key) }
            }
        }
        wait("the detached profile action states") {
            profileButton("host.profile.exportOriginal")?.enabled == true && profileButton("host.profile.load")?.enabled == false
        }
        let loadBefore = sent("load_profile")
        model.loadProfile("Kept")
        guard sent("load_profile") == loadBefore, !context.session.currentStatus.busy else { fail("A trusted-only detached load was dispatched") }
        var offlineExport: Bool?
        var opaqueBytes: String?
        manage(.export, keptProfile.id, nil) { encoded, ok in opaqueBytes = encoded; offlineExport = ok }
        wait("the detached opaque profile export") { offlineExport != nil && !context.session.currentStatus.busy }
        guard offlineExport == true, opaqueBytes.flatMap({ Data(base64Encoded: $0) }) == Data(newerKept.utf8),
              sent("manage_newer_profile") == manageBefore + 1, try String(contentsOf: keptFile, encoding: .utf8) == newerKept else {
            fail("The permitted detached opaque export did not reach the Worker exactly once")
        }
        model.management.profilesPresented = false
        wait("the detached profile sheet closes") { window.attachedSheet == nil }

        let openBefore = sent("save_editor_open"), stageBefore = sent("save_editor_stage"), closeBefore = sent("save_editor_close")
        let saveWindow = context.toolWindows.open(id: "detached-editor", title: "Save editor",
                                                  localization: localization, theme: .standard) {
            detachedEditor.windowContent()
        }
        wait("the detached editor inventory and open") {
            !detachedEditor.busy && !detachedEditor.queryLoading && detachedEditor.rows.map(\.id) == ["gold"]
        }
        guard sent("save_editor_inventory") == inventoryBefore + 1, sent("save_editor_open") == openBefore + 1 else {
            fail("The admitted detached editor did not send inventory and open exactly once")
        }
        let row = detachedEditor.rows[0]
        _ = detachedEditor.commitText(row, text: "251", workspace: detachedEditor.workspaceID)
        wait("the trusted-only stage refusal") { detachedEditor.failures[row.id]?.key == locked && visibleIssue(in: saveWindow, key: locked) }
        guard sent("save_editor_stage") == stageBefore, detachedEditor.review.count == 0,
              try String(contentsOf: home.appendingPathComponent("ReferencePack/Saves/Slot1.sav"), encoding: .utf8) == "name=Hero\ngold=250\n" else {
            fail("A trusted-only detached stage reached the Worker")
        }
        detachedEditor.discardDraft(row, workspace: detachedEditor.workspaceID)
        context.toolWindows.closeAll()
        wait("the detached workspace release") { !context.toolWindows.hasOpenWindows && !context.session.currentStatus.busy && sent("save_editor_close") == closeBefore + 1 }
        context.session.targetLifetimeChanged()
        guard tied().allSatisfy({ $0?.isEnabled == true }) else { fail("A management action stayed closed") }
        model.refreshFromHost()
        wait("the offline report") { !model.connected && value("enabled") == .bool(false) }

        // A report Core cannot read is an issue of this game, never a crash or an old value.
        for unreadable: Any in [NSNull(), "text", 7, [1], ["connected": "yes"],
                                ["connected": false, "controls": ["quality": ["list": "missing"]]],
                                ["connected": false, "controls": ["item": ["choices": [["id": "bow"], ["id": "bow"]]]]]] {
            model.applyBackendPayload(["workbench": unreadable])
            guard model.state == nil, model.hostCurrentIssues.map(\.id) == ["workbench.state"],
                  !model.togglePresentation(model.workbench.toggles[0]).supported else {
                fail("An unreadable report was accepted: \(unreadable)")
            }
        }
        // A reply about an earlier process is not shown, and is asked for again only once.
        model.applyStaleBackendPayload(["workbench": NSNull()])
        guard model.state == nil else { fail("A stale report was shown") }
        wait("the repeated report") { shows(gold: "9999", gifts: "2") && model.hostCurrentIssues.isEmpty }

        // A successful mutation can still return no usable reading. The real
        // Worker has changed its value, but the old report must disappear.
        model.set(gold, to: 9998, generation: model.controlGeneration(gold.id))
        wait("missing state receipt") {
            model.state == nil && model.hostCurrentIssues.map(\.id) == ["workbench.state"]
        }
        guard unavailable("gold", reason: "host.workbench.notReported"),
              !model.togglePresentation(enabled).supported else { fail("Missing receipt kept an old value available") }
        model.refreshFromHost()
        wait("confirmed reading after refresh") { shows(gold: "9998", gifts: "2") && model.hostCurrentIssues.isEmpty }

        // The real Worker accepts a speed step but omits its reading. That
        // receipt cannot authorize the held key's following step or toast a
        // stale speed, even if the command returned success.
        let speedForReceipt = model.workbench.rows.first { $0.kind == .speed }!
        model.set(speedForReceipt, to: 1.6, generation: model.controlGeneration(speedForReceipt.id))
        wait("the known speed before the defective receipt") { value("speed") == .real(1.6) && !context.session.currentStatus.busy }
        let speedTraceURL = BackendDataLayout.directory(gameID: "reference_pack", home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)).appendingPathComponent("admission-commands.txt")
        let priorSpeedTrace = (try! String(contentsOf: speedTraceURL, encoding: .utf8)).split(separator: "\n").filter { $0 == "set_value" }.count
        var speedStep: Bool?, speedSounds: [TrainerHotkeyFeedback] = []
        let earlierNotice = context.services.feedback.notice?.id
        model.performShortcut("increaseGameSpeed", play: { speedSounds.append($0) }, receipt: { speedStep = $0 })
        wait("the held step refused a successful but unreadable speed receipt") { speedStep == false && !context.session.currentStatus.busy }
        let speedTrace = (try! String(contentsOf: speedTraceURL, encoding: .utf8)).split(separator: "\n").filter { $0 == "set_value" }.count
        guard model.state == nil, speedTrace == priorSpeedTrace + 1 else { fail("An unreadable speed authorized another command") }
        guard speedSounds == [.unconfirmed], context.services.feedback.notice?.id == earlierNotice
                || context.services.feedback.notice?.text.key != "host.hotkeys.speedTarget" else {
            fail("An unreadable speed was announced: \(speedSounds)")
        }
        model.refreshFromHost()
        wait("the actual restored speed") { value("speed") == .real(1.7) && !context.session.currentStatus.busy }
        model.send("fixture_readiness",params:["mode":"attachable","hide":false,"connected":true],operation:"live speed fixture")
        wait("connected speed with a genuine coefficient") { model.connected && !context.session.currentStatus.busy }
        let beforeIndependentPower = powerFeedback.count
        model.set(power, to: 1.75, generation: model.controlGeneration(power.id))
        wait("connected but independent multiplier acknowledgement") {
            value("power") == .real(1.75) && !context.session.currentStatus.busy
        }
        guard powerFeedback.count == beforeIndependentPower + 1 && powerFeedback.last?.tone == .information
              && context.feedback.notice?.text.key != "referencePack.power.waiting" else {
            fail("An independent durable receipt falsely declared a live multiplier applied")
        }
        let beforeLivePower = powerFeedback.count
        model.set(power, to: 1.8, generation: model.controlGeneration(power.id))
        wait("current live observation receipt permits applied feedback") {
            value("power") == .real(1.8) && !context.session.currentStatus.busy
                && powerFeedback.count == beforeLivePower + 2
                && powerFeedback.last?.tone == .success
                && powerFeedback.last?.text == .init(key: "referencePack.power.applied", arguments: ["referencePack.power", "180%"])
        }
        model.set(power, to: 1, generation: model.controlGeneration(power.id))
        wait("restore the prior multiplier") { value("power") == .integer(1) && !context.session.currentStatus.busy }
        model.set(speedForReceipt,to:2,generation:model.controlGeneration(speedForReceipt.id))
        wait("a live coefficient before the held key") { value("speed") == .integer(2) && !context.session.currentStatus.busy }
        guard let heldSpeed = model.shortcuts.entries.first(where:{$0.action.rawValue == "increaseGameSpeed"}).flatMap(model.held),
              let speedOwner = heldSpeed.owner() else { fail("No connected held shortcut") }
        for expected in [2.1,2.2] {
            var step: Bool?
            heldSpeed.step { step = $0 }
            wait("confirmed connected held speed without optional tag") { step != nil && !context.session.currentStatus.busy }
            guard step == true, value("speed") == .real(expected), heldSpeed.owner() == speedOwner else {
                fail("A verified effective speed stopped the held shortcut")
            }
        }
        // A drag that began in this connection is released after its end.
        func speedSlider() -> Binding<Double> {
            TrainerTimeWarpRow.slider(
                generation: model.controlGeneration(speedForReceipt.id), owner: { model.controlGeneration(speedForReceipt.id) },
                value: { model.number(speedForReceipt.id) ?? 1 }, admitted: { model.unavailableReason(speedForReceipt) == nil },
                set: { model.set(speedForReceipt, to: $0, generation: model.controlGeneration(speedForReceipt.id)) })
        }
        let connectedSlider = speedSlider()
        model.send("fixture_readiness",params:["mode":"offlineOnly","hide":false,"connected":false],operation:"detach speed fixture")
        wait("held speed fixture detached") { !model.connected && !context.session.currentStatus.busy }
        let speedBeforeRelease = value("speed")
        connectedSlider.wrappedValue = 1.4
        idle("A drag released after its connection")
        guard value("speed") == speedBeforeRelease else { fail("A drag wrote after its connection ended") }
        speedSlider().wrappedValue = 1.4
        wait("a drag of the present page") { value("speed") == .real(1.4) && !context.session.currentStatus.busy }
        model.set(speedForReceipt, to: 0.5, generation: model.controlGeneration(speedForReceipt.id))
        wait("the original profile speed") { value("speed") == .real(0.5) && !context.session.currentStatus.busy }

        // Another language needs no new report.
        localization.language = .zhCN
        wait("the Chinese page") { text("示例开关") && picked("trainer.select.slot") == "炸弹 · 等级 9 · 优良" }

        // A lost Worker takes its readings with it; the next one reports its own. Only the settings are handed on.
        model.toggle(enabled, generation: model.controlGeneration(enabled.id))
        type("50", "trainer.speed.speed.field")
        wait("the settings of this Worker") { value("enabled") == .bool(true) && value("speed") == .real(0.5) }
        let before = model.generation
        context.restartBackend()
        guard model.state == nil, model.generation != before else { fail("Readings outlived their Worker") }
        wait("the empty page") { control("trainer.action.addGold")?.enabled == false }
        wait("the new Worker's report") { model.state?.controls["gold"]?.value == .integer(100) }
        guard value("enabled") == .bool(true), value("speed") == .real(0.5) else { fail("The new Worker lost the settings") }

        // A Worker that is lost before it answers leaves only what was confirmed. The request is not sent again.
        let sentValues = sent("set_value"), restored = sent("restore_settings")
        type("77", "trainer.percent.luck.field")
        wait("the lost Worker") { sent("restore_settings") == restored + 1 && value("speed") == .real(0.5) && !context.session.currentStatus.busy }
        guard value("enabled") == .bool(true), value("luck") != .integer(77), value("luck")?.number != 77, sent("set_value") == sentValues + 1 else {
            fail("An unanswered setting came back: \(String(describing: value("luck")))")
        }

        // The real Save service, not a guessed status transition, restores
        // a fixture checkpoint. The module observes it exactly once.
        context.saveManager.refresh()
        wait("a native backup remains available to restore") {
            !context.saveManager.busy && context.saveManager.snapshots.contains(where: \.valid) && !context.session.currentStatus.busy
        }
        let snapshotToRestore = context.saveManager.snapshots.first(where: \.valid)!
        let beforeRefusedRestore = sent("core.save.restore"), beforeRefusedStatus = sent("status")
        context.saveManager.restore(id: "missing-readiness-fixture-snapshot", preserveCurrent: true)
        wait("an actual refused restore settles") {
            sent("core.save.restore") == beforeRefusedRestore + 1 && !context.saveManager.busy &&
                !context.session.currentStatus.busy && !context.saveManager.error.isEmpty
        }
        guard sent("status") == beforeRefusedStatus else { fail("A refused restore refreshed the module") }
        let beforeRestore = sent("core.save.restore"), beforeRestoreStatus = sent("status")
        context.saveManager.restore(id: snapshotToRestore.id, preserveCurrent: true)
        wait("one observation after the successful real restore") {
            sent("core.save.restore") == beforeRestore + 1 && sent("status") == beforeRestoreStatus + 1 &&
                !context.session.currentStatus.busy && !context.saveManager.busy
        }
        guard context.session.currentStatus.error.isEmpty else { fail("The real restore did not succeed") }

        // A termination barrier also closes questions if the page is still visible.
        apply(originalOwner)
        model.ask(forget, generation: model.controlGeneration(forget.id))
        guard let lastQuestion = model.management.confirming else { fail("No question before quit") }
        model.askAction(confirm, intent: model.actionIntent(confirm), generation: model.controlGeneration(confirm.id))
        guard let lastOrdinary = model.actionQuestion,
              let unconfirmed = model.workbench.rows.first(where: { row in
                  guard case .action = row.kind else { return false }
                  return row.confirmation == nil && row.confirmAdjustment == nil && model.unavailableReason(row) == nil
              }) else { fail("No ordinary questions/actions before quit") }
        let beforeEndingConfirm = sent("clear_relative")
        let unconfirmedCommand = unconfirmed.action.request(connected: model.connected).command
        let unconfirmedCount = sent(unconfirmedCommand)
        let preQuitGenerate = sent("generate_luck"), preQuitSetter = sent("set_value")
        let quitObserver = context.session.observeStatus { previous, current in
            if previous.busy && !current.busy {
                DispatchQueue.main.async { model.beginTerminationFromHost() }
            }
        }
        submitPaired(21)
        wait("termination retires the confirmed paired setter before its follow dispatch") {
            model.following.ending && value("luck") == .integer(21) && !context.session.currentStatus.busy
        }
        context.session.removeStatusObserver(quitObserver)
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        guard sent("set_value") == preQuitSetter + 1, sent("generate_luck") == preQuitGenerate else { fail("A Generate was dispatched after termination") }
        model.beginTerminationFromHost()
        model.answerActionQuestion(lastOrdinary.id, approved: true)
        model.askAction(confirm, intent: model.actionIntent(confirm), generation: model.controlGeneration(confirm.id))
        var ordinaryEnding: Bool?
        model.perform(unconfirmed, intent: model.actionIntent(unconfirmed), generation: model.controlGeneration(unconfirmed.id)) { ordinaryEnding = $0 }
        guard model.actionQuestion == nil, sent("clear_relative") == beforeEndingConfirm,
              ordinaryEnding == false, sent(unconfirmedCommand) == unconfirmedCount else {
            fail("An ordinary action crossed the termination barrier")
        }
        model.answerMaintenance(lastQuestion.id, approved: true)
        model.ask(forget, generation: model.controlGeneration(forget.id))
        guard model.management.confirming == nil, sent("forget_skills") == beforeForget + 1 else {
            fail("Maintenance survived termination")
        }
        idle("A question during termination")
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true && !context.session.isStarted }
        window.contentView = nil
        window.close()
        // The first real Worker stopped before this second Host takes the
        // installed pack's ownership. A synthetic process observation and
        // genuine fixture Worker events drive the production Host policy,
        // without launching any game or invoking a native attachment.
        context.release(localization)
        try verifyAutomaticLaunchBarrier(installed: installed, localization: localization,
                                         defaults: defaults, trace: readinessTrace, runtimeOnly: false)
        let secondTrace = BackendDataLayout.directory(gameID: "second_pack", home: URL(fileURLWithPath: NSHomeDirectory()))
            .appendingPathComponent("admission-commands.txt")
        try verifyAutomaticLaunchBarrier(installed: installed.deletingLastPathComponent().appendingPathComponent("same-keys"),
                                         localization: localization, defaults: defaults, trace: secondTrace, runtimeOnly: true)
        print("declared_pack_journey_ok")
    }

    @MainActor
    private static func verifyAutomaticLaunchBarrier(installed: URL, localization: TrainerLocalizationStore,
                                                    defaults: UserDefaults, trace: URL, runtimeOnly: Bool) throws {
        let pack = try TrainerGamePack(verifying: installed)
        var target = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        let monitor = TrainerTargetProcessMonitor { target }
        let context = TrainerGameContext<TrainerPackGame>(
            identity: pack.identity,
            session: TrainerBackendSession(packLocation: pack.location, descriptor: pack.identity.descriptor,
                                           admission: pack.commands, recoversLostOutcomes: pack.identity.recoversLostOutcomes),
            targetMonitor: monitor, localization: localization, startsBackendOnDemand: true,
            makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0, defaults: defaults) })
        let model = context.model
        guard context.session.hasTargetOwnership else { fail("Launch fixture does not own its verified pack") }
        defer {
            model.beginTerminationFromHost()
            context.session.stop()
            context.release(localization)
        }
        func count() -> Int {
            ((try? String(contentsOf: trace, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0 == "fixture_connect" }.count
        }
        func signal(_ values: String...) {
            model.send("fixture_lifecycle_signal", params: ["signals": values], operation: "native lifecycle fixture")
        }
        context.startBackendIfNeeded()
        wait("installed launch fixture's real Worker and observation channel") {
            model.state != nil && model.lifecycle?.canObserveLifecycle == true && !context.session.currentStatus.busy
        }
        model.send("fixture_readiness", params: ["mode": "attachable", "hide": false], operation: "fixture supports attachment")
        wait("observed attachment admitted") { model.connectionMode == .attachable && !context.session.currentStatus.busy }
        let before = count()
        target = .init(isRunning: true, launchGeneration: 1, processIdentifier: 42)
        monitor.refresh()
        wait("new process waits for its existing readiness signal") {
            model.launchReadiness.isPending && model.lifecycle?.canObserveLifecycle == true
                && !context.session.currentStatus.busy
        }
        guard count() == before, model.connectionStatus == .loading else { fail("Launch alone sent a native Connect") }
        signal("initialMenu")
        wait("initial menu is not new native readiness") { !context.session.currentStatus.busy && model.launchReadiness.isPending }
        guard count() == before else { fail("An old initial menu released the startup gate") }
        if runtimeOnly {
            signal("mainMenu")
            wait("loading the native menu is not runtime readiness") { !context.session.currentStatus.busy && model.launchReadiness.isPending }
            guard count() == before else { fail("Menu-load signal admitted a runtime-only Connect") }
            signal("runtimeReady", "mainMenu")
            wait("a same-batch menu reset retires runtime readiness") { !context.session.currentStatus.busy && model.launchReadiness.isPending }
            guard count() == before else { fail("A retired runtime readiness spent the pending Connect") }
            signal("runtimeReady")
        } else {
            signal("bootReady", "roomTransitionStarted")
            wait("a same-batch room transition retires boot readiness") { !context.session.currentStatus.busy && model.launchReadiness.isPending }
            guard count() == before else { fail("An already-retired boot proof sent a native Connect") }
            signal("roomLoaded")
        }
        wait("real Worker readiness spends exactly one deferred Connect") {
            count() == before + 1 && !model.launchReadiness.isPending && !context.session.currentStatus.busy
        }

        target = .init(isRunning: true, launchGeneration: 2, processIdentifier: 43)
        monitor.refresh()
        wait("replacement process denies the old readiness proof") {
            model.launchReadiness.isPending && model.lifecycle?.canObserveLifecycle == true && !context.session.currentStatus.busy
        }
        guard count() == before + 1 else { fail("Retired process readiness authorized its replacement") }
        model.connectFromHost(reason: .manual)
        wait("manual Connect does not wait for automatic launch readiness") {
            count() == before + 2 && !model.launchReadiness.isPending && !context.session.currentStatus.busy
        }

        target = .init(isRunning: false, launchGeneration: 2)
        monitor.refresh()
        wait("old process ended") { !context.session.currentStatus.busy && !model.launchReadiness.isPending }
        target = .init(isRunning: true, launchGeneration: 2, processIdentifier: 44)
        monitor.refresh()
        wait("native discovery subscribed before definitive application launch") {
            model.lifecycle?.canObserveLifecycle == true && !context.session.currentStatus.busy
        }
        let discovered = count()
        // Discovery may legally connect, so isolate proof retention from
        // any already-admitted discovery attempt by recording its baseline.
        signal(runtimeOnly ? "runtimeReady" : "mainMenu")
        wait("same-process native readiness arrives before the launch notice") { !context.session.currentStatus.busy }
        target = .init(isRunning: true, launchGeneration: 3, processIdentifier: 44)
        monitor.refresh()
        wait("late definitive launch uses same-process readiness") {
            !context.session.currentStatus.busy && !model.launchReadiness.isPending && count() == discovered + 1
        }
        target = .init(isRunning: true, launchGeneration: 4, processIdentifier: 45)
        monitor.refresh()
        wait("new pending launch while observation is available") {
            model.launchReadiness.isPending && model.lifecycle?.canObserveLifecycle == true && !context.session.currentStatus.busy
        }
        let pending = count()
        signal("observationUnavailable")
        wait("unavailable lifecycle falls back to the normal one-shot Connect") {
            count() == pending + 1 && !model.launchReadiness.isPending && !context.session.currentStatus.busy
        }
        model.send("fixture_readiness", params: ["mode": "attachable", "hide": false, "connected": true], operation: "fixture live")
        wait("connected fixture native reset admission") { model.connected && !context.session.currentStatus.busy }
        func commandHistory() -> [String] {
            ((try? String(contentsOf: trace, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func commands(_ name: String) -> Int { commandHistory().filter { $0 == name }.count }
        let sameOwnerStatic = pack.workbench.resourceEditors.first { $0.id == "resources" }!
        let sameOwnerDynamic = pack.workbench.resourceEditors.first { $0.id == "dynamicResources" }!
        wait("current resource readings before the same-process launch notification") {
            model.resourceReading(sameOwnerStatic, item: "currency/101")?.value != nil &&
                model.resourceReading(sameOwnerDynamic, item: "runtime")?.value != nil && !context.session.currentStatus.busy
        }
        let staticReading = model.resourceReading(sameOwnerStatic, item: "currency/101")
        let dynamicReading = model.resourceReading(sameOwnerDynamic, item: "runtime")
        let lateConnected = count(), lateStatus = commands("status")
        target = .init(isRunning: true, launchGeneration: 5, processIdentifier: 45)
        monitor.refresh()
        wait("late definitive launch retains the already attached lease") {
            model.connected && model.state?.controls["gold"]?.value != nil && !context.session.currentStatus.busy
        }
        // The shared launch policy asks once more; the lease and every reading stay.
        guard count() == lateConnected, commands("status") == lateStatus + 1,
              model.resourceReading(sameOwnerStatic, item: "currency/101") == staticReading,
              model.resourceReading(sameOwnerDynamic, item: "runtime") == dynamicReading else {
            fail("Late same-process notification retired current resources or reattached the live lease")
        }
        signal("observationAvailable")
        wait("actual lifecycle available again") { model.lifecycle?.canObserveLifecycle == true && !context.session.currentStatus.busy }
        let beforeRuntimeRead = commands("status"), beforeRuntimeReset = commands("fixture_runtime_reset")
        let browsing = pack.workbench.rows.first { $0.id == "editorAcquire" }!
        let browseInput = browsing.inputs.first { $0.id == "editSubject" }!
        let liveBrowseGeneration = model.controlGeneration(browsing.id)
        let staticBefore = commands("editor_acquire")
        // A switch whose live command is its offline setting. "enabled" has a live command of its own.
        let durable = pack.workbench.rows.first { $0.id == "rarityEnabled" }!
        guard case .bool(let previousChoice)? = model.state?.controls[durable.id]?.value else { fail("Missing durable choice") }
        func durableChoice(_ value: Bool) -> Bool {
            model.state?.controls[durable.id]?.value == .bool(value)
        }
        func retiredRuntime() -> Bool {
            model.following.runtimeReadiness == .awaiting &&
                model.state?.controls["gold"] == nil &&
                model.state?.controls["itemMaximum"] == nil && model.state?.controls["itemLock"] == nil &&
                model.state?.controls["leaseAction"] == nil &&
                model.state?.controls["editorAcquire"] == nil &&
                model.state?.controls["editorRemove"] == nil &&
                model.state?.controls["editGrade"] == nil &&
                model.state?.controls["editLevel"] == nil &&
                model.state?.controls["editSubject"]?.variants?["alpha"]?.choices?.map(\.id) == ["a"] &&
                model.state?.controls["editSubject"]?.variants?["beta"]?.choices?.map(\.id) == ["b"] &&
                model.state?.controls["editSubject"]?.binding == nil &&
                model.state?.controls[durable.id]?.active == false
        }
        signal(runtimeOnly ? "mainMenu" : "roomTransitionStarted")
        wait("the connected native scene retires without authorizing its old reading") {
            retiredRuntime() && durableChoice(previousChoice) && !context.session.currentStatus.busy
        }
        guard commands("status") == beforeRuntimeRead else { fail("Retired native scene was read before readiness") }

        // The actual catalog from the preceding verified Worker report
        // remains searchable, but an unmarked live subject and every
        // acquisition binding/setting have been retired.
        model.search("Second owner", for: browseInput, names: localization)
        let found = model.displayedChoices(browseInput, in: browsing)
        guard found.count == 1, let staticTarget = found.first,
              staticTarget.id == "b", staticTarget.group == "beta", model.canChoose(browseInput, in: browsing) else {
            fail("The static catalog could not be searched across sources during native loading")
        }
        model.chooseDisplayed(staticTarget.identity, for: browseInput, in: browsing,
                              generation: model.inputGeneration(browseInput, in: browsing))
        guard model.value(of: browseInput, in: browsing) == .string("b"),
              model.unavailableReason(browsing) != nil,
              model.controlGeneration(browsing.id) != liveBrowseGeneration else {
            fail("Browse-only selection acquired a live action owner")
        }
        model.perform(browsing, intent: model.actionIntent(browsing), generation: model.controlGeneration(browsing.id))
        guard commands("editor_acquire") == staticBefore else { fail("A static browse input dispatched a native action") }
        model.hostDidBecomeActive()
        let settingCount = commands("set_inline")
        var retiredShortcutFeedback: TrainerHotkeyFeedback?
        model.performShortcut(durable.id, play: { retiredShortcutFeedback = $0 })
        wait("the actual offline-intent choice settles while native values remain retired") {
            commands("set_inline") == settingCount + 1 && durableChoice(!previousChoice) &&
                model.state?.controls[durable.id]?.dormant == !previousChoice && retiredRuntime() &&
                !context.session.currentStatus.busy && retiredShortcutFeedback != nil
        }
        if previousChoice {
            guard case .disabled? = retiredShortcutFeedback else { fail("Confirmed OFF was not retained during native loading") }
        } else {
            guard case .deferred? = retiredShortcutFeedback else { fail("A retired native scene played its raw completed feedback") }
        }
        guard commands("status") == beforeRuntimeRead else { fail("Durable setting acknowledgement restored retired runtime readings") }
        if runtimeOnly {
            signal("runtimeReset")
            wait("runtime invalidation settles, but does not authorize a reading") {
                commands("fixture_runtime_reset") == beforeRuntimeReset + 1 &&
                    retiredRuntime() && durableChoice(!previousChoice) && !context.session.currentStatus.busy
            }
        } else {
            signal("mainMenu")
            wait("Hades I's attached menu does not use its startup readiness proof") {
                retiredRuntime() && durableChoice(!previousChoice) && !context.session.currentStatus.busy
            }
        }
        guard commands("status") == beforeRuntimeRead else { fail("An activation or reset acknowledgement read the retired native scene") }
        signal(runtimeOnly ? "runtimeReady" : "roomLoaded")
        wait("native readiness authorizes exactly one fresh status") {
            commands("status") == beforeRuntimeRead + 1 && model.following.runtimeReadiness == nil &&
                model.state?.controls["gold"]?.value != nil &&
                model.state?.controls["editSubject"]?.variants?["alpha"]?.choices?.map(\.id) == ["a", "a2"] &&
                model.state?.controls["editorAcquire"]?.binding != nil && !context.session.currentStatus.busy
        }
        // The log can miss the line that ends a load. Then only the player's own refresh helps,
        // and only if the report shows that the scene really changed.
        func report(_ scene: [String: Any]?) {
            var params: [String: Any] = ["mode": "attachable", "hide": false, "connected": true]
            if let scene { params["scene"] = scene }
            model.send("fixture_readiness", params: params, operation: "fixture scene")
            wait("the scene is reported") { !context.session.currentStatus.busy }
        }
        func owned(by owners: [String: String]) { report(["phase": "ready", "owners": owners]) }
        func refresh(_ message: String, admits: Bool) {
            let asked = commands("status")
            model.refreshFromHost()
            wait(message) { commands("status") == asked + 1 && !context.session.currentStatus.busy }
            guard admits ? model.following.runtimeReadiness == nil && model.state?.controls["gold"]?.value != nil : retiredRuntime()
            else { fail("Refresh without a completed load: " + message) }
        }
        func leaveScene() {
            signal(runtimeOnly ? "mainMenu" : "roomTransitionStarted")
            wait("the scene ends without a completion line") { retiredRuntime() && !context.session.currentStatus.busy }
        }
        owned(by: ["hero": "h1", "room": "r1"])
        leaveScene()
        refresh("the scene before the load does not come back", admits: false)
        owned(by: ["hero": "h1", "room": "r2"])
        guard retiredRuntime() else { fail("Another command's receipt restored a retired scene") }
        let unasked = commands("status")
        model.hostDidBecomeActive()
        guard commands("status") == unasked else { fail("A missed completion line made the page poll") }
        refresh("a room that changed ends the wait", admits: true)
        leaveScene()
        report(nil)
        refresh("a report without a certain scene changes nothing", admits: false)
        owned(by: ["hero": "h1"])
        refresh("a report that omits the room is no other room", admits: false)
        report(["phase": "loading"])
        refresh("a loading scene without an owner is not playable yet", admits: false)
        report(nil)
        refresh("an incomplete report after it is not playable either", admits: false)
        owned(by: ["hero": "h1", "room": "r2"])
        refresh("the same owner may return after the game was seen loading", admits: true)
        leaveScene()
        report(["phase": "loading"])
        refresh("a loading scene is seen", admits: false)
        report(["phase": "menu"])
        refresh("a menu after it forgets the load", admits: false)
        owned(by: ["hero": "h1", "room": "r2"])
        refresh("the owner from before that menu does not come back", admits: false)
        owned(by: ["hero": "h2", "room": "r2"])
        refresh("another hero ends the wait", admits: true)
        report(nil)

        // This installed pack has an actual Worker and a synthetic process monitor. Keep the
        // legacy HostSession's cross-target management/readback assertions in the shared journey.
        if !runtimeOnly {
            let folder = trace.deletingLastPathComponent()
            func gate(_ command: String) -> URL { folder.appendingPathComponent("hostsession-hold-" + command) }
            func ready(_ command: String) -> URL { folder.appendingPathComponent("hostsession-ready-" + command) }
            func hold(_ command: String) throws {
                if FileManager.default.fileExists(atPath: ready(command).path) { try FileManager.default.removeItem(at: ready(command)) }
                try Data().write(to: gate(command))
            }
            func held(_ command: String) -> Bool { FileManager.default.fileExists(atPath: ready(command).path) }
            func release(_ command: String) throws { try FileManager.default.removeItem(at: gate(command)) }
            func replaceTarget() {
                target = .init(isRunning: true, launchGeneration: target.launchGeneration + 1,
                               processIdentifier: target.processIdentifier! + 1)
                monitor.refresh()
                guard context.services.targetObservation == target else { fail("Target replacement was not observed") }
            }
            func applied(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }

            // The newest queued choice is pending, not a new native observation; the first
            // command's receipt is held while two further edits are admitted.
            if durableChoice(true) {
                model.toggle(durable, generation: model.controlGeneration(durable.id))
                wait("the OFF baseline") { durableChoice(false) && !context.session.currentStatus.busy }
            }
            let queuedBefore = commands("set_inline")
            try hold("set_inline")
            model.toggle(durable, generation: model.controlGeneration(durable.id))
            wait("the actual toggle reply is held") { held("set_inline") && context.session.currentStatus.busy }
            let owner = model.controlGeneration(durable.id)
            model.toggle(durable, generation: owner)
            model.toggle(durable, generation: owner)
            let pending = model.togglePresentation(durable)
            guard durableChoice(false), pending.enabled, pending.activationPending, !pending.active,
                  pending.isInteractive, pending.tint(using: .standard) == TrainerTheme.standard.accent else {
                fail("A queued toggle became an observed effect or stopped accepting edits")
            }
            try release("set_inline")
            wait("the newest queued choice is acknowledged") {
                durableChoice(true) && !model.togglePresentation(durable).activationPending && !context.session.currentStatus.busy
            }
            guard commands("set_inline") == queuedBefore + 3 else { fail("The queued toggle requests did not settle once each") }

            let savedChord = HotkeyChord(keyCode: 9, modifiers: HotkeyChord.commandModifier, keyLabel: "V")
            let otherChord = HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X")
            guard model.setShortcut("addGold", chord: savedChord) == .applied else { fail("Could not seed a Profile shortcut") }
            var saved: Bool?
            model.saveProfile("Late Owner") { saved = $0 }
            wait("the actual profile was saved") { saved == true && !context.session.currentStatus.busy }
            guard model.setShortcut("addGold", chord: otherChord) == .applied else { fail("Could not change the Profile shortcut") }
            try hold("load_profile")
            model.loadProfile("Late Owner")
            wait("the profile reply has committed but not arrived") { held("load_profile") }
            try hold("status")
            replaceTarget()
            try release("load_profile")
            wait("independent profile metadata arrives while the replacement read is held") {
                held("status") && model.shortcutText("addGold") == savedChord.displayText &&
                    model.management.profiles.contains { $0.name == "Late Owner" }
            }
            guard applied("gold") != .integer(9998) else { fail("An old Profile reply reached the new target") }
            try release("status")
            wait("a new target has its own live report") {
                model.connected && applied("gold") != nil && !context.session.currentStatus.busy
            }
            guard applied("gold") != .integer(9998), model.shortcutText("addGold") == savedChord.displayText else {
                fail("The replacement erased independent shortcuts or inherited the old reading")
            }
            model.deleteProfile("Late Owner")
            wait("delete the temporary profile") {
                !context.session.currentStatus.busy && !model.management.profiles.contains { $0.name == "Late Owner" }
            }

            func rejectOldExport(_ label: String) throws {
                var savedOldReport = false
                var warned = false
                let warning = context.feedback.$notice.sink {
                    if $0?.text.key == "host.diagnostics.targetChanged" { warned = true }
                }
                defer { warning.cancel() }
                try hold("diagnostics")
                model.exportDiagnostics { _, _, done in savedOldReport = true; done(.saved) }
                wait("the actual diagnostics reply is held: " + label) { held("diagnostics") }
                guard context.resolvedManagementCatalog(localization: localization)?.diagnostics?.isEnabled == false else {
                    fail("Busy diagnostics export remained available: " + label)
                }
                replaceTarget()
                try release("diagnostics")
                wait("the stale export is refused: " + label) { warned && !context.session.currentStatus.busy }
                guard !savedOldReport, model.management.checks.isEmpty else { fail("A stale diagnostic report was reused: " + label) }
                wait("the replacement report is current") { model.connected && applied("gold") != nil && !context.session.currentStatus.busy }
            }
            guard model.management.checks.isEmpty else { fail("Expected no preceding diagnostic report") }
            try rejectOldExport("before any report")
            model.runDiagnostics()
            wait("the actual checks from the current target") { model.management.checks.count == 2 && !context.session.currentStatus.busy }
            var exported: Data?, filename: String?
            model.exportDiagnostics { data, name, done in exported = data; filename = name; done(.cancelled) }
            wait("a valid diagnostic export") { exported != nil && !context.session.currentStatus.busy }
            guard let exported, filename?.hasSuffix("-Diagnostics.json") == true,
                  let bundle = try JSONSerialization.jsonObject(with: exported) as? [String: Any],
                  bundle["gameID"] as? String == "reference_pack", (bundle["checks"] as? [[String: Any]])?.count == 2 else {
                fail("The current diagnostic bundle was not produced")
            }
            try rejectOldExport("after an accepted report")

            // A write really changes Gold in the Worker, but its receipt is lost to the Host.
            // A passive observation exposes the new value without authorizing another mutation.
            guard let gold = pack.workbench.sections.flatMap(\.groups).compactMap({ group -> GamePackWorkbench.Metric? in
                if case .metrics(let metrics, _, _) = group { return metrics.first { $0.id == "gold" } }
                return nil
            }).first else { fail("Missing Gold metric") }
            // The replacement's full report schedules resource reads asynchronously. They
            // also carry Gold, so let the old owner's replacement reads settle before editing.
            wait("the current resource reports and their requests settled") {
                context.session.hasNothingPending && !context.session.currentStatus.busy &&
                    !model.following.asking && !model.following.signalled &&
                    model.resourceIssue(sameOwnerStatic, item: "currency/101") == nil &&
                    model.resourceIssue(sameOwnerDynamic, item: "runtime") == nil
            }
            guard let baseline = applied("gold"), model.unavailableReason(gold) == nil,
                  !context.session.currentStatus.requiresTargetRestart else { fail("Missing trusted Gold baseline") }
            let changedGold: Int64 = baseline == .integer(737) ? 738 : 737
            let changedReading = BackendValue.integer(changedGold)
            let lost = folder.appendingPathComponent("hostsession-unknown-gold")
            try Data().write(to: lost)
            let edits = commands("set_gold"), connects = commands("fixture_connect")
            // The first published trust lock belongs to the failed reply, after its payload
            // was applied and before another admitted observation can report the actual Gold.
            var failedReceipt: (reading: BackendValue?, code: String?, mutations: Int)?
            let lossObserver = context.session.observeStatus { previous, current in
                if !previous.requiresTargetRestart && current.requiresTargetRestart {
                    failedReceipt = (applied("gold"), current.errorCode, commands("set_gold"))
                }
            }
            model.set(gold, to: Double(changedGold), generation: model.controlGeneration(gold.id))
            wait("the real Gold write has an unknown outcome") {
                failedReceipt != nil && context.session.currentStatus.requiresTargetRestart &&
                    !context.session.currentStatus.busy && context.session.hasNothingPending
            }
            context.session.removeStatusObserver(lossObserver)
            try FileManager.default.removeItem(at: lost)
            guard let failedReceipt, failedReceipt.reading != changedReading, failedReceipt.code == "outcome_unknown",
                  failedReceipt.mutations == edits + 1, commands("set_gold") == edits + 1 else {
                fail("A lost Gold write did not settle once without a new reading: baseline=\(baseline), actual=\(String(describing: failedReceipt)), commands=\(commands("set_gold")) expected=\(edits + 1)")
            }
            let reads = commands("fixture_observe")
            let refreshCard = context.connectionStatusCard(onLaunch: nil)
            guard refreshCard.refreshEnabled, model.sessionIssue(.refresh) == nil else { fail("The target lock refused a passive read") }
            refreshCard.onRefresh()
            wait("read-only Gold after the lost outcome") {
                commands("fixture_observe") == reads + 1 && applied("gold") == changedReading &&
                    !context.session.currentStatus.busy && context.session.hasNothingPending
            }
            guard commands("fixture_connect") == connects, model.connected,
                  context.session.currentStatus.requiresTargetRestart, context.session.currentStatus.errorCode == "outcome_unknown",
                  model.unavailableReason(gold)?.key == "host.backend.admission.targetRestartRequired" else {
                fail("Passive readback cleared the target lock or reconnected")
            }
            func requireRefusedWrite() {
                var accepted: Bool?
                context.session.send(commandName: "set_gold", using: pack.commands, connected: true,
                                     params: ["value": 740, "expectedGold": changedGold], operation: "blocked Gold",
                                     completion: { accepted = $0 })
                guard accepted == false, !context.session.currentStatus.busy, commands("set_gold") == edits + 1 else {
                    fail("Another write reached the locked target")
                }
            }
            requireRefusedWrite()
            model.runDiagnostics()
            wait("read-only diagnostics preserve the unknown outcome") {
                model.management.checks.count == 2 && !context.session.currentStatus.busy
            }
            guard context.session.currentStatus.requiresTargetRestart, context.session.currentStatus.errorCode == "outcome_unknown",
                  applied("gold") == changedReading else {
                fail("Diagnostics cleared the unknown outcome")
            }
            let lifecycle = context.session.lifecycleID
            let restartStart = commandHistory().count
            let passiveReads: Set<String> = ["fixture_observe", "read_static", "read_dynamic"]
            func replacementEvidence() -> String {
                "commands=\(Array(commandHistory().dropFirst(restartStart))) status=\(context.session.currentStatus) " +
                    "connected=\(model.connected) reading=\(String(describing: applied("gold"))) asking=\(model.following.asking) signalled=\(model.following.signalled)"
            }
            context.restartBackend()
            wait("the replacement Worker retains target trust: " + replacementEvidence()) {
                context.session.lifecycleID != lifecycle && context.session.currentStatus.backendAvailable &&
                    model.state != nil && !model.connected && context.session.hasNothingPending && !context.session.currentStatus.busy &&
                    model.lifecycle?.canObserveLifecycle == true && !model.following.asking && !model.following.signalled && model.canRefreshFromHost
            }
            guard context.session.currentStatus.requiresTargetRestart, context.session.currentStatus.errorCode == "outcome_unknown",
                  Array(commandHistory().dropFirst(restartStart)).allSatisfy({ passiveReads.contains($0) || $0 == "restore_settings" }) else {
                fail("Restarting the Worker restored trust or sent live work: " + replacementEvidence())
            }
            // The new subscription can still deliver its initial loading signal. Count
            // the explicit refresh at its actual held Worker reply, not against unrelated
            // startup/lifecycle observations that can arrive afterwards.
            let replacementStart = commandHistory().count
            let replacementLifecycle = context.session.lifecycleID
            try hold("fixture_observe")
            // The Worker emits a unique notice only in this held Workbench reply. Core
            // publishes it only after admitting and applying the complete Workbench.
            var projectedReadReceipts = 0
            let projectedRead = context.feedback.$notice.sink {
                if $0?.text.key == "referencePack.status.hostSessionPassiveRead", $0?.tone == .information {
                    projectedReadReceipts += 1
                }
            }
            defer { projectedRead.cancel() }
            let replacementCard = context.connectionStatusCard(onLaunch: nil)
            guard replacementCard.refreshEnabled, model.sessionIssue(.refresh) == nil else {
                fail("The replacement Worker refused passive Refresh: " + replacementEvidence())
            }
            replacementCard.onRefresh()
            guard !context.session.hasNothingPending else { fail("Refresh did not enter the replacement Worker's request lane") }
            wait("the replacement Worker's explicit read is held: " + replacementEvidence()) {
                held("fixture_observe") && context.session.currentStatus.busy
            }
            guard Array(commandHistory().dropFirst(replacementStart)) == ["fixture_observe"], projectedReadReceipts == 0,
                  context.session.lifecycleID == replacementLifecycle, context.session.currentStatus.requiresTargetRestart else {
                fail("The explicit Refresh did not reach the locked replacement exactly once: " + replacementEvidence())
            }
            try release("fixture_observe")
            wait("the new Worker applies the held read: projected=\(projectedReadReceipts) " + replacementEvidence()) {
                projectedReadReceipts == 1 && model.state != nil && !model.connected && !context.session.currentStatus.busy &&
                    context.session.hasNothingPending && !model.following.asking && !model.following.signalled
            }
            requireRefusedWrite()
            guard Array(commandHistory().dropFirst(replacementStart)).allSatisfy({ passiveReads.contains($0) }),
                  context.session.lifecycleID == replacementLifecycle, commands("fixture_connect") == connects, !model.connected,
                  context.session.currentStatus.requiresTargetRestart, context.session.currentStatus.errorCode == "outcome_unknown" else {
                fail("The replacement Worker sent more than reads or restored trust: " + replacementEvidence())
            }
        }

        if runtimeOnly {
            let start = commandHistory().count
            // Both events are emitted by a single outstanding Worker request.
            // The queued reset must still execute before a fresh status.
            signal("runtimeReset", "runtimeReady")
            wait("a same-batch reset survives readiness and precedes its read") {
                let recent = Array(commandHistory().dropFirst(start))
                guard let reset = recent.firstIndex(of: "fixture_runtime_reset"),
                      let status = recent.firstIndex(of: "status") else { return false }
                return reset < status && recent.filter { $0 == "fixture_runtime_reset" }.count == 1 &&
                    recent.filter { $0 == "status" }.count == 1 &&
                    model.following.runtimeReadiness == nil && !context.session.currentStatus.busy
            }
        }
    }
}
