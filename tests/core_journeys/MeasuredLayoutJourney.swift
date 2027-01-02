import AppKit
import Combine
import SwiftUI

/// Change one measurement input at a time, without replacing any of the layouts or their children.
@MainActor
func verifyMeasuredLayoutReflow() {
    verifyInitialPopupStyles()
    verifyEmptyPopupSizes()
    verifyLongLabeledRow()
    verifyLongInlineShortcuts()
    verifyIdealMetricGrid()

    final class Values: ObservableObject {
        @Published var width: CGFloat = 620
        @Published var badge: CGFloat = 0
        @Published var label = "速度"
        @Published var fontSize: CGFloat = 12
        @Published var selected = false
    }
    struct Panel: View {
        @ObservedObject var values: Values
        func picker(_ name: String, selected: Bool = false) -> some View {
            let short = TrainerPopupLabel(primary: "A")
            let long = TrainerPopupLabel(primary: "B", metadata: ["A longer selected description"])
            return TrainerNestedPopupButton(title: selected ? long : short, entries: [
                .item(id: "a", label: short, enabled: true, selected: !selected),
                .item(id: "b", label: long, enabled: true, selected: selected)
            ], menuTitle: name, onSelect: { _ in })
        }
        var label: some View { Text(values.label).font(.system(size: values.fontSize)).fixedSize() }
        var body: some View {
            VStack(spacing: 10) {
                TrainerPickerActionLayout(labelWidth: 90, minimumPickerWidth: 90, maximumPickerWidth: 600,
                                          minimumIntermediateWidth: 50, minimumActionWidth: 60) {
                    Text("Title")
                    picker("single")
                    Color.clear.frame(width: values.badge, height: 20)
                        .layoutValue(key: TrainerShortcutLane.self, value: true)
                    label
                }
                TrainerDualInlinePickerLayout(minimumPickerWidth: 120, maximumPickerWidth: 360,
                                              minimumShortcutWidth: 50, minimumActionWidth: 60) {
                    label
                    picker("left")
                    Text("Count").fixedSize()
                    picker("right")
                    Color.clear.frame(width: 80, height: 20)
                }
                TrainerInlineWrapLayout(pinsFirst: true) {
                    TrainerTextField(title: "Value", text: .constant("100"), accessibilityIdentifier: "draft")
                        .frame(width: 140)
                    picker("wrap", selected: values.selected).fixedSize()
                }
                TrainerMetricGrid() {
                    ForEach(0..<3, id: \.self) { index in
                        TrainerTextField(title: "Value", text: .constant("1"), accessibilityIdentifier: "grid.\(index)")
                    }
                }
            }
            .frame(width: values.width)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    let values = Values()
    let host = NSHostingView(rootView: Panel(values: values))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 700, height: 450),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func find(_ name: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == name { return view }
        return view.subviews.lazy.compactMap { find(name, in: $0) }.first
    }
    let names = ["single", "left", "right", "draft", "wrap", "grid.0"]
    waitWindow(host, message: "mounted rows") { names.allSatisfy { find($0, in: host) != nil } }
    let controls = Dictionary(uniqueKeysWithValues: names.map { ($0, find($0, in: host)!) })
    func frame(_ name: String) -> NSRect {
        let view = controls[name]!
        return view.convert(view.bounds, to: host)
    }
    let initial = names.map(frame)
    let single = frame("single"), left = frame("left"), wrap = frame("wrap")
    guard let field = controls["draft"] as? NSTextField, window.makeFirstResponder(field),
          let editor = field.currentEditor() as? NSTextView else { fail("cannot begin inline draft") }
    editor.selectAll(nil)
    editor.insertText("007", replacementRange: editor.selectedRange())

    values.badge = 60
    waitWindow(host, message: "shortcut takes its width and gap") { frame("single").width == single.width - 76 }
    values.badge = 0
    waitWindow(host, message: "empty shortcut releases its gap") { frame("single") == single }
    values.label = "Animation Speed"
    waitWindow(host, message: "localized labels reserve their natural width") {
        frame("single").width < single.width && frame("left").minX > left.minX
    }
    let singleEnglish = frame("single"), leftEnglish = frame("left")
    values.fontSize = 19
    waitWindow(host, message: "font alone resizes the single and dual rows") {
        frame("single").width < singleEnglish.width && frame("left").minX > leftEnglish.minX
    }
    values.selected = true
    waitWindow(host, message: "closed popup follows the selected item") {
        let popup = controls["wrap"]!
        return popup.frame.width > wrap.width && abs(popup.frame.width - popup.intrinsicContentSize.width) <= 1
    }
    values.badge = 60
    values.width = 400
    waitWindow(host, message: "a narrow row continues its picker below the title and action") {
        let picker = frame("single")
        return picker.minX == 54 && picker.maxX == 400 && picker.minY > initial[0].maxY
    }
    let beforeWrapped = frame("grid.0").minY
    values.badge = 360
    waitWindow(host, message: "a long shortcut and action receive additional lines without widening the row") {
        let picker = frame("single")
        return picker.minX >= 0 && picker.maxX <= 400 && find("single", in: host) === controls["single"]
            && frame("grid.0").minY != beforeWrapped
    }
    values.width = 620
    values.badge = 0
    values.width = 320
    waitWindow(host, message: "width alone stacks the pairs and wraps the popup") {
        frame("right").minY >= frame("left").maxY && frame("wrap").minY >= frame("draft").maxY
    }
    values.width = 620
    values.selected = false
    values.fontSize = 12
    values.label = "速度"
    waitWindow(host, message: "returning to the original content restores every frame") { names.map(frame) == initial }
    check(names.allSatisfy { find($0, in: host) === controls[$0] } && field.currentEditor() === editor
          && editor.string == "007", "reflow replaced controls or the active draft")
}

/// The ideal proposal and its resolved placement must agree even when all
/// four cards have intrinsic widths smaller than the normal column minimum.
@MainActor
private func verifyIdealMetricGrid() {
    struct Marker: NSViewRepresentable {
        let name: String
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = .init(name)
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    let host = NSHostingView(rootView: TrainerMetricGrid() {
        ForEach(0..<4, id: \.self) { index in
            Color.clear.frame(width: 100, height: 80)
                .background { Marker(name: "ideal.\(index)") }
        }
    }
    .fixedSize(horizontal: true, vertical: true)
    .background { Marker(name: "ideal.grid") }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }

    func find(_ name: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == name { return view }
        return view.subviews.lazy.compactMap { find(name, in: $0) }.first
    }
    let expectedWidth = 4 * max(100, TrainerMetricCardSize.minimumWidth) + 3 * TrainerMetricGrid.spacing
    waitWindow(host, message: "the ideal metric grid measures and places one complete row") {
        guard let grid = find("ideal.grid", in: host) else { return false }
        let bounds = grid.convert(grid.bounds, to: host)
        let cards = (0..<4).compactMap { find("ideal.\($0)", in: host) }
            .map { $0.convert($0.bounds, to: host) }
        return cards.count == 4 && abs(bounds.width - expectedWidth) <= 1 && abs(bounds.height - 80) <= 1
            && cards.allSatisfy { abs($0.minY - bounds.minY) <= 1 && bounds.insetBy(dx: -1, dy: -1).contains($0) }
            && zip(cards, cards.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1 }
    }
}

/// Natural-width shortcut text must stay whole. A legal long chord can
/// send the next control to its own line, rather than drawing outside the row.
@MainActor
private func verifyLongInlineShortcuts() {
    let decrease = "⌃⌥" + String(repeating: "界", count: 16)
    let increase = "⌃⌥" + String(repeating: "界", count: 15) + "二"
    struct Panel: View {
        let decrease: String
        let increase: String
        var body: some View {
            TrainerLabeledControlRow(title: "Game Speed", icon: .speedometer, tint: .purple, emphasized: false) {
                TrainerTextField(title: "Speed", text: .constant("100"), accessibilityIdentifier: "long-shortcut-speed")
                    .frame(width: 90)
                TrainerShortcutBadgeSlot(text: decrease)
                Color.clear.frame(minWidth: 100, idealWidth: 200, maxWidth: 200).frame(height: 24)
                TrainerShortcutBadgeSlot(text: increase)
            }
            .frame(width: 350)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    prepareNativeFixture()
    let host = NSHostingView(rootView: Panel(decrease: decrease, increase: increase).trainerTheme(.standard))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 350, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    waitWindow(host, message: "both complete long shortcuts stay inside the narrow native row") {
        guard let left = namedNativeControl(host, role: "AXStaticText", name: decrease)?.frame,
              let right = namedNativeControl(host, role: "AXStaticText", name: increase)?.frame else { return false }
        let card = window.convertToScreen(host.convert(host.bounds, to: nil))
        return !left.isEmpty && !right.isEmpty && left.minX >= card.minX && left.maxX <= card.maxX
            && right.minX >= card.minX && right.maxX <= card.maxX
            && abs(left.midY - right.midY) >= min(left.height, right.height)
    }
}

/// The title in Save Editor rows is supplied by the Worker, not a bounded
/// localized control label. A long name must wrap without expanding the card.
@MainActor
private func verifyLongLabeledRow() {
    final class Values: ObservableObject {
        @Published var title = "Field"
    }
    struct Panel: View {
        @ObservedObject var values: Values
        var body: some View {
            TrainerLabeledControlRow(title: values.title, icon: .field, tint: .purple, emphasized: false) {
                let item = TrainerPopupLabel(primary: "A")
                TrainerNestedPopupButton(title: item,
                    entries: [.item(id: "a", label: item, enabled: true, selected: true)],
                    menuTitle: "long-field-editor", onSelect: { _ in }).fixedSize()
            }
            .frame(width: 320)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    prepareNativeFixture()
    let values = Values()
    let host = NSHostingView(rootView: Panel(values: values).trainerTheme(.standard))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 320, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func popup(in view: NSView) -> NSPopUpButton? {
        if view.identifier?.rawValue == "long-field-editor" { return view as? NSPopUpButton }
        return view.subviews.lazy.compactMap(popup).first
    }
    func title() -> NSRect? {
        namedNativeControl(host, role: "AXStaticText", name: values.title)?.frame
    }
    func frame(_ view: NSView) -> NSRect {
        window.convertToScreen(view.convert(view.bounds, to: nil))
    }
    waitWindow(host, message: "natural width title and editor mounted") { popup(in: host) != nil && title() != nil }
    let control = popup(in: host)!
    let initialTitle = title()!, initialControl = frame(control)
    for label in [String(repeating: "A very long Worker field name ", count: 6), String(repeating: "长", count: 90)] {
        values.title = label
        waitWindow(host, message: "long Worker title wraps above the editor within the card") {
            guard let label = title() else { return false }
            let editor = frame(control), card = frame(host)
            return label.height > initialTitle.height + 1 && editor.maxY <= label.minY + 1
                && label.minX >= card.minX && label.maxX <= card.maxX
                && editor.minX >= card.minX && editor.maxX <= card.maxX
                && popup(in: host) === control
        }
    }
    values.title = "Field"
    waitWindow(host, message: "natural title width and native editor restored") {
        title() == initialTitle && frame(control) == initialControl && popup(in: host) === control
    }
}

@MainActor
private func verifyEmptyPopupSizes() {
    func panel(_ title: String?) -> some View {
        VStack {
            ForEach(0..<3, id: \.self) { index in
                let value = index == 2 ? "没有匹配项目" : (index == 1 ? title : nil)
                let label = TrainerPopupLabel(primary: value ?? "—")
                let active = index == 1 && title != nil
                TrainerNestedPopupButton(title: label, entries: active
                    ? [.item(id: "first", label: label, enabled: true, selected: true)] : [],
                    menuTitle: "popup.\(index)", onSelect: { _ in })
                    .disabled(!active)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 620, height: 180),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: panel(nil))
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func find(_ index: Int, in view: NSView) -> NSPopUpButton? {
        if let popup = view as? NSPopUpButton, popup.identifier?.rawValue == "popup.\(index)" { return popup }
        return view.subviews.lazy.compactMap { find(index, in: $0) }.first
    }
    waitWindow(host, message: "mounted empty controls") { (0..<3).allSatisfy { find($0, in: host) != nil } }
    let controls = (0..<3).map { find($0, in: host)! }
    func nativeSizes() -> Bool {
        controls.allSatisfy { abs($0.frame.width - $0.intrinsicContentSize.width) <= 1
            && abs($0.frame.height - $0.intrinsicContentSize.height) <= 1 }
    }
    let dash = controls[0].frame.size
    check(nativeSizes() && controls[1].frame.size == dash && controls[2].frame.width > dash.width,
          "a different disabled title used the empty placeholder size")
    host.rootView = panel("An actual selected option")
    waitWindow(host, message: "selection takes its native width after attachment") {
        nativeSizes() && controls[1].isEnabled && controls[1].openedItems.count == 1 && controls[1].indexOfSelectedItem == 0
            && controls[1].frame.width > dash.width && controls[0].frame.size == dash
    }
    host.rootView = panel(nil)
    waitWindow(host, message: "return to native disabled, empty width") {
        nativeSizes() && !controls[1].isEnabled && controls[1].openedItems.isEmpty && controls[1].frame.size == dash
    }
}

/// Even an opted-in empty popup must take its own size if its style changed
/// between creation and the first unattached measurement.
@MainActor
private func verifyInitialPopupStyles() {
    func verify(_ name: String, _ change: (TrainerPopupDescriptionButton, NSMenuItem) -> Void) {
        let button = TrainerPopupDescriptionButton(frame: .zero, pullsDown: false)
        button.canShareInitialPlaceholder = true
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.isEnabled = false
        guard let cell = button.cell as? NSPopUpButtonCell else { fail("missing popup cell") }
        cell.usesItemFromMenu = false
        let item = NSMenuItem(title: "—", action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(string: "—", attributes: [
            .font: button.font!, .foregroundColor: NSColor.disabledControlTextColor
        ])
        cell.menuItem = item
        change(button, item)
        let measured = button.layoutSize
        check(measured == button.intrinsicContentSize, "\(name) borrowed the wrong native popup size")
    }
    verify("standard") { _, _ in }
    verify("title font") { _, item in
        item.attributedTitle = NSAttributedString(string: "—", attributes: [.font: NSFont.systemFont(ofSize: 30)])
    }
    verify("item image") { _, item in item.image = NSImage(size: NSSize(width: 40, height: 20)) }
    verify("bezel") { button, _ in button.bezelStyle = .smallSquare }
    verify("border") { button, _ in button.isBordered = false }
    verify("arrow") { button, _ in (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow }
}
