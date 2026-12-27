import AppKit
import Foundation
import SwiftUI
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

@MainActor
private func wait(_ message: String, _ ready: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        if ready() { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    fail("timed out: " + message)
}

/// A Core with no game compiled in opens a genuine, separately built pack,
/// renders its declared native page, receives a real Worker action result, and quits.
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
        library.start()
        guard application.contexts.map(\.id) == ["reference_pack"],
              application.contexts[0].moduleVersion.hasPrefix("1.0.0-"),
              application.selectedGameID == "reference_pack",
              let context = application.context(id: "reference_pack")?.typed(as: TrainerPackGame.self) else {
            fail("Wrong packs opened: \(log)")
        }
        guard log.contains(where: { $0.hasPrefix("Game pack damaged refused:") && $0.contains("workbench.json") }),
              library.rows.contains(where: { $0.id == "second-copy" && $0.status == .refused(.init(key: "host.modules.refused.otherCopy")) }) else {
            fail("Unusable pack copies were not refused: \(log)")
        }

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
        func field(_ id: String, in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField,
               field.accessibilityIdentifier() == id || field.placeholderString == id { return field }
            return view.subviews.lazy.compactMap { field(id, in: $0) }.first
        }
        func shows(gold: String, gifts: String) -> Bool {
            field("Gold", in: host)?.stringValue == gold && field("Gifts Received", in: host)?.stringValue == gifts
        }
        func press(_ id: String) {
            wait("a click on " + id) { control(id).map { $0.enabled && $0.press() } == true }
        }

        wait("the Worker's first report and native declared page") {
            shows(gold: "100", gifts: "0") && !context.session.currentStatus.busy
        }
        guard context.session.isStarted, context.session.hasTargetOwnership,
              context.connectionStatusCard(onLaunch: nil).connectionMode == .offlineOnly else {
            fail("The independent pack has no real Worker or offline workbench")
        }
        // This is a declared durable, unbound offline command. Withhold its
        // reading at the model receipt seam and witness the real independent
        // Worker setting it immediately, not an eventual native-owner write.
        var received: BackendReply?
        context.session.send(commandName: "status", connected: false, operation: "host.refreshStatus",
                             announceSuccess: false, reply: { received = $0 })
        wait("offline pre-entry baseline") { received?.success == true && context.session.hasNothingPending }
        let base = received!
        var payload = base.result!, report = payload[WorkbenchState.payloadKey] as! [String: Any]
        var fields = report["controls"] as! [String: [String: Any]]
        fields["health"]?.removeValue(forKey: "value")
        report["controls"] = fields
        payload[WorkbenchState.payloadKey] = report
        var unobserved = BackendReply(requestID: UUID().uuidString, command: base.command,
            hostProtocolVersion: base.hostProtocolVersion, moduleProtocolVersion: base.moduleProtocolVersion,
            gameID: base.gameID, operation: base.operation, announceSuccess: false, success: true,
            projectedResult: payload, projectedState: nil, deferredBody: nil, failure: nil,
            targetScope: base.targetScope, hello: nil, save: nil, managementPayload: nil)
        unobserved.targetAccepted = base.targetAccepted
        unobserved.admittedObservation = base.admittedObservation
        let health = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let cards, _, _) = group { return cards }; return []
        }.first { $0.id == "health" }!
        guard model.applyDecodedBackendReply(unobserved), model.reading(health) == nil, model.metricEditIssue(health) == nil else {
            fail("explicitly admitted offline value cannot be entered without a reading")
        }
        model.set(health, to: 75, generation: model.controlGeneration(health.id))
        wait("real durable unobserved offline value receipt") { model.number(health.id) == 75 && context.session.hasNothingPending }
        guard model.pendingMetricTarget(health.id) == nil, !model.connected else {
            fail("offline preference was converted into a future native write")
        }

        // A real offline Worker saves the first speed tap. It must sound
        // deferred, report no effective step to the hold driver, and not show
        // a successful speed-target notice.
        var speedSound: TrainerHotkeyFeedback?
        var speedStep: Bool?
        model.performShortcut("increaseGameSpeed", play: { speedSound = $0 }, receipt: { speedStep = $0 })
        wait("the offline speed shortcut receipt") {
            speedSound != nil && speedStep != nil && !context.session.currentStatus.busy
        }
        guard model.state?.controls["speed"]?.value?.number == 1.1,
              speedSound == .deferred, speedStep == false,
              model.services.feedback.notice?.text.key != "host.hotkeys.speedTarget" else {
            fail("A saved speed intent was not kept separate from a confirmed held step")
        }
        press("trainer.toggle.enabled")
        wait("the Worker's switch receipt") { model.state?.controls["enabled"]?.value == .bool(true) }
        press("trainer.action.addGold")
        wait("the Worker's action receipt and readback") {
            shows(gold: "125", gifts: "1") && !context.session.currentStatus.busy
        }

        // The actual Worker rejects stale input instead of changing the page;
        // this is also a small witness that its manifest protocol is used.
        var refusal: BackendFailure?
        context.session.send(commandName: "add_gold", connected: false,
                             params: ["amount": 25, "expectedGold": 100], operation: "stale",
                             reply: { refusal = $0.failure })
        wait("the stale action refusal") { refusal != nil }
        guard refusal?.code == "stale_action", shows(gold: "125", gifts: "1") else {
            fail("A stale action was not refused: \(String(describing: refusal))")
        }
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true && !context.session.isStarted }
        window.contentView = nil
        window.close()
        context.release(localization)
        print("declared_pack_journey_ok")
    }
}
