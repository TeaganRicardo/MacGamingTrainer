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

/// Core draws a declared editor over the pack's own controls: they share the
/// declared lines, and a narrow page wraps them without ending a live edit.
@MainActor
private func verifyEditorLines(_ model: TrainerPackModel, _ localization: TrainerLocalizationStore) throws {
    func input(_ id: String, number: Bool = false) -> [String: Any] {
        var fields: [String: Any] = ["kind": number ? "number" : "choice", "id": id, "title": "referencePack.quality", "param": id]
        if number { fields["count"] = ["minimum": 1, "maximum": 50] }
        return fields
    }
    func action(_ id: String, changes: [String] = []) -> [String: Any] {
        ["id": id, "button": "referencePack.apply", "action": ["command": "status"],
         "inputIDs": ["slot", "charm", "takeLevel"] + changes, "subject": "slot", "changes": changes]
    }
    let layout: [String: Any] = [
        "header": ["takeLevel"],
        "rows": [["slot", "charm", "changeCharm"], ["level", "setLevel", "quality", "setQuality", "forgetSkills"]],
    ]
    let declaration: [String: Any] = [
        "id": "lines", "title": "referencePack.slot", "icon": "controls", "layout": layout,
        "inputs": [input("slot"), input("charm"), input("takeLevel", number: true), input("level", number: true), input("quality")],
        "actions": [action("changeCharm"), action("setLevel", changes: ["level"]),
                    action("setQuality", changes: ["quality"]), action("forgetSkills")],
    ]
    let editor = try JSONDecoder().decode(GamePackWorkbench.ChoiceEditor.self, from: JSONSerialization.data(withJSONObject: declaration))
    let page = NSHostingView(rootView: TrainerPackChoiceEditor(model: model, editor: editor)
        .trainerTheme(.standard).environmentObject(localization))
    page.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 760, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = page
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    func native(_ id: String, in view: NSView) -> NSControl? {
        if let control = view as? NSControl, control.accessibilityIdentifier() == id { return control }
        return view.subviews.lazy.compactMap { native(id, in: $0) }.first
    }
    func frame(_ id: String) -> NSRect {
        if let control = native(id, in: page) {
            return window.convertToScreen(control.convert(control.alignmentRect(forFrame: control.bounds), to: nil))
        }
        return nativeAccessibilityControls(page).first { $0.identifier == id && !$0.frame.isEmpty }?.frame ?? .zero
    }
    /// In this order on one line, without overlap and inside the page.
    func share(_ ids: ArraySlice<String>) -> Bool {
        let frames = ids.map { frame($0) }
        let bounds = window.convertToScreen(page.convert(page.bounds, to: nil)), middle = frames[0].midY
        return frames.allSatisfy { !$0.isEmpty && bounds.contains($0) && abs($0.midY - middle) < 4 }
            && zip(frames, frames.dropFirst()).allSatisfy { $0.0.maxX <= $0.1.minX + 2 }
    }
    let pair = ["trainer.input.slot", "trainer.input.charm", "trainer.action.changeCharm"]
    let edits = ["trainer.input.level", "trainer.action.setLevel", "trainer.input.quality", "trainer.action.setQuality",
                 "trainer.action.forgetSkills"]
    wait("the declared lines") { share(pair[...]) && share(edits[...]) && frame(pair[0]).minY > frame(edits[0]).maxY }
    guard frame("trainer.input.takeLevel").minY > frame(pair[0]).maxY else { fail("The setting is not beside the title") }

    guard let level = native(edits[0], in: page) as? NSTextField, window.makeFirstResponder(level),
          let typing = level.currentEditor() as? NSTextView else { fail("Could not edit the declared number") }
    typing.insertText("9", replacementRange: NSRange(location: 0, length: typing.string.utf16.count))
    window.setContentSize(NSSize(width: 460, height: 400))
    wait("whole units on their own lines in a narrow page") {
        page.layoutSubtreeIfNeeded()
        return !share(pair[...]) && share(pair[1...]) && !share(edits[0...2]) && share(edits[0...1]) && share(edits[2...3])
            && share(edits[4...])
    }
    guard level.currentEditor() === typing, typing.string == "9" else { fail("Wrapping ended a live edit") }
    _ = window.makeFirstResponder(nil)
    model.drafts["level"] = nil
}

/// The actual mounted declaration puts the owner and subject below the first row.
@MainActor
private func verifyUnselectedEditor(_ model: TrainerPackModel, _ localization: TrainerLocalizationStore) {
    guard let editor = model.workbench.editors.first(where: { $0.id == "editorFixture" }),
          let row = editor.rows.first(where: { $0.id == "editorAcquire" }),
          let subject = editor.inputs.first(where: { $0.id == "editSubject" }),
          let source = editor.inputs.first(where: { $0.id == "editSource" }) else {
        fail("The mounted pack has no choice editor fixture")
    }
    let page = NSHostingView(rootView: TrainerPackChoiceEditor(model: model, editor: editor)
        .trainerTheme(.standard).environmentObject(localization))
    page.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 760, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = page
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    func popup(_ id: String, in view: NSView) -> NSPopUpButton? {
        if let button = view as? NSPopUpButton, button.accessibilityIdentifier() == "trainer.input." + id { return button }
        return view.subviews.lazy.compactMap { popup(id, in: $0) }.first
    }
    func pick(_ id: String, _ value: String) {
        // State changes before SwiftUI updates the native menu. Wait for the
        // actual enabled choice, not merely the previous menu's enabled button.
        var ready: NSMenuItem?
        wait("enabled native choice " + value + " in " + id) {
            page.layoutSubtreeIfNeeded()
            guard let button = popup(id, in: page), button.isEnabled else { return false }
            ready = button.itemArray.flatMap { [$0] + ($0.submenu?.items ?? []) }
                .first { $0.representedObject as? String == value && $0.isEnabled }
            return ready != nil
        }
        guard let item = ready, let action = item.action, NSApp.sendAction(action, to: item.target, from: item) else {
            fail("Could not pick " + value + " in " + id)
        }
    }
    wait("the worker's preselected subject") { model.selectedSubject(row) == "a" }
    pick(source.id, "beta")
    wait("a source with an available but unselected subject") {
        model.value(of: source, in: row) == .string("beta")
            && model.selectedSubject(row) == nil
            && model.choices(subject, in: row).map(\.id) == ["b"]
    }
    // Both the owner and subject must stay reachable, independent of where
    // the pack declared their rows. Neither selection sends a command.
    wait("both selectors with no selected subject") {
        popup(source.id, in: page)?.isEnabled == true && popup(subject.id, in: page)?.isEnabled == true
    }
    pick(subject.id, "b")
    wait("the newly picked subject") { model.selectedSubject(row) == "b" }
}

/// Core owns metric-card geometry, single-line non-wrapping, horizontal width
/// utilization, unified header lock slots, and secondary reset context menus.
/// Enforce all five invariants once here so individual game modules only test
/// their own Worker wiring, lock IDs, and module-specific copy.
@MainActor
private func verifyMetricCardGeometryAndLocks(_ localization: TrainerLocalizationStore) {
    let theme = TrainerTheme.standard
    let contentWidth = theme.contentMinWidth - 2 * theme.pagePadding
    let resetLabel = "Reset Multiplier to Default"
    let vitalTitle = "Very Long Localized Vital Health Title"
    let multiplierTitle = "Very Long Localized Damage Multiplier Title"
    let counterTitle = "Very Long Localized Ergo Balance Title"
    let statTitle = "Very Long Localized Attack Speed Title"
    let percentField = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "scale", percent: 25...10000, step: 1, reset: 100)

    struct MetricGateHost: View {
        let vitalTitle: String
        let multiplierTitle: String
        let counterTitle: String
        let statTitle: String
        let resetLabel: String
        let percentField: TrainerPercentField
        @State private var vitalCurrent = "999999999"
        @State private var vitalMaximum = "999999999"
        @State private var multiplierText = "375"
        @State private var counterText = "999999999"
        @State private var statText = "150"
        @State private var focused: String?

        var body: some View {
            TrainerMetricGrid(columns: 4) {
                TrainerVitalMetricCard(
                    title: vitalTitle, icon: .heart, tint: .red,
                    current: $vitalCurrent, maximum: $vitalMaximum,
                    focus: $focused, currentField: "vital.cur", maximumField: "vital.max",
                    editable: true, maximumEditable: false,
                    accessory: .lock(locked: false, enabled: true, accessibilityIdentifier: "trainer.lock.vitalLock", action: {})
                )
                TrainerMultiplierMetricCard(
                    title: multiplierTitle, icon: .hit, tint: .orange,
                    text: $multiplierText, focus: $focused, focusValue: "multiplier",
                    meaning: .relativeScale, accessibilityIdentifier: "trainer.metric.multiplier",
                    editable: true, placeholder: "100", fieldHelp: nil,
                    accessory: .lock(locked: true, enabled: true, accessibilityIdentifier: "trainer.lock.multiplierLock", action: {}),
                    resetAction: TrainerMetricResetAction(label: resetLabel, enabled: true, action: {})
                )
                TrainerCounterMetricCard(
                    title: counterTitle, icon: .coin, tint: .yellow,
                    text: $counterText, focus: $focused, focusValue: "counter",
                    accessory: .readOnly(detail: "Observed detail"),
                    editable: true
                )
                TrainerStatMetricCard(
                    title: statTitle, icon: .bolt, tint: .blue,
                    text: $statText, focus: $focused, focusValue: "stat",
                    unit: .percent(percentField), accessibilityIdentifier: "trainer.metric.stat",
                    supported: true, available: true, editable: true,
                    accessory: .readOnly()
                )
            }
        }
    }

    let page = NSHostingView(rootView: MetricGateHost(
        vitalTitle: vitalTitle, multiplierTitle: multiplierTitle, counterTitle: counterTitle,
        statTitle: statTitle, resetLabel: resetLabel, percentField: percentField
    ).frame(width: contentWidth).trainerTheme(theme).environmentObject(localization))
    page.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: contentWidth, height: 320),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = page
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    func field(_ id: String, in view: NSView) -> NSTextField? {
        if let f = view as? NSTextField, f.accessibilityIdentifier() == id { return f }
        return view.subviews.lazy.compactMap { field(id, in: $0) }.first
    }
    let ids = [vitalTitle + ".current", "trainer.metric.multiplier", counterTitle, "trainer.metric.stat"]
    wait("four metric cards mounted at minimum content width") {
        page.layoutSubtreeIfNeeded()
        return ids.allSatisfy { field($0, in: page) != nil }
    }
    let mountedFields = ids.map { field($0, in: page)! }
    func frames() -> [NSRect] {
        page.layoutSubtreeIfNeeded()
        return mountedFields.map { $0.convert($0.bounds, to: page) }
    }
    let resting = frames()
    guard resting[0].minX >= -1 && resting[3].maxX <= page.bounds.width + 1
            && zip(resting, resting.dropFirst()).allSatisfy({ $0.0.maxX <= $0.1.minX + 1 }) else {
        fail("Metric card row overflowed minimum content width")
    }
    let baselineMidY = resting[0].midY
    let baselineHeight = resting[0].height
    guard resting.allSatisfy({ abs($0.midY - baselineMidY) <= 1.5 && abs($0.height - baselineHeight) <= 1.5 }) else {
        fail("Metric cards wrapped or diverged in row height: \(resting)")
    }
    for f in mountedFields {
        guard f.usesSingleLineMode, f.cell?.wraps == false, f.cell?.isScrollable == true else {
            fail("Metric field did not enforce single-line non-wrapping scrolling: \(f.accessibilityIdentifier())")
        }
    }
    let counterField = mountedFields[2]
    guard counterField.bounds.width >= 80 else {
        fail("Counter metric field did not utilize card horizontal width: \(counterField.bounds.width)")
    }
    let multiplierField = mountedFields[1]
    let font = multiplierField.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
    let sampleWidth = ("9999.99" as NSString).size(withAttributes: [.font: font]).width
    guard multiplierField.bounds.width >= ceil(sampleWidth) + 8 else {
        fail("Multiplier metric field clips 9999.99 at minimum content width: \(multiplierField.bounds.width)")
    }
    for draftText in ["9999.99", "10000"] {
        guard window.makeFirstResponder(multiplierField), let editor = multiplierField.currentEditor() as? NSTextView else {
            fail("Could not focus multiplier metric field for wide draft check")
        }
        editor.insertText(draftText, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        guard editor.string == draftText,
              ceil((draftText as NSString).size(withAttributes: [.font: editor.font!]).width) <= editor.visibleRect.width else {
            fail("Wide multiplier draft clipped at minimum content width: \(draftText)")
        }
        let editing = frames()
        guard zip(resting, editing).allSatisfy({ abs($0.0.minY - $0.1.minY) <= 1 && abs($0.0.height - $0.1.height) <= 1 }) else {
            fail("Wide draft wrapped or displaced sibling metric cards")
        }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }
    let controls = nativeAccessibilityControls(page)
    guard controls.contains(where: { $0.identifier == "trainer.lock.vitalLock" && $0.role == "AXButton" }),
          controls.contains(where: { $0.identifier == "trainer.lock.multiplierLock" && $0.role == "AXButton" }) else {
        fail("Unified metric-card lock buttons missing from card headers")
    }
    guard !controls.contains(where: { $0.role == "AXButton" && ($0.label == resetLabel || $0.identifier == resetLabel) }) else {
        fail("Metric-card reset action leaked into primary card header instead of secondary context menu")
    }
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
        try verifyEditorLines(model, localization)
        verifyUnselectedEditor(model, localization)
        verifyMetricCardGeometryAndLocks(localization)
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true && !context.session.isStarted }
        window.contentView = nil
        window.close()
        context.release(localization)
        print("declared_pack_journey_ok")
    }
}
