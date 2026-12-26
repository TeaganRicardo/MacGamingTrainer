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
              log.contains("Game pack same-keys refused: second_pack 1.0.0, presentationPrefix."),
              log.contains(where: { $0.hasPrefix("Game pack invalid-workbench-version refused:") && $0.contains("workbenchVersion must be an integer") }),
              log.contains(where: { $0.hasPrefix("Game pack invalid-locale-version refused:") && $0.contains("unsupported schemaVersion") }),
              log.contains(where: { $0.hasPrefix("Game pack duplicate-locale-key refused:") && $0.contains("Duplicate JSON key") }) else {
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

        // The numeric edit uses the same model and native field as the page.
        guard let gold = model.workbench.sections[0].groups.first.flatMap({ group -> GamePackWorkbench.Metric? in
            if case .metrics(let metrics, _) = group { metrics.first } else { nil }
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
        model.perform(addGold, generation: model.controlGeneration(addGold.id))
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
            if case .metrics(let metrics, _) = group { return metrics.first { $0.id == "gifts" } }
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
        model.set(gifts, to: 2, generation: model.controlGeneration(gifts.id))
        wait("the restored reading") { shows(gold: "150", gifts: "2") && !context.session.currentStatus.busy }

        let search = TrainerPackGame.workbenchSearch(model: model)!
        guard let observed = model.state else { fail("No confirmed workbench") }
        func apply(_ report: WorkbenchState) {
            let object = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(report))
            model.applyBackendPayload(["workbench": object])
        }
        func unavailable(_ id: String, reason: String) -> Bool {
            let result = search.search("", localization).first { $0.id == "control." + id }
            return result?.isAvailable == false && result?.unavailableReason == localization.string(reason)
        }
        // Exercise the real receipt token decoder, with a real zero in both
        // the displayed value and a nested owner binding.
        func zero(_ token: String) {
            let json = """
            {"result":{"workbench":{"connected":false,"controls":{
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
        model.perform(addGold, generation: model.controlGeneration(addGold.id))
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
