import AppKit
import Foundation
import SwiftUI
import Synchronization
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

/// Core draws a declared editor over the pack's own readings: its controls share
/// the declared lines, and a narrow page wraps them without ending a live edit.
@MainActor
private func verifyEditorLines(_ source: TrainerPackModel, _ localization: TrainerLocalizationStore) throws {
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
    let plan = try JSONDecoder().decode(GamePackWorkbench.self, from: JSONSerialization.data(withJSONObject: [
        "workbenchVersion": 1, "session": ["refresh": ["command": "status"]],
        "sections": [["id": "values", "title": "host.section.values", "icon": "chart",
                      "groups": [["kind": "editor", "editor": declaration], ["kind": "management"]]]],
    ] as [String: Any]))
    let model = TrainerPackModel(workbench: plan, commands: source.commands, services: source.services)
    // The Worker's own report, for these controls. A choice names its action's
    // button only for a plain row, and an editor's actions have fixed titles.
    guard var report = source.state, let editor = plan.editors.first else { fail("No report to draw the lines over") }
    let drawn = Set(editor.inputs.map(\.id) + editor.actions.map(\.id))
    report.controls = report.controls.filter { drawn.contains($0.key) }
    for index in (report.controls["charm"]?.choices ?? []).indices {
        report.controls["charm"]!.choices![index].button = nil
        report.controls["charm"]!.choices![index].destructive = nil
    }
    model.applyBackendPayload([WorkbenchState.payloadKey: try JSONSerialization.jsonObject(with: JSONEncoder().encode(report))])
    guard model.state?.controls == report.controls else { fail("The editor's lines refused the Worker's own report") }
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

    // Accessibility can report the planned bounds before SwiftUI installs
    // the native field that will actually handle keyboard input.
    wait("the declared number has a mounted editor") {
        guard let field = native(edits[0], in: page) as? NSTextField else { return false }
        return field.window === window && field.isEnabled
    }
    guard let level = native(edits[0], in: page) as? NSTextField, window.makeFirstResponder(level),
          let typing = level.currentEditor() as? NSTextView else { fail("Could not edit the declared number") }
    typing.insertText("9", replacementRange: NSRange(location: 0, length: typing.string.utf16.count))
    for language in [TrainerPresentationLanguage.zhCN, .en] {
        localization.language = language
        wait("translated actions keep the same focused editor in \(language)") {
            let controls = nativeAccessibilityControls(page)
            return controls.contains { $0.role == "AXButton" && $0.text == localization.string("referencePack.apply") }
                && controls.contains { $0.role == "AXTextField" && $0.identifier == edits[0] }
        }
        guard level.currentEditor() === typing, typing.string == "9" else { fail("Locale change ended a live edit") }
    }
    window.setContentSize(NSSize(width: 460, height: 400))
    wait("whole units on their own lines in a narrow page") {
        page.layoutSubtreeIfNeeded()
        return !share(pair[...]) && share(pair[1...]) && !share(edits[0...2]) && share(edits[0...1]) && share(edits[2...3])
            && share(edits[4...])
    }
    guard level.currentEditor() === typing, typing.string == "9" else { fail("Wrapping ended a live edit") }
    _ = window.makeFirstResponder(nil)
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
            ready = button.openedItems.flatMap { [$0] + ($0.submenu?.items ?? []) }
                .first { $0.choiceID == value && $0.isEnabled }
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

/// A transparent, fixture-only marker over the actual card surface. Its size
/// follows the returned card, not the grid's proposal or a native text field.
private struct MetricCardBounds: NSViewRepresentable {
    let id: Int

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("fixture.metricCard.\(id)")
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

@MainActor
private final class MetricGateValues: ObservableObject {
    @Published var language = TrainerPresentationLanguage.en
    @Published var long = false
    @Published var multiplier = "375"
    @Published var currentDraft: String?
    @Published var maximumDraft: String?
    @Published var vitalLocked = false
    @Published var maximumEditable = false
    @Published var multiplierLocked = true
    @Published var featureEnabled = false
    @Published var accessoryDetail: String? = nil
    var commits = 0

    var titles: [String] {
        switch (language, long) {
        case (.en, false): ["Health", "Damage", "Ergo", "Speed", "Amount"]
        case (.en, true): ["Very Long Localized Vital Health Title", "Very Long Localized Damage Multiplier Title",
                           "Very Long Localized Ergo Balance Title", "Very Long Localized Attack Speed Title",
                           "Very Long Localized Resource Amount Title"]
        case (.zhCN, false): ["生命", "伤害", "货币", "速度", "数量"]
        case (.zhCN, true): ["非常长的本地化生命体力最大值标题", "非常长的本地化实际伤害倍率标题",
                             "非常长的本地化灵魂货币余额标题", "非常长的本地化攻击速度倍率标题",
                             "非常长的本地化资源当前数量标题"]
        }
    }

    var digits: String { long ? "999999999" : "9" }
    var observed: String { long ? "999999999.99" : "1" }
}

/// Core owns the rendered surface and control geometry, independently of game
/// declarations. Each actual card variant is exercised against short and long
/// values in both product languages. The Worker journey below owns reset wiring.
@MainActor
private func verifyMetricCardGeometryAndLocks(_ localization: TrainerLocalizationStore) {
    let theme = TrainerTheme.standard
    let contentWidth = theme.contentRegularWidth
    let values = MetricGateValues()
    let percentField = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "scale", percent: 25...10000, step: 1, reset: 100)
    let lockIDs = ["trainer.lock.vitalLock", "trainer.lock.multiplierLock", "trainer.lock.amountFeature"]

    struct MetricGateHost: View {
        @ObservedObject var values: MetricGateValues
        let percentField: TrainerPercentField
        let lockIDs: [String]
        @State private var focused: String?

        var body: some View {
            let titles = values.titles
            TrainerMetricGrid() {
                TrainerVitalMetricCard(
                    title: titles[0], icon: .heart, tint: .red,
                    current: Binding(get: { values.currentDraft ?? values.digits }, set: { values.currentDraft = $0 }),
                    maximum: Binding(get: { values.maximumDraft ?? values.digits }, set: { values.maximumDraft = $0 }),
                    focus: $focused, currentField: "vital.cur",
                    onCurrentCommit: { values.commits += 1; return $0.text },
                    onMaximumCommit: { values.commits += 1; return $0.text },
                    maximumField: "vital.max", editable: true, maximumEditable: values.maximumEditable,
                    accessory: .lock(locked: values.vitalLocked, enabled: true,
                                     accessibilityIdentifier: lockIDs[0], action: { values.vitalLocked.toggle() })
                )
                .background { GeometryReader { proxy in MetricCardBounds(id: 0).frame(width: proxy.size.width, height: proxy.size.height) } }
                TrainerStatMetricCard(
                    title: titles[1], icon: .hit, tint: .orange,
                    text: $values.multiplier, focus: $focused, focusValue: "multiplier",
                    unit: .percent(percentField), accessibilityIdentifier: "trainer.metric.multiplier",
                    supported: true, available: true, editable: true, placeholder: "100", fieldHelp: nil,
                    accessory: .lock(locked: values.multiplierLocked, enabled: true,
                                     accessibilityIdentifier: lockIDs[1], action: { values.multiplierLocked.toggle() }),
                    onCommit: { values.commits += 1; return $0.text }
                )
                .background { GeometryReader { proxy in MetricCardBounds(id: 1).frame(width: proxy.size.width, height: proxy.size.height) } }
                TrainerCounterMetricCard(
                    title: titles[2], icon: .coin, tint: .yellow,
                    text: .constant(values.digits), focus: $focused, focusValue: "counter",
                    accessory: .readOnly(detail: values.accessoryDetail), editable: true
                )
                .background { GeometryReader { proxy in MetricCardBounds(id: 2).frame(width: proxy.size.width, height: proxy.size.height) } }
                TrainerStatMetricCard(
                    title: titles[3], icon: .bolt, tint: .blue,
                    text: .constant(values.digits), focus: $focused, focusValue: "stat",
                    unit: .percent(percentField), observedReading: values.observed, accessibilityIdentifier: "trainer.metric.stat",
                    supported: true, available: true, editable: false, accessory: .readOnly()
                )
                .background { GeometryReader { proxy in MetricCardBounds(id: 3).frame(width: proxy.size.width, height: proxy.size.height) } }
                TrainerStatMetricCard(
                    title: titles[4], icon: .coin, tint: .yellow,
                    text: .constant(values.digits), focus: $focused, focusValue: "amount",
                    unit: .count, supported: true, available: true, editable: true,
                    accessory: .feature(TrainerMetricFeatureLock(title: titles[4],
                        state: TrainerFeaturePresentation(enabled: values.featureEnabled, supported: true, connected: true,
                            active: values.featureEnabled, dormant: false, activationPending: false, canActivate: true, canEditDesired: true),
                        help: "", accessibilityIdentifier: lockIDs[2], action: { values.featureEnabled.toggle() }))
                )
                .background { GeometryReader { proxy in MetricCardBounds(id: 4).frame(width: proxy.size.width, height: proxy.size.height) } }
            }
        }
    }

    let page = NSHostingView(rootView: MetricGateHost(values: values, percentField: percentField, lockIDs: lockIDs)
        .frame(width: contentWidth).frame(maxHeight: .infinity)
        // An unmistakable test canvas lets us distinguish painted card edges
        // from a frame that has the correct size but no full-size surface.
        .background(Color(red: 1, green: 0, blue: 1))
        .trainerTheme(theme).environmentObject(localization))
    page.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: contentWidth, height: 320),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = page
    window.orderBack(nil)
    defer { localization.language = .en; window.contentView = nil; window.close() }

    func view(_ root: NSView, matching: (NSView) -> Bool) -> NSView? {
        if matching(root) { return root }
        for child in root.subviews {
            if let found = view(child, matching: matching) { return found }
        }
        return nil
    }
    func field(_ id: String) -> NSTextField? {
        view(page) { ($0 as? NSTextField)?.accessibilityIdentifier() == id } as? NSTextField
    }
    func cardFrames() -> [NSRect] {
        page.layoutSubtreeIfNeeded()
        return (0..<5).compactMap { id in
            view(page) { $0.identifier?.rawValue == "fixture.metricCard.\(id)" }.map { $0.convert($0.bounds, to: page) }
        }
    }
    func shown(_ control: NativeAccessibilityControl) -> NSRect {
        page.convert(window.convertFromScreen(control.frame), from: nil)
    }
    func paintedSize(_ card: NSRect) -> NSSize {
        let canvasRect = NSRect(x: 0, y: 0, width: 4, height: 4).intersection(page.bounds)
        guard let canvasBitmap = page.bitmapImageRepForCachingDisplay(in: canvasRect) else {
            fail("Missing metric canvas paint")
        }
        page.cacheDisplay(in: canvasRect, to: canvasBitmap)
        guard let canvas = canvasBitmap.colorAt(x: canvasBitmap.pixelsWide / 2, y: canvasBitmap.pixelsHigh / 2)?
            .usingColorSpace(.sRGB),
              canvas.alphaComponent > 0.5,
              canvas.redComponent - canvas.greenComponent > 0.25,
              canvas.blueComponent - canvas.greenComponent > 0.25 else {
            fail("Metric test canvas did not paint magenta background")
        }
        let rect = card.insetBy(dx: -2, dy: -2).integral.intersection(page.bounds)
        guard let bitmap = page.bitmapImageRepForCachingDisplay(in: rect) else { fail("Missing metric card paint") }
        page.cacheDisplay(in: rect, to: bitmap)
        func painted(_ x: Int, _ y: Int) -> Bool {
            guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return pixel.alphaComponent > 0.5 && (
                abs(pixel.redComponent - canvas.redComponent) > 0.08 ||
                abs(pixel.greenComponent - canvas.greenComponent) > 0.08 ||
                abs(pixel.blueComponent - canvas.blueComponent) > 0.08
            )
        }
        // Straight middle sections exclude the rounded corners.
        let width = (0..<bitmap.pixelsWide).filter { painted($0, bitmap.pixelsHigh / 2) }.count
        let height = (0..<bitmap.pixelsHigh).filter { painted(bitmap.pixelsWide / 2, $0) }.count
        return NSSize(width: CGFloat(width) * rect.width / CGFloat(bitmap.pixelsWide),
                      height: CGFloat(height) * rect.height / CGFloat(bitmap.pixelsHigh))
    }

    func vitalName(_ title: String, maximum: Bool = false) -> String {
        switch values.language {
        case .en: title + (maximum ? ", Maximum Value" : ", Current Value")
        case .zhCN: title + (maximum ? "，上限" : "，当前值")
        }
    }

    struct Sample {
        let cards: [NSRect]
        let text: [NSRect]
        let fields: [NSTextField]
    }
    func sample() -> Sample {
        var result: Sample?
        wait("all five actual metric cards, headings, separators and suffixes") {
            let cards = cardFrames()
            let titles = values.titles
            let ids = [titles[0] + ".current", "trainer.metric.multiplier", titles[2], "trainer.metric.stat", titles[4]]
            let fields = ids.compactMap(field)
            guard cards.count == 5, fields.count == 5 else { return false }
            let controls = nativeAccessibilityControls(page)
            func text(_ text: String, card: Int) -> NSRect? {
                controls.filter { $0.role == "AXStaticText" && $0.text == text }
                    .map { control in MainActor.assumeIsolated { shown(control) } }
                    .first { !$0.isEmpty && cards[card].intersects($0) }
            }
            let titlesAndPieces = titles.enumerated().compactMap { text($0.element, card: $0.offset) }
                + [text("/", card: 0), text(values.digits, card: 0), text("%", card: 1),
                   text("% → " + values.observed, card: 3)].compactMap { $0 }
            guard titlesAndPieces.count == 9, fields[0].stringValue == values.digits,
                  fields[2].stringValue == values.digits, fields[3].stringValue == values.digits,
                  fields[4].stringValue == values.digits else { return false }
            result = Sample(cards: cards, text: titlesAndPieces, fields: fields)
            return true
        }
        let sample = result!
        let cards = sample.cards
        let fields = sample.fields.map { $0.convert($0.bounds, to: page) }
        let paint = cards.map(paintedSize)
        let expectedWidth = (contentWidth - 3 * 12) / 4
        guard abs(page.bounds.width - contentWidth) <= 1,
              cards.allSatisfy({ abs($0.width - expectedWidth) <= 1.5 && page.bounds.insetBy(dx: -1, dy: -1).contains($0) }),
              cards.prefix(4).allSatisfy({ abs($0.midY - cards[0].midY) <= 1.5 }),
              zip(cards.prefix(4), cards.dropFirst().prefix(3)).allSatisfy({ abs($0.1.minX - $0.0.maxX - 12) <= 1.5 }),
              zip(cards, paint).allSatisfy({ abs($0.0.width - $0.1.width) <= 1.5 && abs($0.0.height - $0.1.height) <= 1.5 }),
              paint.prefix(4).allSatisfy({ abs($0.height - paint[0].height) <= 1.5 }) else {
            fail("Metric card surface geometry: cards=\(cards), paint=\(paint)")
        }
        guard [1, 2, 3].allSatisfy({ abs(fields[$0].midY - fields[1].midY) <= 1.0 }),
              zip(cards, fields).allSatisfy({ $0.0.insetBy(dx: -1, dy: -1).contains($0.1) }) else {
            fail("Metric value field alignment: \(fields)")
        }
        for f in sample.fields {
            guard f.usesSingleLineMode, f.cell?.wraps == false, f.cell?.isScrollable == true else {
                fail("Metric field did not enforce single-line scrolling: \(f.accessibilityIdentifier())")
            }
        }
        guard !sample.fields[3].isEnabled,
              [2, 4].allSatisfy({ fields[$0].width >= cards[$0].width - 26 }) else {
            fail("Read-only field or full card width was lost")
        }
        let controls = nativeAccessibilityControls(page)
        for (index, field) in sample.fields.enumerated() {
            let id = field.accessibilityIdentifier()
            let expected = index == 0 ? vitalName(values.titles[0]) : values.titles[index]
            let matches = controls.filter { $0.role == "AXTextField" && $0.identifier == id }
            guard matches.count == 1, matches[0].label == expected else {
                fail("Expected named native editor \(expected) for \(id); got \(matches.map { $0.label ?? "nil" })")
            }
        }
        guard !controls.contains(where: { $0.role == "AXCheckBox" || $0.role == "AXSwitch" }) else {
            fail("A metric card rendered a checkbox or switch instead of a padlock")
        }
        let locks = controls.filter { $0.identifier?.hasPrefix("trainer.lock.") == true }
        guard locks.count == 3, Set(locks.compactMap(\.identifier)) == Set(lockIDs),
              locks.allSatisfy({ $0.role == "AXButton" && $0.enabled }) else {
            fail("Metric header did not render exactly the genuine locks")
        }
        for (index, id) in zip([0, 1, 4], lockIDs) {
            let control = locks.first { $0.identifier == id }!
            let locked = index == 0 ? values.vitalLocked : index == 1 ? values.multiplierLocked : values.featureEnabled
            let expectedLabel = localization.localized(locked ? "host.unlockValue" : "host.lockValue", arguments: [values.titles[index]])
            guard control.label == expectedLabel else { fail("Metric header button has no localized accessibility label: \(id)") }
            let lock = shown(control)
            guard abs(lock.width - 26) <= 1.5, abs(lock.height - 24) <= 1.5,
                  abs(cards[index].maxX - lock.maxX - 12) <= 1.5,
                  abs(lock.midY - sample.text[index].midY) <= 2 else {
                fail("Padlock is not in its 26 × 24 header slot: \(id) \(lock)")
            }
        }
        // Long labels on lockless cards must stop before the reserved slot.
        if values.long && [2, 3].contains(where: { cards[$0].maxX - sample.text[$0].maxX < 41 }) {
            fail("Lockless metric lost its reserved header footprint")
        }
        for (frame, index) in zip(sample.text, [0, 1, 2, 3, 4, 0, 0, 1, 3]) {
            guard cards[index].insetBy(dx: -1, dy: -1).contains(frame) else { fail("Metric text escaped its card") }
        }
        return sample
    }
    for language in TrainerPresentationLanguage.allCases {
        localization.language = language
        values.language = language
        values.long = false
        let short = sample()
        values.long = true
        let long = sample()
        // A title may take a second line, in a card of the same height.
        guard zip(short.cards, long.cards).allSatisfy({ abs($0.0.height - $0.1.height) < 0.5 && abs($0.0.midY - $0.1.midY) < 0.5 }),
              zip(short.text, long.text).enumerated().allSatisfy({ index, text in
                  text.1.height <= (index < values.titles.count ? 2 : 1) * text.0.height + 1
              }) else {
            fail("Long metric titles, values, separators or suffixes grew vertically")
        }
        if let cut = long.fields.first(where: { !showsEveryDigit($0) }) {
            fail("A long value lost digits: \(cut.accessibilityIdentifier()) at \(cut.bounds.width)")
        }
        let multiplier = long.fields[1]
        let font = multiplier.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        guard multiplier.bounds.width >= ceil(("9999.99" as NSString).size(withAttributes: [.font: font]).width) + 8 else {
            fail("Multiplier field is too narrow for its declared draft")
        }
        for draft in ["9999.99", "10000"] {
            guard window.makeFirstResponder(multiplier), let editor = multiplier.currentEditor() as? NSTextView else {
                fail("Could not focus wide multiplier draft")
            }
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            let editingCards = cardFrames()
            guard editor.string == draft,
                  ceil((draft as NSString).size(withAttributes: [.font: editor.font!]).width) <= editor.visibleRect.width,
                  editingCards.count == long.cards.count,
                  zip(long.cards, editingCards).allSatisfy({ abs($0.0.midY - $0.1.midY) <= 1 && abs($0.0.height - $0.1.height) <= 1 }) else {
                fail("Wide draft clipped, wrapped or displaced actual metric cards")
            }
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("cancelled wide draft restores the original value without commit") {
                multiplier.stringValue == "375" && multiplier.currentEditor() == nil
            }
            guard values.multiplier == "375", values.commits == 0 else { fail("Escape committed a draft") }
        }
    }
    // A clipped accessory description must remain available as complete help.
    values.long = false
    for language in TrainerPresentationLanguage.allCases {
        localization.language = language
        values.language = language
        let detail = language == .en ? "Additional information about this read-only summary" : "这是一条较长的只读摘要补充说明"
        values.accessoryDetail = detail
        wait("the full accessory help is accessible in \(language)") {
            nativeAccessibilityControls(page).contains { $0.role == "AXStaticText" && $0.text == detail && $0.help == detail }
        }
    }
    values.accessoryDetail = nil
    values.maximumEditable = true
    values.long = false
    func hasVitalNames() -> Bool {
        let title = values.titles[0]
        let controls = nativeAccessibilityControls(page)
        return [false, true].allSatisfy { maximum in
            let suffix = maximum ? ".maximum" : ".current"
            return controls.contains {
                $0.role == "AXTextField" && $0.identifier == title + suffix && $0.enabled
                    && $0.label == vitalName(title, maximum: maximum)
            }
        }
    }
    for language in TrainerPresentationLanguage.allCases {
        localization.language = language
        values.language = language
        wait("current and maximum have distinct accessible names in \(language)") { hasVitalNames() }
    }
    // Renaming only the AX label, including a live language change, must
    // leave each native field, its editor, the draft and caret in place.
    for maximum in [false, true] {
        let from: TrainerPresentationLanguage = maximum ? .zhCN : .en
        let to: TrainerPresentationLanguage = maximum ? .en : .zhCN
        let suffix = maximum ? ".maximum" : ".current"
        localization.language = from
        values.language = from
        wait("vital labels before editing \(suffix)") { hasVitalNames() }
        guard let mounted = field(values.titles[0] + suffix), window.makeFirstResponder(mounted),
              let editor = mounted.currentEditor() as? NSTextView else { fail("Cannot focus named vital field") }
        editor.insertText("007", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        func draft() -> String? { maximum ? values.maximumDraft : values.currentDraft }
        wait("vital accessibility draft \(suffix)") { draft() == "007" }
        let caret = NSRange(location: 2, length: 0)
        editor.setSelectedRange(caret)
        localization.language = to
        values.language = to
        wait("vital labels after language change \(suffix)") { hasVitalNames() }
        guard field(values.titles[0] + suffix) === mounted, mounted.currentEditor() === editor,
              window.firstResponder === editor, editor.string == "007", editor.selectedRange() == caret,
              draft() == "007", values.commits == 0 else { fail("Naming a vital field replaced or submitted its draft") }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        wait("cancel the named vital draft \(suffix)") {
            mounted.currentEditor() == nil && mounted.stringValue == values.digits && draft() == values.digits
        }
        guard values.commits == 0 else { fail("Naming a vital field submitted its draft on Escape") }
        values.currentDraft = nil
        values.maximumDraft = nil
    }
    values.long = true
    wait("a long value and a long maximum share one card") {
        page.layoutSubtreeIfNeeded()
        let pair = [".current", ".maximum"].compactMap { field(values.titles[0] + $0) }
        return pair.count == 2 && pair.allSatisfy { $0.stringValue == values.digits && showsEveryDigit($0) }
    }
    values.long = false
    wait("short values return") { field(values.titles[0] + ".current")?.stringValue == values.digits }
    let controls = nativeAccessibilityControls(page)
    for id in lockIDs {
        guard controls.first(where: { $0.identifier == id })?.press() == true else { fail("Could not press " + id) }
    }
    wait("the genuine lock and feature actions") { values.vitalLocked && !values.multiplierLocked && values.featureEnabled }
}

@MainActor
private func verifyMetricHelp(_ source: TrainerPackModel, _ localization: TrainerLocalizationStore) throws {
    let plan = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(#"""
        {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
         "sections":[{"id":"values","title":"host.section.values","icon":"chart","groups":[{"kind":"metrics","metrics":[
          {"id":"power","title":"referencePack.power","help":"referencePack.power.help","icon":"hit","style":"percent",
           "edit":{"percent":{"minimum":25,"maximum":300,"factor":true,"reset":1},
                   "action":{"command":"set_value","params":{"field":"power"},"valueParam":"value"}},
           "lock":{"id":"powerLock","action":{"command":"set_enabled","valueParam":"value"}}},
          {"id":"relative","title":"host.control.gameSpeed","help":"referencePack.power.help","icon":"speedometer","style":"stat",
           "edit":{"percent":{"minimum":25,"maximum":300,"factor":true,"reset":1},
                   "action":{"command":"set_value","params":{"field":"gameSpeed"},"valueParam":"value"}},
           "relative":{"measurement":"host.readback.settingReported","resetTitle":"host.reset","clearTitle":"host.clear",
                       "clear":{"id":"clear","action":{"command":"set_value","params":{"field":"gameSpeed","value":1}}}}}
         ]}]}]}
        """#.utf8))
    let model = TrainerPackModel(workbench: plan, commands: source.commands, services: source.services)
    let host = NSHostingView(rootView: TrainerPackView(model: model).trainerTheme(.standard).environmentObject(localization))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    for blocked in [true, false] {
        var control: [String: Any] = ["value": 1]
        if blocked { control["issue"] = ["key": "host.workbench.precision"] }
        var relative = control
        relative["readback"] = ["kind": "configured", "value": 1.5]
        let controls = ["power": control, "relative": relative, "powerLock": ["value": false]]
        model.applyBackendPayload([WorkbenchState.payloadKey: ["connected": false, "controls": controls]])
        let reason = localization.string("host.workbench.precision")
        let expected = blocked ? [reason, reason] : [
            localization.string("referencePack.power.help"),
            localization.string("host.readback.settingReported", arguments: ["150%"]) + "\n"
                + localization.string("referencePack.power.help")
        ]
        wait("percent and relative metric help, blocked=\(blocked)") {
            let controls = nativeAccessibilityControls(host)
            let nodes = controls.filter { $0.role == "AXStaticText" }
            let titles = ["referencePack.power", "host.control.gameSpeed"].map { localization.string($0) }
            // A card can cut a long name, so its label help starts with all of it.
            let expected = zip(titles, expected).map { $0 + "\n" + $1 }
            let lockHelp = controls.first { $0.role == "AXButton" && $0.identifier == "trainer.lock.powerLock" }?.help
            let lockHint = localization.localized("host.lock.currentValue")
            let lockAction = localization.localized("host.lockValue", arguments: [titles[0]])
            // The native button retains its specific lock hint, never the card's label help.
            return nodes.filter { $0.text == "%" }.compactMap(\.help) == expected
                && zip(titles, expected).allSatisfy { title, help in
                    nodes.contains { $0.text == title && $0.help == help }
                }
                && lockHelp != expected[0]
                && (lockHelp?.contains(lockHint) == true || lockHelp == lockAction)
        }
    }
}

/// Select the actual secondary SwiftUI context menu on a mounted, declared
/// metric header. The native menu must exist and its action must reach the real
/// reference Worker; a missing primary reset alone is not a passing result.
@MainActor
private func selectSecondaryMetricReset(in host: NSView, title: String, resetLabel: String) {
    let window = host.window!
    var header: NativeAccessibilityControl?
    wait("the declared reset metric header") {
        host.layoutSubtreeIfNeeded()
        let controls = nativeAccessibilityControls(host)
        guard !controls.contains(where: { $0.role == "AXButton" && $0.label == resetLabel }) else {
            fail("Metric reset leaked into the primary header")
        }
        header = controls.first { $0.role == "AXStaticText" && $0.text == title && !$0.frame.isEmpty }
        return header != nil
    }
    let frame = window.convertFromScreen(header!.frame)
    func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: frame.midX, y: frame.midY),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: type == .rightMouseDown ? 1 : 0)!
    }
    var selected = false
    let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { notification in
        MainActor.assumeIsolated {
            guard let menu = notification.object as? NSMenu else { return }
            // The menu itself owns AppKit's nested event-tracking loop.
            let timer = Timer(timeInterval: 0.10, repeats: false) { _ in
                MainActor.assumeIsolated {
                    defer { menu.cancelTrackingWithoutAnimation() }
                    guard let item = menu.items.firstIndex(where: { $0.title == resetLabel && $0.isEnabled }) else { return }
                    menu.performActionForItem(at: item)
                    selected = true
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
        }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    window.sendEvent(event(.rightMouseDown))
    window.sendEvent(event(.rightMouseUp))
    wait("enabled action in the native secondary metric reset menu") { selected }
}

/// Every pack reports another game build the same way. Core names both builds and offers the modules.
@MainActor
private func verifyUnsupportedGame(_ source: TrainerPackModel, _ localization: TrainerLocalizationStore) throws {
    let plan = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(#"""
        {"workbenchVersion":1,"session":{"refresh":{"command":"status"},"connect":{"command":"status"},"observedReadiness":true},
         "sections":[{"id":"values","title":"host.section.values","icon":"chart","groups":[{"kind":"management"}]}]}
        """#.utf8))
    let supported = GamePackManifest.SupportedBuild(architecture: "arm64", uuid: "", originalExecutableSHA256: "",
                                                    steamBuildID: "200", buildVersion: "1.2.0")
    let named = "1.2.0 · Steam 200"
    guard var report = source.state else { fail("No report to add the game build to") }
    report.controls = [:]
    report.connectionMode = .offlineOnly
    func issue(_ model: TrainerPackModel, _ installed: String?) throws -> TrainerCurrentIssue? {
        report.currentIssues = installed.map { [.unsupportedGame("referencePack.status.offline", installed: $0)] }
        report.sessionIssues = installed.map { _ in ["connect": .init("referencePack.status.offline")] }
        model.applyBackendPayload([WorkbenchState.payloadKey: try JSONSerialization.jsonObject(with: JSONEncoder().encode(report))])
        return model.hostCurrentIssues.first { $0.id == WorkbenchState.CurrentIssue.unsupportedGameID }
    }
    let model = TrainerPackModel(workbench: plan, commands: source.commands, services: source.services, supportedBuild: supported)
    let translated = GamePackManifest.SupportedBuild(architecture: "x86_64", uuid: "", originalExecutableSHA256: "")
    guard model.approvalDelay == nil, TrainerPackModel(workbench: plan, commands: source.commands, services: source.services,
                                                       supportedBuild: translated).approvalDelay != nil else {
        fail("Only a translated game can wait for the player's approval")
    }
    for (installed, text) in [
        ("1.3.0 · Steam 300", TrainerTextToken(key: "host.gameBuild.other", arguments: ["1.3.0 · Steam 300", named])),
        (named, .init(key: "host.gameBuild.changed", arguments: [named])), ("", .init(key: "host.gameBuild.changed", arguments: [named])),
    ] {
        let shown = try issue(model, installed)
        guard shown?.text == text, shown?.title?.key == "host.gameBuild.title", shown?.offersModules == true, shown?.replacedKey == "referencePack.status.offline",
              model.sessionIssue(.connect) == text, localization.string(text).contains(named) else {
            fail("An unsupported game read \(String(describing: shown)) and \(String(describing: model.sessionIssue(.connect)))")
        }
    }
    // A pack that names no build keeps its own words.
    let unnamed = TrainerPackModel(workbench: plan, commands: source.commands, services: source.services)
    guard try issue(unnamed, "1.3.0")?.text.key == "referencePack.status.offline", try issue(model, nil) == nil else {
        fail("Core invented a supported game build, or kept a settled issue")
    }
}

@MainActor
private func verifyMultiplierLabelHelp(_ model: TrainerPackModel, _ localization: TrainerLocalizationStore) throws {
    let row = try JSONDecoder().decode(GamePackWorkbench.Row.self, from: Data(#"""
        {"kind":"toggle","id":"enabled","title":"referencePack.enabled","help":"referencePack.enabled.help",
         "icon":"shield","action":{"command":"set_enabled","valueParam":"value"},
         "multiplier":{"id":"power","percent":{"minimum":25,"maximum":300,"factor":true},"preset":1,
         "action":{"command":"set_value","params":{"field":"power"},"valueParam":"value"}}}
        """#.utf8))
    let state = TrainerFeatureControlState(isOn: false, isInteractive: false, canEditValue: true,
        opacity: 1, indicatorColor: .blue, helpText: "toggle status", isWarning: false)
    struct SampleResource: Identifiable { let id: String; let name: String }
    struct ControlsHost: View {
        let model: TrainerPackModel
        let row: GamePackWorkbench.Row
        let state: TrainerFeatureControlState
        @EnvironmentObject var localization: TrainerLocalizationStore
        var body: some View {
            let reset = localization.localized("host.control.reset")
            VStack {
                TrainerPackRow(model: model, row: row)
                TrainerFeatureMultiplierRow(
                    title: localization.string("referencePack.power"), icon: .bolt, state: state,
                    helpText: localization.string("referencePack.power.help"), text: .constant("100"),
                    valueID: "value", toggleID: "toggle", percentPreset: "100",
                    reset: (label: reset, enabled: true, action: {}), shortcutText: nil, action: {}
                )
                TrainerPercentageSettingRow(
                    title: localization.string("referencePack.luck"), identifier: "fixture.pct", icon: .dice,
                    input: .constant("50"), hasOverride: true, enabled: true,
                    nativeLabel: localization.localized("host.percent.native"),
                    resetLabel: reset, probabilityHelp: localization.string("referencePack.luck.help"),
                    onEditingChanged: { _ in }, onCommit: { $0.text }, onReset: {}
                )
                TrainerResourceEditor(
                    title: localization.string("referencePack.gold"), icon: .coin,
                    search: .constant(""), selection: .constant("item1"), amount: .constant("10"),
                    sections: [TrainerPickerSection(id: 0, title: "Group", items: [SampleResource(id: "item1", name: "Item")])],
                    enabled: true, lock: nil, identifierPrefix: "fixture.res", itemLabel: \.name
                )
            }
        }
    }
    let host = NSHostingView(rootView: ControlsHost(model: model, row: row, state: state)
        .trainerTheme(.standard).environmentObject(localization))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 720, height: 360),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { localization.language = .en; window.contentView = nil; window.close() }
    for language in TrainerPresentationLanguage.allCases {
        localization.language = language
        let powerTitle = localization.string("referencePack.power")
        let enabledTitle = localization.string("referencePack.enabled")
        let luckTitle = localization.string("referencePack.luck")
        let goldTitle = localization.string("referencePack.gold")
        let reset = localization.localized("host.control.reset")
        let amountLabel = "\(goldTitle) · \(localization.localized("host.amount"))"
        wait("multiplier labels, non-card numeric fields, and reset buttons expose localized accessibility in \(language)") {
            let nodes = nativeAccessibilityControls(host)
            let helpOK = ["referencePack.power", "referencePack.enabled"].allSatisfy { key in
                nodes.contains { $0.text == localization.string(key) && $0.help == localization.string(key + ".help") }
            }
            let fieldsOK = [
                ("power", enabledTitle),
                ("value", powerTitle),
                ("fixture.pct.field", luckTitle),
                ("fixture.res.amount", amountLabel),
            ].allSatisfy { id, label in
                nodes.contains { $0.role == "AXTextField" && $0.identifier == id && $0.label == label }
            }
            let resetsOK = ["\(reset) · \(powerTitle)", "\(reset) · \(luckTitle)"].allSatisfy { label in
                nodes.contains { $0.role == "AXButton" && $0.identifier == reset && $0.label == label }
            }
            return helpOK && fieldsOK && resetsOK
        }
    }
}

@MainActor
private func verifyDiagnosticReceipts(_ model: TrainerPackModel, admitted: BackendReply) throws {
    func receipt(_ payload: [String: Any], current: Bool = true, command: String = "diagnostics") throws -> BackendReply {
        var reply = BackendReply(requestID: UUID().uuidString, command: command,
            hostProtocolVersion: admitted.hostProtocolVersion, moduleProtocolVersion: admitted.moduleProtocolVersion,
            gameID: admitted.gameID, operation: .init(key: "host.diagnostics.title"), announceSuccess: false, success: true,
            projectedResult: payload, projectedState: nil, deferredBody: nil, failure: nil,
            targetScope: admitted.targetScope, hello: nil, save: nil,
            managementPayload: try JSONSerialization.data(withJSONObject: ["result": payload]))
        reply.targetAccepted = admitted.targetAccepted
        reply.admittedObservation = current ? admitted.admittedObservation : UUID()
        return reply
    }
    let passed: [String: Any] = ["name": "probe.old", "ok": true, "detail": "probe.cached"]
    let failed: [String: Any] = ["name": "probe.new", "ok": false, "detail": "probe.current"]
    let nested = try receipt(["diagnostics": ["checks": [passed]]])
    model.applyManagementReply(nested)
    guard model.management.checks.map(\.ok) == [true] else { fail("nested diagnostics not applied") }
    let flat = try receipt(["checks": [failed], "untouched": 42])
    model.applyManagementReply(flat)
    let fresh = model.management.checks
    guard fresh.map(\.ok) == [false], fresh.first?.name.key == "probe.new" else { fail("flat diagnostics retained an earlier pass") }
    model.applyManagementReply(try receipt(["diagnostics": ["checks": [passed]]], current: false))
    guard model.management.checks == fresh else { fail("stale diagnostics replaced current checks") }
    // A passive route can reuse an existing status command. Its ordinary
    // polling receipts must not clear the most recent diagnostic checks.
    let plan = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(#"""
        {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
         "management":{"diagnostics":{"help":"referencePack.diagnostics.help","passive":{"command":"status"}}},
         "sections":[]}
        """#.utf8))
    let passive = TrainerPackModel(workbench: plan, commands: model.commands, services: model.services)
    passive.applyManagementReply(nested)
    let status = try receipt(["checks": [failed]], command: "status")
    passive.applyManagementReply(status)
    guard passive.management.checks == fresh else { fail("flat passive diagnostics were ignored") }
    let poll = try receipt(["connected": false], command: "status")
    passive.applyManagementReply(poll)
    passive.finishDiagnostics(try receipt([:], current: false, command: "status"))
    guard passive.management.checks == fresh else { fail("routine or stale status erased the latest report") }
    passive.finishDiagnostics(poll)
    guard passive.management.diagnosticReport == nil else { fail("explicit refresh kept a stale report") }
    passive.applyManagementReply(try receipt(["diagnostics": ["checks": [passed]]], command: "status"))
    guard passive.management.checks.map(\.ok) == [true] else { fail("nested passive report did not recover") }

    model.applyManagementReply(nested)
    let nameless: [String: Any] = ["name": "", "ok": false, "detail": "probe.current"]
    model.applyManagementReply(try receipt(["diagnostics": ["checks": [passed, nameless]]]))
    guard model.management.diagnosticReport == nil else { fail("malformed failing check was silently dropped") }
    model.applyManagementReply(nested)
    let broken = try receipt(["diagnostics": NSNull(), "checks": [passed]])
    model.applyManagementReply(broken)
    guard model.management.diagnosticReport == nil else { fail("malformed nested report fell back to stale checks") }
    var panelShown = false
    model.services.exportDiagnosticReply(broken) { _, _, finish in panelShown = true; finish(.cancelled) }
    guard !panelShown, let warning = model.services.feedback.notice, warning.tone == .warning,
          warning.text.key == "host.diagnostics.unreadable" else { fail("unreadable export did not explain the failure") }
    model.services.feedback.dismiss(warning.id)
    model.applyManagementReply(try receipt(["checks": []]))
    guard model.management.diagnosticReport == [] else { fail("valid empty diagnostics did not clear the warning") }
    var exported: Data?
    model.services.exportDiagnosticReply(flat) { data, _, finish in exported = data; finish(.cancelled) }
    guard let exported, let report = try JSONSerialization.jsonObject(with: exported) as? [String: Any],
          report["untouched"] as? Int == 42, (report["checks"] as? [[String: Any]])?.first?["ok"] as? Bool == false
    else { fail("flat diagnostic export lost raw Worker evidence") }
}

/// A Core with no game compiled in opens a genuine, separately built pack,
/// renders its declared native page, receives a real Worker action result, and quits.
struct DeclaredPackJourney {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        prepareNativeFixture()
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
        localization.language = .en
        var log: [String] = []
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        let library = TrainerPackLibrary(application: application) { log.append($0) }
        library.start()
        guard application.contexts.map(\.id) == ["reference_pack"],
              application.contexts[0].moduleVersion.hasPrefix("1.0.0-"),
              application.selectedGameID == "reference_pack",
              let context = application.context(id: "reference_pack") as? TrainerPackContext else {
            fail("Wrong packs opened: \(log)")
        }
        guard log.contains(where: { $0.hasPrefix("Game pack damaged refused:") && $0.contains("workbench.json") }),
              library.rows.contains(where: { $0.id == "second-copy" && $0.status == .refused(.init(key: "host.modules.refused.otherCopy")) }) else {
            fail("Unusable pack copies were not refused: \(log)")
        }

        let model = context.model
        // Before any native window is mounted, the declared Pack already
        // owns its pending sheet intent; this is the coordinator's hold.
        guard !model.hasPendingPagePresentation else { fail("the unopened Pack pinned its page") }
        model.shortcutSettingsPresented = true
        guard model.hasPendingPagePresentation else { fail("the unmounted shortcut sheet did not hold its page") }
        model.shortcutSettingsPresented = false
        model.management.profilesPresented = true
        guard model.hasPendingPagePresentation else { fail("the unmounted profile sheet did not hold its page") }
        model.management.profilesPresented = false
        model.management.diagnosticsPresented = true
        guard model.hasPendingPagePresentation else { fail("the unmounted diagnostics sheet did not hold its page") }
        model.management.diagnosticsPresented = false
        guard !model.hasPendingPagePresentation else { fail("retired presentations pinned their page") }
        // Selection starts two real requests for this offline pack. Neither
        // is a connection change, even while the Worker reserves input.
        let indicator = TrainerGameStatusIndicator(context: context)
        guard context.backendStatus.busy, context.backendStatus.interaction == .observation,
              indicator.state == .inactive, !model.hostActionsEnabled, !context.canTerminate else {
            fail("The first report changed the connection color or admitted an action")
        }
        var checkedQueue = false
        let startup = context.services.backendStatusTransitions.sink { _, status in
            guard status.busy, status.operation.key == "host.save.operation.applyPending" else { return }
            guard indicator.state == .inactive, !context.canTerminate else {
                fail("Checking an empty startup queue changed the connection color or allowed quit")
            }
            checkedQueue = true
        }
        // The signed legacy declaration was independently admitted, but
        // its retired tool has no management action or search result.
        let management = context.managementGroups(localization: localization).flatMap(\.actions)
        guard !management.contains(where: { $0.id == "file-transform" }),
              management.contains(where: { $0.id == "refreshStatus" }) else {
            fail("Retired file transform was presented or live management lost")
        }
        guard let catalog = context.resolvedWorkbenchSearch(localization: localization),
              !catalog.search("File Export", localization).contains(where: { $0.id.contains("file-transform") }) else {
            fail("Missing search catalog or retired file transform remains searchable")
        }
        for (id, section, terms) in [("maxHealth", "values", ["Max Health", "生命上限"]),
                                     ("gameSpeed", "common", ["Game Speed", "游戏速度"]),
                                     ("addGold", "rewards", ["Add Gold", "增加金币"])] {
            for term in terms {
                guard catalog.search(term, localization).contains(where: {
                    $0.id == "control." + id && $0.sectionID == section && $0.canNavigate
                }) else { fail("Missing bilingual search destination for " + term) }
            }
        }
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
            checkedQueue && shows(gold: "100", gifts: "0") && !context.session.currentStatus.busy
        }
        startup.cancel()
        // A user refresh uses the same command and interaction as startup.
        model.refreshFromHost()
        guard context.backendStatus.interaction == .observation, indicator.state == .busy else {
            fail("A manual refresh lost its busy color")
        }
        wait("manual refresh") { context.session.hasNothingPending && indicator.state == .inactive }
        wait("mounted non-card numeric inputs expose semantic accessibility names") {
            let nodes = nativeAccessibilityControls(host)
            return [
                ("trainer.speed.gameSpeed.field", localization.string("host.control.gameSpeed")),
                ("trainer.percent.luck.field", localization.string("referencePack.luck")),
                ("trainer.input.level", localization.string("referencePack.level")),
            ].allSatisfy { id, label in
                nodes.contains { $0.role == "AXTextField" && $0.identifier == id && $0.label == label }
            }
        }
        try verifyMultiplierLabelHelp(model, localization)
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
        try verifyDiagnosticReceipts(model, admitted: base)
        var payload = base.result!, report = payload[WorkbenchState.payloadKey] as! [String: Any]
        var fields = report["controls"] as! [String: [String: Any]]
        // A Worker refusal can leave the last speed visible. A press must
        // stop polling even if the text field still belongs to this owner.
        guard let entry = model.shortcuts.entries.first(where: { $0.action.rawValue == "increaseGameSpeed" }),
              let hold = model.held(entry), let generation = hold.owner(), hold.ready() else {
            fail("the initial speed reading did not admit a held shortcut")
        }
        var disabled = report, controls = fields
        controls["gameSpeed"]?["issue"] = ["key": "host.status.restartRequired"]
        disabled["controls"] = controls
        model.applyBackendPayload([WorkbenchState.payloadKey: disabled])
        guard !hold.ready(), hold.owner() == nil, model.controlGeneration("gameSpeed") == generation,
              model.number("gameSpeed") != nil else {
            fail("a refused speed control kept a hold alive or retired the field")
        }
        model.applyBackendPayload(payload)
        guard hold.ready(), hold.owner() == generation else { fail("a fresh speed press stayed disabled after recovery") }
        // Management offers shortcut settings. Which keys they hold is not news to it.
        let offered = context.managementSource(localization: localization)
        func track(_ read: () -> Void) -> () -> Bool {
            let told = Mutex(false)
            withObservationTracking(read) { told.withLock { $0 = true } }
            return { told.withLock { $0 } }
        }
        let keysChanged = track { _ = context.managementGroups(localization: localization) }
        let managementChanged = track {
            for action in offered.groups.flatMap(\.actions) where action.id == "shortcuts" {
                _ = offered.availability(of: action)
            }
        }
        let keys = model.shortcuts.store.chord(entry.action)
        guard model.setShortcut(entry.action.rawValue, chord: HotkeyChord(keyCode: 105, modifiers: 0, keyLabel: "F13")) == .applied,
              model.shortcuts.store.chord(entry.action) != keys else { fail("the shortcut kept its keys") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        guard keysChanged(), !managementChanged() else { fail("a shortcut's keys redrew the management actions") }
        model.resetShortcuts()
        // Keys that macOS refuses are a lasting problem, also while the shortcut sheet is closed.
        do {
            func refused() -> [TrainerCurrentIssue] { model.hostCurrentIssues.filter { $0.id == "host.shortcuts" } }
            let taken = HotkeyChord(keyCode: 105, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier
                                    | HotkeyChord.shiftModifier | HotkeyChord.commandModifier, keyLabel: "F13")
            GlobalHotkeys.selectGame(model.services.descriptor.id)
            defer { GlobalHotkeys.selectGame(model.services.descriptor.id) }
            let owner = GlobalHotkeys(gameID: model.services.descriptor.id) { _ in }
            guard owner.register([HotkeyBinding(actionID: "taken", chord: taken)]) == nil, refused().isEmpty,
                  model.setShortcut(entry.action.rawValue, chord: taken) == .applied,
                  refused().map(\.text) == [.init(key: "host.hotkeys.refusedKeys", arguments: [taken.displayText])] else {
                fail("a shortcut that macOS refused is not a current issue: \(refused())")
            }
            model.resetShortcuts()
            guard refused().isEmpty else { fail("free shortcuts stayed a current issue: \(refused())") }
        }

        // Assign from the actual Workbench badge, without entering its settings
        // sheet or triggering the game action while global keys are suspended.
        let shortcutBefore = model.shortcuts.store.payload()
        let beforeToggle = model.state?.controls["enabled"]?.value
        func badge(_ id: String) -> NativeAccessibilityControl? { control("trainer.shortcut.badge." + id) }
        func record(_ id: String) {
            let originalFrame = badge(id)?.frame
            press("trainer.shortcut.badge." + id)
            wait("the clicked shortcut records directly") {
                badge(id)?.text == localization.localized("host.hotkeys.pressNew")
            }
            guard !model.shortcutSettingsPresented, let originalFrame, let frame = badge(id)?.frame,
                  abs(frame.width - originalFrame.width) < 1 else { fail("recording opened settings or changed the badge width") }
        }
        func sendKey(_ keyCode: UInt16, _ characters: String = "", modifiers: NSEvent.ModifierFlags = [], to owner: NSWindow? = nil) {
            let target = owner ?? window
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            guard event.window === target else { fail("the test key has no actual target window") }
            NSApp.sendEvent(event)
        }
        wait("both editable badges and both speed shortcut owners") {
            ["enabled", "addGold", "decreaseGameSpeed", "increaseGameSpeed"].allSatisfy {
                badge($0)?.role == "AXButton" && badge($0)?.enabled == true && badge($0)?.text == model.shortcutText($0)
            }
        }
        guard badge("disableAll") == nil, !model.canAssignShortcut("disableAll") else { fail("the panic key is editable") }
        let enabledBefore = model.shortcutText("enabled"), addBefore = model.shortcutText("addGold")
        // Subscribe to the same per-action presentation stream as the actual
        // badges: clicking one recorder must not invalidate its siblings.
        let recording = model.inlineShortcutCapture
        var firstChanges: [Bool] = [], secondChanges: [Bool] = [], otherChanges: [Bool] = []
        let firstRecording = recording.recording(for: "enabled").sink { firstChanges.append($0) }
        let secondRecording = recording.recording(for: "addGold").sink { secondChanges.append($0) }
        let otherRecording = recording.recording(for: "increaseGameSpeed").sink { otherChanges.append($0) }
        record("enabled")
        sendKey(19, "2", modifiers: [.control, .option])
        wait("the two actual Workbench shortcut keys swap") {
            model.shortcutText("enabled") == addBefore && model.shortcutText("addGold") == enabledBefore
                && badge("enabled")?.text == addBefore && badge("addGold")?.text == enabledBefore
        }
        guard model.state?.controls["enabled"]?.value == beforeToggle, shows(gold: "100", gifts: "0"),
              context.session.hasNothingPending else { fail("assigning a shortcut performed a game action") }
        guard firstChanges == [false, true, false], secondChanges == [false], otherChanges == [false] else {
            fail("a badge assignment invalidated unrelated recording presentation")
        }
        record("enabled")
        record("addGold")
        sendKey(53)
        wait("the new target cancels without recording a chord") { badge("addGold")?.text == enabledBefore }
        guard firstChanges == [false, true, false, true, false], secondChanges == [false, true, false],
              otherChanges == [false] else { fail("changing or cancelling the target invalidated unrelated badges") }
        firstRecording.cancel(); secondRecording.cancel(); otherRecording.cancel()

        let decreaseBefore = model.shortcutText("decreaseGameSpeed")
        record("decreaseGameSpeed")
        sendKey(53)
        wait("Escape restores the speed badge") { badge("decreaseGameSpeed")?.text == decreaseBefore }
        guard model.shortcutText("decreaseGameSpeed") == decreaseBefore else { fail("Escape assigned a shortcut") }

        // Both events arrive before the queued assignment can run.
        let beforePending = model.shortcuts.store.chords
        record("decreaseGameSpeed")
        sendKey(105)
        guard recording.capturingActionID == "decreaseGameSpeed" else { fail("the chord did not queue its assignment") }
        sendKey(53)
        guard recording.capturingActionID == nil else { fail("Escape did not retire the pending assignment") }
        var pendingDrained = false
        DispatchQueue.main.async { pendingDrained = true }
        wait("Escape cancels a chord that has not yet been assigned") {
            pendingDrained && badge("decreaseGameSpeed")?.text == decreaseBefore
        }
        guard model.shortcuts.store.chords == beforePending else { fail("a queued chord survived Escape") }

        record("decreaseGameSpeed")
        sendKey(105)
        wait("the decrease-speed badge records its exact chord") { badge("decreaseGameSpeed")?.text == "F13" && model.shortcutText("decreaseGameSpeed") == "F13" }
        record("increaseGameSpeed")
        sendKey(107)
        wait("the increase-speed badge records independently") {
            badge("increaseGameSpeed")?.text == "F14" && model.shortcutText("increaseGameSpeed") == "F14"
                && model.shortcutText("decreaseGameSpeed") == "F13"
        }

        let current = model.shortcutText("addGold")
        record("addGold")
        sendKey(51, "\u{7F}", modifiers: [.control, .option])
        wait("the fixed panic chord is refused") {
            badge("addGold")?.text == current && model.services.feedback.notice?.text.key == "host.hotkeys.conflict"
        }
        guard model.shortcutText("addGold") == current, model.shortcutText("disableAll") == "⌃⌥⌫" else {
            fail("the badge reassigned a fixed shortcut")
        }
        let otherWindow = NSWindow(contentRect: NSRect(x: -14000, y: -14000, width: 300, height: 180),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        otherWindow.orderBack(nil)
        record("addGold")
        sendKey(113, to: otherWindow)
        wait("a key in another actual window cancels without assignment") { badge("addGold")?.text == current }
        guard model.shortcutText("addGold") == current else { fail("another window assigned the shortcut") }
        otherWindow.close()

        record("addGold")
        context.pageVisibilityChanged(false)
        sendKey(113)
        context.pageVisibilityChanged(true)
        wait("a retired page cannot capture a new shortcut") { badge("addGold")?.text == current }
        guard model.shortcutText("addGold") == current else { fail("a hidden page reassigned a shortcut") }
        guard model.shortcuts.applyProfile(shortcutBefore) == .applied else { fail("could not restore the shortcut fixture") }
        model.shortcutsChanged()
        model.services.feedback.clearNotice()

        fields["health"]?.removeValue(forKey: "value")
        report["controls"] = fields
        payload[WorkbenchState.payloadKey] = report
        func observation(_ payload: [String: Any]) -> BackendReply {
            var reply = BackendReply(requestID: UUID().uuidString, command: base.command,
                hostProtocolVersion: base.hostProtocolVersion, moduleProtocolVersion: base.moduleProtocolVersion,
                gameID: base.gameID, operation: base.operation, announceSuccess: false, success: true,
                projectedResult: payload, projectedState: nil, deferredBody: nil, failure: nil,
                targetScope: base.targetScope, hello: nil, save: nil, managementPayload: nil)
            reply.targetAccepted = base.targetAccepted
            reply.admittedObservation = base.admittedObservation
            return reply
        }
        let unobserved = observation(payload)
        let health = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let cards, _) = group { return cards }; return []
        }.first { $0.id == "health" }!
        // The established declaration accepts positive local grant metadata
        // only for editable metrics, not arbitrary controls or fake owners.
        let grant = WorkbenchState.PreEntry(token: UUID(), phase: .awaitingOwner)
        try WorkbenchState(connected: false, controls: [health.id: .init(preEntry: grant)])
            .check(for: model.workbench)
        for bad in [
            WorkbenchState(connected: false, controls: ["enabled": .init(preEntry: grant)]),
            WorkbenchState(connected: false, controls: [health.id: .init(value: .integer(1), preEntry: grant)]),
            WorkbenchState(connected: false, controls: [health.id: .init(inputEnabled: false, preEntry: grant)]),
            WorkbenchState(connected: false, controls: [health.id: .init(preEntry: .init(token: grant.token, phase: .eligibleOwner))]),
        ] {
            do { try bad.check(for: model.workbench); fail("invalid first-owner grant accepted") }
            catch is DecodingError {}
        }
        guard model.applyDecodedBackendReply(unobserved), model.reading(health) == nil, model.metricEditIssue(health) == nil else {
            fail("explicitly admitted offline value cannot be entered without a reading")
        }
        model.set(health, to: 75, generation: model.controlGeneration(health.id))
        wait("real durable unobserved offline value receipt") { model.number(health.id) == 75 && context.session.hasNothingPending }
        guard model.pendingMetricTarget(health.id) == nil, !model.connected,
              model.services.feedback.notice?.text.key == "host.backend.notice.deferred",
              model.services.feedback.notice?.tone == .information else {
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
        guard model.state?.controls["gameSpeed"]?.value?.number == 1.1,
              speedSound == .deferred, speedStep == false,
              model.services.feedback.notice?.text.key == "host.backend.notice.deferred",
              model.services.feedback.notice?.tone == .information else {
            fail("A saved speed intent was not kept separate from a confirmed held step")
        }

        // A missing coefficient from the same speed control is not a new
        // editing owner. Retain the actual native field and uncommitted input.
        let sink = context.services.logSink
        func valueWrites() throws -> Int {
            sink.flush()
            return try String(contentsOf: sink.currentLogURL(), encoding: .utf8).split(separator: "\n")
                .filter { $0.contains(" HOST request set_value ·") }.count
        }
        let beforeDraft = try valueWrites()
        var speedPayload: [String: Any]?
        context.session.send(commandName: "status", connected: false, operation: "host.refreshStatus",
                             announceSuccess: false, reply: { speedPayload = $0.result })
        let fieldID = "trainer.speed.gameSpeed.field"
        wait("editable declared speed") {
            speedPayload != nil && context.session.hasNothingPending && field(fieldID, in: host)?.isEnabled == true
        }
        let original = speedPayload!, owner = model.controlGeneration("gameSpeed")
        let speedField = field(fieldID, in: host)!
        speedField.scrollToVisible(speedField.bounds)
        guard window.makeFirstResponder(speedField), let editor = speedField.currentEditor() as? NSTextView else {
            fail("Speed field did not begin native editing")
        }
        editor.selectAll(nil)
        editor.insertText("0137", replacementRange: editor.selectedRange())
        func observeSpeed(_ update: [String: Any]) {
            model.applyBackendPayload(update)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        var missing = original, speedReport = original[WorkbenchState.payloadKey] as! [String: Any]
        var speedFields = speedReport["controls"] as! [String: [String: Any]]
        speedFields["gameSpeed"]?.removeValue(forKey: "value")
        speedReport["controls"] = speedFields
        missing[WorkbenchState.payloadKey] = speedReport
        for update in [missing, original] {
            observeSpeed(update)
            guard model.controlGeneration("gameSpeed") == owner, speedField === field(fieldID, in: host),
                  editor === speedField.currentEditor(), editor.string == "0137", context.session.hasNothingPending else {
                fail("A transient missing coefficient lost the focused speed draft or submitted it")
            }
        }
        var newer = missing, newerReport = speedReport, newerFields = speedFields
        newerFields["gameSpeed"]?["value"] = 1.25
        newerReport["controls"] = newerFields
        newer[WorkbenchState.payloadKey] = newerReport
        observeSpeed(newer)
        guard editor === speedField.currentEditor(), editor.string == "0137" else {
            fail("A newer same-owner speed replaced an active draft")
        }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        wait("Escape returns to the latest speed") {
            speedField.currentEditor() == nil && speedField.stringValue == "125"
        }
        guard window.makeFirstResponder(speedField) else { fail("Cannot refocus the speed field") }
        observeSpeed(original)
        guard window.makeFirstResponder(nil) else { fail("Cannot end an unchanged speed edit") }
        wait("unchanged blur returns to the latest speed") { speedField.stringValue == "110" }
        for cancel in [false, true] {
            guard window.makeFirstResponder(speedField), let gapEditor = speedField.currentEditor() as? NSTextView else {
                fail("Cannot start a suspended speed edit")
            }
            gapEditor.selectAll(nil)
            gapEditor.insertText("0137", replacementRange: gapEditor.selectedRange())
            observeSpeed(missing)
            if cancel { gapEditor.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
            else if !window.makeFirstResponder(nil) { fail("Could not end a suspended speed edit") }
            wait("ending an edit during a reading gap shows the unavailable state") {
                speedField.currentEditor() == nil && speedField.stringValue.isEmpty && !speedField.isEnabled
            }
            observeSpeed(original)
        }
        guard speedField.stringValue == "110", window.makeFirstResponder(speedField),
              let nextEditor = speedField.currentEditor() as? NSTextView else {
            fail("A suspended speed edit did not yield to the next coefficient")
        }
        nextEditor.selectAll(nil)
        nextEditor.insertText("0151", replacementRange: nextEditor.selectedRange())
        speedFields["gameSpeed"] = nil
        speedReport["controls"] = speedFields
        missing[WorkbenchState.payloadKey] = speedReport
        observeSpeed(missing)
        observeSpeed(original)
        guard model.controlGeneration("gameSpeed") != owner, field(fieldID, in: host)?.stringValue == "110",
              context.session.hasNothingPending, try valueWrites() == beforeDraft else {
            fail("An unavailable or replacement speed owner received an old draft")
        }

        // Health can change several times during a native edit. Cancelling or
        // leaving an untouched value should show the latest report immediately.
        let amount = field("Health.current", in: host)!
        func reportHealth(_ value: Int?, gifts: Int = 0) {
            var update = original, report = original[WorkbenchState.payloadKey] as! [String: Any]
            var controls = report["controls"] as! [String: [String: Any]]
            controls["health"]?["value"] = value
            controls["gifts"]?["value"] = gifts
            report["controls"] = controls
            update[WorkbenchState.payloadKey] = report
            guard model.applyDecodedBackendReply(observation(update)) else { fail("Health observation was not admitted") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        func editHealth(_ value: String) -> NSTextView {
            amount.scrollToVisible(amount.bounds)
            guard window.makeFirstResponder(amount), let editor = amount.currentEditor() as? NSTextView else {
                fail("Could not edit the declared health metric")
            }
            editor.selectAll(nil)
            editor.insertText(value, replacementRange: editor.selectedRange())
            return editor
        }
        // Idle readings are binding defaults. Keep the actual native field
        // and its previous reading when focus and a refresh race in one turn.
        for value in [67, 68] {
            reportHealth(value)
            guard field("Health.current", in: host) === amount, amount.stringValue == String(value) else {
                fail("A live reading replaced its editor or remained one report behind")
            }
        }
        let immediate = editHealth("81")
        reportHealth(69)
        guard amount.currentEditor() === immediate, immediate.string == "81" else { fail("The first refresh stole focus") }
        immediate.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        wait("Escape catches the first refreshed reading") { amount.currentEditor() == nil && amount.stringValue == "69" }
        let healthEditor = editHealth("77")
        reportHealth(71)
        reportHealth(72)
        guard amount.currentEditor() === healthEditor, healthEditor.string == "77" else { fail("Health refresh stole the draft") }
        healthEditor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        wait("cancelled health shows the last report") { amount.currentEditor() == nil && amount.stringValue == "72" }
        guard window.makeFirstResponder(amount) else { fail("Could not refocus health") }
        reportHealth(73)
        guard window.makeFirstResponder(nil) else { fail("Could not blur health") }
        wait("unchanged health catches up to the last report") { amount.stringValue == "73" }
        let oldOwner = model.controlGeneration("health")
        _ = editHealth("88")
        reportHealth(nil)
        guard model.controlGeneration("health") != oldOwner, amount.currentEditor() == nil, amount.isEnabled else {
            fail("A draft started on a reading crossed into pre-entry")
        }
        let earlyOwner = model.controlGeneration("health")
        let early = editHealth("99")
        reportHealth(nil, gifts: 1)
        reportHealth(74)
        guard model.controlGeneration("health") == earlyOwner, amount.currentEditor() === early, early.string == "99" else {
            fail("An unrelated refresh or first reading ended a pre-entry health draft")
        }
        early.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        wait("health catches up after a transient gap") { amount.currentEditor() == nil && amount.stringValue == "74" }
        _ = editHealth("invalid")
        reportHealth(76)
        guard window.makeFirstResponder(nil) else { fail("Could not finish an invalid health draft") }
        wait("rejected health retains its validation cue") { amount.stringValue == "invalid" && amount.toolTip != nil }
        reportHealth(75)
        guard amount.stringValue == "75", context.session.hasNothingPending, try valueWrites() == beforeDraft else {
            fail("Cancelling, leaving or rejecting a draft submitted health")
        }
        // Settings, actions and saves reserve the Worker, but none of them
        // changes the connection. Check every status this real Worker causes.
        func keepsSidebarSteady(_ work: String, _ request: () -> Void, until settled: @escaping () -> Bool) {
            var reserved = 0, settledSignals = 0, redraws = 0
            // The end of earlier work is announced on a later turn of the main queue.
            var drained = false
            DispatchQueue.main.async { DispatchQueue.main.async { drained = true } }
            wait("earlier announcements") { drained }
            let signals = context.lifecycleChanges.sink { settledSignals += 1 }
            let drawn = context.objectWillChange.sink { redraws += 1 }
            defer { signals.cancel(); drawn.cancel() }
            // The sections and the issues below them. The work may show a toast.
            let issuesDrawn = Mutex(false)
            withObservationTracking {
                _ = TrainerHostSidebarSectionStack(feedback: context.feedback, diagnostics: context.services.diagnostics) { EmptyView() }.body
            } onChange: { issuesDrawn.withLock { $0 = true } }
            let observer = context.session.observeStatus { _, status in
                guard status.busy else { return }
                reserved += 1
                let card = context.connectionStatusCard(onLaunch: nil)
                guard indicator.state == .inactive else { fail("\(work) changed the connection color") }
                guard card.refreshEnabled else { fail("\(work) dimmed the sidebar") }
                guard !context.canTerminate else { fail("\(work) allowed quit before its receipt") }
            }
            request()
            wait(work) { settled() && context.session.hasNothingPending }
            context.session.removeStatusObserver(observer)
            drained = false
            DispatchQueue.main.async { DispatchQueue.main.async { drained = true } }
            wait("the announcements of " + work) { drained }
            guard reserved > 0, settledSignals > 0 else { fail("\(work) never reached the Worker or the Host") }
            guard redraws == 0, !issuesDrawn.withLock({ $0 }) else { fail("\(work) redrew the sidebar \(redraws) times, or its issues") }
        }
        func enabled() -> BackendValue? { model.state?.controls["enabled"]?.value }
        keepsSidebarSteady("the Worker's switch receipt", { press("trainer.toggle.enabled") }) { enabled() == .bool(true) }
        guard model.services.feedback.notice?.text.key == "host.backend.notice.deferred",
              model.services.feedback.notice?.tone == .information else { fail("A saved toggle was presented as a native effect") }
        var toggleSound: TrainerHotkeyFeedback?
        keepsSidebarSteady("the same offline toggle by shortcut", { model.performShortcut("enabled", play: { toggleSound = $0 }) }) {
            toggleSound != nil
        }
        guard toggleSound == .deferred, enabled() == .bool(false),
              model.services.feedback.notice?.text.key == "host.backend.notice.deferred",
              model.services.feedback.notice?.tone == .information else { fail("Mouse and keyboard disagreed on a deferred toggle") }
        let switchRow = model.workbench.rows.first { $0.id == "enabled" }!
        keepsSidebarSteady("queued switches", {
            for _ in 0..<3 { model.toggle(switchRow, generation: model.controlGeneration(switchRow.id)) }
        }) { enabled() == .bool(true) }
        keepsSidebarSteady("the Worker's action receipt and readback", { press("trainer.action.addGold") }) {
            shows(gold: "125", gifts: "1")
        }
        guard model.services.feedback.notice?.text.key == "referencePack.addGold.receipt",
              model.services.feedback.notice?.tone == .success else { fail("Specific action receipt was overwritten") }
        keepsSidebarSteady("the save inventory", { context.saveManager.refresh() }) { !context.saveManager.busy }

        // The player's own refresh waits behind a setting. It is shown from
        // the click, sent once and never lost. That also holds when the game
        // became readable meanwhile, so that the read cannot be queued yet.
        for readable in [false, true] {
            var sent: [String] = [], gaps: [String] = []
            let requests = context.services.backendStatusTransitions.sink { previous, status in
                if status.busy, !previous.busy || previous.operation != status.operation { sent.append(status.operation.key) }
            }
            let before = enabled()
            model.toggle(switchRow, generation: model.controlGeneration(switchRow.id))
            if readable { model.following.runtimeReadiness = .readyToRead }
            context.connectionStatusCard(onLaunch: nil).onRefresh()
            guard indicator.state == .busy, !context.connectionStatusCard(onLaunch: nil).refreshEnabled else {
                fail("A refresh behind a setting was not shown or could be sent twice (readable: \(readable))")
            }
            guard (model.waitingConnectionActivity != nil) == readable else { fail("The refresh did not wait as this case needs") }
            let shown = context.session.observeStatus { previous, status in
                let answered = sent.last == "host.refreshStatus" && !status.busy
                if !answered, indicator.state != .busy { gaps.append(status.operation.key) }
            }
            wait("the refresh behind a setting") {
                context.session.hasNothingPending && model.waitingConnectionActivity == nil
                    && indicator.state == .inactive && enabled() != before
            }
            context.session.removeStatusObserver(shown)
            requests.cancel()
            guard gaps.isEmpty else { fail("The refresh lost its activity before its answer: \(gaps)") }
            guard sent == [switchRow.title, "host.refreshStatus"] else { fail("The queued refresh was lost or reordered: \(sent)") }
            guard model.following.runtimeReadiness == nil, context.connectionStatusCard(onLaunch: nil).refreshEnabled else {
                fail("The sidebar stayed held after the refresh")
            }
        }
        keepsSidebarSteady("the next switch", { press("trainer.toggle.enabled") }) { enabled() == .bool(false) }
        // A setting leaves a field that is being edited, and the page around
        // it, as they are. Search finds the same destinations too.
        do {
            let gold = field("Gold", in: host)!
            gold.scrollToVisible(gold.bounds)
            guard window.makeFirstResponder(gold), let draft = gold.currentEditor() as? NSTextView,
                  let viewport = gold.enclosingScrollView else { fail("Could not edit gold beside a setting") }
            draft.insertText("73", replacementRange: NSRange(location: 0, length: draft.string.utf16.count))
            let caret = NSRange(location: 1, length: 0)
            draft.setSelectedRange(caret)
            let place = gold.convert(gold.bounds, to: nil), offset = viewport.contentView.bounds
            @MainActor final class Search { var changed = false }
            let search = Search()
            withObservationTracking {
                _ = catalog.search("Game Speed", localization)
            } onChange: {
                MainActor.assumeIsolated { search.changed = true }
            }
            keepsSidebarSteady("a switch beside an edit", {
                model.toggle(switchRow, generation: model.controlGeneration(switchRow.id))
            }) { enabled() == .bool(true) }
            guard field("Gold", in: host) === gold, gold.currentEditor() === draft, draft.string == "73", draft.selectedRange() == caret,
                  gold.convert(gold.bounds, to: nil) == place, viewport.contentView.bounds == offset else {
                fail("A setting replaced or moved a field that was being edited")
            }
            guard !search.changed else { fail("A setting made the search find its destinations again") }
            draft.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("the cancelled draft beside a setting") { gold.currentEditor() == nil && shows(gold: "125", gifts: "1") }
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
        var actionSound: TrainerHotkeyFeedback?
        model.performShortcut("addGold", play: { actionSound = $0 })
        wait("the same action by shortcut") { actionSound != nil && shows(gold: "150", gifts: "2") && context.session.hasNothingPending }
        guard actionSound == .completed, model.services.feedback.notice?.text.key == "referencePack.addGold.receipt",
              model.services.feedback.notice?.tone == .success else { fail("Mouse and keyboard disagreed on a verified action") }
        wait("the declared power metric is mounted") {
            field("trainer.metric.power", in: host)?.isEnabled == true
        }
        let power = field("trainer.metric.power", in: host)!
        // Store a real fractional value through this Pack's command, then edit
        // the actual native field. Idle presentation may be rounded, but that
        // rounded text must not replace the edit's exact starting value.
        let exactPower = 1.8499999
        context.session.send(commandName: "set_value", connected: false,
                             params: ["field": "power", "value": exactPower], operation: "precision fixture")
        wait("the exact power reading") {
            model.number("power") == exactPower && power.stringValue == "184.99999" && context.session.hasNothingPending
        }
        guard showsEveryDigit(power, showing: "185") else { fail("The rounded power reading was not drawn") }
        let beforePrecision = try valueWrites()
        power.scrollToVisible(power.bounds)
        guard window.makeFirstResponder(power), let unchanged = power.currentEditor() as? NSTextView,
              unchanged.string == "184.99999", window.makeFirstResponder(nil) else {
            fail("Focus lost the exact decimal reading")
        }
        guard try valueWrites() == beforePrecision else { fail("An unchanged exact draft submitted a value") }
        guard window.makeFirstResponder(power), let exact = power.currentEditor() as? NSTextView else {
            fail("Could not reopen the exact power field")
        }
        exact.insertText("185", replacementRange: NSRange(location: 0, length: exact.string.utf16.count))
        guard window.makeFirstResponder(nil) else { fail("Could not commit the explicit rounded target") }
        wait("explicitly entering the displayed value sends a real change") {
            model.number("power") == 1.85 && power.stringValue == "185" && context.session.hasNothingPending
        }
        guard try valueWrites() == beforePrecision + 1 else { fail("The explicit decimal change did not send exactly once") }
        power.scrollToVisible(power.bounds)
        guard window.makeFirstResponder(power), let editing = power.currentEditor() as? NSTextView else {
            fail("Could not edit the declared power metric")
        }
        editing.insertText("200", replacementRange: NSRange(location: 0, length: editing.string.utf16.count))
        guard window.makeFirstResponder(nil) else { fail("Could not commit the declared power metric") }
        wait("the actual nondefault power receipt and native field") {
            model.number("power") == 2 && power.stringValue == "200" && power.currentEditor() == nil
                && context.session.hasNothingPending
        }
        let beforeReset = try valueWrites()
        let title = localization.string("referencePack.power")
        let resetLabel = localization.string("host.control.reset")
        guard resetLabel == "Reset" else { fail("Declared reset label did not resolve") }
        selectSecondaryMetricReset(in: host, title: title, resetLabel: resetLabel)
        wait("the actual secondary reset receipt") {
            model.number("power") == 1 && power.stringValue == "100" && context.session.hasNothingPending
        }
        guard try valueWrites() == beforeReset + 1 else { fail("Secondary reset did not send exactly one value command") }

        // A successful transport and a localized positive action notice
        // cannot vouch for a contradictory typed value receipt. Exercise the
        // same Host send path with an actual Reference Worker report.
        model.send("add_gold", params: ["amount": 25, "expectedGold": 150], operation: "receipt fixture",
                   receiptExpectation: .value("gold", expected: .integer(999)))
        wait("the contradictory value receipt and its real action report") {
            shows(gold: "175", gifts: "3") && context.session.hasNothingPending
        }
        guard model.state?.notice?.text.key == "referencePack.addGold.receipt",
              model.services.feedback.notice?.text.key == "host.backend.notice.unconfirmed",
              model.services.feedback.notice?.tone == .warning else { fail("A positive business notice masked a contradictory value receipt") }

        try verifyEditorLines(model, localization)
        try verifyMetricHelp(model, localization)
        try verifyUnsupportedGame(model, localization)
        verifyUnselectedEditor(model, localization)
        verifyMetricCardGeometryAndLocks(localization)
        record("enabled")
        let retiringChord = model.shortcutText("enabled")
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true && !context.session.isStarted }
        guard model.inlineShortcutCapture.capturingActionID == nil, !model.canAssignShortcut("enabled"),
              model.shortcutText("enabled") == retiringChord else { fail("a retiring Pack kept its shortcut recording") }
        window.contentView = nil
        window.close()
        context.release(localization)
        print("declared_pack_journey_ok")
    }
}
