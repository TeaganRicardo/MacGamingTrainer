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
            // The page takes no click during a request or while its last sheet closes.
            wait("a click on \(id)") { control(id).map { $0.enabled && $0.press() } == true }
        }
        func field(_ id: String, in view: NSView) -> NSTextField? {
            // The shared search field has only its placeholder.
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
            wait("the picker \(id)") { popup(id, in: host)?.isEnabled == true }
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
        model.perform(quality, generation: drawn)
        guard model.drafts == ["quality": "fine"], !context.session.currentStatus.busy else { fail("A stale button was dispatched") }
        var collidingInput = observed
        collidingInput.controls["setQuality"]?.binding?["quality"] = .string("plain")
        apply(collidingInput)
        guard unavailable("setQuality", reason: "host.workbench.unreadable") else { fail("An input replaced a bound parameter") }
        func idle(_ what: String) { if context.session.currentStatus.busy { fail("\(what) was dispatched") } }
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
        wait("restored maximum") { model.state == observed && !context.session.currentStatus.busy }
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
            model.perform(setLevel, generation: model.controlGeneration("setLevel"))
            model.perform(takeItem, generation: model.controlGeneration("takeItem"))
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
        model.perform(takeItem, generation: model.controlGeneration("takeItem"))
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
        type("sword", "host.workbench.searchChoices")
        wait("the hidden suggestion") { picked("trainer.input.item") == "host.workbench.choose" && control("trainer.action.takeItem")?.enabled == false }
        guard unavailable("takeItem", reason: "host.workbench.chooseFirst") else { fail("A hidden item can be taken") }
        model.perform(takeItem, generation: model.controlGeneration("takeItem"))
        idle("A hidden item")
        type("", "host.workbench.searchChoices")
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
        model.perform(takeItem, generation: model.controlGeneration("takeItem"))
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
        model.perform(setLevel, generation: earlier)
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

        // This program has no Host string table, so Host texts show as their keys.
        // Every number goes through its own card or row, in the unit the pack declared.
        type("50", "Health.current")
        wait("the health report") { value("health") == .integer(50) && field("Health.current", in: host)?.stringValue == "50" }
        guard text("100"), text("/ 20") else { fail("A maximum or a capacity is missing") }
        type("21", "Arrows")
        guard value("arrows") == .integer(5), field("Arrows", in: host)?.toolTip == "host.count.range" else {
            fail("More than the capacity was accepted")
        }
        type("150%", "trainer.metric.power")
        wait("the factor") { value("power") == .real(1.5) && field("trainer.metric.power", in: host)?.stringValue == "150" }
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
        guard let probability = field("trainer.percent.luck.field", in: host), window.makeFirstResponder(probability),
              let probabilityEditor = probability.currentEditor() as? NSTextView else { fail("No paired probability field") }
        probabilityEditor.insertText("12", replacementRange: NSRange(location: 0, length: probabilityEditor.string.utf16.count))
        guard value("luck") == .null, value("generateLuck") == .integer(0) else { fail("A paired draft reached the Worker early") }
        press("trainer.percent.luck.action")
        wait("the successful paired action") { value("luck") == .integer(12) && value("generateLuck") == .integer(1) && !context.session.currentStatus.busy }
        let probabilityRow = row("luck"), pair = probabilityRow.pairedAction!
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
        model.performShortcut(pair.id)
        wait("the paired shortcut") { value("generateLuck") == .integer(2) && !context.session.currentStatus.busy }
        model.resetNative(probabilityRow, generation: model.controlGeneration(probabilityRow.id))
        wait("the restored native chance") { value("luck") == .null }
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
        let confirm = row("confirmFixture")
        model.perform(confirm, generation: model.controlGeneration(confirm.id))
        idle("An unconfirmed action")
        guard value("relative") == .real(123.125) else { fail("An unconfirmed action changed a value") }
        model.clear(relative, title: "referencePack.speed", generation: model.controlGeneration(relative.clear.id))
        wait("the independent clear receipt") { value("relative") == .integer(100) }
        type("125", "trainer.metric.relative")
        wait("the changed target before confirmation") { value("relative") == .integer(125) }
        model.perform(confirm, generation: model.controlGeneration(confirm.id), confirmationTarget: model.services.targetObservation)
        wait("the confirmed action receipt") { value("relative") == .integer(100) && !context.session.currentStatus.busy }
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

        // A panel filters by either language, sends its settings and stays ready for the next item.
        guard options("trainer.input.item").map(\.title) == ["Sword", "Bow", "Bomb"] else { fail("Core reordered the items") }
        type("9", "trainer.input.takeLevel")
        pick("fine", "trainer.input.takeQuality")
        type("炸", "host.workbench.searchChoices")
        wait("the found item") { options("trainer.input.item").map(\.title) == ["Bomb"] }
        pick("bomb", "trainer.input.item")
        wait("the picked item") { control("trainer.action.takeItem")?.enabled == true }
        press("trainer.action.takeItem")
        wait("the new item") { picked("trainer.select.slot") == "Bomb · Level 9 · Fine" }
        guard ["takeLevel": "9", "takeQuality": "fine", "item": "bomb"].allSatisfy({ model.drafts[$0] == $1 }) else { fail("The panel lost its settings: \(model.drafts)") }
        type("sword", "host.workbench.searchChoices")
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
        model.shortcutSettingsPresented = false
        wait("the closed settings") { window.attachedSheet == nil }
        model.performShortcut("disableAll")
        wait("Disable All") { value("speed") == .integer(1) && value("enabled") == .bool(false) }

        // A profile keeps the Worker's settings together with Core's shortcuts.
        func shortcut(_ digit: Int) { if model.setShortcut("addGold", chord: .controlOptionDigit(digit)!) != .applied { fail("No shortcut \(digit)") } }
        press("trainer.toggle.enabled")
        type("50", "trainer.speed.speed.field")
        wait("the settings to save") { value("enabled") == .bool(true) && value("speed") == .real(0.5) }
        press("trainer.management.profiles")
        wait("the profile sheet") { window.attachedSheet != nil && !context.session.currentStatus.busy }
        guard model.management.profiles.isEmpty else { fail("Unexpected profiles") }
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
        model.perform(setLevel, generation: captured.0)
        model.set(gold, to: 1, generation: captured.1)
        idle("An action captured before the profile")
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

        // While the game is connected the switch sends its live request, and no earlier pick is sent.
        model.drafts["quality"] = "plain"
        var live = model.state!
        live.connected = true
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
        guard tied().allSatisfy({ $0?.isEnabled == false && $0?.searchUnavailableReason?.key == locked }), catalog().refresh?.isEnabled == true else {
            fail("A management action hides what the session refuses")
        }
        for (id, _) in zip(["profiles", "diagnostics", "saveEditor"], tied()) {
            wait("the closed action \(id)") { control("trainer.management." + id)?.enabled == false }
        }
        tied().forEach { $0?.perform() }
        model.openProfiles()
        model.openDiagnostics()
        var refusedCheck = false
        model.exportDiagnostics { _, _, _ in refusedCheck = true }
        idle("A refused management action")
        guard !model.management.profilesPresented, !model.management.diagnosticsPresented, !context.toolWindows.hasOpenWindows, !refusedCheck,
              Set(model.profileIssues.keys) == [.listProfiles, .loadProfile, .manageNewerProfile],
              model.profileIssues.values.allSatisfy({ $0.key == locked }) else {
            fail("The sheets and the session disagree: \(model.profileIssues)")
        }
        guard save("Kept") else { fail("A command that only writes a file was refused") }

        // The same declared command may be admitted detached but refused live.
        // Count actual Worker invocations, including the workspace close.
        let trace = BackendDataLayout.directory(gameID: "reference_pack", home: home).appendingPathComponent("admission-commands.txt")
        func sent(_ command: String) -> Int {
            (try! String(contentsOf: trace, encoding: .utf8)).split(separator: "\n").filter { $0 == command }.count
        }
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

        // Create the editor while connected, then change the report. The
        // connection intent belongs to each request, not the opening moment.
        let detachedEditor = model.makeSaveEditorModel()
        live.connected = false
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

        // Another language needs no new report.
        localization.language = .zhCN
        wait("the Chinese page") { text("示例开关") && picked("trainer.select.slot") == "炸弹 · 等级 9 · 优良" }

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
