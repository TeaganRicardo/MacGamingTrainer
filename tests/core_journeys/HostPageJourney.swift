import AppKit
import SwiftUI

private protocol PageProbeID { static var id: String { get } }
private enum AlphaPageProbe: PageProbeID { static let id = "alpha_ui_fixture" }
private enum BetaPageProbe: PageProbeID { static let id = "beta_ui_fixture" }

// A changing capacity annotation must not exchange the native numeric editor.
@MainActor
private func verifyCounterCapacityTransition() {
    final class Values: ObservableObject {
        @Published var capacity: Int?
        @Published var width: CGFloat = 280
        @Published var draft = "100"
        var commits = 0
    }
    struct Panel: View {
        @ObservedObject var values: Values
        @State private var focus: Int?
        var body: some View {
            TrainerCounterMetricCard(
                title: "Fixture Count", icon: .gauge, tint: TrainerTheme.standard.accent,
                text: $values.draft, focus: $focus, focusValue: 0,
                accessory: .readOnly(detail: nil), detail: "Fixture detail", capacity: values.capacity,
                onCommit: { values.commits += 1; return $0.text }, editable: true
            )
            .frame(width: values.width)
        }
    }
    let values = Values()
    let strings = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(values: values).environmentObject(strings).trainerTheme(.standard))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 360, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.identifier?.rawValue == "Fixture Count" { return field }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }
    // The previous capacity presentation was a stat card. Measure that
    // mounted field at the same proposed widths instead of assuming that an
    // NSTextField's bounds are identical to its SwiftUI wrapper's frame.
    func referenceWidth(capacity: Int, width: CGFloat) -> CGFloat {
        let reference = NSHostingView(rootView: TrainerStatMetricCard(
            title: "Fixture Count", icon: .gauge, tint: TrainerTheme.standard.accent,
            text: .constant("007"), focus: .constant(nil), focusValue: 0,
            unit: .capacity(capacity), supported: true, available: true, editable: true,
            accessory: .readOnly(detail: nil)
        ).frame(width: width).environmentObject(strings).trainerTheme(.standard))
        let referenceWindow = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 360, height: 200),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        referenceWindow.isReleasedWhenClosed = false
        referenceWindow.contentView = reference
        referenceWindow.orderBack(nil)
        defer { referenceWindow.contentView = nil; referenceWindow.close() }
        waitWindow(reference, message: "reference capacity field at \(width)pt") {
            (field(in: reference)?.bounds.width ?? 0) > 0
        }
        pump()
        guard let measured = field(in: reference), measured.bounds.width > 0 else { fail("missing reference capacity field") }
        return measured.bounds.width
    }
    let referenceWidths = [400: referenceWidth(capacity: 400, width: 280),
                           123456789: referenceWidth(capacity: 123456789, width: 176)]
    waitWindow(host, message: "the count has its original annotation") {
        field(in: host) != nil && hasAXText("Fixture detail", in: host)
    }
    guard let original = field(in: host), window.makeFirstResponder(original),
          let editor = original.currentEditor() as? NSTextView else { fail("missing count editor") }
    editor.selectAll(nil)
    editor.insertText("007", replacementRange: editor.selectedRange())
    waitWindow(host, message: "count draft") { values.draft == "007" }
    let caret = editor.selectedRange()
    for (capacity, width) in [(400, CGFloat(280)), (123456789, 176), (nil, 280)] as [(Int?, CGFloat)] {
        values.width = width
        values.capacity = capacity
        let annotation = capacity.map { "/ \($0)" } ?? "Fixture detail"
        waitWindow(host, message: "the count annotation \(annotation) at \(width)pt") {
            hasAXText(annotation, in: host)
        }
        pump()
        check(field(in: host) === original && original.currentEditor() === editor && window.firstResponder === editor
              && editor.string == "007" && editor.selectedRange() == caret && values.draft == "007" && values.commits == 0,
              "the count annotation \(annotation) replaced the editor, changed its draft or submitted it")
        if let capacity, let expected = referenceWidths[capacity] {
            let measured = original.bounds.width
            check(measured > 0 && abs(measured - expected) <= 2,
                  "capacity field at \(width)pt measured \(measured)pt, previous presentation \(expected)pt")
        }
    }
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    waitWindow(host, message: "cancel count edit") { original.currentEditor() == nil }
    check(values.commits == 0, "an annotation change completed the count edit")
}

@MainActor
private func verifyShortcutColumns() {
    prepareNativeFixture()
    // Percentage rows display the paired action's shortcut. A plain action
    // in the same group participates in the same column, even after a swap.
    func rate(_ id: String, bound: Bool) -> String {
        #"""
        {"kind":"percent","id":"\#(id)","title":"host.section.values","icon":"gift",
         "action":{"command":"set_rate","valueParam":"value"},
         "percent":{"minimum":0,"maximum":100,"factor":false,"reset":null,"meaning":"absoluteProbability"},
         "pairedAction":{"id":"apply_\#(id)","button":"host.refresh","action":{"command":"apply"},"shortcut":\#(bound)}}
        """#
    }
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"common","title":"host.section.common","icon":"chart","groups":[
       {"kind":"rows","rows":[\#(rate("first", bound: true)),\#(rate("second", bound: false)),
         {"kind":"action","id":"plain","title":"host.section.management","icon":"gift",
          "shortcut":true,"button":"host.refresh","action":{"command":"apply"}}]},
       {"kind":"rows","rows":[\#(rate("empty", bound: false))]}
     ]}]}
    """#
    let services = TrainerModuleServices(descriptor: LifecycleStubModule.descriptor, session: .unavailableFixture(),
        logSink: TrainerLogSink(gameID: "fixture", homeDirectory: FileManager.default.temporaryDirectory),
        targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0))
    let model = TrainerPackModel(workbench: try! JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
                                commands: try! TrainerCommandAdmissionTable(packCommands: []), services: services)
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: TrainerTheme.standard.contentMinWidth, height: 360),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: TrainerPackView(model: model).trainerTheme(.standard).environmentObject(localization))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func field(_ name: String, in view: NSView) -> NSTextField? {
        if let input = view as? NSTextField, input.identifier?.rawValue == "trainer.percent.\(name).field" { return input }
        return view.subviews.lazy.compactMap { field(name, in: $0) }.first
    }
    waitWindow(host, message: "mounted shortcut groups") { field("empty", in: host) != nil }
    let first = field("first", in: host)!, second = field("second", in: host)!, empty = field("empty", in: host)!
    func x(_ input: NSTextField) -> CGFloat { input.convert(input.bounds, to: host).minX }
    let initial = x(first), noKeys = x(empty)
    check(x(second) == initial && noKeys > initial, "a missing shortcut did not follow its group")
    let wide = HotkeyChord(keyCode: 49, modifiers: HotkeyChord.supportedModifierMask, keyLabel: "Space")
    for action in ["apply_first", "plain"] {
        if action == "plain" { localization.language = .zhCN }
        check(model.setShortcut(action, chord: wide) == .applied, "could not assign wide shortcut")
        waitWindow(host, message: "wide shortcut on \(action) aligns its group") {
            let controls = nativeAccessibilityControls(host)
            guard let label = controls.first(where: { $0.text == wide.displayText }) else { return false }
            let row = window.convertToScreen(first.convert(first.bounds, to: nil))
            let inFirstRow = (row.minY...row.maxY).contains(label.frame.midY)
            return inFirstRow == (action == "apply_first") && x(first) < initial && x(second) == x(first) && x(empty) == noKeys
        }
    }
    model.resetShortcuts()
    waitWindow(host, message: "shortcut column shrinks on reset") { x(first) == initial && x(second) == initial }
}

@MainActor
private func verifyLocalizedNumberRejection() {
    final class Values: ObservableObject {
        @Published var draft = "100"
        @Published var unavailable = false
        var attempts: [String] = []
        var accepted: [Double] = []
    }
    // Like a raw metric, this field has no localized title or placeholder
    // that would otherwise force its native view to refresh.
    struct FixedMetric: View {
        @State private var draft = "1"
        let names: TrainerLocalizationStore
        var body: some View {
            TrainerTextField(title: "—", text: $draft, onCommit: { edit in
                let bounds = 0...10
                guard let value = TrainerCountField.integer(edit.text, bounds: bounds) else {
                    return edit.rejected(TrainerCountField.rejection(bounds), localization: names)
                }
                return String(value)
            })
        }
    }
    struct Panel: View {
        @ObservedObject var values: Values
        @EnvironmentObject var names: TrainerLocalizationStore
        let percent: GamePackWorkbench.Percent
        var body: some View {
            VStack {
                FixedMetric(names: names).trainerLocalizedFields(names)
                TrainerNumberField(numeric: .percent(percent.field), text: $values.draft, placeholder: "100",
                                   enabled: !values.unavailable, onCommit: { edit in
                    values.attempts.append(edit.text)
                    return edit.finished(showing: "100", localization: names, parse: percent.parse) {
                        values.accepted.append($0)
                    }
                })
                .environment(\.trainerUnavailableFieldHelp, values.unavailable ? names.string("host.readback.unavailable") : nil)
            }
        }
    }
    let declaration = Data(#"{"minimum":10,"maximum":500,"factor":true}"#.utf8)
    let percent = try! JSONDecoder().decode(GamePackWorkbench.Percent.self, from: declaration)
    let values = Values(), names = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(values: values, percent: percent).environmentObject(names))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 240, height: 100),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func number(_ title: String, in view: NSView) -> TrainerTextField.Field? {
        if let field = view as? TrainerTextField.Field, field.placeholderString == title { return field }
        return view.subviews.lazy.compactMap { number(title, in: $0) }.first
    }
    waitWindow(host, message: "mounted numeric editors") { number("100", in: host) != nil && number("—", in: host) != nil }
    let field = number("100", in: host)!, metric = number("—", in: host)!
    func enter(_ text: String, in field: NSTextField) -> NSTextView {
        guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
            fail("could not focus numeric editor")
        }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        return editor
    }
    let correction = TrainerTextToken(key: "host.percent.legacyFactor", arguments: ["200"])
    let english = names.string(correction)
    let countRange = TrainerCountField.rejection(0...10)
    enter("11", in: metric).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    enter("２ｘ", in: field).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    waitWindow(host, message: "full-width factor rejected with a percent correction") {
        field.presentation == .invalid && field.toolTip == english && english.contains("200%")
            && metric.toolTip == names.string(countRange)
    }
    names.language = .zhCN
    let chinese = names.string(correction)
    waitWindow(host, message: "rejection follows the current language") {
        field.toolTip == chinese && chinese != english && chinese.contains("200%")
            && metric.toolTip == names.string(countRange)
    }
    values.unavailable = true
    waitWindow(host, message: "unavailable reason supersedes earlier validation") {
        !field.isEnabled && field.toolTip == names.string("host.readback.unavailable")
    }
    let replacement = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    host.rootView = Panel(values: values, percent: percent).environmentObject(replacement)
    waitWindow(host, message: "the unavailable reason follows the new localization store") {
        !field.isEnabled && field.toolTip == replacement.string("host.readback.unavailable")
    }
    values.unavailable = false
    waitWindow(host, message: "re-enabling restores the localized correction") {
        field.isEnabled && field.presentation == .invalid && field.toolTip == english && field.stringValue == "２ｘ"
    }
    let editor = enter("５６", in: field)
    replacement.language = .zhCN
    waitWindow(host, message: "language changes preserve the active draft") {
        field.toolTip == chinese && field.currentEditor() === editor && editor.string == "５６"
    }
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    check(field.toolTip == chinese && values.draft == "２ｘ" && values.attempts == ["２ｘ"] && values.accepted.isEmpty,
          "Escape restores the same error in the new language without replaying validation")
    enter("２００％", in: field).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    waitWindow(host, message: "valid correction clears feedback and completes once") {
        field.toolTip == nil && values.draft == "100" && values.accepted == [2] && values.attempts == ["２ｘ", "２００％"]
    }
    values.unavailable = true
    waitWindow(host, message: "a valid value still explains why editing is unavailable") {
        field.toolTip == replacement.string("host.readback.unavailable")
    }
    values.unavailable = false
    waitWindow(host, message: "re-enabling the valid field leaves old errors cleared") {
        field.isEnabled && field.toolTip == nil && field.stringValue == "100" && values.accepted == [2]
    }
}

@MainActor
private func verifyMetricReflow() {
    final class Values: ObservableObject {
        @Published var pointSize: CGFloat = 14
        @Published var width: CGFloat = 400
        @Published var count = 3
    }
    struct Panel: View {
        @ObservedObject var values: Values
        var body: some View {
            TrainerMetricGrid() {
                ForEach(0..<values.count, id: \.self) { index in
                    TrainerTextField(title: "Value", text: .constant("100"), accessibilityIdentifier: "cell.\(index)",
                                     font: .systemFont(ofSize: index == 0 ? values.pointSize : 14))
                }
            }
            .frame(width: values.width)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    let values = Values(), window = NSWindow(
        contentRect: NSRect(x: -12000, y: -12000, width: 680, height: 300), styleMask: [.titled],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: Panel(values: values))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func field(_ index: Int, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.identifier?.rawValue == "cell.\(index)" { return field }
        return view.subviews.lazy.compactMap { field(index, in: $0) }.first
    }
    waitWindow(host, message: "mounted three metric fields") { field(2, in: host) != nil }
    let first = field(0, in: host)!, second = field(1, in: host)!, third = field(2, in: host)!
    func rect(_ field: NSTextField) -> NSRect { field.convert(field.bounds, to: host) }
    let initial = rect(first)
    check(initial.width == 194 && rect(third).minY == initial.maxY + 12, "initial grid spacing")
    guard window.makeFirstResponder(second), let editor = second.currentEditor() as? NSTextView else {
        fail("could not begin grid edit")
    }
    editor.selectAll(nil)
    editor.insertText("007", replacementRange: editor.selectedRange())
    values.pointSize = 30
    waitWindow(host, message: "a taller first field pushed the next row down at constant width") {
        let grown = rect(first)
        return grown.height > initial.height && grown.height == first.intrinsicContentSize.height
            && rect(third).minY == grown.maxY + 12
    }
    values.width = 624
    values.count = 4
    waitWindow(host, message: "a wider grid adds a column and keeps a partial final row") {
        guard let fourth = field(3, in: host) else { return false }
        return rect(first).width == 200 && rect(third).minX == rect(first).minX + 424
            && rect(fourth).minY == rect(first).maxY + 12
    }
    values.width = 400
    values.pointSize = 14
    values.count = 3
    waitWindow(host, message: "shrunken fields released the old row height") {
        rect(first).height == initial.height && rect(first).width == 194 && rect(third).minY == initial.maxY + 12
    }
    check(second.currentEditor() === editor && editor.string == "007", "grid reflow recycled a live native draft")
}

/// A collapsed section shows one row, however many cards the width fits there.
/// Neither resizing nor expanding replaces a card or loses what is typed in it.
@MainActor
private func verifyCollapsedMetrics() {
    final class Values: ObservableObject {
        @Published var width: CGFloat = 760
        @Published var expanded = false
        @Published var tallerCard: Int?
        @Published var drafts: [Int: String] = [:]
        var lockHits: Set<Int> = []
        var commits = 0
    }
    struct Card: Identifiable { let id: Int }
    struct Bounds: NSViewRepresentable {
        let id: String
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = .init(id)
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }
    struct Panel: View {
        @ObservedObject var values: Values
        @State private var focus: Int?
        var body: some View {
            TrainerMetricCards((0..<11).map(Card.init), isExpanded: values.expanded) { card in
                let id = card.id
                TrainerStatMetricCard(
                    title: "Value", icon: .gauge,
                    text: Binding(get: { values.drafts[id] ?? "100" }, set: { values.drafts[id] = $0 }),
                    focus: $focus, focusValue: id, unit: .count, accessibilityIdentifier: "card.\(id)",
                    supported: true, available: true, editable: true,
                    accessory: .lock(locked: false, enabled: true, accessibilityIdentifier: "lock.\(id)") { values.lockHits.insert(id) },
                    onCommit: { values.commits += 1; return $0.text }
                )
                .frame(minHeight: values.tallerCard == id ? 120 : 80, maxHeight: .infinity)
                .background { Bounds(id: "bounds.\(id)").allowsHitTesting(false) }
            }
            .background { Bounds(id: "section").allowsHitTesting(false) }
            .frame(width: values.width)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    let values = Values(), strings = TrainerLocalizationStore(defaults: InMemoryDefaults())
    let host = NSHostingView(rootView: Panel(values: values).environmentObject(strings))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1200, height: 700), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func find(_ id: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == id { return view }
        return view.subviews.lazy.compactMap { find(id, in: $0) }.first
    }
    waitWindow(host, message: "mounted every card of a collapsed section") {
        (0..<11).allSatisfy { find("card.\($0)", in: host) is NSTextField && find("bounds.\($0)", in: host) != nil }
    }
    let fields = (0..<11).map { find("card.\($0)", in: host) as! NSTextField }
    let cards = (0..<11).map { find("bounds.\($0)", in: host)! }, section = find("section", in: host)!
    func rect(_ view: NSView) -> NSRect { view.convert(view.bounds, to: host) }
    func near(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool { abs(lhs - rhs) <= 1 }
    func receivesClick(_ field: NSTextField) -> Bool {
        let frame = rect(field)
        guard let hit = host.hitTest(host.convert(NSPoint(x: frame.midX, y: frame.midY), to: host.superview)) else { return false }
        return hit.isDescendant(of: field) || field.currentEditor().map { hit.isDescendant(of: $0) } == true
    }
    /// Every card has its slot in one grid. Those below the section's edge are
    /// off in every way.
    func shows(rows: Int, columns: Int, height: CGFloat) -> Bool {
        let origin = rect(cards[0]), width = (values.width - CGFloat(columns - 1) * 12) / CGFloat(columns)
        return near(rect(section).height, height) && cards.indices.allSatisfy { index in
            let frame = rect(cards[index]), visible = index < rows * columns
            return near(frame.minX, origin.minX + CGFloat(index % columns) * (width + 12)) && near(frame.width, width)
                && (frame.minY < rect(section).maxY - 1) == visible
                && fields[index].isEnabled == visible && receivesClick(fields[index]) == visible
        }
    }

    // The width decides the columns, and with them how many cards one row has.
    let narrow = TrainerTheme.standard.contentMinWidth
    for (width, shown) in [(760, 4), (740, 4), (narrow, 3), (400, 2), (1160, 4), (760, 4)] as [(CGFloat, Int)] {
        values.width = width
        waitWindow(host, message: "collapsed to one row of \(shown) cards at \(Int(width)) points") {
            shows(rows: 1, columns: shown, height: 80)
        }
    }
    values.tallerCard = 1
    waitWindow(host, message: "the row takes its tallest card") { shows(rows: 1, columns: 4, height: 120) }
    values.tallerCard = 5
    waitWindow(host, message: "a hidden card leaves the row alone") { shows(rows: 1, columns: 4, height: 80) }
    values.tallerCard = nil

    // Type in the last card of the row, then make room for one card less.
    guard window.makeFirstResponder(fields[3]), let editor = fields[3].currentEditor() as? NSTextView else {
        fail("cannot edit the last card of the row")
    }
    editor.selectAll(nil)
    editor.insertText("007", replacementRange: editor.selectedRange())
    values.width = narrow
    waitWindow(host, message: "the card that no longer fits keeps its draft") {
        shows(rows: 1, columns: 3, height: 80) && fields[3].currentEditor() == nil && values.drafts[3] == "007"
    }
    values.expanded = true
    waitWindow(host, message: "expanding shows every row of the same grid") {
        shows(rows: 4, columns: 3, height: 4 * 80 + 3 * 12) && fields[3].stringValue == "007"
    }
    for card in [2, 3, 10] {
        guard let lock = namedNativeControl(host, role: "AXButton", name: "lock.\(card)") else { fail("missing lock \(card)") }
        let point = window.convertPoint(fromScreen: .init(x: lock.frame.midX, y: lock.frame.midY))
        FixtureSheetGesture.click(in: window, at: point)
        waitWindow(host, message: "lock \(card) received its click") { values.lockHits.contains(card) }
    }
    values.width = 760
    waitWindow(host, message: "an expanded section keeps every card at another width") {
        shows(rows: 3, columns: 4, height: 3 * 80 + 2 * 12)
    }
    values.expanded = false
    waitWindow(host, message: "collapsed again, the draft is back in the row") {
        shows(rows: 1, columns: 4, height: 80) && fields[3].stringValue == "007"
    }
    check(fields.indices.allSatisfy { find("card.\($0)", in: host) === fields[$0] } && values.commits == 0,
          "collapsing or resizing replaced a card or submitted its draft")
}

@MainActor
private func verifyDisclosureContinuity() {
    final class Values: ObservableObject {
        @Published var expanded = true
        @Published var height: CGFloat = 120
        @Published var draft = "100"
        var commits: [String] = []
    }
    struct Panel: View {
        @ObservedObject var values: Values
        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    TrainerDisclosureButton(isExpanded: $values.expanded)
                    TrainerDisclosure(isExpanded: values.expanded) {
                        TrainerTextField(title: "inside", text: $values.draft, onCommit: {
                            values.commits.append($0.text)
                            return $0.text
                        })
                        .frame(height: values.height, alignment: .top)
                    }
                    TrainerTextField(title: "outside", text: .constant(""))
                    Color.clear.frame(height: 640)
                }
            }
        }
    }
    let values = Values(), names = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(values: values).environmentObject(names))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 760, height: 440),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func field(_ title: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.placeholderString == title { return field }
        return view.subviews.lazy.compactMap { field(title, in: $0) }.first
    }
    waitWindow(host, message: "mounted expanded disclosure") {
        field("inside", in: host) != nil && field("outside", in: host)?.enclosingScrollView != nil
    }
    let inside = field("inside", in: host)!, outside = field("outside", in: host)!
    let scroll = outside.enclosingScrollView!, clip = scroll.contentView
    func height() -> CGFloat {
        outside.convert(outside.bounds, to: clip).minY - inside.convert(inside.bounds, to: clip).minY
    }
    func toggle(_ action: String) {
        let title = names.localized("host.disclosure." + action)
        check(namedNativeControl(host, role: "AXButton", name: title)?.press() == true, "missing \(title)")
    }
    check(height() == values.height && window.makeFirstResponder(inside), "initial disclosure lost its natural height or focus")
    guard let editor = inside.currentEditor() as? NSTextView else { fail("missing disclosure editor") }
    editor.selectAll(nil)
    editor.setMarkedText("007", selectedRange: NSRange(location: 3, length: 0), replacementRange: editor.selectedRange())
    toggle("collapse")
    waitWindow(host, message: "collapsed disclosure suspended the draft") {
        !inside.isEnabled && inside.currentEditor() == nil && values.draft == "007" && height() == 0
    }
    names.language = .zhCN
    values.height = 650
    waitWindow(host, message: "localized reveal button") {
        namedNativeControl(host, role: "AXButton", name: names.localized("host.disclosure.expand")) != nil
    }
    guard window.makeFirstResponder(outside), let other = outside.currentEditor() else { fail("missing outside editor") }
    toggle("expand")
    waitWindow(host, message: "outside editor stayed visible through the entire reveal") {
        height() == values.height && clip.bounds.contains(outside.convert(outside.bounds, to: clip))
    }
    check(outside.currentEditor() === other && field("inside", in: host) === inside && inside.isEnabled
          && inside.stringValue == "007" && values.commits.isEmpty, "disclosure lost focus, recycled or submitted the draft")
}

private enum ProbeModule<Page: PageProbeID>: FixtureWorkbench {
    static var descriptor: GameModuleDescriptor {
        GameModuleDescriptor(id: Page.id, displayName: Page.id, targetProcessName: Page.id,
            targetBundleIdentifier: "test." + Page.id,
            expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1, supportsSaveManagement: false)
    }
    static var presentation: TrainerGamePresentation { TrainerGamePresentation() }
    static func makeModel(services: TrainerModuleServices) -> LifecycleStubModel { LifecycleStubModel() }
    static func makeContent(model: LifecycleStubModel) -> some View { PageProbeContent(id: Page.id) }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String { key }
}

@MainActor
func verifyRailConnectionActions(_ context: FixtureGameContext<LifecycleStubModule>, localization: TrainerLocalizationStore) {
    let model = context.model
    var launches = 0
    model.launchActionFromHost = { launches += 1 }
    model.notifyChanged()
    let other = FixtureGameContext<ProbeModule<AlphaPageProbe>>(session: .unavailableFixture(), startsBackendOnDemand: true)
    let app = TrainerApplicationCoordinator(contexts: [context, other], localization: localization, sidebarDefaults: InMemoryDefaults())
    let width = TrainerSidebarDivider.standardRailWidth
    let host = NSHostingView(rootView: TrainerGameRail(application: app, width: width)
        .environmentObject(localization).trainerTheme(.standard))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close(); other.session.stop() }

    func icon(_ game: TrainerGameContext = context) -> NativeAccessibilityControl? {
        namedNativeControl(host, role: "AXButton", name: "host.game.icon." + game.id)
    }
    func action(_ key: String) -> NativeAccessibilityControl? {
        NSApp.windows.lazy.filter {
            $0 !== window && $0.isVisible && hasAXText(context.descriptor.displayName, in: $0)
        }.compactMap {
            namedNativeControl($0, role: "AXButton", name: localization.localized(key))
        }.first
    }
    waitWindow(host, message: "compact artwork retains a 48-point target and 58-point center spacing") {
        guard let first = icon(), first.selected, let second = icon(other) else { return false }
        return first.frame.height == 48 && second.frame.height == 48 && first.frame.midY - second.frame.midY == 58
    }
    func event(_ kind: NSEvent.EventType, at game: TrainerGameContext, dy: CGFloat = 0) -> NSEvent {
        guard let frame = icon(game)?.frame else { fail("missing game icon") }
        let point = window.convertPoint(fromScreen: .init(x: frame.midX, y: frame.midY + dy))
        return NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 8, clickCount: 1, pressure: 1)!
    }
    func click(_ game: TrainerGameContext, dy: CGFloat = 0) {
        window.sendEvent(event(.leftMouseDown, at: game, dy: dy))
        window.sendEvent(event(.leftMouseUp, at: game, dy: dy))
    }
    let connects = model.manualConnectCount, disconnects = model.manualDisconnectCount, refreshes = model.refreshCount
    click(context, dy: 21) // Inside the existing target, just outside the smaller icon.
    waitWindow(host, message: "reselecting a rail icon exposes the current game's controls") {
        action("host.launchGame")?.enabled == true && action("host.refreshStatus")?.enabled == true
    }
    check(launches == 0 && model.manualConnectCount == connects && model.refreshCount == refreshes
          && app.mountedGameIDs == [context.id], "opening the controls executed a command or visited another game")
    check(action("host.launchGame")!.press(), "compact launch refused activation")
    waitUntil(message: "compact launch reached its owner") { launches == 1 }
    check(action("host.refreshStatus")!.press(), "compact refresh refused activation")
    waitUntil(message: "compact refresh reached its owner") { model.refreshCount == refreshes + 1 }
    model.launchActionFromHost = nil
    model.connected = true
    model.notifyChanged()
    waitWindow(host, message: "open rail actions followed connection") { action("host.disconnectGame")?.enabled == true }
    check(action("host.disconnectGame")!.press(), "compact disconnect refused activation")
    waitUntil(message: "compact disconnect reached its owner") { model.manualDisconnectCount == disconnects + 1 }
    model.connected = false
    model.notifyChanged()
    waitWindow(host, message: "compact reconnect") { action("host.connectGame")?.enabled == true }
    check(action("host.connectGame")!.press(), "compact reconnect refused activation")
    waitUntil(message: "compact reconnect reached its owner") { model.manualConnectCount == connects + 1 }

    // Full screen hides the top bar, so the rail itself shows lasting problems.
    func issues() -> NativeAccessibilityControl? {
        namedNativeControl(host, role: "AXButton", name: localization.localized("host.feedback.currentIssues"))
    }
    let iconFrame = icon()?.frame
    check(issues() == nil, "no current issue reserved a rail button")
    context.feedback.setIssueProvider {
        [TrainerCurrentIssue(id: "rail-fixture", text: TrainerTextToken(key: "lifecycleFixture.detail"))]
    }
    waitWindow(host, message: "a lasting problem appears in the rail") { issues() != nil && icon()?.frame == iconFrame }

    check(issues()!.press(), "compact Current Issues refused activation")
    waitUntil(message: "compact Current Issues details open") { context.feedback.detailsPresented }

    // This game's Worker is missing, so it has an issue of its own.
    click(other)
    waitWindow(host, message: "another game dismissed the compact controls and details") {
        icon(other)?.selected == true && action("host.refreshStatus") == nil
            && !context.feedback.detailsPresented && issues() != nil
    }
    check(issues()!.press(), "the other game's issues refused activation")
    waitUntil(message: "the rail entry follows the selected game") {
        other.feedback.detailsPresented && !context.feedback.detailsPresented
    }
    context.feedback.setIssueProvider { [] }
    click(context)
    waitWindow(host, message: "clicking another icon only selects it") { icon()?.selected == true }
    waitWindow(host, message: "a game without issues has no rail entry") {
        issues() == nil && !other.feedback.detailsPresented
    }
    check(action("host.refreshStatus") == nil && launches == 1 && model.manualConnectCount == connects + 1,
          "switching games activated connection controls")
    let menuEvent = event(.rightMouseDown, at: context)
    let point = host.superview?.convert(menuEvent.locationInWindow, from: nil) ?? menuEvent.locationInWindow
    guard let handle = host.hitTest(point) as? TrainerGameDrag.Handle,
          let menu = handle.menu(for: menuEvent) else { fail("missing rail menu") }
    menu.update()
    let index = menu.indexOfItem(withTitle: localization.localized("host.sidebar.gameActions"))
    check(index >= 0, "no actions entry for the selected game")
    menu.performActionForItem(at: index)
    waitWindow(host, message: "right-click exposes the same controls") { action("host.refreshStatus") != nil }
    app.selectedGameID = other.id
    waitWindow(host, message: "changing selection dismissed the menu's popover") { action("host.refreshStatus") == nil }
    check(launches == 1 && model.manualConnectCount == connects + 1, "showing actions sent another game command")
    app.selectedGameID = context.id
    waitWindow(host, message: "selected game returned") { icon()?.selected == true }
    check(icon()!.press(), "selected icon refused accessibility activation")
    waitWindow(host, message: "accessibility reaches the same compact controls") { action("host.refreshStatus") != nil }
    click(context)
    waitWindow(host, message: "clicking the selected icon again dismisses its controls") { action("host.refreshStatus") == nil }
    window.sendEvent(event(.leftMouseDown, at: context))
    window.sendEvent(event(.leftMouseDragged, at: other, dy: -10))
    window.sendEvent(event(.leftMouseUp, at: other, dy: -10))
    waitWindow(host, message: "selected icon moved below its neighbor") {
        app.sidebarGames.last === context && icon()!.frame.midY < icon(other)!.frame.midY
    }
    check(icon()?.selected == true && action("host.refreshStatus") == nil && launches == 1,
          "sorting the current game opened its controls or changed the selection")
}

private enum SidebarPage: TrainerGameWorkbench {
    static let rows = 0..<7
    static func makeContent(model: LifecycleStubModel) -> some View {
        VStack {
            ForEach(rows, id: \.self) { index in
                Color.clear.frame(height: 180).trainerSectionTarget("fixture.\(index)")
            }
        }
    }
    static func workbenchSections(model: LifecycleStubModel) -> [TrainerWorkbenchSectionItem] {
        rows.map { .init(id: "fixture.\($0)", titleKey: "host.section.values", icon: .declared("controls")) }
    }
}

@MainActor
private func verifySidebarMotion() {
    let duration = TrainerMotion.duration(.disclosure)
    weak var released: TrainerSidebarDisclosure?
    do {
        let motion = TrainerSidebarDisclosure("a")
        released = motion
        let ids = ["a", "b", "c"]
        func fractions() -> [CGFloat] { ids.map { motion.fraction(of: $0) } }
        check(fractions() == [1, 0, 0], "the initial card animated on mount")
        motion.select("b")
        motion.advance(elapsed: duration / 3)
        let interrupted = fractions()
        check(interrupted[0] > 0 && interrupted[1] > 0 && interrupted[2] == 0,
              "the two moving cards did not share a disclosure")
        motion.select("c")
        check(fractions() == interrupted, "retargeting jumped to an endpoint")
        motion.advance(elapsed: duration / 2)
        let halfway = fractions()
        check(halfway.allSatisfy { $0 > 0 } && abs(halfway.reduce(0, +) - 1) < 0.0001,
              "overlapping selections lost the current disclosure heights")
        motion.advance(elapsed: duration / 4)
        check(fractions() == halfway, "an old frame reversed the current transition")
        motion.select("a")
        check(fractions() == halfway, "reversing a selection jumped")
        motion.advance(elapsed: duration)
        check(fractions() == [1, 0, 0], "the accordion kept work past its duration")
        motion.select("c")
        motion.finish()
        motion.advance(elapsed: duration / 2)
        check(fractions() == [0, 0, 1], "an interrupted transition resumed after dismissal")
    }
    check(released == nil, "the display clock retained a dismissed sidebar")
}

@MainActor
private func verifyLargeSidebar(_ application: TrainerApplicationCoordinator, in host: NSView,
                                localization: TrainerLocalizationStore, showSidebar: (Bool) -> Void) {
    verifySidebarMotion()
    guard let window = host.window else { fail("unmounted sidebar") }
    let originalSize = host.bounds.size, height = TrainerTheme.standard.contentMinHeight
    defer { window.setContentSize(originalSize) }
    waitWindow(host, message: "short sidebar retains its natural minimum") {
        window.contentMinSize.height > 0 && window.contentMinSize.height < height
    }
    let ids = (0..<10).map { "sidebar_fixture_\($0)" }
    let first = ids[0], last = ids[9]
    for id in ids {
        let descriptor = GameModuleDescriptor(id: id, displayName: id, targetProcessName: id,
            targetBundleIdentifier: "test." + id, expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1,
            supportsSaveManagement: false)
        let game = TrainerModuleVersion(id: id, version: "1", presentationKeyPrefix: "") {
            let identity = TrainerGameIdentity(descriptor: descriptor, presentation: { TrainerGamePresentation() },
                quitResetSettingsPaths: [], recoversLostOutcomes: false, presentationKeyPrefix: "",
                presentationText: { key, _, _ in key })
            return FixtureGameContext<SidebarPage>(identity: identity,
                session: TrainerBackendSession.unavailableFixture(), targetMonitor: TrainerTargetProcessMonitor(snapshot: {
                    TrainerTargetObservation(isRunning: false, launchGeneration: 0)
                }), startsBackendOnDemand: true) { _ in LifecycleStubModel() }
        }
        check(application.addGame(game) == nil, "failed to add a sidebar game")
    }
    waitWindow(host, message: "large sidebar limits the window minimum") {
        abs(window.contentMinSize.height - height) < 1
    }
    func visible(_ id: String) -> Bool {
        let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
        let controls = nativeAccessibilityControls(host)
        func shown(_ name: String) -> Bool {
            controls.contains { $0.identifier == name && $0.enabled && !$0.frame.isEmpty && viewport.contains($0.frame) }
        }
        return shown("host.game." + id) && shown("trainer.section.fixture.6")
    }
    // The workbench retains several other scroll views. Locate this one
    // through the actual game button before checking its size and clipping.
    func sidebar(_ id: String) -> NSScrollView {
        let controls = nativeAccessibilityControls(host)
        guard let game = controls.first(where: { $0.identifier == "host.game." + id && $0.enabled }) else {
            fail("missing sidebar game \(id) in \(host.bounds)")
        }
        let center = NSPoint(x: game.frame.midX, y: game.frame.midY)
        let point = window.convertPoint(fromScreen: center)
        let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
        guard let scroll = (hit as? NSScrollView) ?? hit?.enclosingScrollView,
              let document = scroll.documentView else {
            fail("missing sidebar viewport for \(id), host \(host.bounds), game \(game.frame), hit \(String(describing: hit))")
        }
        let frame = scroll.convert(scroll.bounds, to: host)
        let clip = scroll.contentView
        let viewport = window.convertToScreen(clip.convert(clip.visibleRect, to: nil))
        guard frame.minX == host.bounds.minX, frame.width == TrainerTheme.standard.sidebarWidth,
              document.bounds.height > clip.bounds.height, viewport.contains(game.frame),
              controls.contains(where: {
                  $0.identifier == "trainer.section.fixture.6" && $0.enabled && !$0.frame.isEmpty && viewport.contains($0.frame)
              }) else {
            fail("sidebar \(id) style \(scroll.scrollerStyle) scale \(window.backingScaleFactor), host \(host.bounds), " +
                 "frame \(frame), clip \(clip.bounds), document \(document.bounds), viewport \(viewport), game \(game.frame)")
        }
        return scroll
    }
    for language: TrainerPresentationLanguage in [.en, .zhCN] {
        localization.language = language
        for id in [last, first] {
            application.selectedGameID = id
            pump(TrainerMotion.duration(.disclosure))
            waitWindow(host, message: "expanded sidebar card for \(id) in \(language)") { visible(id) }
            _ = sidebar(id)
            if id == last {
                pump(TrainerMotion.duration(.disclosure))
                for size in [NSSize(width: originalSize.width, height: height), originalSize] {
                    window.setContentSize(size)
                    waitWindow(host, message: "last sidebar section at \(size.height) in \(language)") {
                        abs(host.bounds.height - size.height) < 1 && visible(id)
                    }
                    _ = sidebar(id)
                }
            }
        }
    }
    // A row can be fully visible but its marker clipped by the accordion.
    // Sample the actual leading inset, independent of the display scale.
    func section(_ index: Int) -> NativeAccessibilityControl {
        guard let row = nativeAccessibilityControls(host).first(where: {
            $0.identifier == "trainer.section.fixture.\(index)" && $0.enabled
        }) else { fail("missing sidebar section \(index)") }
        return row
    }
    func marked(_ row: NativeAccessibilityControl) -> Bool {
        let frame = host.convert(window.convertFromScreen(row.frame), from: nil)
        let inset = TrainerTheme.standard.sidebarCardPadding
        let rect = NSRect(x: frame.minX - inset, y: frame.midY - 1, width: inset, height: 2).integral
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect),
              let accent = NSColor(TrainerTheme.standard.accent).usingColorSpace(.sRGB) else { return false }
        host.cacheDisplay(in: rect, to: bitmap)
        return (0..<bitmap.pixelsWide).contains { x in
            guard let pixel = bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { return false }
            return abs(pixel.redComponent - accent.redComponent) < 0.1
                && abs(pixel.greenComponent - accent.greenComponent) < 0.1
                && abs(pixel.blueComponent - accent.blueComponent) < 0.1
        }
    }
    waitWindow(host, message: "initial section marker in the card inset") { marked(section(0)) && !marked(section(6)) }
    check(section(6).press(), "last section refused selection")
    waitWindow(host, message: "section marker moved to the selected row") { marked(section(6)) && !marked(section(0)) }

    // Browsing the other cards must not cause a selection or snap back.
    let scroll = sidebar(first)
    guard let document = scroll.documentView else { fail("sidebar lost its document") }
    let clip = scroll.contentView
    clip.scroll(to: NSPoint(x: 0, y: document.bounds.height - clip.bounds.height))
    scroll.reflectScrolledClipView(clip)
    pump()
    guard let button = namedNativeControl(host, role: "AXButton", name: "host.game." + last) else {
        fail("missing last sidebar game")
    }
    check(application.selectedGameID == first && window.convertToScreen(clip.convert(clip.visibleRect, to: nil)).contains(button.frame),
          "manual sidebar scrolling lost the last game or changed the selection")
    check(button.press(), "scrolled game was not selectable")
    waitWindow(host, message: "last sidebar selection") { application.selectedGameID == last && visible(last) }
    func icon(_ id: String) -> NativeAccessibilityControl? {
        namedNativeControl(host, role: "AXButton", name: "host.game.icon." + id)
    }
    func shownIcon(_ id: String) -> Bool {
        guard let button = icon(id), button.enabled, !button.frame.isEmpty else { return false }
        let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
        return viewport.contains(button.frame) && button.selected
    }
    showSidebar(false)
    window.setContentSize(.init(width: originalSize.width, height: 380))
    waitWindow(host, message: "icon rail reveals the last game") {
        guard shownIcon(last), let item = icon(last) else { return false }
        let viewport = window.convertToScreen(host.convert(host.bounds, to: nil))
        return item.frame.minY >= viewport.minY + TrainerTheme.standard.sidebarPadding - 1
    }
    // A drag held at either edge continues through a stack longer than
    // the viewport. Cancelling must stop the timer without visiting a page.
    guard let lastButton = icon(last) else { fail("missing last icon") }
    let source = window.convertPoint(fromScreen: NSPoint(x: lastButton.frame.midX, y: lastButton.frame.midY))
    guard let handle = host.hitTest(host.superview?.convert(source, from: nil) ?? source) as? TrainerGameDrag.Handle,
          let rail = handle.enclosingScrollView else { fail("no drag target inside the long rail") }
    let clipBounds = rail.contentView
    let end = clipBounds.bounds.origin
    let initialMounts = application.mountedGameIDs
    func drag(_ type: NSEvent.EventType, to point: NSPoint) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 12, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }
    drag(.leftMouseDown, to: source)
    drag(.leftMouseDragged, to: NSPoint(x: source.x, y: window.contentLayoutRect.maxY - 3))
    waitWindow(host, message: "upward drag scrolls to the first icon") {
        guard let top = icon(application.sidebarGames[0].id) else { return false }
        return window.convertToScreen(window.contentLayoutRect).contains(top.frame)
    }
    drag(.leftMouseDragged, to: NSPoint(x: source.x, y: window.contentLayoutRect.minY + 3))
    waitWindow(host, message: "downward drag scrolls back to the last icon") {
        shownIcon(last) && abs(clipBounds.bounds.origin.y - end.y) <= TrainerTheme.standard.sidebarPadding
    }
    handle.cancelOperation(nil)
    drag(.leftMouseUp, to: source)
    check(application.selectedGameID == last && application.mountedGameIDs == initialMounts
          && !application.hasCustomSidebarOrder, "cancelled edge drag changed the library")
    let mounted = application.mountedGameIDs
    application.selectedGameID = first
    waitWindow(host, message: "rail follows an external selection") { shownIcon(first) }
    check(application.mountedGameIDs == mounted, "revealing icons loaded unvisited games")
    guard let next = icon(ids[1]), next.press() else { fail("second icon was not selectable") }
    waitWindow(host, message: "compact game selection") {
        shownIcon(ids[1]) && application.selectedGameID == ids[1] && application.mountedGameIDs == mounted.union([ids[1]])
    }
    application.selectedGameID = last
    waitWindow(host, message: "compact rail returns to last game") { shownIcon(last) }
    window.setContentSize(originalSize)
    showSidebar(true)
    waitWindow(host, message: "card restored from last icon") { visible(last) }
    application.removeGame(id: last) { check($0 == nil, "sidebar removal refused") }
    waitWindow(host, message: "replacement sidebar selection") {
        application.selectedGameID == ids[8] && visible(ids[8])
    }
}

/// A native marker laid out behind a real SwiftUI label with `.help`.
/// This witnesses viewport ownership, not the drawing of AppKit help bubbles.
private struct PageHelpLabelProbe: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(id + ".swiftui-label")
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct PageProbeContent: View {
    let id: String
    @Environment(\.trainerWorkbenchCompact) private var compact
    @State private var draft = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(id + ".feature")
                .help(id + ".swiftui-help")
                .background(PageHelpLabelProbe(id: id).allowsHitTesting(false))
            TrainerTextField(title: id, text: $draft, accessibilityIdentifier: id, helpText: id + ".help")
            TrainerNestedPopupButton(title: TrainerPopupLabel(primary: id), entries: [
                .submenu(label: .init(primary: "Group"), enabled: true, entries: [
                    .item(id: id, label: .init(primary: id), enabled: true, selected: true)
                ])
            ], menuTitle: id + ".popup", toolTip: id + ".description", onSelect: { _ in })
                .frame(width: 200)
            Text(compact ? "compact" : "regular").accessibilityIdentifier(id + ".widthMode")
            Color.clear.frame(height: 3000)
        }
    }
}

@MainActor
private func verifyPopupNaturalSize() {
    func control(_ metadata: String) -> some View {
        TrainerNestedPopupButton(title: .init(primary: "One", metadata: [metadata]),
            entries: [.item(id: "one", label: .init(primary: "One"), enabled: true, selected: true)],
            menuTitle: "Values", onSelect: { _ in })
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    func popup(in view: NSView) -> NSPopUpButton? {
        if let button = view as? NSPopUpButton { return button }
        return view.subviews.lazy.compactMap { popup(in: $0) }.first
    }
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 600, height: 80),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: control(""))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    waitWindow(host, message: "mounted natural-width popup") { popup(in: host) != nil }
    guard let button = popup(in: host) else { fail("no native popup") }
    let original = button.frame.size
    host.rootView = control("a longer localized description")
    waitWindow(host, message: "popup expanded with its closed title") {
        button.frame.width > original.width && abs(button.frame.width - button.intrinsicContentSize.width) <= 1
    }
    host.rootView = control("")
    waitWindow(host, message: "popup shrank with its closed title") { button.frame.size == original }
}

@MainActor
private func verifyNativeVisibilityOwnership() {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    let document = NSView(frame: scroll.bounds)
    let probe = NSView()
    scroll.documentView = document
    document.addSubview(probe)
    check(probe.enclosingScrollView === scroll, "missing native viewport")
    let owner = TrainerSectionScroll()
    owner.attachViewport(probe)

    // A first hide waits on the queue. Show and hide again before it runs.
    // The intervening witness must see the first hide retired, and the next
    // witness must see the latest hide applied without waiting for a fade.
    var afterSuperseded: Bool?
    var afterCurrent: Bool?
    owner.setPageVisible(false)
    DispatchQueue.main.async { afterSuperseded = scroll.isHidden }
    owner.setPageVisible(true)
    owner.setPageVisible(false)
    DispatchQueue.main.async { afterCurrent = scroll.isHidden }
    waitUntil(message: "current native visibility applied") { afterCurrent != nil }
    check(afterSuperseded == false, "old hide applied to a later unselected epoch")
    check(afterCurrent == true, "native viewport kept tracking through an outgoing fade")

    owner.setPageVisible(true)
    owner.setPageVisible(false)
    owner.setPageVisible(true)
    var afterReselection: Bool?
    DispatchQueue.main.async { afterReselection = scroll.isHidden }
    waitUntil(message: "reselection native visibility applied") { afterReselection != nil }
    check(afterReselection == false, "an old hide removed a reselected native viewport")

    // Issue and supersede jumps in one turn, independent of the frame rate.
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 200, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = scroll
    defer { window.contentView = nil; window.close() }
    document.frame.size.height = 1000
    probe.frame = NSRect(x: 0, y: 900, width: 100, height: 100)
    owner.register(probe, id: "far")
    let navigation = TrainerSectionNavigation()
    func jump() {
        navigation.navigate(to: "far")
        guard let request = navigation.request else { fail("interrupted or completed jump could not restart") }
        owner.scroll(request, navigation: navigation)
        check(navigation.selection == "far" && navigation.request == nil, "native jump did not start")
    }
    scroll.contentView.scroll(to: .zero)
    jump()
    navigation.navigate(to: "far")
    check(navigation.request == nil, "repeat click restarted the same jump")
    navigation.navigate(to: "other")
    guard let stale = navigation.request else { fail("could not retarget jump") }
    navigation.navigate(to: "far")
    check(navigation.request == nil, "returning to the active destination queued a second jump")
    owner.scroll(stale, navigation: navigation)
    navigation.setVisible(false)
    check(scroll.contentView.bounds.maxY == document.bounds.maxY, "stale viewport task interrupted the current jump")
    navigation.setVisible(true)
    scroll.contentView.scroll(to: .zero)
    jump()
    owner.cancel()
    jump()
    navigation.setVisible(false)
    check(scroll.contentView.bounds.maxY == document.bounds.maxY, "reselection after interruption did not finish")
}

@MainActor @Observable
private final class PickerStock {
    var gold = 1
    var refused = false
}

@MainActor
private func verifyPopupRefresh() {
    var selections: [String] = []
    func control(_ help: String, title: String = "Value", id: String = "popup", enabled: Bool = true, owner: Int = 1,
                 entries: [TrainerPopupMenuEntry] = [.item(id: "one", label: .init(primary: "One"), enabled: true, selected: true)]) -> AnyView {
        AnyView(TrainerNestedPopupButton(title: .init(primary: title, metadata: ["units"]), entries: entries,
            menuTitle: "Values", accessibilityIdentifier: id, toolTip: help, selectionIdentity: owner, onSelect: { selections.append($0) })
            .disabled(!enabled).frame(width: 200, height: 40))
    }
    func popup(in view: NSView) -> TrainerPopupDescriptionButton? {
        if let button = view as? TrainerPopupDescriptionButton { return button }
        return view.subviews.lazy.compactMap { popup(in: $0) }.first
    }
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 220, height: 60),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: control("first"))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    waitWindow(host, message: "mounted popup title") { popup(in: host)?.descriptionHover?.closedText == "first" }
    guard let button = popup(in: host), let cell = button.cell as? NSPopUpButtonCell,
          let menu = button.menu, let item = cell.menuItem else { fail("missing native popup title") }
    host.rootView = control("second")
    waitWindow(host, message: "popup updated just its help") { button.descriptionHover?.closedText == "second" }
    check(button.menu === menu && cell.menuItem === item, "unrelated refresh replaced the native popup title")

    host.rootView = control("third", title: "Changed", id: "updated")
    waitWindow(host, message: "popup title and identifier refreshed") {
        cell.menuItem?.attributedTitle?.string == "Changed · units" && button.identifier?.rawValue == "updated"
            && button.accessibilityIdentifier() == "updated" && cell.accessibilityIdentifier() == "updated"
    }
    button.font = .systemFont(ofSize: 17)
    host.rootView = control("fourth", title: "Changed", id: "updated")
    waitWindow(host, message: "popup title adopted a different font") {
        (cell.menuItem?.attributedTitle?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 17
    }
    host.rootView = control("last", title: "Changed", id: "updated", enabled: false)
    waitWindow(host, message: "disabled popup state reached the button, title and menu") {
        !button.isEnabled && !cell.isEnabled && cell.menuItem?.isEnabled == false && button.openedItems.first?.isEnabled == false
            && (cell.menuItem?.attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
                == .disabledControlTextColor
    }
    let first = TrainerPopupMenuEntry.item(id: "first", label: .init(primary: "First"), enabled: true, selected: false)
    let second = TrainerPopupMenuEntry.item(id: "second", label: .init(primary: "Second"), enabled: true, selected: true)
    host.rootView = control("empty", title: "Choose", entries: [first])
    waitWindow(host, message: "unselected popup has no implicit first choice") {
        button.openedItems.first?.state == .off && button.indexOfSelectedItem == -1
    }
    host.rootView = control("nested", entries: [first, .submenu(label: .init(primary: "More"), enabled: true, entries: [second])])
    waitWindow(host, message: "only the selected child carries a checkmark") {
        button.openedItems.first?.state == .off && button.indexOfSelectedItem == -1
            && button.itemArray.last?.submenu?.items.first?.state == .on
    }
    guard let root = button.menu, let top = root.items.first, let submenu = root.items.last?.submenu,
          let child = submenu.items.first, let coordinator = child.target as? TrainerNestedPopupButton.Coordinator
    else { fail("missing native menu tree") }
    let selected = TrainerPopupMenuEntry.item(id: "first", label: .init(primary: "First"), enabled: true, selected: true)
    let cleared = TrainerPopupMenuEntry.item(id: "second", label: .init(primary: "Second"), enabled: true, selected: false)
    host.rootView = control("moved", entries: [selected, .submenu(label: .init(primary: "More"), enabled: true, entries: [cleared])])
    waitWindow(host, message: "selected a top-level item instead of the child") {
        button.openedItems.first?.state == .on && button.indexOfSelectedItem == 0
    }
    check(button.menu === root && root.items.first === top && submenu.items.first === child
          && top.state == .on && child.state == .off, "moving a checkmark rebuilt or desynchronized the menu")

    // While the menu is open, the pointer is on one of its items. They keep
    // their places and show what is current, and only that can be picked.
    func settle(_ message: String) {
        var drained = false
        DispatchQueue.main.async { DispatchQueue.main.async { drained = true } }
        waitWindow(host, message: message) { drained }
    }
    func more(_ entries: [TrainerPopupMenuEntry]) -> TrainerPopupMenuEntry { .submenu(label: .init(primary: "More"), enabled: true, entries: entries) }
    root.delegate?.menuWillOpen?(root)
    submenu.delegate?.menuWillOpen?(submenu)
    let noted = TrainerPopupMenuEntry.item(id: "second", label: .init(primary: "Second", metadata: ["2"]), enabled: true, selected: true)
    host.rootView = control("tracked", entries: [first, more([noted])])
    waitWindow(host, message: "the open submenu shows a new reading") { child.attributedTitle?.string == "Second · 2" }
    check(root.items.first === top && submenu.items.first === child && top.state == .off && child.state == .on,
          "a new reading replaced or desynchronized an open menu")
    coordinator.selectItem(child)
    check(selections == ["second"], "the item under the pointer could not be picked")
    for allowed in [false, true] {
        host.rootView = control("submenu", entries: [first, .submenu(label: .init(primary: "More"), enabled: allowed, entries: [noted])])
        waitWindow(host, message: "a submenu's own permission") { child.isEnabled == allowed && root.items.last?.isEnabled == allowed }
    }
    host.rootView = control("shorter", entries: [first])
    waitWindow(host, message: "an open menu refuses an item that is gone") { !child.isEnabled }
    check(submenu.items.first === child && top.isEnabled, "an open menu lost its items")
    check(root.items.last?.isEnabled == false, "an open menu offers a submenu with nothing left in it")
    // Simulate a retained AppKit sender without leaving a forged native
    // availability behind for the subsequent presentation checks.
    func tryRetired(_ item: NSMenuItem) {
        check(!item.isEnabled, "a retired item still looks available")
        item.isEnabled = true
        defer { item.isEnabled = false }
        coordinator.selectItem(item)
    }
    tryRetired(child)
    check(selections == ["second"], "an item that is gone was picked")
    // The same opening goes on following: a new reading and a refusal. What was gone waits for the next one.
    let renamed = TrainerPopupMenuEntry.item(id: "first", label: .init(primary: "First", metadata: ["3"]), enabled: false, selected: true)
    host.rootView = control("renamed", entries: [renamed])
    waitWindow(host, message: "a second change in one opening") { top.attributedTitle?.string == "First · 3" }
    check(!top.isEnabled && top.state == .on && child.state == .off, "an open menu stopped at its first change")
    host.rootView = control("back", entries: [first, more([noted])])
    waitWindow(host, message: "the item that stayed") { top.isEnabled && top.state == .off }
    check(root.items.first === top && submenu.items.first === child && child.state == .off, "an open menu lost its items or an old checkmark stayed")
    tryRetired(child)
    check(selections == ["second"] && root.items.last?.isEnabled == false, "a retired item came back with its ID")
    host.rootView = control("another owner", owner: 2, entries: [first, more([noted])])
    waitWindow(host, message: "another owner of the open menu") { button.descriptionHover?.closedText == "another owner" }
    check(!child.isEnabled && !top.isEnabled, "an open menu still offers an earlier owner's items")
    tryRetired(child)
    tryRetired(top)
    submenu.delegate?.menuDidClose?(submenu)
    root.delegate?.menuDidClose?(root)
    check(selections == ["second"] && button.openedItems.first !== top && root.items.last?.submenu?.items.first?.isEnabled == true,
          "an open menu acted for an earlier owner, or the next one did not open")
    selections = []

    // AppKit may prepare a menu just before SwiftUI supplies a new parent's
    // value snapshot. There is no Observation change in the captured entries.
    host.rootView = control("prepare snapshot", owner: 3, entries: [first])
    waitWindow(host, message: "a snapshot ready to prepare") { button.descriptionHover?.closedText == "prepare snapshot" }
    guard let preparedSnapshot = button.openedItems.first else { fail("missing prepared snapshot") }
    let changedSnapshot = TrainerPopupMenuEntry.item(id: "first", label: .init(primary: "Updated"), enabled: false,
                                                     selected: true, toolTip: "Not available")
    host.rootView = control("new snapshot", owner: 3, entries: [changedSnapshot, second])
    waitWindow(host, message: "a new parent snapshot before tracking") { button.descriptionHover?.closedText == "new snapshot" }
    settle("the closed snapshot does not refresh")
    check(preparedSnapshot.title == "First" && preparedSnapshot.isEnabled && root.items.count == 1,
          "the prepared but closed menu read a replacement snapshot")
    root.delegate?.menuWillOpen?(root)
    check(root.items.first === preparedSnapshot && root.items.count == 1 && preparedSnapshot.title == "Updated"
          && !preparedSnapshot.isEnabled && preparedSnapshot.state == .on && preparedSnapshot.toolTip == "Not available",
          "a prepared menu displayed an outdated parent snapshot")
    root.delegate?.menuDidClose?(root)
    check(button.openedItems.count == 2, "the next opening did not include the added item")

    // A new owner before menuWillOpen retires the already prepared items,
    // visibly as well as for retained native senders.
    host.rootView = control("prepare owner", owner: 4, entries: [first, more([second])])
    waitWindow(host, message: "an owner ready to prepare") { button.descriptionHover?.closedText == "prepare owner" }
    guard let preparedOwner = button.openedItems.first, let preparedSubmenu = root.items.last,
          let preparedChild = preparedSubmenu.submenu?.items.first else { fail("missing prepared owner") }
    host.rootView = control("replace prepared owner", owner: 5, entries: [first, more([second])])
    waitWindow(host, message: "a replacement owner before tracking") { button.descriptionHover?.closedText == "replace prepared owner" }
    root.delegate?.menuWillOpen?(root)
    check(!preparedOwner.isEnabled && !preparedSubmenu.isEnabled && !preparedChild.isEnabled
          && preparedOwner.state == .off && preparedChild.state == .off,
          "a prepared menu still offers an earlier owner's items")
    tryRetired(preparedOwner)
    tryRetired(preparedChild)
    root.delegate?.menuDidClose?(root)
    check(selections.isEmpty && button.openedItems.first !== preparedOwner
          && root.items.last?.submenu?.items.first !== preparedChild && root.items.last?.submenu?.items.first?.isEnabled == true,
          "a prepared menu acted for an earlier owner, or its next opening did not recover")

    // A closed control follows only its label. Its menu follows what the entries
    // read, while it is open. AppKit's own tracking delivers both.
    let stock = PickerStock()
    var looks = 0
    func entries() -> [TrainerPopupMenuEntry] {
        looks += 1
        return [.item(id: "gold", label: .init(primary: "Gold", metadata: [String(stock.gold)]), enabled: !stock.refused, selected: true)]
    }
    host.rootView = AnyView(TrainerNestedPopupButton(title: .init(primary: "Gold"), entries: entries(), menuTitle: "Stock",
        toolTip: "stock", onSelect: { selections.append($0) }).frame(width: 200, height: 40))
    waitWindow(host, message: "a picker of live readings") { popup(in: host)?.descriptionHover?.closedText == "stock" }
    guard let live = popup(in: host) else { fail("no live picker") }
    stock.gold = 2
    settle("a reading behind a closed menu")
    check(looks == 0, "a closed menu read its entries")

    // A read can become stale between AppKit preparing and opening its menu.
    guard let prepared = live.openedItems.first, let preparedMenu = live.menu else { fail("no prepared item") }
    let preparedTitle = prepared.title
    stock.gold += 1
    var drained = false
    RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { drained = true } }
    waitWindow(host, message: "the prepared menu's change") { drained }
    check(prepared.title == preparedTitle, "a closed menu changed its item")
    preparedMenu.delegate?.menuWillOpen?(preparedMenu)
    check(preparedMenu.items.first === prepared && prepared.title == "Gold · \(stock.gold)",
          "a prepared menu lost a change before tracking")
    preparedMenu.delegate?.menuDidClose?(preparedMenu)

    for refused in [false, true] {
        var seen: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: live.menu, queue: nil) { _ in
            MainActor.assumeIsolated {
                guard let menu = live.menu, let item = menu.items.first else { return }
                seen.append(item.title)
                stock.gold += 1
                stock.refused = refused
                // Observe the same actual item in AppKit's tracking loop, rather than
                // assuming its new permission and title arrive within a fixed delay.
                let expected = "Gold · \(stock.gold)"
                let deadline = Date().addingTimeInterval(2)
                let timer = Timer(timeInterval: 0.01, repeats: true) { timer in
                    MainActor.assumeIsolated {
                        let current = menu.items.first === item && item.title == expected && item.isEnabled != refused
                        guard current || Date() >= deadline else { return }
                        timer.invalidate()
                        menu.cancelTrackingWithoutAnimation()
                        check(current, "an open menu kept an old reading or permission: \(item.title), enabled=\(item.isEnabled)")
                        seen.append(item.title)
                        menu.performActionForItem(at: 0)
                    }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        let before = stock.gold
        live.performClick(nil)
        NotificationCenter.default.removeObserver(observer)
        check(seen == ["Gold · \(before)", "Gold · \(before + 1)"], "an open menu did not show its readings: \(seen)")
        check(selections == ["gold"], "an open menu picked what it refused, or refused what it offered: \(selections)")
    }
    let closed = looks
    stock.gold += 1
    settle("a reading after the menu closed")
    stock.gold += 1
    settle("another reading after the menu closed")
    check(looks == closed, "a closed menu went on reading its entries")
    selections = []

    host.rootView = control("flat", entries: [first, second])
    waitWindow(host, message: "top-level selection matches the declared item") {
        popup(in: host)?.openedItems.map(\.state) == [.off, .on] && popup(in: host)?.indexOfSelectedItem == 1
    }
    host.rootView = control("shared", entries: [selected, second])
    waitWindow(host, message: "the first of two matching rows is selected") {
        popup(in: host)?.openedItems.map(\.state) == [.on, .on]
    }
    check(popup(in: host)?.indexOfSelectedItem == 0, "selecting the first match erased another checkmark")
    check(selections.isEmpty, "refreshing popup state delivered a user selection")
}

private final class PointedMenu: NSMenu {
    var pointed: NSMenuItem?
    override var highlightedItem: NSMenuItem? { pointed }
}

/// The pointer rests on an item of an open menu while the menu follows its readings.
@MainActor
private func verifyPopupHelpOverReadings() {
    guard let app = NSApp as? TestHostApplication else { fail("the fixture's application is not its own") }
    app.fakeActive = true
    defer { app.fakeActive = false }
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 200, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let button = TrainerPopupDescriptionButton(frame: NSRect(x: 0, y: 0, width: 200, height: 30), pullsDown: false)
    window.contentView?.addSubview(button)
    window.orderBack(nil)
    let hover = TrainerPopupDescriptionHover()
    hover.button = button
    defer { hover.reset(); window.close() }
    let menu = PointedMenu(), item = TrainerPopupDescriptionItem(title: "One", action: nil, keyEquivalent: "")
    menu.addItem(item)
    menu.setAccessibilityFrame(NSRect(x: 200, y: 200, width: 120, height: 40))
    item.setAccessibilityFrame(NSRect(x: 200, y: 210, width: 120, height: 20))
    func help() -> String? {
        NSApp.windows.first { $0.isVisible && $0.level.rawValue == Int(CGWindowLevelForKey(.helpWindow)) }
            .flatMap { $0.contentView?.subviews.lazy.compactMap { ($0 as? NSTextView)?.string }.first }
    }
    item.descriptionText = "First help"
    hover.menuWillOpen(menu)
    menu.pointed = item
    hover.menu(menu, willHighlight: item)
    // Readings arrive faster than help is due.
    let due = Date().addingTimeInterval(2)
    while help() == nil, Date() < due {
        hover.itemsChanged()
        pump(0.05)
    }
    check(help() == "First help", "new readings kept the item's help away")
    hover.itemsChanged()
    check(help() == "First help", "a reading hid help that did not change")
    item.descriptionText = "Second help"
    hover.itemsChanged()
    check(help() == "Second help", "the item's own help is an old one")
    // AppKit can drop the highlight of an item that is refused now, without a word.
    menu.pointed = nil
    hover.itemsChanged()
    check(help() == nil, "help outlived its highlight")
    menu.pointed = item
    hover.menu(menu, willHighlight: item)
    let again = Date().addingTimeInterval(2)
    while help() == nil, Date() < again { pump(0.05) }
    check(help() == "Second help", "the pointer's return brought no help")
    hover.closedText = "Help of the selected item"
    check(help() == "Second help", "another selection hid the help under the pointer")
    item.descriptionText = nil
    hover.itemsChanged()
    check(help() == nil, "help outlived its item's description")
    hover.menuDidClose(menu)
}

/// Exercise the actual declared dependent picker, not just a static array
/// supplied to the native primitive. Its choices may change under the same
/// owner even though the input's edit revision needs to advance.
@MainActor
private func verifyDeclaredPickerOwner() {
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"editor","editor":{
       "id":"options","title":"stub.options","icon":"gift",
       "inputs":[{"kind":"choice","id":"family","title":"stub.family","param":"family"},
                 {"kind":"choice","id":"grade","title":"stub.grade","param":"grade","dependsOn":"family"},
                 {"kind":"choice","id":"quality","title":"stub.grade","param":"quality","dependsOn":"grade"}],
       "actions":[{"id":"apply","button":"stub.apply","action":{"command":"fixture_edit"},
                   "inputIDs":["family","grade","quality"],"subject":"grade"}],
       "layout":{"rows":[["family","grade"],["quality","apply"]]}
     }},{"kind":"rows","rows":[{"kind":"action","id":"legacy","title":"stub.options","icon":"gift","button":"stub.apply",
       "inputs":[{"kind":"choice","id":"door","title":"stub.family","param":"door"},
                 {"kind":"choice","id":"reward","title":"stub.grade","param":"reward"}],
       "action":{"command":"fixture_edit"},"retainsSelection":true}]},{"kind":"management"}]}]}
    """#
    let workbench = try! GamePackWorkbench.validated(Data(declaration.utf8), commands: ["status", "fixture_edit"],
        prefix: "stub.", texts: ["stub.values", "stub.options", "stub.family", "stub.grade", "stub.apply"])
    let services = TrainerModuleServices(descriptor: LifecycleStubModule.descriptor, session: .unavailableFixture(),
        logSink: TrainerLogSink(gameID: "fixture", homeDirectory: FileManager.default.temporaryDirectory),
        targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0))
    let model = TrainerPackModel(workbench: workbench, commands: try! TrainerCommandAdmissionTable(packCommands: []), services: services)
    let row = workbench.rows.first { $0.id == "apply" }!, family = row.inputs[0], grade = row.inputs[1], quality = row.inputs[2]
    let legacy = workbench.rows.first { $0.id == "legacy" }!, door = legacy.inputs[0], reward = legacy.inputs[1]
    let strings = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    func option(_ id: String, name: String) -> [String: Any] {
        ["id": id, "names": ["en": name, "zh-CN": name]]
    }
    func report(_ second: String, extra: Bool = false, first: String = "First", legacyDoor: String = "A", selectedFamily: String = "A",
                terms: [String]? = nil) {
        var choices = [option("a", name: first), option("b", name: second)]
        if let terms {
            choices[0]["searchTerms"] = terms
            choices[0]["button"] = ["key": "stub.apply"]
        }
        if extra { choices.append(option("c", name: "Third")) }
        let grouped = ["A", "B"].flatMap { group in
            [("a", "first"), ("b", "second")].map { id, name -> [String: Any] in
                var choice = option(id, name: group + " " + name)
                choice["group"] = group
                return choice
            }
        }
        let qualityVariant: [String: Any] = ["selected": "low", "choices": [option("low", name: "Low"), option("high", name: "High")]]
        var qualityVariants = ["a": qualityVariant, "b": qualityVariant]
        if extra { qualityVariants["c"] = qualityVariant }
        let controls: [String: Any] = [
            "family": ["selected": selectedFamily, "choices": [["id": "A"], ["id": "B"]]],
            "grade": ["variants": [
                "A": ["selected": "a", "choices": choices],
                "B": ["selected": "a", "choices": [option("a", name: "Other first"), option("b", name: "Other second")]]
            ]],
            "quality": ["variants": qualityVariants],
            "apply": ["binding": ["owner": "same"]],
            "legacy": ["binding": ["owner": "legacy"]],
            "door": ["selected": legacyDoor, "choices": [["id": "A"], ["id": "B"]]],
            "reward": ["selected": "a", "choices": grouped]
        ]
        model.applyBackendPayload(["workbench": ["connected": false, "controls": controls]])
        check(model.state != nil, "invalid declared picker report")
        // A menu that opens now must already have the reported owner.
        for (row, input) in [(row, grade), (row, quality), (legacy, reward)] {
            let shown = model.pickerReadout(row, input: input).value
            check(shown == model.pickerValue(row, input: input), "the closed \(input.id) picker waited for another turn after its report")
        }
    }
    report("Second")
    let host = NSHostingView(rootView: TrainerPackView(model: model).trainerTheme(.standard).environmentObject(strings))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 760, height: 420),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func popup(_ view: NSView, input: String = "grade") -> NSPopUpButton? {
        if let button = view as? NSPopUpButton, button.accessibilityIdentifier() == "trainer.input." + input { return button }
        return view.subviews.lazy.compactMap { popup($0, input: input) }.first
    }
    let readout = model.pickerReadout(row, input: grade)
    waitWindow(host, message: "declared closed dependent picker") {
        readout.value.choice?.id == "a" && popup(host)?.isEnabled == true
    }
    let button = popup(host)!, native = button.menu!
    guard let original = button.openedItems.first(where: { $0.choiceID == "b" }),
          let coordinator = original.target as? TrainerNestedPopupButton.Coordinator else { fail("missing actual Pack choice") }
    let owner = readout.value.owner
    let revision = model.inputGeneration(grade, in: row)
    @MainActor final class Probe { var changed = false }
    let probe = Probe()
    withObservationTracking { _ = readout.value } onChange: { MainActor.assumeIsolated { probe.changed = true } }
    report("Renamed", terms: ["Starter"])
    var drained = false
    DispatchQueue.main.async { DispatchQueue.main.async { drained = true } }
    waitWindow(host, message: "closed projection settled an unrelated label") { drained }
    check(model.inputGeneration(grade, in: row) != revision && !probe.changed
          && readout.value.owner == owner && original.title == "Second",
          "an unselected label, a search term or an action's title invalidated the closed picker or its owner")

    // Opening sees the new label; ordinary membership changes do not retire
    // the item or its exact group. The menu uses the newest edit revision.
    check(button.openedItems.first(where: { $0.choiceID == "b" }) === original && original.title == "Renamed",
          "opening lost a surviving Pack choice")
    native.delegate?.menuWillOpen?(native)
    report("Current second", extra: true)
    waitWindow(host, message: "membership change in the actual open Pack menu") {
        original.title == "Current second" && original.isEnabled
    }
    check(native.items.contains(where: { $0 === original }) && !native.items.contains(where: { $0.choiceID == "c" }),
          "a membership change replaced the current native list")
    coordinator.selectItem(original)
    check(model.value(of: grade, in: row) == .string("b"), "surviving choice did not use the current input revision")
    report("Current second", extra: true, first: "Changed first")
    waitWindow(host, message: "the open menu changed another choice") {
        native.items.first(where: { $0.choiceID == "a" })?.title == "Changed first"
    }
    check(model.value(of: grade, in: row) == .string("b"), "changing another option discarded the current local pick")
    // A different source is a real owner change, including a round trip
    // before SwiftUI may render. Reusing the same ID cannot revive the item.
    for source in ["B", "A"] {
        model.choose(source, for: family, in: row, generation: model.inputGeneration(family, in: row))
        check(model.value(of: family, in: row) == .string(source), "could not switch the declared owner")
    }
    let restored = model.value(of: grade, in: row)
    coordinator.selectItem(original)
    check(model.pickerOwner(row, input: grade) != owner && model.value(of: grade, in: row) == restored,
          "a stale item crossed a real parent-owner round trip")
    native.delegate?.menuDidClose?(native)
    report("Current second", extra: true, first: "New first")
    waitWindow(host, message: "selected display changed") { readout.value.choice?.names?["en"] == "New first" }
    check(probe.changed, "the closed picker did not follow its selected reading or owner")

    // Hades I/II have source → selected trait/reward → level/rarity.
    // Keep the direct parent ID identical while the ancestor changes.
    model.dropDrafts(of: row.id)
    let qualityReadout = model.pickerReadout(row, input: quality)
    waitWindow(host, message: "three-level dependent picker") {
        qualityReadout.value.owner == model.pickerOwner(row, input: quality)
            && popup(host, input: "quality")?.openedItems.contains { $0.choiceID == "high" && $0.isEnabled } == true
    }
    let child = popup(host, input: "quality")!.openedItems.first { $0.choiceID == "high" }!
    let childOwner = model.pickerOwner(row, input: quality), childTarget = child.target!, childAction = child.action!
    for source in ["B", "A"] {
        report("Current second", extra: true, selectedFamily: source)
        check(model.value(of: family, in: row) == .string(source)
              && model.value(of: grade, in: row) == .string("a"), "ancestor transition changed its direct child")
    }
    check(NSApp.sendAction(childAction, to: childTarget, from: child)
          && model.pickerOwner(row, input: quality) != childOwner
          && model.value(of: quality, in: row) == .string("low"),
          "a stale native item crossed a reported ancestor round trip")

    // Hades exit rewards and Dead Cells mutations instead use a legacy
    // grouped second picker. Equal IDs must not revive a former owner.
    let legacyReadout = model.pickerReadout(legacy, input: reward)
    waitWindow(host, message: "ordinary grouped choice") {
        legacyReadout.value.choice?.id == "a" && popup(host, input: "reward")?.isEnabled == true
    }
    let legacyButton = popup(host, input: "reward")!, legacyMenu = legacyButton.menu!
    func secondItem() -> NSMenuItem {
        legacyButton.openedItems.first { $0.choiceID == "b" }!
    }
    let oldItem = secondItem(), oldAction = oldItem.action!, oldTarget = oldItem.target!
    let oldOwner = model.pickerOwner(legacy, input: reward)
    for source in ["B", "A"] {
        model.choose(source, for: door, in: legacy, generation: model.inputGeneration(door, in: legacy))
        check(model.value(of: door, in: legacy) == .string(source), "could not change ordinary group")
    }
    check(NSApp.sendAction(oldAction, to: oldTarget, from: oldItem)
          && model.pickerOwner(legacy, input: reward) != oldOwner
          && model.value(of: reward, in: legacy) == .string("a"),
          "a stale native item crossed a local legacy group round trip")

    // The same owner transition can come from a Worker receipt rather than
    // a local selection. Remove the local parent draft, then capture a fresh
    // native item, before the two receipts can trigger a SwiftUI update.
    model.dropDrafts(of: legacy.id)
    waitWindow(host, message: "legacy owner settled") {
        legacyReadout.value.owner == model.pickerOwner(legacy, input: reward)
            && legacyButton.openedItems.contains { $0.choiceID == "b" && $0 !== oldItem && $0.isEnabled }
    }
    let current = secondItem(), currentAction = current.action!, currentTarget = current.target!
    check(current !== oldItem, "the old native item was not retired")
    let reportedOwner = model.pickerOwner(legacy, input: reward)
    report("Current second", extra: true, legacyDoor: "B")
    check(model.value(of: door, in: legacy) == .string("B"), "group report did not reach the ordinary picker")
    report("Current second", extra: true, legacyDoor: "A")
    check(NSApp.sendAction(currentAction, to: currentTarget, from: current)
          && model.pickerOwner(legacy, input: reward) != reportedOwner
          && model.value(of: reward, in: legacy) == .string("a"),
          "a stale native item crossed a reported legacy group round trip")
    legacyMenu.delegate?.menuDidClose?(legacyMenu)
}

@MainActor
private func verifyPackPickerRefresh() {
    typealias Choice = WorkbenchState.Choice
    let strings = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let choices = [Choice(id: "a", names: ["en": "Reward 10", "zh-CN": "奖励1"]),
                   Choice(id: "b", names: ["en": "Reward 2", "zh-CN": "奖励2"])]
    var picked: [String] = []
    func picker(_ options: [Choice], _ name: String, owner: UInt64 = 1, selected: String? = "a",
                sorted: Bool = true, reason: String? = nil, ownerGroup: String? = nil,
                onIdentity: ((Choice.Identity) -> Void)? = nil) -> AnyView {
        AnyView(TrainerPackPicker(title: name, choices: options, sorted: sorted, selected: selected.map(BackendValue.string),
                          identifier: "rewards", owner: owner, reason: reason, ownerGroup: ownerGroup,
                          current: options.named(by: selected.map(BackendValue.string), in: ownerGroup.map { Data($0.utf8) }),
                          hasChoices: !options.isEmpty, onIdentity: onIdentity,
                          onSelect: { picked.append(name + "." + $0) })
            .environmentObject(strings)
            .disabled(reason != nil))
    }
    func popup(in view: NSView) -> NSPopUpButton? {
        if let popup = view as? NSPopUpButton { return popup }
        return view.subviews.lazy.compactMap { popup(in: $0) }.first
    }
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 340, height: 70),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: picker(choices, "first"))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    waitWindow(host, message: "numeric sorting of localized picker options") {
        popup(in: host)?.openedItems.map(\.title) == ["Reward 2", "Reward 10"]
    }
    guard let button = popup(in: host), let menu = button.menu, let original = menu.items.first,
          let coordinator = original.target as? TrainerNestedPopupButton.Coordinator else { fail("missing picker owner") }
    host.rootView = picker(choices, "second")
    waitWindow(host, message: "fresh picker callback") { button.menu?.title == "second" }
    check(button.menu === menu, "unchanged picker lost its menu")
    coordinator.selectItem(original)
    host.rootView = picker(choices, "third", owner: 2)
    waitWindow(host, message: "replacement picker owner") { button.menu?.title == "third" }
    coordinator.selectItem(original)
    check(picked == ["second.b"] && button.openedItems.first !== original, "a retired item was kept")
    _ = button.openedItems
    button.menu?.performActionForItem(at: 0)
    check(picked == ["second.b", "third.b"], "reused picker invoked a retired callback")

    // One opening of the same picker. Its list grows and shrinks; an ID can come back for another group.
    var groups: [Choice.Identity] = []
    func grouped(_ group: String?, _ extra: [Choice], _ name: String) -> AnyView {
        picker([Choice(id: "a", names: ["en": "Reward 10"], group: group)] + extra, name, owner: 2, sorted: false, onIdentity: { groups.append($0) })
    }
    host.rootView = grouped("x", [], "one")
    waitWindow(host, message: "a picker of one choice") { button.menu?.title == "one" }
    guard let kept = button.openedItems.first, let opened = button.menu else { fail("missing choice") }
    opened.delegate?.menuWillOpen?(opened)
    for (extra, name) in [([choices[1]], "two"), ([], "one again")] {
        host.rootView = grouped("x", extra, name)
        waitWindow(host, message: "another list in one opening") { button.menu?.title == name }
        pump(0.05)
        check(button.itemArray.first === kept && kept.isEnabled, "a new list retired a choice that is still in it")
        coordinator.selectItem(kept)
    }
    check(groups == Array(repeating: .init(group: "x", id: "a"), count: 2), "a choice that is still there could not be picked: \(groups)")
    host.rootView = grouped("y", [], "another group")
    waitWindow(host, message: "the same ID for another group") { !kept.isEnabled }
    kept.isEnabled = true
    coordinator.selectItem(kept)
    check(groups.count == 2, "a choice was picked for another group")
    opened.delegate?.menuDidClose?(opened)
    host.rootView = picker(choices, "third", owner: 2)
    waitWindow(host, message: "the next list") { button.menu?.title == "third" && button.openedItems.count == 2 }

    let sameItem = button.itemArray.first
    host.rootView = picker(choices, "selected", owner: 2, selected: "b")
    waitWindow(host, message: "selection moved without an option change") {
        button.openedItems.first?.state == .on && button.openedItems.last?.state == .off
    }
    check(button.itemArray.first === sameItem && button.indexOfSelectedItem == 0, "selection rebuilt the Pack menu")
    host.rootView = picker(choices, "unsorted", selected: "b", sorted: false)
    waitWindow(host, message: "source order and new picker selection") {
        button.openedItems.map(\.title) == ["Reward 10", "Reward 2"] && button.openedItems.last?.state == .on
    }
    host.rootView = picker(choices, "sorted", selected: "b")
    waitWindow(host, message: "same options sorted again") { button.openedItems.first?.title == "Reward 2" }
    strings.language = .zhCN
    waitWindow(host, message: "translated options reordered") {
        button.openedItems.map(\.title) == ["奖励1", "奖励2"] && button.openedItems.last?.state == .on
    }
    var changed = choices
    changed[0].enabled = false
    changed[0].help = ["zh-CN": "暂不可用"]
    host.rootView = picker(changed, "disabled", selected: "b")
    waitWindow(host, message: "same identities with new availability and help") {
        button.openedItems.first?.isEnabled == false && button.openedItems.first?.toolTip == "暂不可用"
    }
    guard let native = button as? TrainerPopupDescriptionButton else { fail("missing native picker help") }
    let reason = strings.string("host.readback.unavailable")
    host.rootView = picker(changed, "unavailable", selected: "b", reason: reason)
    waitWindow(host, message: "unavailable selected option without a description falls back to the reason") {
        !native.isEnabled && native.descriptionText == reason
    }
    host.rootView = picker(changed, "described", selected: "a", reason: reason)
    waitWindow(host, message: "an option's own description still takes precedence") {
        !native.isEnabled && native.descriptionText == "暂不可用"
    }
    host.rootView = picker(changed, "available", selected: "b")
    waitWindow(host, message: "re-enabled picker drops the previous reason") {
        native.isEnabled && native.descriptionText == nil
    }
    for (old, new) in [("é", "e\u{301}"), ("e\u{301}", "é")] {
        for grouped in [false, true] {
            let option = Choice(id: grouped ? "same" : new, names: ["zh-CN": "新选项"],
                                group: grouped ? new : nil, help: ["zh-CN": "说明"])
            host.rootView = picker([option], "same title", selected: grouped ? "same" : old,
                                   ownerGroup: grouped ? old : nil)
            waitWindow(host, message: "a different ID or group cannot select the replacement") {
                let title = (native.cell as? NSPopUpButtonCell)?.menuItem?.title
                return native.openedItems.first?.state == .off && native.descriptionText == nil
                    && title == strings.localized("host.workbench.choose")
            }
            host.rootView = picker([option], "same title", selected: option.id, ownerGroup: option.group)
            waitWindow(host, message: "the current identity restores title, help and checkmark") {
                let title = (native.cell as? NSPopUpButtonCell)?.menuItem?.title
                return native.openedItems.first?.state == .on && native.descriptionText == "说明" && title == "新选项"
            }
        }
    }
    let grouped = [
        Choice(id: "before"),
        Choice(id: "ten", names: ["zh-CN": "奖励10"], sectionNames: ["zh-CN": "组一"], menu: ["zh-CN": "类型"]),
        Choice(id: "middle"),
        Choice(id: "other", sectionNames: ["zh-CN": "组二"], menu: ["zh-CN": "类型"]),
        Choice(id: "two", names: ["zh-CN": "奖励2"], sectionNames: ["zh-CN": "组一"], menu: ["zh-CN": "类型"]),
        Choice(id: "after", menu: ["zh-CN": "其他"]),
    ]
    host.rootView = picker(grouped, "nested")
    waitWindow(host, message: "first-seen sections, submenus and separate ungrouped runs") {
        guard let items = Optional(button.openedItems), items.map(\.title) == ["before", "类型", "middle", "其他"] else { return false }
        return items[1].submenu?.items.map(\.title) == ["组一", "奖励2", "奖励10", "组二", "other"]
    }
    var label = "奖励10"
    check(strings.registerModulePresentation(prefix: "fixture.", resolver: { _, _, _ in label }), "picker resolver")
    var sections = grouped
    sections[3].title = .init("fixture.other")
    sections.append(Choice(id: "third", names: ["zh-CN": "奖励3"], sectionNames: ["zh-CN": "组二"], menu: ["zh-CN": "类型"]))
    func submenuItems() -> [NSMenuItem]? { button.openedItems.first { $0.title == "类型" }?.submenu?.items }
    host.rootView = picker(sections, "two sorted headings")
    waitWindow(host, message: "each heading sorts its own choices") {
        submenuItems()?.map(\.title) == ["组一", "奖励2", "奖励10", "组二", "奖励3", "奖励10"]
    }
    label = "奖励1"
    sections[4].enabled = false
    sections[4].help = ["zh-CN": "暂不可用"]
    host.rootView = picker(sections, "updated headings", selected: "other")
    waitWindow(host, message: "reused order has fresh availability while the other heading reorders") {
        guard let items = submenuItems(),
              items.map(\.title) == ["组一", "奖励2", "奖励10", "组二", "奖励1", "奖励3"] else { return false }
        return !items[1].isEnabled && items[1].toolTip == "暂不可用" && items[4].state == .on
    }
    sections.remove(at: 4)
    host.rootView = picker(sections, "smaller headings")
    waitWindow(host, message: "a singleton first heading leaves the other order intact") {
        submenuItems()?.map(\.title) == ["组一", "奖励10", "组二", "奖励1", "奖励3"]
    }
    label = "奖励10"
    let dynamic = [Choice(id: "a", title: .init("fixture.a")), choices[1]]
    host.rootView = picker(dynamic, "dynamic")
    waitWindow(host, message: "module-provided option") { button.openedItems.map(\.title) == ["奖励2", "奖励10"] }
    label = "奖励1"
    host.rootView = picker(dynamic, "fresh")
    waitWindow(host, message: "picker reordered fresh module text") { button.openedItems.map(\.title) == ["奖励1", "奖励2"] }
    label = "奖励2"
    host.rootView = picker(Array(dynamic.reversed()), "equal")
    waitWindow(host, message: "equal names break ties by option ID") {
        button.openedItems.compactMap { $0.representedObject as? String } == ["a", "b"]
            && button.openedItems.map(\.title) == ["奖励2", "奖励2"]
    }
    var identities: [Choice.Identity] = []
    for group in ["é", "e\u{301}", "é"] {
        let duplicate = [Choice(id: "same", group: group), Choice(id: "same", group: "other")]
        let name = "group.\(group.utf8.count)"
        host.rootView = picker(duplicate, name, selected: nil, sorted: false, onIdentity: { identities.append($0) })
        waitWindow(host, message: "current unselected grouped picker") { button.menu?.title == name }
        let prior = identities.count
        _ = button.openedItems
        button.menu?.performActionForItem(at: 0)
        check(identities.count == prior + 1 && identities.last?.group?.utf8.elementsEqual(group.utf8) == true
              && identities.last?.id == "same" && picked == ["second.b", "third.b"],
              "grouped selection missed the current identity or sent a menu-local ID")
    }
    for id in ["é", "e\u{301}"] {
        let name = "plain.\(id.utf8.count)"
        host.rootView = picker([Choice(id: id, names: ["zh-CN": "一"])], name, selected: nil)
        waitWindow(host, message: "plain picker with a canonically equivalent ID") { button.menu?.title == name }
        _ = button.openedItems
        button.menu?.performActionForItem(at: 0)
        check(picked.last?.utf8.elementsEqual((name + "." + id).utf8) == true, "plain picker sent an old ID encoding")
    }

    // A search narrows the source in place. Keep numeric order but take
    // the latest notes, availability and help from the filtered choices.
    let catalog = (1...96).reversed().map { number in
        Choice(id: "item.\(number)", names: ["zh-CN": "道具🎯\(number)"], detailNames: ["zh-CN": ["常见", "武器"]],
               help: ["zh-CN": "说明\(number)"], count: 2)
    }
    host.rootView = picker(catalog, "all", selected: "item.10")
    waitWindow(host, message: "localized catalog with numeric ordering") {
        button.openedItems.count == 96 && button.indexOfSelectedItem == 9 && native.descriptionText == "说明10"
    }
    guard let retired = button.itemArray.first else { fail("missing catalog menu") }
    host.rootView = picker(catalog, "next", selected: "item.12")
    waitWindow(host, message: "selection moved along with closed help") {
        button.openedItems.count == 96 && button.indexOfSelectedItem == 11 && native.descriptionText == "说明12"
    }
    check(button.itemArray.first === retired && button.itemArray[9].state == .off, "selection discarded the native catalog")
    var filtered = catalog.filter { $0.id.hasSuffix("2") }
    filtered[0].enabled = false
    filtered[0].help = ["zh-CN": "暂不可用"]
    host.rootView = picker(filtered, "matches", selected: "item.12")
    waitWindow(host, message: "filtered catalog with refreshed reasons") {
        button.openedItems.count == 10 && button.indexOfSelectedItem == 1 && button.openedItems.last?.toolTip == "暂不可用"
    }
    let oldCount = picked.count
    coordinator.selectItem(retired)
    let title = button.openedItems.last?.attributedTitle
    check(picked.count == oldCount && title?.string == "道具🎯92 ×2 · 常见 · 武器"
          && title?.attribute(.foregroundColor, at: "道具🎯92".utf16.count, effectiveRange: nil) as? NSColor == .tertiaryLabelColor,
          "a filtered-out item fired or the disabled note lost its styling")
    host.rootView = picker(catalog, "clear search", selected: "item.92")
    waitWindow(host, message: "restored full menu with current selection") {
        button.openedItems.count == 96 && button.indexOfSelectedItem == 91 && button.itemArray[91].isEnabled && native.descriptionText == "说明92"
    }
}

/// The menus of a real pack model, open while its reports change their lists.
@MainActor
private func verifyPackMenuOwners() {
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"common","title":"host.section.common","icon":"chart","groups":[
       {"kind":"editor","editor":{"id":"options","title":"host.section.values","icon":"gift",
         "inputs":[{"kind":"choice","id":"family","title":"host.section.values","param":"family"},
                   {"kind":"choice","id":"grade","title":"host.section.values","param":"grade","dependsOn":"family"}],
         "actions":[{"id":"apply","button":"host.refresh","action":{"command":"apply"},"inputIDs":["family","grade"],"subject":"family"}],
         "layout":{"rows":[["family","grade","apply"]]}}},
       {"kind":"acquisition","row":{"kind":"action","id":"take","title":"host.section.values","icon":"gift","button":"host.refresh",
         "action":{"command":"apply"},"inputs":[{"kind":"choice","id":"item","title":"host.section.values","param":"item"}]}},
       {"kind":"resourceEditor","editor":{"id":"materials","title":"host.section.values","icon":"gift",
         "count":{"minimum":1,"maximum":999},"action":{"command":"apply","valueParam":"value"},"refresh":{"command":"status"}}}
     ]}]}
    """#
    let services = TrainerModuleServices(descriptor: LifecycleStubModule.descriptor, session: .unavailableFixture(),
        logSink: TrainerLogSink(gameID: "fixture", homeDirectory: FileManager.default.temporaryDirectory),
        targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0))
    let model = TrainerPackModel(workbench: try! JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
                                 commands: try! TrainerCommandAdmissionTable(packCommands: []), services: services)
    func names(_ name: String) -> [String: String] { ["en": name, "zh-CN": name] }
    func choices(_ list: [(id: String, name: String)]) -> [[String: Any]] { list.map { ["id": $0.id, "names": names($0.name)] } }
    func report(family: String = "fruit", _ grades: [(id: String, name: String)], binding: String = "one", ore: Int = 1, version: String = "one") {
        let fixed: [String: Any] = ["choices": choices([("a", "Fixed"), ("b", "Other")]), "selected": "b"]
        let directory: [String: Any] = ["groups": [["id": "all", "names": names("All")] as [String: Any]], "items": ["ore", "wood"].map {
            ["id": $0, "group": "all", "names": names($0), "params": ["item": $0]] as [String: Any]
        }]
        model.applyBackendPayload(["workbench": ["connected": false, "controls": [
            "family": ["choices": choices([("fruit", "Fruit"), ("bread", "Bread")]), "selected": family],
            "grade": ["variants": ["fruit": ["choices": choices(grades), "selected": "b"], "bread": fixed]],
            "apply": ["binding": ["owner": binding], "allowedSubjects": ["fruit", "bread"]],
            "item": ["choices": choices([("sword", "Sword"), ("shield", "Shield")]), "selected": "sword"],
            "take": ["binding": ["owner": "one"]],
            "materials": ["resource": ["catalogVersion": version, "catalog": directory,
                                       "items": ["ore": ["value": ore], "wood": ["value": 5]]]],
        ] as [String: Any]] as [String: Any]])
        check(model.state?.controls["grade"] != nil, "the report was not read")
    }
    let strings = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    report([("a", "A"), ("b", "B")])
    let host = NSHostingView(rootView: TrainerPackView(model: model).trainerTheme(.standard).environmentObject(strings))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func popup(_ id: String, in view: NSView? = nil) -> NSPopUpButton? {
        let view = view ?? host
        if let button = view as? NSPopUpButton, button.accessibilityIdentifier() == id { return button }
        return view.subviews.lazy.compactMap { popup(id, in: $0) }.first
    }
    /// The button, its first item and what picks it, in a menu that is open now.
    func open(_ id: String) -> (button: NSPopUpButton, item: NSMenuItem, pick: () -> Void) {
        waitWindow(host, message: "the picker \(id)") { popup(id)?.isEnabled == true }
        guard let button = popup(id), let item = button.openedItems.first(where: { $0.representedObject != nil }),
              let coordinator = item.target as? TrainerNestedPopupButton.Coordinator else { fail("no items in \(id)") }
        button.menu?.delegate?.menuWillOpen?(button.menu!)
        return (button, item, { coordinator.selectItem(item) })
    }
    func close(_ button: NSPopUpButton) { button.menu?.delegate?.menuDidClose?(button.menu!) }
    guard let row = model.workbench.rows.first(where: { $0.id == "apply" }), let take = model.workbench.rows.first(where: { $0.id == "take" }),
          let grade = row.inputs.last, let item = take.inputs.last else { fail("missing declared rows") }

    // Its own list changes three times. The closed label and the item under the pointer stay the same ones.
    var grades = open("trainer.input.grade")
    let label = (grades.button.cell as? NSPopUpButtonCell)?.menuItem
    for (number, list) in [[("a", "A1"), ("b", "B")], [("a", "A2"), ("b", "B"), ("c", "C")], [("a", "A3"), ("b", "B")]].enumerated() {
        report(list)
        waitWindow(host, message: "the open menu shows report \(number + 1)") { grades.item.title == "A\(number + 1)" }
        check(grades.item.isEnabled && grades.item.menu === grades.button.menu, "an ordinary report retired an open menu")
    }
    check(label != nil && (grades.button.cell as? NSPopUpButtonCell)?.menuItem === label, "another list replaced an unchanged label")
    grades.pick()
    check(model.value(of: grade, in: row) == .string("a"), "an open menu refused a choice that is still there")
    close(grades.button)

    // The same ID for another parent, or for another binding of the action, is another choice.
    for (family, binding) in [("bread", "one"), ("bread", "two")] {
        grades = open("trainer.input.grade")
        report(family: family, [("a", "A"), ("b", "B")], binding: binding)
        waitWindow(host, message: "another owner of the open menu") { !grades.item.isEnabled }
        check(model.value(of: grade, in: row) == .string("b"), "another owner kept a pick")
        grades.item.isEnabled = true
        grades.pick()
        check(model.value(of: grade, in: row) == .string("b"), "an open menu picked for an earlier owner")
        close(grades.button)
    }

    // A search drops the picked item. The panel can still pick another one.
    model.choose("shield", for: item, in: take, generation: model.inputGeneration(item, in: take))
    model.search("sword", for: item, names: strings)
    model.search("", for: item, names: strings)
    check(model.value(of: item, in: take) == .string("sword"), "the search kept a hidden pick")
    waitWindow(host, message: "the whole list after the search") { popup("trainer.input.item")?.openedItems.count == 2 }
    popup("trainer.input.item")?.menu?.performActionForItem(at: 1)
    check(model.value(of: item, in: take) == .string("shield"), "a search left the panel without a pick")

    // Amounts are readings. Another directory is another owner.
    let materials = open("trainer.resource.materials.item")
    report([("a", "A"), ("b", "B")], ore: 7)
    waitWindow(host, message: "an amount in the open menu") { materials.item.title.contains("7") }
    check(materials.item.isEnabled, "an amount retired an open menu")
    report([("a", "A"), ("b", "B")], ore: 7, version: "two")
    waitWindow(host, message: "another directory behind the open menu") { !materials.item.isEnabled }
    close(materials.button)
}

@MainActor
private func verifyRetainedSectionAfterReflow() {
    struct Panel: View {
        let navigation: TrainerSectionNavigation
        @EnvironmentObject var localization: TrainerLocalizationStore
        var body: some View {
            TrainerWorkbenchViewport(navigation: navigation) {
                VStack(spacing: 0) {
                    // Localized metric labels can change the number of preceding rows.
                    Color.clear.frame(height: localization.language == .en ? 480 : 400)
                    PageHelpLabelProbe(id: "destination").frame(height: 80).trainerSectionTarget("destination")
                    Color.clear.frame(height: 600)
                }
            } feedback: { EmptyView() }
        }
    }
    let navigation = TrainerSectionNavigation(), visibility = TrainerGamePageVisibility()
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(navigation: navigation).trainerTheme(.standard)
        .environmentObject(localization).environment(\.trainerGamePageVisibility, visibility))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 480, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func marker(_ view: NSView) -> NSView? {
        if view.identifier?.rawValue == "destination.swiftui-label" { return view }
        return view.subviews.lazy.compactMap(marker).first
    }
    waitWindow(host, message: "mounted section") { marker(host)?.enclosingScrollView != nil }
    let label = marker(host)!, scroll = label.enclosingScrollView!, clip = scroll.contentView
    func aligned() -> Bool { abs(label.convert(label.bounds, to: scroll).minY) < 1 }
    navigation.navigate(to: "destination")
    waitWindow(host, message: "jumped to section") { navigation.selection == "destination" && aligned() }
    visibility.setVisible(false)
    waitWindow(host, message: "hid page at selected section") { scroll.isHidden }
    let height = scroll.documentView!.bounds.height
    localization.language = .zhCN
    visibility.setVisible(true)
    waitWindow(host, message: "selected heading followed shorter translated content") {
        !scroll.isHidden && scroll.documentView!.bounds.height < height && aligned()
    }
    clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + 32))
    scroll.reflectScrolledClipView(clip)
    let manual = clip.bounds.origin
    localization.language = .en
    waitWindow(host, message: "restored longer content") { scroll.documentView!.bounds.height == height }
    pump()
    check(clip.bounds.origin == manual, "reflow overrode a player's manual scroll")
}

@MainActor
@Observable
private final class RetainedSearchQuery {
    var text = ""
    var available = true
    @ObservationIgnored var lookups: [(text: String, enabled: Bool, language: TrainerPresentationLanguage)] = []
}

@MainActor
private func verifyRetainedSearch() {
    struct Panel: View {
        @Bindable var query: RetainedSearchQuery
        var body: some View {
            TrainerHostWorkbenchSearch(catalog: .init(query: $query.text) { text, localization in
                query.lookups.append((text, query.available, localization.language))
                return [.init(id: "one", title: localization.localized("host.search.clear"), detail: "",
                              icon: .declared("controls"), sectionID: "tools", isAvailable: query.available,
                              onNavigate: { fail("unexpected navigation") })]
            })
        }
    }
    let query = RetainedSearchQuery(), visibility = TrainerGamePageVisibility()
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(query: query).trainerTheme(.standard)
        .environmentObject(localization).environment(\.trainerGamePageVisibility, visibility))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 480, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func field(_ view: NSView) -> NSTextField? {
        if let input = view as? NSTextField { return input }
        return view.subviews.lazy.compactMap(field).first
    }
    func rendered(_ text: String, enabled: Bool = true) {
        waitWindow(host, message: "search text \(text) in \(localization.language)") {
            guard let input = field(host) else { return false }
            return input.stringValue == text && input.isEnabled == enabled
                && input.placeholderString == localization.localized("host.workbench.search")
        }
    }
    rendered("")
    query.text = "   "
    rendered("   ")
    check(query.lookups.isEmpty, "empty search resolved the whole catalog")
    query.text = "one"
    rendered("one")
    waitWindow(host, message: "active search") { query.lookups.last?.text == "one" }
    query.available = false
    waitWindow(host, message: "result changed while the query stayed the same") { query.lookups.last?.enabled == false }
    localization.language = .zhCN
    waitWindow(host, message: "results translated without retyping") { query.lookups.last?.language == .zhCN }
    visibility.setVisible(false)
    rendered("one", enabled: false)
    query.lookups.removeAll()
    localization.language = .en
    rendered("one", enabled: false)
    visibility.setVisible(true)
    rendered("one")
    check(query.lookups.isEmpty, "switching back reopened a dismissed search")
    query.text = "two"
    rendered("two")
    waitWindow(host, message: "new search after switching pages") { query.lookups.last?.text == "two" }
    query.text = ""
    rendered("")
    check(query.lookups.allSatisfy { $0.text == "two" }, "clearing a search scanned the catalog")
}

@MainActor
private func verifyLargeSearchResults() {
    struct Row: Identifiable { let id: Int }
    let rows = (0..<240).map(Row.init)
    let query = RetainedSearchQuery()
    var rendered: Set<Int> = []
    let field = TrainerWorkbenchSearchField(
        text: Binding(get: { query.text }, set: { query.text = $0 }),
        placeholder: "Search", clearLabel: "Clear", emptyLabel: "Empty",
        search: { text in
            if text == "first" { return [rows[0]] }
            if text == "last" { return [rows.last!] }
            return rows
        },
        title: { row in
            rendered.insert(row.id)
            return "Item \(row.id)"
        },
        detail: { _ in "Inventory" }, icon: { _ in .declared("controls") },
        isAvailable: { query.available || $0.id == rows.last!.id },
        onNavigate: { _ in fail("scrolling a result should not navigate") }
    )
    let host = NSHostingView(rootView: field.trainerTheme(.standard))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 480, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func scrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap(scrollView).first
    }
    func resultViewport() -> NSScrollView? {
        NSApp.windows.lazy.filter { $0 !== window && $0.isVisible }
            .compactMap(\.contentView).compactMap(scrollView).first
    }
    host.layoutSubtreeIfNeeded()
    query.text = "all"
    waitWindow(host, message: "large result viewport") {
        guard let scroll = resultViewport(), let document = scroll.documentView else { return false }
        return rendered.contains(0) && document.bounds.height > scroll.contentView.bounds.height
    }
    check(!rendered.contains(rows.last!.id), "opening results constructed the entire offscreen catalog")
    let scroll = resultViewport()!, clip = scroll.contentView
    clip.scroll(to: NSPoint(x: 0, y: scroll.documentView!.bounds.height - clip.bounds.height))
    scroll.reflectScrolledClipView(clip)
    waitWindow(host, message: "scrolling reached the final result") { rendered.contains(rows.last!.id) }
    query.text = "first"
    waitWindow(host, message: "narrowing a scrolled catalog exposed its one result") {
        guard let document = resultViewport()?.documentView else { return false }
        return document.bounds.height <= clip.bounds.height && clip.bounds.minY == 0
    }

    // Broadening the query inserts disabled rows above the only navigable
    // result. Return must still have a visible destination.
    rendered.removeAll()
    query.available = false
    query.text = "last"
    waitWindow(host, message: "selected the isolated last result") { rendered.contains(rows.last!.id) }
    query.text = "all"
    waitWindow(host, message: "the selection stayed visible after broadening the query") {
        guard let document = scroll.documentView, document.bounds.height > clip.bounds.height else { return false }
        return clip.bounds.maxY >= document.bounds.height - 1
    }
}

@MainActor
private func verifyHostTemplateResolution() {
    let names = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let count = "host.save.fileCount"
    check(names.localized(count, arguments: ["7"]) == "7 files", "initial argument")
    check(names.localized(count, arguments: ["{0}"]) == "{0} files", "argument interpreted as a new template")
    check(names.localized(count, language: .zhCN, arguments: ["2"]) == "2 个文件", "explicit language")
    check(names.localized(count, arguments: ["3"]) == "3 files", "explicit language changed current table")
    check(names.localized("host.saveEditor.appendKey") == "Key", "missing known Host label")
    // Swift strings compare these K spellings equally. Bundle keys are literal.
    let unknown = "host.saveEditor.append\u{212A}ey"
    check(names.localized(unknown).utf8.elementsEqual(unknown.utf8), "unknown Host key reused an equivalent spelling")
    check(names.localized("host.unknown.{0}", arguments: ["first"]) == "host.unknown.first"
          && names.localized("host.unknown.{0}", arguments: ["next"]) == "host.unknown.next",
          "fallback retained an earlier argument")

    let key = "fixture.status"
    let message = TrainerTextToken(key: count, arguments: ["5"]).about(.init(key: key, arguments: ["current"]))
    check(names.registerModulePresentation(prefix: "fixture.") { _, args, _ in args[0] }, "first module registration")
    check(names.string(message) == "current: 5 files", "mixed module and Host token")
    names.unregisterModulePresentation(prefix: "fixture.")
    check(names.string(message) == "fixture.status: 5 files", "retired module still owns the token")
    check(names.registerModulePresentation(prefix: "fixture.") { _, _, _ in "new" }, "replacement module registration")
    names.language = .zhCN
    check(names.string(message) == "new：5 个文件", "module replacement or language change retained old copy")
}

/// Backup summaries have distinct, readable lines even when their display labels
/// repeat. The localized omission explanation and a legacy literal "+2" stay distinct.
@MainActor
private func verifyBackupSummaryPresentation() {
    let first = "Slot 0: 12,345,678,901,234 · Complete summary"
    let second = "Slot 0: 98,765"
    let third = "+2"
    final class Values: ObservableObject {
        @Published var includesOmission = true
    }
    struct Panel: View {
        @ObservedObject var values: Values
        @EnvironmentObject private var localization: TrainerLocalizationStore
        let details: [String]

        var body: some View {
            let marker = localization.language == .zhCN ? "另有 2 条摘要未显示" : "2 additional summaries omitted"
            TrainerSaveBackupDetails(details: values.includesOmission ? details + [marker] : details)
                .frame(width: 160)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    let values = Values()
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(values: values, details: [first, second, third])
        .environmentObject(localization))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 220, height: 240),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    func expect(_ expected: [String], absent: String? = nil) {
        waitWindow(host, message: "every backup summary line remains visible and accessible verbatim") {
            let frames = expected.compactMap { namedNativeControl(host, role: "AXStaticText", name: $0)?.frame }
            guard frames.count == expected.count, frames[0].height > frames[1].height else { return false }
            if let absent, namedNativeControl(host, role: "AXStaticText", name: absent) != nil { return false }
            return zip(frames, frames.dropFirst()).allSatisfy {
                abs($0.0.midY - $0.1.midY) >= ($0.0.height + $0.1.height) / 2 - 1
            }
        }
    }
    expect([first, second, third, "2 additional summaries omitted"])
    localization.language = .zhCN
    expect([first, second, third, "另有 2 条摘要未显示"], absent: "2 additional summaries omitted")
    values.includesOmission = false
    // In an older backup the final detail can be literal text. Its spelling
    // alone must not create an omission explanation.
    expect([first, second, third], absent: "另有 2 条摘要未显示")
}

@MainActor
func verifyRetainedHostPages() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    verifyNativeVisibilityOwnership()
    verifyLargeSearchResults()
    verifyPopupRefresh()
    verifyPopupHelpOverReadings()
    verifyPopupNaturalSize()
    verifyPackPickerRefresh()
    verifyPackMenuOwners()
    verifyDeclaredPickerOwner()
    verifyRetainedSearch()
    verifyRetainedSectionAfterReflow()
    verifyHostTemplateResolution()
    verifyBackupSummaryPresentation()
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    // Metric card suffixes use the Host locale, including live language changes.
    check(TrainerStatMetricUnit.perSecond.suffix(using: localization) == "/秒", "Chinese rate unit must be localized")
    check(TrainerStatMetricUnit.seconds.suffix(using: localization) == "秒", "Chinese duration unit changed")
    check(TrainerValueReadback.configured(reportedCoefficient: "85%").label(localization) == "设定 · 系数回报：85%", "Chinese speed hover lost reported coefficient")
    check(TrainerValueReadback.previous.label(localization) == "上次读数", "Chinese speed hover lost historical source")
    localization.language = .en
    check(TrainerValueReadback.configured(reportedCoefficient: nil).label(localization) == "Setting · Reported: —", "Missing speed sample became a measured coefficient")
    check(TrainerValueReadback.coefficient.label(localization) == "Reported coefficient", "English speed hover lost coefficient source")
    check(TrainerValueReadback.unavailable.label(localization) == "No game sample", "Unavailable speed hover copy changed")
    check(TrainerValueReadback.setting.label(localization) == "Trainer setting", "Desired speed hover lost setting source")
    check(TrainerStatMetricUnit.perSecond.suffix(using: localization) == "/s", "English rate unit changed")
    check(TrainerStatMetricUnit.seconds.suffix(using: localization) == "s", "English duration unit changed")
    check(TrainerStatMetricUnit.count.suffix(using: localization).isEmpty, "Count must remain unitless")
    check(TrainerStatMetricUnit.capacity(42).suffix(using: localization) == "/ 42", "Capacity formatting changed")
    verifyShortcutColumns()
    verifyLocalizedNumberRejection()
    verifyCounterCapacityTransition()
    verifyMetricReflow()
    verifyCollapsedMetrics()
    verifyLocalizedMetricLayout()
    verifyLongMetricValueHelp()
    localization.language = .zhCN
    let alpha = FixtureGameContext<ProbeModule<AlphaPageProbe>>(
        session: TrainerBackendSession.unavailableFixture())
    let beta = FixtureGameContext<ProbeModule<BetaPageProbe>>(
        session: TrainerBackendSession.unavailableFixture())
    let application = TrainerApplicationCoordinator(contexts: [alpha, beta], localization: localization, sidebarDefaults: InMemoryDefaults())
    // The window and the App menu follow structural changes alone. The
    // library also follows what settles in each game, even a hidden one.
    @MainActor final class WindowProbe {
        var changed = false
        var published = false
    }
    let probe = WindowProbe()
    withObservationTracking {
        _ = (application.contexts, application.selectedGameID, application.mountedGameIDs,
             application.stoppingGameID, application.terminationRequested)
    } onChange: {
        MainActor.assumeIsolated { probe.changed = true }
    }
    let structure = application.objectWillChange.sink { probe.changed = true }
    let subscription = application.lifecycleChanges.sink { probe.published = true }
    beta.objectWillChange.send()
    beta.lifecycleChanges.send()
    // SwiftUI manages contentMaxSize. Simulate a hard upper bound even
    // when the offscreen test window has no associated display.
    final class LimitedWindow: NSWindow {
        var widthLimit: CGFloat = .infinity
        override var contentMaxSize: NSSize {
            get { NSSize(width: min(super.contentMaxSize.width, widthLimit), height: super.contentMaxSize.height) }
            set { super.contentMaxSize = newValue }
        }
    }
    let window = LimitedWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                               styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    final class Sidebar: ObservableObject {
        @Published var preferred = true
        @Published var room = TrainerSidebarRoom()
        @MainActor var shown: Bool {
            get { preferred && room.available }
            set { TrainerSidebarRoom.sidebar(Binding(get: { self.preferred }, set: { self.preferred = $0 }),
                                             in: Binding(get: { self.room }, set: { self.room = $0 })).wrappedValue = newValue }
        }
    }
    struct Mounted: View {
        let application: TrainerApplicationCoordinator
        @ObservedObject var sidebar: Sidebar
        var body: some View {
            TrainerGamePages(application: application,
                             sidebarVisible: TrainerSidebarRoom.sidebar($sidebar.preferred, in: $sidebar.room),
                             room: $sidebar.room).trainerTheme(.standard)
                .environment(\.trainerUnifiedTopBar, true)
        }
    }
    let sidebar = Sidebar()
    let host = NSHostingView(rootView: Mounted(application: application, sidebar: sidebar).environmentObject(localization))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func field(_ id: String, in view: NSView) -> NSTextField? {
        if let n = view as? NSTextField, n.accessibilityIdentifier() == id { return n }
        for subview in view.subviews {
            if let n = field(id, in: subview) { return n }
        }
        return nil
    }
    /// Native help AppKit can still show: hidden views are out of its tracking.
    func reachableHelp(in view: NSView) -> Set<String> {
        guard !view.isHidden else { return [] }
        return view.subviews.reduce(into: Set([view.toolTip].compactMap { $0 }.filter { $0.hasSuffix(".help") })) {
            $0.formUnion(reachableHelp(in: $1))
        }
    }
    func popup(_ id: String, in view: NSView) -> TrainerPopupDescriptionButton? {
        if let n = view as? TrainerPopupDescriptionButton, n.accessibilityIdentifier() == id + ".popup" { return n }
        return view.subviews.lazy.compactMap { popup(id, in: $0) }.first
    }
    func label(_ id: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == id + ".swiftui-label" { return view }
        return view.subviews.lazy.compactMap { label(id, in: $0) }.first
    }
    func receivesClicks(_ control: NSView) -> Bool {
        let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: host.superview)
        guard let hit = host.hitTest(point) else { return false }
        return hit === control || hit.isDescendant(of: control)
    }
    let a = AlphaPageProbe.id, b = BetaPageProbe.id
    waitWindow(host, message: "first page mounted") { field(a, in: host) != nil }
    let first = field(a, in: host)!
    waitWindow(host, message: "hidden game still updates library") { probe.published }
    subscription.cancel()
    structure.cancel()
    check(!probe.changed, "a game reading invalidated the window structure")
    check(field(b, in: host) == nil && application.mountedGameIDs == [a], "mounted an unselected page at launch")
    check(window.makeFirstResponder(first), "could not edit the first page")
    guard let firstEditor = first.currentEditor() as? NSTextView else { fail("missing first native editor") }
    firstEditor.insertText("draft A", replacementRange: NSRange(location: 0, length: firstEditor.string.utf16.count))
    guard let viewport = first.enclosingScrollView else { fail("missing workbench") }
    let initialWidth = viewport.bounds.width
    let rail = TrainerSidebarDivider.standardRailWidth
    let fullWidth = initialWidth + TrainerTheme.standard.sidebarWidth - rail
    prepareNativeFixture()
    func hasSidebar() -> Bool {
        namedNativeControl(host, role: "AXButton", name: "host.game." + a) != nil
    }
    firstEditor.setMarkedText("输入", selectedRange: NSRange(location: 1, length: 0),
                              replacementRange: NSRange(location: NSNotFound, length: 0))
    let composing = firstEditor.string
    func orderGames(compact: Bool) {
        let prefix = compact ? "host.game.icon." : "host.game."
        func center(_ game: String) -> NSPoint {
            guard let node = namedNativeControl(host, role: "AXButton", name: prefix + game) else {
                fail("missing draggable game " + game)
            }
            return window.convertPoint(fromScreen: NSPoint(x: node.frame.midX, y: node.frame.midY))
        }
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 3, clickCount: 1, pressure: 1)!
        }
        let start = center(b), end = center(a)
        guard let handle = host.hitTest(host.superview?.convert(start, from: nil) ?? start) as? TrainerGameDrag.Handle else {
            fail("mouse did not reach the game drag source at \(start)")
        }
        func begin() {
            let down = event(.leftMouseDown, start)
            _ = TrainerTextEditingDismissal.handle(down, in: window)
            handle.mouseDown(with: down)
            handle.mouseDragged(with: event(.leftMouseDragged, end))
            pump()
            check(application.sidebarGames.map(\.id) == [a, b], "a preview changed the saved order")
        }
        func cancelWithEscape() {
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            NSApp.sendEvent(escape)
        }
        handle.mouseDown(with: event(.leftMouseDown, start))
        let slightMove = NSPoint(x: start.x + 2, y: start.y + 2)
        handle.mouseDragged(with: event(.leftMouseDragged, slightMove))
        check(application.selectedGameID == a && !application.hasCustomSidebarOrder,
              "a short press visited a game or entered sorting before release")
        cancelWithEscape()
        handle.mouseUp(with: event(.leftMouseUp, start))
        check(application.selectedGameID == a, "Escape turned a press into a selection")
        begin()
        cancelWithEscape()
        handle.mouseUp(with: event(.leftMouseUp, end))
        check(!application.hasCustomSidebarOrder, "cancelled move was persisted")
        begin()
        handle.mouseUp(with: event(.leftMouseUp, .init(x: host.bounds.maxX - 5, y: end.y)))
        check(!application.hasCustomSidebarOrder, "outside drop was persisted")
        begin()
        handle.mouseUp(with: event(.leftMouseUp, end))
        waitWindow(host, message: "inactive game moved first") {
            application.sidebarGames.map(\.id) == [b, a] && center(b).y > center(a).y
        }
        check(application.hasCustomSidebarOrder && application.contexts.map(\.id) == [a, b],
              "game order changed the workspace")
        check(application.selectedGameID == a && application.mountedGameIDs == [a] && field(b, in: host) == nil,
              "reordering visited the inactive game")
        check(first.currentEditor() === firstEditor && firstEditor.hasMarkedText() && firstEditor.string == composing,
              "reordering ended the active composition")
        pump(TrainerMotion.duration(.selection))
        guard let menu = handle.menu(for: event(.rightMouseDown, center(b))) else { fail("missing order menu") }
        menu.update()
        let titles = ["host.sidebar.moveUp", "host.sidebar.moveDown", "host.sidebar.resetOrder"]
        let commands = menu.items.filter { !$0.isSeparatorItem }
        check(commands.map(\.title) == titles.map { localization.localized($0) }
              && commands.map(\.isEnabled) == [false, true, true], "wrong order menu for the first game")
        menu.performActionForItem(at: menu.numberOfItems - 1)
        waitWindow(host, message: "default game order restored") {
            !application.hasCustomSidebarOrder && center(a).y > center(b).y
        }
    }
    orderGames(compact: false)
    func divider(_ view: NSView) -> TrainerSidebarDivider.Handle? {
        if let handle = view as? TrainerSidebarDivider.Handle { return handle }
        return view.subviews.lazy.compactMap(divider).first
    }
    guard let handle = divider(host) else { fail("missing sidebar divider") }
    func mouse(_ kind: NSEvent.EventType, _ x: CGFloat, clicks: Int = 1) {
        let point = NSPoint(x: x, y: host.bounds.midY)
        let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: clicks, pressure: 1)!
        if kind == .leftMouseDown {
            let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
            check(hit === handle, "divider pointer did not reach its native handle")
            _ = TrainerTextEditingDismissal.handle(event, in: window)
            handle.mouseDown(with: event)
        } else if kind == .leftMouseDragged { handle.mouseDragged(with: event) }
        else { handle.mouseUp(with: event) }
    }
    let wide = TrainerTheme.standard.sidebarWidth
    mouse(.leftMouseDown, wide)
    mouse(.leftMouseDragged, wide - 12)
    check(sidebar.shown, "small divider movement flipped the sidebar")
    mouse(.leftMouseDragged, rail)
    waitWindow(host, message: "dragging left revealed the icon rail before mouse-up") {
        viewport.bounds.width == fullWidth && !hasSidebar()
            && namedNativeControl(host, role: "AXButton", name: "host.game.icon." + b) != nil
    }
    check(application.selectedGameID == a && application.mountedGameIDs == [a] && field(b, in: host) == nil,
          "collapsing the sidebar visited another game")
    // Half of a 1440 pt desktop holds the smallest window, whatever the
    // scroll bar setting. An open sidebar does not raise that minimum.
    let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    let pageMinimum = TrainerTheme.standard.contentMinWidth + 2 * TrainerTheme.standard.compactPagePadding + scroller
    let minimum = rail + 1 + pageMinimum, sidebarMinimum = wide + 1 + pageMinimum
    check(minimum <= 720, "the smallest window does not fit half a laptop desktop")
    waitWindow(host, message: "one window minimum") {
        window.contentMinSize.height > 0 && window.contentMinSize.width == minimum
    }
    mouse(.leftMouseDragged, (rail + wide) / 2 + 2)
    check(!sidebar.shown, "midpoint jitter reopened the sidebar")
    for shown in [true, false, true] {
        mouse(.leftMouseDragged, shown ? wide : rail)
        waitWindow(host, message: "interrupted sidebar transition") {
            sidebar.shown == shown && divider(host) === handle && viewport.bounds.width == (shown ? initialWidth : fullWidth)
        }
    }
    mouse(.leftMouseUp, wide)
    waitWindow(host, message: "restored the selected game card") { hasSidebar() }
    check(first.currentEditor() === firstEditor && firstEditor.string == composing && firstEditor.hasMarkedText(),
          "sidebar toggle committed or replaced the active composition")
    let originalSize = host.bounds.size
    mouse(.leftMouseDown, wide, clicks: 2)
    mouse(.leftMouseUp, wide, clicks: 2)
    waitWindow(host, message: "double-click closed the sidebar") {
        !hasSidebar() && window.contentMinSize.width == minimum
    }
    pump(TrainerMotion.duration(.disclosure))
    orderGames(compact: true)
    let clip = viewport.contentView
    /// The page fills what the sidebar or rail leaves, and never scrolls sideways.
    func fits(after leading: CGFloat, width: CGFloat) -> Bool {
        let frame = viewport.convert(viewport.bounds, to: host)
        return host.bounds.width == width && frame.minX == leading + 1 && frame.maxX == width
            && !viewport.hasHorizontalScroller && clip.documentRect.width == clip.bounds.width
            && popup(a, in: host).map(receivesClicks) == true
    }
    let small = NSSize(width: minimum, height: 430)
    window.setContentSize(small)
    waitWindow(host, message: "narrow workbench") { fits(after: rail, width: minimum) }
    mouse(.leftMouseDown, rail)
    mouse(.leftMouseDragged, wide)
    mouse(.leftMouseUp, wide)
    waitWindow(host, message: "opening the sidebar widened the window only as needed") {
        hasSidebar() && fits(after: wide, width: sidebarMinimum) && window.contentMinSize.width == minimum
            && host.bounds.height == small.height
    }
    pump(TrainerMotion.duration(.disclosure))
    check(sidebar.shown && first.currentEditor() === firstEditor && firstEditor.hasMarkedText(),
          "restoring the sidebar obscured the editor or interrupted composition")
    func shortcut(_ target: NSWindow, repeatKey: Bool = false) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
            characters: "s", charactersIgnoringModifiers: "s", isARepeat: repeatKey, keyCode: 1)!
        return target.performKeyEquivalent(with: event)
    }
    let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    check(!shortcut(other) && sidebar.shown, "another window received the main sidebar command")
    other.close()
    check(shortcut(window), "the sidebar shortcut did not reach the narrow window")
    waitWindow(host, message: "collapsing releases the expanded minimum") {
        !hasSidebar() && window.contentMinSize.width == minimum
    }
    window.setContentSize(small)
    waitWindow(host, message: "window can shrink back to rail width") { host.bounds.size == small }
    check(shortcut(window), "could not reopen the sidebar")
    waitWindow(host, message: "the command widened the window") { hasSidebar() && fits(after: wide, width: sidebarMinimum) }
    // Tiling gives the window its width. The icon rail replaces an open
    // sidebar without changing the player's choice, which returns with room.
    for width in [sidebarMinimum - 1, minimum, 864] {
        window.setContentSize(NSSize(width: width, height: small.height))
        waitWindow(host, message: "the rail replaced the open sidebar at \(width)") {
            !hasSidebar() && !sidebar.shown && sidebar.preferred && fits(after: rail, width: width)
        }
    }
    window.setContentSize(NSSize(width: sidebarMinimum, height: small.height))
    waitWindow(host, message: "the sidebar returned with its room") {
        hasSidebar() && sidebar.shown && fits(after: wide, width: sidebarMinimum)
    }
    window.setContentSize(small)
    waitWindow(host, message: "narrow again") { !hasSidebar() && sidebar.preferred }
    // The player can ask for it there too, unless the window cannot grow.
    window.widthLimit = small.width + 64
    check(shortcut(window), "the shortcut did not reach a window of limited width")
    waitWindow(host, message: "a window of limited width keeps its rail") {
        !hasSidebar() && sidebar.preferred && fits(after: rail, width: small.width + 64)
    }
    window.widthLimit = .infinity
    check(shortcut(window), "could not ask for the sidebar again")
    waitWindow(host, message: "the sidebar opened in a narrow window") {
        hasSidebar() && first.enclosingScrollView === viewport && fits(after: wide, width: sidebarMinimum)
    }
    check(shortcut(window), "could not close the sidebar in a narrow window")
    waitWindow(host, message: "rail restored after width change") { !hasSidebar() }
    window.setContentSize(originalSize)
    waitWindow(host, message: "wide workbench") { viewport.bounds.width == fullWidth }
    check(shortcut(window, repeatKey: true) && !sidebar.shown, "a held shortcut kept toggling the sidebar")
    // Full screen takes the top bar's inset away and gives it back.
    func topEdges() -> [CGFloat] {
        guard let icon = namedNativeControl(host, role: "AXButton", name: "host.game.icon." + a) else { return [] }
        let editor = window.convertToScreen(first.convert(first.bounds, to: nil))
        return [editor.maxY, icon.frame.maxY].map { window.frame.maxY - $0 }
    }
    let uncovered = topEdges()
    window.styleMask.insert(.fullSizeContentView)
    waitWindow(host, message: "the top bar takes the place of the page and rail margins") {
        host.safeAreaInsets.top > 0 && zip(uncovered, topEdges()).map { $0 - $1 }
            == [TrainerTheme.standard.pagePadding, TrainerTheme.standard.sidebarPadding]
    }
    window.styleMask.remove(.fullSizeContentView)
    waitWindow(host, message: "pages keep a top margin without the top bar") { topEdges() == uncovered }
    check(shortcut(window), "the sidebar shortcut did not reach the wide window")
    waitWindow(host, message: "sidebar returned beside the workbench") { viewport.bounds.width == initialWidth }
    check(first.currentEditor() === firstEditor && firstEditor.hasMarkedText() && firstEditor.string == composing,
          "narrow presentation lost an edit")
    // An overlay scroll bar consumes no page width; a permanent one does.
    let regularWidth = wide + 1 + TrainerTheme.standard.contentRegularWidth + 2 * TrainerTheme.standard.pagePadding
        + (viewport.scrollerStyle == .legacy ? scroller : 0)
    for width in [regularWidth - 1, regularWidth] {
        window.setContentSize(NSSize(width: width, height: originalSize.height))
        waitWindow(host, message: "regular breakpoint uses actual scroller style") {
            namedNativeControl(host, role: "AXStaticText", name: a + ".widthMode")?.text
                == (width == regularWidth ? "regular" : "compact")
        }
    }
    window.setContentSize(originalSize)
    check(first.currentEditor() === firstEditor && firstEditor.hasMarkedText(), "breakpoint change replaced the editor")

    firstEditor.unmarkText()
    firstEditor.insertText("draft A", replacementRange: NSRange(location: 0, length: firstEditor.string.utf16.count))
    guard let game = namedNativeControl(host, role: "AXButton", name: "host.game." + b) else {
        fail("missing second game after expanding the sidebar")
    }
    let down = window.convertPoint(fromScreen: NSPoint(x: game.frame.midX, y: game.frame.midY))
    for kind: NSEvent.EventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
        let point = kind == .leftMouseDown ? down : NSPoint(x: down.x + 2, y: down.y + 2)
        window.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 7, clickCount: 1, pressure: 1)!)
    }
    check(application.selectedGameID == b && !application.hasCustomSidebarOrder, "small click movement started a reorder")
    check(probe.changed, "the window missed a real selection")
    waitWindow(host, message: "second page mounted and previous edit completed") { field(b, in: host) != nil && first.currentEditor() == nil }
    let second = field(b, in: host)!
    check(second.stringValue.isEmpty, "first page draft leaked into second page")
    guard let firstPopup = popup(a, in: host), let secondPopup = popup(b, in: host),
          let firstLabel = label(a, in: host), let secondLabel = label(b, in: host),
          let firstScroll = first.enclosingScrollView, let secondScroll = second.enclosingScrollView,
          firstScroll !== secondScroll else { fail("missing native page controls") }
    check(firstLabel.enclosingScrollView === firstScroll && secondLabel.enclosingScrollView === secondScroll,
          "SwiftUI help labels are outside their owning viewport")
    check(firstPopup.descriptionHover?.visibleFrame == nil, "an unselected page kept its popup description")
    waitWindow(host, message: "only the selected page keeps native help") {
        first.isHiddenOrHasHiddenAncestor && firstLabel.isHiddenOrHasHiddenAncestor
            && !secondLabel.isHiddenOrHasHiddenAncestor && reachableHelp(in: host) == [b + ".help"]
    }
    check(!first.canBecomeKeyView, "keyboard focus could enter an unselected page")
    waitWindow(host, message: "selected controls receive native clicks") {
        receivesClicks(second) && receivesClicks(secondPopup)
    }
    check(!second.isHiddenOrHasHiddenAncestor && secondPopup.descriptionHover?.visibleFrame != nil,
          "the selected page lost its hover descriptions")
    // A description floats outside the scroll view. Use its actual panel
    // presentation path without moving the system pointer. Changing pages
    // must close it synchronously, even before the queued native viewport hide.
    guard let hover = secondPopup.descriptionHover,
          let child = secondPopup.openedItems.first?.submenu, let menu = secondPopup.menu else { fail("Missing nested menu") }
    func showDescription() -> NSPanel {
        guard let frame = hover.visibleFrame, let panel = hover.show(.init(key: ObjectIdentifier(secondPopup),
            text: b + ".description", frame: frame, anchor: frame, opened: false)), panel.isVisible
        else { fail("Could not present the popup's actual description panel") }
        return panel
    }
    // Neither the selected item nor its submenu has description text.
    let closed = showDescription()
    menu.delegate?.menuWillOpen?(menu)
    check(!closed.isVisible, "Opening a plain menu left the closed description above its items")
    check(child.delegate === hover, "A plain submenu lost description tracking")
    child.delegate?.menuWillOpen?(child)
    child.delegate?.menuDidClose?(child)
    menu.delegate?.menuDidClose?(menu)
    let live = showDescription()
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: firstScroll)
    check(live.isVisible, "scrolling another page dismissed the selected popup description")
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: secondScroll)
    check(!live.isVisible, "starting a live scroll left the popup description visible")
    let description = showDescription()
    application.selectedGameID = a
    check(!description.isVisible, "unselected page left its floating description panel visible")
    application.selectedGameID = b
    waitWindow(host, message: "description owner reselected") {
        secondPopup.descriptionHover?.visibleFrame != nil && reachableHelp(in: host) == [b + ".help"]
    }
    // Relayout must not reveal the retained page again.
    let parkedSize = firstScroll.bounds.size
    window.setContentSize(NSSize(width: 1200, height: 820))
    pump(0.1)
    host.layoutSubtreeIfNeeded()
    check(firstScroll.bounds.size == parkedSize, "resizing relaid out the hidden workbench")
    check(secondScroll.bounds.width == host.bounds.width - wide - 1,
          "the active viewport did not fill the space beside the sidebar")
    check(reachableHelp(in: host) == [b + ".help"], "resizing revealed an unselected page's help")
    check(window.makeFirstResponder(second), "could not edit the second page")
    guard let secondEditor = second.currentEditor() as? NSTextView else { fail("missing second native editor") }
    secondEditor.insertText("draft B", replacementRange: NSRange(location: 0, length: secondEditor.string.utf16.count))
    // Scroll the popup half out, then fully out, of the selected page.
    guard let document = secondScroll.documentView else { fail("missing page document") }
    func scrollSecond(past fraction: CGFloat) {
        let frame = secondPopup.convert(secondPopup.bounds, to: document)
        let clip = secondScroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: frame.minY + frame.height * fraction))
        secondScroll.reflectScrolledClipView(clip)
    }
    let fullHeight = secondPopup.descriptionHover?.visibleFrame?.height ?? 0
    let floating = showDescription()
    scrollSecond(past: 0.5)
    check(!floating.isVisible, "scrolling left a floating description at its old position")
    let clippedHeight = secondPopup.descriptionHover?.visibleFrame?.height ?? 0
    check(clippedHeight > 0 && clippedHeight < fullHeight, "popup help ignored its clipped part: \(clippedHeight) of \(fullHeight)")
    let clipped = showDescription()
    scrollSecond(past: 2)
    check(!clipped.isVisible, "scrolling the popup offscreen left its description visible")
    check(secondPopup.descriptionHover?.visibleFrame == nil, "a popup scrolled out of view kept its description")
    let scrolled = secondScroll.contentView.bounds.origin
    application.selectedGameID = a
    waitWindow(host, message: "second page edit completed") { second.currentEditor() == nil && first.stringValue == "draft A" }
    check(field(a, in: host) === first && field(b, in: host) === second && second.stringValue == "draft B"
          && application.mountedGameIDs == [a,b], "switching pages lost the native fields or mixed independent drafts")
    waitWindow(host, message: "returning page regained its own help only") { reachableHelp(in: host) == [a + ".help"] }
    // The returning page sits below a later sibling in the native view tree.
    // It must fill the resized viewport and receive input through that sibling.
    waitWindow(host, message: "returning controls receive native clicks after resize") {
        firstScroll.bounds.size == secondScroll.bounds.size && receivesClicks(first) && receivesClicks(firstPopup)
    }
    // Repeated A -> B -> A -> B switches preserve the native view identity
    // and the labels' visibility, without depending on the fade timing.
    for id in [b, a, b, a, b] {
        application.selectedGameID = id
        waitWindow(host, message: "rapid switch exposes only " + id) {
            reachableHelp(in: host) == [id + ".help"]
                && firstLabel.isHiddenOrHasHiddenAncestor == (id != a)
                && secondLabel.isHiddenOrHasHiddenAncestor == (id != b)
        }
        if id == a {
            check(firstPopup.descriptionHover?.visibleFrame != nil, "reselected page lost popup help")
        } else {
            check(firstPopup.descriptionHover?.visibleFrame == nil, "unselected page kept popup help")
        }
    }
    pump(0.4)
    host.layoutSubtreeIfNeeded()
    check(reachableHelp(in: host) == [b + ".help"] && firstLabel.isHiddenOrHasHiddenAncestor
          && !secondLabel.isHiddenOrHasHiddenAncestor, "rapid switching lost or mixed page help after settling")
    check(second.enclosingScrollView === secondScroll && secondScroll.contentView.bounds.origin == scrolled,
          "switching pages lost the scroll position")
    // AppKit can deliver an old sidebar action after the Pack or its version leaves.
    prepareNativeFixture()
    verifyDisclosureContinuity()
    func sidebarButton() -> NativeAccessibilityControl? {
        namedNativeControl(host, role: "AXButton", name: "host.game." + a)
    }
    guard let retired = sidebarButton() else { fail("missing sidebar button") }
    var removed = false
    application.removeGame(id: a) { refusal in
        check(refusal == nil, "idle sidebar game refused removal")
        removed = true
    }
    waitWindow(host, message: "removed sidebar game") { removed && sidebarButton() == nil }
    _ = retired.press()
    check(application.selectedGameID == b && application.mountedGameIDs == [b],
          "a removed sidebar button selected an absent game")
    let replacement = TrainerModuleVersion(id: a, version: "2", presentationKeyPrefix: "") {
        FixtureGameContext<ProbeModule<AlphaPageProbe>>(
            session: TrainerBackendSession.unavailableFixture(), version: "2")
    }
    check(application.addGame(replacement) == nil, "sidebar game refused reinstallation")
    waitWindow(host, message: "replacement sidebar game") { sidebarButton() != nil }
    _ = retired.press()
    check(application.selectedGameID == b && application.mountedGameIDs == [b],
          "a removed sidebar button selected a later version of the same game")
    check(sidebarButton()?.press() == true && application.selectedGameID == a,
          "the current sidebar button did not select its game")
    check(!alpha.session.isStarted && !beta.session.isStarted, "UI fixture started a worker")
    verifyLargeSidebar(application, in: host, localization: localization) { sidebar.shown = $0 }

    print("retained_host_pages_ok")
}

@MainActor
private func verifyLocalizedMetricLayout() {
    final class Values: ObservableObject {
        @Published var width = TrainerTheme.standard.contentRegularWidth
        @Published var compact = false
        let cards = 6
        @Published var title = "Speed"
        @Published var reading = "100"
        @Published var locked = false
        @Published var expanded = false
        var commits = 0
    }
    struct Panel: View {
        @ObservedObject var values: Values
        @State private var focus: Int?
        @State private var draft = "100"

        var body: some View {
            TrainerMetricGrid() {
                ForEach(0..<values.cards, id: \.self) { index in
                    TrainerStatMetricCard(
                        title: index == 1 ? values.title : "Speed", icon: .gauge,
                        text: index == 2 ? $draft : .constant(values.reading), focus: $focus, focusValue: index,
                        unit: .percent(.gameSpeed), accessibilityIdentifier: "metric.\(index)",
                        supported: true, available: true, editable: true,
                        placeholder: "100", fieldHelp: nil,
                        accessory: .lock(locked: values.locked, enabled: true, action: {}),
                        resetAction: .init(label: "Reset", enabled: true, action: {}),
                        onCommit: { values.commits += 1; return $0.text }
                    )
                    .environment(\.trainerDraftGeneration, 1)
                    .help("Metric")
                }
            }
            .environment(\.trainerWorkbenchCompact, values.compact)
            .fontWidth(values.expanded ? .expanded : nil)
            .frame(width: values.width)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    func field(_ index: Int, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityIdentifier() == "metric.\(index)" { return field }
        return view.subviews.lazy.compactMap { field(index, in: $0) }.first
    }
    let values = Values()
    let strings = TrainerLocalizationStore(defaults: InMemoryDefaults())
    let host = NSHostingView(rootView: Panel(values: values).environmentObject(strings))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1200, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    var rowPitch: CGFloat?
    func expectColumns(_ count: Int) {
        waitWindow(host, message: "localized metric grid uses \(count) columns at one card height") {
            let fields = (0..<values.cards).compactMap { field($0, in: host) }
            guard fields.count == values.cards, fields[0].stringValue == values.reading else { return false }
            let frames = fields.map { $0.convert($0.bounds, to: host) }
            let pitch = frames[count].midY - frames[0].midY
            guard frames.filter({ abs($0.midY - frames[0].midY) <= 1 }).count == count,
                  abs(frames[0].midX - frames[count].midX) <= 1, abs(pitch - (rowPitch ?? pitch)) < 0.5 else { return false }
            rowPitch = pitch
            return true
        }
    }
    func expectName(_ name: String, lines: CGFloat) {
        values.title = name
        waitWindow(host, message: "a name takes \(lines) lines: \(name)") {
            guard let one = namedNativeControl(host, role: "AXStaticText", name: "Speed")?.frame.height,
                  let shown = namedNativeControl(host, role: "AXStaticText", name: name)?.frame.height else { return false }
            return one > 0 && abs(shown - lines * one) <= 1
        }
    }
    values.title = "Fire"
    expectColumns(4)
    guard let active = field(2, in: host), window.makeFirstResponder(active),
          let editor = active.currentEditor() as? NSTextView else { fail("Cannot edit a reflowing metric") }
    editor.selectAll(nil)
    editor.insertText("0137", replacementRange: editor.selectedRange())
    let regular = field(0, in: host)!.bounds.width
    // The width alone decides the columns. A long name takes a second line,
    // a longer one is cut there, and neither changes a card's height.
    let long = "Bonus Critical Chance (percentage points)"
    func expectNames(columns: Int) {
        for (name, lines) in [("Fire", 1), ("暴击率加成（百分点）", 1), (long, 2), (long + " " + long, 2)] as [(String, CGFloat)] {
            expectName(name, lines: lines)
            expectColumns(columns)
        }
    }
    expectNames(columns: 4)
    values.width = 1160
    expectName("Enemy Animation Speed", lines: 1)
    expectColumns(4)
    values.width = TrainerTheme.standard.contentRegularWidth
    values.locked = true
    values.reading = "98765432123456789"
    expectNames(columns: 4)
    values.expanded = true
    expectColumns(4)
    values.expanded = false
    values.compact = true
    values.width = TrainerTheme.standard.contentMinWidth
    // Fewer cards, each with at least the room it had at the regular width.
    expectNames(columns: 3)
    check(field(0, in: host)!.bounds.width >= regular, "a compact page squeezed a reading")
    values.compact = false
    values.width = TrainerTheme.standard.contentRegularWidth
    expectColumns(4)
    check(active === field(2, in: host) && active.currentEditor() === editor && editor.string == "0137"
          && values.commits == 0, "metric reflow replaced the editor, lost the draft or submitted it")
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    waitWindow(host, message: "Escape after reflow") { active.currentEditor() == nil && active.stringValue == "100" }
}

/// A value that cannot fit a narrow card remains readable without focusing the field.
@MainActor
private func verifyLongMetricValueHelp() {
    final class Values: ObservableObject {
        @Published var current = "18446744073709551615.125"
        @Published var editable = false
        @Published var reason: String? = "Fixture unavailable"
    }
    struct Panel: View {
        @ObservedObject var values: Values
        let maximum: String
        var body: some View {
            TrainerVitalMetricCard(
                title: "Fixture Vital", icon: .gauge, tint: TrainerTheme.standard.accent,
                current: .constant(values.current), maximum: .constant(maximum),
                focus: .constant(nil as Int?), currentField: 0, maximumField: 1,
                editable: values.editable, maximumEditable: false, accessory: .readOnly()
            )
            .environment(\.trainerUnavailableFieldHelp, values.reason)
            .frame(width: 150)
        }
    }
    let values = Values()
    let maximum = "18446744073709551614"
    let names = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let host = NSHostingView(rootView: Panel(values: values, maximum: maximum).environmentObject(names).trainerTheme(.standard))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 210, height: 160),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.identifier?.rawValue == "Fixture Vital.current" { return field }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }
    waitWindow(host, message: "complete formatted readings are available without an editor") {
        guard let value = field(in: host) else { return false }
        return !value.isEnabled && value.toolTip == "Fixture unavailable\n18446744073709551615"
            && nativeAccessibilityControls(host).contains {
                $0.role == "AXStaticText" && $0.text == maximum && $0.help == maximum
            }
    }
    values.current = "12345678901234567890.125"
    values.reason = "New fixture reason"
    waitWindow(host, message: "a replacement reading and reason update the same help") {
        field(in: host)?.toolTip == "New fixture reason\n12345678901234567890"
    }
    values.editable = true
    values.reason = nil
    waitWindow(host, message: "an enabled long reading still has its complete hover value") {
        guard let value = field(in: host) else { return false }
        return value.isEnabled && value.toolTip == "12345678901234567890"
    }
    values.current = "12"
    waitWindow(host, message: "a short editable reading has no redundant tooltip") {
        guard let value = field(in: host) else { return false }
        return value.isEnabled && value.stringValue == "12" && value.toolTip == nil
    }
}
