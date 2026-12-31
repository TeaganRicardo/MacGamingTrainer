import AppKit
import Combine
import SwiftUI

/// Change one measurement input at a time, without replacing any of the layouts or their children.
@MainActor
func verifyMeasuredLayoutReflow() {
    final class Values: ObservableObject {
        @Published var width: CGFloat = 620
        @Published var badge: CGFloat = 0
        @Published var label = "速度"
        @Published var fontSize: CGFloat = 12
        @Published var selected = false
        @Published var header: CGFloat = 140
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
                TrainerMetricGrid(columns: 3, fittingHeaders: true) {
                    ForEach(0..<3, id: \.self) { index in
                        TrainerTextField(title: "Value", text: .constant("1"), accessibilityIdentifier: "grid.\(index)")
                            .layoutValue(key: TrainerMetricHeaderWidth.self, value: values.header)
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
    values.header = 240
    waitWindow(host, message: "header requirement alone reduces columns") { frame("grid.0").width == 304 }
    values.width = 320
    waitWindow(host, message: "width alone stacks the pairs and wraps the popup") {
        frame("right").minY >= frame("left").maxY && frame("wrap").minY >= frame("draft").maxY
    }
    values.width = 620
    values.header = 140
    values.selected = false
    values.fontSize = 12
    values.label = "速度"
    waitWindow(host, message: "returning to the original content restores every frame") { names.map(frame) == initial }
    check(names.allSatisfy { find($0, in: host) === controls[$0] } && field.currentEditor() === editor
          && editor.string == "007", "reflow replaced controls or the active draft")
}
