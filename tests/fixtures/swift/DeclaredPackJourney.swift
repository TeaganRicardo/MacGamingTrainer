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

/// A Core with no game compiled in opens a separately built pack from the
/// Modules folder, shows it, and sends its declared commands.
@main
struct DeclaredPackJourney {
    @MainActor
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        enableNativeAccessibility()
        let localization = TrainerLocalizationStore(defaultLanguage: .en)
        localization.language = .en
        var log: [String] = []
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        let library = TrainerPackLibrary(application: application) { log.append($0) }
        library.start()
        guard application.contexts.map(\.id) == ["reference_pack"], application.contexts[0].moduleVersion.hasPrefix("1.0.0-"),
              application.selectedGameID == "reference_pack" else {
            fail("Wrong packs opened: \(log)")
        }
        // Damaged files, the same game twice, and a different game that claims the same text keys.
        guard log.contains(where: { $0.hasPrefix("Game pack damaged refused:") && $0.contains("workbench.json") }),
              library.rows.contains(where: { $0.id == "second-copy" && $0.status == .refused(.init(key: "host.modules.refused.otherCopy")) }),
              log.contains("Game pack same-keys refused: second_pack 1.0.0, presentationPrefix.") else {
            fail("Unusable packs were not explained: \(log)")
        }
        guard let context = application.context(id: "reference_pack")?.typed(as: TrainerPackGame.self) else { fail("No pack context") }
        let model = context.model
        let host = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard).environmentObject(localization))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)

        func control(_ id: String) -> NativeAccessibilityControl? {
            nativeAccessibilityControls(host).first { $0.identifier == id }
        }
        func press(_ id: String) {
            guard let target = control(id), target.enabled, target.press() else { fail("Could not press \(id)") }
        }
        func field(_ id: String, in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.accessibilityIdentifier() == id { return field }
            return view.subviews.lazy.compactMap { field(id, in: $0) }.first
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

        // An action goes to the Worker, and only its report changes the page.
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

        // An edit outside the declared bounds stays with Core; the limit is the Worker's rule.
        guard let gold = model.workbench.sections[0].groups.first.flatMap({ group -> GamePackWorkbench.Metric? in
            if case .metrics(let metrics, _) = group { metrics.first } else { nil }
        }) else { fail("No gold card") }
        model.set(gold, to: 9999)
        wait("the edited value") { shows(gold: "9999", gifts: "1") }
        wait("the limit") { control("trainer.action.addGold")?.enabled == false }
        let search = TrainerPackGame.workbenchSearch(model: model)!
        let results = search.search("增加", localization)
        guard results.map(\.id) == ["control.addGold"], results[0].title == "Add Gold", !results[0].isAvailable,
              results[0].unavailableReason == "Gold is already at its limit of 9999." else {
            fail("Search and its control disagree: \(results)")
        }

        // A report Core cannot read is an issue of this game, never a crash or an old value.
        for unreadable: Any in [NSNull(), "text", 7, [1], ["connected": "yes"]] {
            model.applyBackendPayload(["workbench": unreadable])
            guard model.state == nil, model.hostCurrentIssues.map(\.id) == ["workbench.state"],
                  !model.togglePresentation(model.workbench.toggles[0]).supported else {
                fail("An unreadable report was accepted: \(unreadable)")
            }
        }
        // A reply about an earlier process is not shown, and is asked for again only once.
        model.applyStaleBackendPayload(["workbench": NSNull()])
        guard model.state == nil else { fail("A stale report was shown") }
        wait("the repeated report") { shows(gold: "9999", gifts: "1") && model.hostCurrentIssues.isEmpty }

        // Another language needs no new report.
        localization.language = .zhCN
        wait("the Chinese page") { text("示例开关") }

        // A lost Worker takes its readings with it; the next one reports its own.
        let before = model.generation
        context.restartBackend()
        guard model.state == nil, model.generation != before else { fail("Readings outlived their Worker") }
        wait("the empty page") { control("trainer.action.addGold")?.enabled == false }
        wait("the new Worker's report") { model.state?.controls["gold"]?.value == .integer(100) }
        guard model.state?.controls["enabled"]?.value == .bool(false) else { fail("A new Worker inherited old readings") }

        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true && !context.session.isStarted }
        window.contentView = nil
        window.close()
        print("declared_pack_journey_ok")
    }
}
