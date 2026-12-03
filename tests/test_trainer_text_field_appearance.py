MGT_PLATFORM = "macos"

from macos_fixture_policy import launch_fixture
from fixture_budgets.core_ui import JOURNEY_BUDGETS
from swift_test_compiler import SWIFT_CORE_MODULE, compile_swift_test
"""Exercise the real shared SwiftUI/AppKit text control on macOS."""
import shutil
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from native_picker_harness import NATIVE_PICKER

if sys.platform != "darwin":
    raise SystemExit("macOS-only AppKit text field presentation")

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
if not SWIFTC:
    raise SystemExit("swiftc required")

HARNESS = r'''
import AppKit
import QuartzCore
import SwiftUI

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

func fields(in view: NSView) -> [NSTextField] {
    (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
}

func pump(_ seconds: TimeInterval = 0.08) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

@MainActor
final class InputModel: ObservableObject {
    @Published var text = "12"
    @Published var enabled = true
    @Published var selection = "first"
    @Published var search = ""
    @Published var amounts = ["first": "20", "second": "80"]
    var commits: [String] = []
    var resourceCommits: [(String, String)] = []
}

struct InputOption: Identifiable {
    let id: String
    let title: String
}

private func pickerAllocation(_ view: NSView) -> NSView? {
    if view is PickerAllocationProbe.Frame { return view }
    return view.subviews.lazy.compactMap(pickerAllocation).first
}

struct InputFixture: View {
    @ObservedObject var model: InputModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let target = model.selection
        VStack(spacing: 16) {
            TrainerTextField(title: "Input", text: $model.text, onCommit: { completion in
                guard let value = Int(completion.text), value >= 0 else {
                    return completion.rejected(message: "Enter a whole number.")
                }
                if completion.changed { model.commits.append(String(value)) }
                return String(value)
            })
            .frame(width: 96)
            .disabled(!model.enabled)
            TrainerResourceEditor(title: "Resource", icon: "circle", search: $model.search,
                selection: $model.selection,
                amount: Binding(get: { model.amounts[target]! }, set: { model.amounts[target] = $0 }),
                sections: [.init(id: 0, title: "", items: [
                    InputOption(id: "first", title: localization.language == .en ? "First resource" : "第一种材料"),
                    InputOption(id: "second", title: localization.language == .en ? "Second resource with a longer name" : "名称较长的第二种材料")])],
                enabled: model.enabled, lock: nil, itemLabel: { $0.title },
                onCommit: { completion in
                    if completion.changed { model.resourceCommits.append((target, completion.text)) }
                    return completion.text
                })
        }
        .padding(12)
    }
}

private struct ExpandingResourceFixture: View {
    @ObservedObject var model: InputModel
    let language: TrainerPresentationLanguage

    var body: some View {
        TrainerResourceEditor(title: "Geometry Resource", icon: "circle", search: $model.search,
            selection: $model.selection, amount: $model.text,
            sections: [.init(id: 0, title: "", items: [
                InputOption(id: "first", title: language == .en ? "One" : "一"),
                InputOption(id: "second", title: language == .en
                    ? "A resource with a much longer native display name"
                    : "使用较长原生显示名称的第二种材料")])],
            enabled: model.enabled,
            lock: TrainerResourceLock(locked: false, toggle: {}),
            itemLabel: { $0.title })
            .padding(12)
    }
}

@MainActor
private func exerciseExpandingPickerGeometry() {
    // Measure the real ResourceEditor popup and trailing native controls. The
    // allocation probe observes the production role without sizing its bezel.
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    for language in [TrainerPresentationLanguage.en, .zhCN] {
        localization.language = language
        var previousWidth: CGFloat?
        for width in [CGFloat(520), CGFloat(860)] {
            let model = InputModel()
            model.text = "42"
            let host = NSHostingView(rootView: ExpandingResourceFixture(model: model, language: language)
                .environmentObject(localization))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 150),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded(); pump()
            var measuredWidth: CGFloat?
            for selection in ["first", "second"] {
                for enabled in [true, false] {
                    model.selection = selection; model.enabled = enabled
                    let expectedTitle = selection == "first"
                        ? (language == .en ? "One" : "一")
                        : (language == .en ? "A resource with a much longer native display name" : "使用较长原生显示名称的第二种材料")
                    nativePickerWait("expanding resource selected value and availability") {
                        host.layoutSubtreeIfNeeded()
                        guard let popup = namedNativeControl(host, role: "AXPopUpButton", name: "Geometry Resource") else {
                            return false
                        }
                        return popup.valueText == expectedTitle && popup.enabled == enabled
                    }
                    guard let popup = namedNativeControl(host, role: "AXPopUpButton", name: "Geometry Resource"),
                          let allocation = pickerAllocation(host),
                          let amount = fields(in: host).first(where: { $0.stringValue == "42" }),
                          let lock = namedNativeControl(host, role: "AXButton",
                              name: localization.localized("host.lockValue", arguments: ["Geometry Resource"])) else {
                        fatalError("expanding resource row lost a native control or its allocation")
                    }
                    let allocated = window.convertToScreen(allocation.convert(allocation.bounds, to: nil))
                    let amountFrame = window.convertToScreen(amount.convert(amount.bounds, to: nil))
                    let gap = amountFrame.minX - popup.frame.maxX
                    let diagnostic = "expanding_picker_geometry language=\(language.rawValue) width=\(width) "
                        + "selection=\(selection) enabled=\(enabled) allocation=\(allocated) "
                        + "native=\(popup.frame) amount=\(amountFrame) lock=\(lock.frame) gap=\(gap)"
                    print(diagnostic)
                    check(popup.enabled == enabled && amount.isEnabled == enabled && lock.enabled == enabled,
                          "resource row availability changed: " + diagnostic)
                    check(abs(amountFrame.width - 100) <= 1 && abs(lock.frame.width - 26) <= 1
                          && abs(lock.frame.minX - amountFrame.maxX - 12) <= 1,
                          "resource row changed its fixed amount/lock widths or spacing: " + diagnostic)
                    check(!popup.frame.isEmpty && allocated.width >= TrainerTheme.standard.pickerStandardWidth,
                          "expanding picker lost its native bezel or minimum allocation: " + diagnostic)
                    if #available(macOS 26.0, *) {
                        check(abs(popup.frame.minX - allocated.minX) <= 1
                              && abs(popup.frame.maxX - allocated.maxX) <= 1 && abs(gap - 12) <= 1,
                              "native expanding popup does not fill the actual resource allocation: " + diagnostic)
                        if let measuredWidth {
                            check(abs(popup.frame.width - measuredWidth) <= 1,
                                  "choice length or availability changed expanding popup width: " + diagnostic)
                        }
                        measuredWidth = popup.frame.width
                    }
                }
            }
            if #available(macOS 26.0, *), let measuredWidth {
                if let previousWidth {
                    check(abs(measuredWidth - previousWidth - 340) <= 1,
                          "native expanding popup did not consume the added row width")
                }
                previousWidth = measuredWidth
            }
            window.contentView = nil
            window.close()
        }
    }
    print("expanding_picker_native_geometry_ok")
}

func edit(_ field: NSTextField, _ text: String, in window: NSWindow) -> NSTextView {
    check(window.makeFirstResponder(field), "native field refused focus")
    guard let editor = field.currentEditor() as? NSTextView else { fatalError("native editor missing") }
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    return editor
}

@MainActor
func exerciseInput(appearance: NSAppearance.Name) {
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    let model = InputModel()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 250),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    let host = NSHostingView(rootView: InputFixture(model: model).environmentObject(localization))
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(nil)
    host.layoutSubtreeIfNeeded(); pump()
    window.makeFirstResponder(nil); pump()
    guard let field = fields(in: host).first(where: { $0.placeholderString == "Input" }) as? TrainerTextField.Field else {
        fatalError("shared interaction field missing")
    }
    check(field.presentation == .idle && field.focusRingType != .none, "default appearance removed native focus semantics")
    let bounds = field.bounds
    let hover = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil)!
    field.mouseEntered(with: hover)
    check(field.presentation == .hovered, "pointer entry did not reveal hover emphasis")
    field.mouseExited(with: hover)
    let editor = edit(field, "17", in: window)
    check(field.presentation == .focused, "native focus did not reveal focused appearance")
    model.text = "900"; pump()
    check(editor.string == "17" && field.currentEditor() === editor && model.commits.isEmpty,
          "external refresh stole focus, reset the draft, or submitted it")
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    window.makeFirstResponder(nil); pump()
    check(model.commits == ["17"] && field.stringValue == "17" && field.currentEditor() == nil,
          "Return and subsequent blur did not complete exactly once")
    edit(field, "bad", in: window).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    let invalidStroke = field.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first
    check(invalidStroke?.opacity == 1 && invalidStroke?.lineDashPattern?.isEmpty == false
          && invalidStroke?.animation(forKey: "field.emphasis") == nil,
          "validation was delayed by motion or relied on color alone")
    pump(0.25)
    check(field.presentation == .invalid && field.validationMessage == "Enter a whole number."
          && field.accessibilityHelp() == field.validationMessage && field.toolTip == field.validationMessage,
          "rejected completion lost visible or accessible recovery feedback")
    check(field.bounds == bounds && field.stringValue == "bad" && model.commits == ["17"],
          "validation moved the control, erased the rejected draft, or committed it")
    edit(field, "bad", in: window).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    check(field.presentation == .invalid, "unchanged invalid completion hid the error")
    edit(field, "18", in: window).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    check(field.validationMessage == nil && model.commits == ["17", "18"], "correction did not recover once")
    edit(field, "19", in: window).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    window.makeFirstResponder(nil); pump()
    check(field.currentEditor() == nil && field.stringValue == "18" && model.text == "18"
          && model.commits == ["17", "18"], "Escape committed a generic numeric draft or lost its original value")
    let abandoned = edit(field, "99", in: window)
    check(field.currentEditor() === abandoned && (field.delegate as? TrainerTextField.Coordinator)?.edit != nil,
          "AppKit abort fixture did not begin a native edit")
    check(field.abortEditing() && field.currentEditor() == nil,
          "AppKit did not discard the field editor")
    pump()
    check((field.delegate as? TrainerTextField.Coordinator)?.edit == nil
          && model.commits == ["17", "18"],
          "AppKit discarded its editor but left the native draft owner active or committed it")
    check(model.text == "18" && field.stringValue == "18", "AppKit abort did not discard the draft")
    _ = edit(field, "98", in: window)
    let coordinator = field.delegate as! TrainerTextField.Coordinator
    let oldEdit = coordinator.edit?.id
    check(oldEdit != nil && field.abortEditing(), "rapid-reopen control did not abort its first edit")
    let reopened = edit(field, "19", in: window)
    check(coordinator.edit?.id != nil && coordinator.edit?.id != oldEdit,
          "a replacement native edit reused the aborted draft owner")
    pump()
    check(coordinator.edit != nil && field.currentEditor() === reopened,
          "deferred cleanup closed the replacement native edit")
    reopened.doCommand(by: #selector(NSResponder.cancelOperation(_:))); pump()
    check(model.commits == ["17", "18"], "aborted and cancelled drafts did not stay noncommitting")
    edit(field, "bad", in: window).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    pump()
    check(field.validationMessage != nil, "validation control did not begin with a rejected value")
    _ = edit(field, "21", in: window)
    model.text = "22"; pump()
    check(field.abortEditing(), "AppKit did not discard the edit with a replacement observation")
    pump()
    check(field.stringValue == "22" && model.text == "22" && field.validationMessage == nil,
          "an orphaned editor erased a newer source observation or retained its old error")
    model.enabled = false; pump()
    check(!field.isEnabled && field.presentation == .disabled && field.stringValue == "22",
          "disabled field lost its native appearance or displayed value")
    model.enabled = true; model.text = "21"; pump()
    check(field.stringValue == "21" && field.validationMessage == nil, "idle observation failed to replace the display")
    check(TrainerMotion.duration(.selection, reduceMotion: true) == 0
          && TrainerMotion.duration(.selection, reduceMotion: false) > 0,
          "native field emphasis ignored the shared Reduce Motion policy")
    print("trainer_field_actual_reduce_motion=\(field.reduceMotion)")

    // Exercise the actual SwiftUI Picker through its native AX popup and menu,
    // while the adjacent number field retains the selected resource identity.
    for language in [TrainerPresentationLanguage.en, .zhCN] {
        localization.language = language; pump(); host.layoutSubtreeIfNeeded()
        guard let popup = namedNativeControl(host, role: "AXPopUpButton", name: "Resource") else {
            fatalError("SwiftUI Picker did not materialize its native popup")
        }
        let width = popup.frame.width
        let hostBounds = window.convertToScreen(host.convert(host.bounds, to: nil))
        guard let allocation = pickerAllocation(host) else { fatalError("production picker allocation probe missing") }
        let allocationFrame = window.convertToScreen(allocation.convert(allocation.bounds, to: nil))
        print("input_picker_geometry language=\(language.rawValue) allocation=\(allocationFrame) native=\(popup.frame)")
        check(allocationFrame.width >= TrainerTheme.standard.pickerStandardWidth && hostBounds.contains(allocationFrame),
              "picker role lost its visible minimum width allocation")
        check(!popup.frame.isEmpty && allocationFrame.contains(popup.frame) && hostBounds.contains(popup.frame),
              "native picker bezel is empty or clipped within its semantic allocation")
        guard let amount = fields(in: host).first(where: { $0.stringValue == model.amounts["first"]! }) else {
            fatalError("selected resource amount missing")
        }
        let before = model.resourceCommits.count
        _ = edit(amount, "34", in: window)
        let click = NSEvent.mouseEvent(with: .leftMouseDown,
            location: window.convertPoint(fromScreen: NSPoint(x: popup.frame.midX, y: popup.frame.midY)),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
        check(TrainerTextEditingDismissal.handle(click, in: window) === click,
              "click-away consumed the native picker event")
        let secondTitle = language == .en ? "Second resource with a longer name" : "名称较长的第二种材料"
        selectNativePicker(popup, in: window, moving: 1, opening: language == .en ? .pointer : .keyboard)
        pump()
        let selectedPopup = namedNativeControl(host, role: "AXPopUpButton", name: "Resource")!
        check(model.selection == "second" && selectedPopup.valueText == secondTitle,
              "native pointer/keyboard opening and Arrow/Return selection did not show the selected value")
        check(selectedPopup.frame.width == width, "a longer bilingual picker value changed its semantic width")
        check(window.convertToScreen(allocation.convert(allocation.bounds, to: nil)) == allocationFrame
              && allocationFrame.contains(selectedPopup.frame),
              "native selection moved its semantic allocation or clipped its new value")
        check(model.resourceCommits.count == before + (language == .en ? 1 : 0)
              && model.resourceCommits.first?.0 == "first" && model.resourceCommits.first?.1 == "34",
              "picker selection duplicated the old amount or sent it to the replacement resource")
        guard let replacement = fields(in: host).first(where: { $0.stringValue == "80" }) else {
            fatalError("picker selection did not replace the numeric field identity")
        }
        _ = edit(replacement, "99", in: window)
        model.selection = "first"; pump()
        window.makeFirstResponder(nil); pump()
        check(model.amounts["first"] == "34" && model.resourceCommits.count == 1,
              "a replaced numeric editor committed its abandoned draft")
        model.amounts["second"] = "80"
    }
    window.close()
}

@MainActor
final class DisclosureInputModel: ObservableObject {
    @Published var expanded = true
    @Published var draft = "12"
    @Published var outside = "7"
    var commits: [String] = []
    var outsideCommits: [String] = []
}

struct DisclosureInputFixture: View {
    @ObservedObject var model: DisclosureInputModel
    var body: some View {
        VStack(spacing: 16) {
            TrainerDisclosureButton(isExpanded: $model.expanded,
                expandTitle: "Expand numbers", collapseTitle: "Collapse numbers")
                .accessibilityIdentifier("disclosure.click")
            TrainerDisclosure(isExpanded: model.expanded) {
                TrainerTextField(title: "Disclosure number", text: $model.draft, onCommit: {
                    if $0.changed { model.commits.append($0.text) }
                    return $0.text
                }).frame(width: 120)
            }
            TrainerTextField(title: "Outside number", text: $model.outside, onCommit: {
                if $0.changed { model.outsideCommits.append($0.text) }
                return $0.text
            }).frame(width: 120)
            Color.clear.frame(height: 40)
        }
        .padding(16)
        .frame(width: 300, height: 250, alignment: .top)
        .trainerDismissTextEditingOnClickAway()
    }
}

@MainActor
func exerciseDisclosureClickHandoff() {
    let model = DisclosureInputModel()
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
    let host = NSHostingView(rootView: DisclosureInputFixture(model: model).environmentObject(localization))
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 250),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    activateNativePickerWindow(window)
    // AppKit activation is asynchronous. The first mouse-down must target a
    // key window of the active app, rather than being lost during activation.
    nativePickerWait("disclosure input window active and key") {
        NSApp.isActive && window.isKeyWindow
    }
    nativePickerWait("disclosure input mounted") {
        fields(in: host).contains { $0.placeholderString == "Disclosure number" }
            && nativeAccessibilityControls(host).contains { $0.identifier == "disclosure.click" }
    }
    let field = fields(in: host).first { $0.placeholderString == "Disclosure number" }!
    let outside = fields(in: host).first { $0.placeholderString == "Outside number" }!
    func buttonPoint() -> NSPoint {
        let button = nativeAccessibilityControls(host).first { $0.identifier == "disclosure.click" }!
        let rect = window.convertFromScreen(button.frame)
        return NSPoint(x: rect.midX, y: rect.midY)
    }
    func click(_ point: NSPoint, releaseAt: NSPoint? = nil) {
        // Count mouse-down delivery at this fixture window/point, including
        // cancelled presses. AppKit may copy a posted NSEvent before dispatch.
        // A dropped event must not satisfy a negative focus/commit assertion.
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: releaseAt ?? point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
        var observedDowns = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if event.window === window && event.locationInWindow == point { observedDowns += 1 }
            return event
        }
        check(monitor != nil, "disclosure click monitor did not install")
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        nativePickerWait("disclosure mouse-down delivered") { observedDowns > 0 }
        // Let the real button finish mouse-up tracking and SwiftUI layout.
        nativePickerPump(0.12)
        host.layoutSubtreeIfNeeded()
        check(observedDowns == 1, "disclosure mouse-down was delivered more than once")
    }
    let blank = NSPoint(x: 4, y: 4)

    // The unchanged click-away path still completes an ordinary numeric edit.
    _ = edit(field, "13", in: window)
    click(blank)
    check(model.commits == ["13"] && field.currentEditor() == nil,
          "ordinary blank click stopped completing a numeric draft")

    // The real mouse-down observer must let the collapse action retire the
    // editor before any completion; AX/direct binding changes skip this path.
    let editor = edit(field, "14", in: window)
    editor.selectAll(nil)
    editor.setMarkedText("14.5", selectedRange: NSRange(location: 4, length: 0),
                         replacementRange: editor.selectedRange())
    click(buttonPoint())
    nativePickerWait("mouse collapsed numeric disclosure") { !model.expanded && !field.isEnabled }
    check(model.commits == ["13"] && field.currentEditor() == nil && field.stringValue == "14.5"
            && model.draft == "14.5",
          "mouse disclosure collapse submitted or discarded its unfinished numeric draft: commits=\(model.commits) hasEditor=\(field.currentEditor() != nil) native=\(field.stringValue.debugDescription) model=\(model.draft.debugDescription)")
    click(buttonPoint())
    nativePickerWait("mouse reopened numeric disclosure") { model.expanded && field.isEnabled }
    check(fields(in: host).first { $0.placeholderString == "Disclosure number" } === field,
          "disclosure mouse handoff replaced the retained native editor")
    check(window.makeFirstResponder(field), "retained draft refused focus")
    (field.currentEditor() as! NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
    check(model.commits == ["13", "14.5"], "explicit Return lost or duplicated the retained draft")

    // A press released outside is cancelled; it cannot retire or submit the
    // editor when the disclosure action never occurs.
    let cancelled = edit(field, "15", in: window)
    click(buttonPoint(), releaseAt: blank)
    check(model.expanded && field.currentEditor() === cancelled && model.commits == ["13", "14.5"],
          "cancelled disclosure click completed or retired the edit")
    click(blank)
    check(model.commits == ["13", "14.5", "15"], "a cancelled collapse suppressed a later blank click")

    // Collapsing another section preserves its outside editor and active draft.
    let outsideEditor = edit(outside, "9", in: window)
    click(buttonPoint())
    nativePickerWait("outside-editor disclosure collapse") { !model.expanded }
    check(outside.currentEditor() === outsideEditor && outsideEditor.string == "9" && model.outsideCommits.isEmpty,
          "a disclosure click completed an unrelated outside draft")
    click(blank)
    check(model.outsideCommits == ["9"], "ordinary click lost the outside draft after collapse")
    window.contentView = nil
    window.close()
    print("disclosure_mouse_focus_handoff_ok")
}

struct Fixture: View {
    @State private var rounded = "123"
    @State private var plain = "456"
    @State private var disabled = "789"

    var body: some View {
        VStack(spacing: 16) {
            TrainerTextField(title: "rounded", text: $rounded)
                .frame(width: 96)
            TrainerTextField(title: "plain", text: $plain, style: .plain)
                .frame(width: 96)
            TrainerTextField(title: "disabled", text: $disabled)
                .frame(width: 96)
                .disabled(true)
        }
    }
}

struct MetricFixture: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focus: String?
    @State private var current = "11"
    @State private var maximum = "22"
    @State private var amount = "33"
    @State private var counter = "44"
    @State private var stat = "55"
    @State private var multiplier = "77"
    @State private var gain = "88"

    private func title(_ zh: String, _ en: String) -> String {
        localization.language == .en ? en : zh
    }
    private var state: TrainerFeatureControlState {
        TrainerFeatureControlState(isOn: true, isInteractive: true, canEditValue: true,
            opacity: 1, indicatorColor: .blue, helpText: "", isWarning: false)
    }
    var body: some View {
        VStack {
            TrainerVitalMetricCard(title: title("能量", "Energy"), icon: "bolt", tint: .blue,
                current: $current, maximum: $maximum, focus: $focus, currentField: "current",
                maximumField: "maximum", locked: false, editable: true, onLock: {})
            TrainerAmountMetricCard(title: title("数量", "Amount"), icon: "circle", tint: .blue,
                text: $amount, focus: $focus, focusValue: "amount", locked: false, editable: true, onLock: {})
            TrainerCounterMetricCard(title: title("计数", "Counter"), icon: "circle", tint: .blue,
                text: $counter, focus: $focus, focusValue: "counter", detail: nil, editable: true)
            TrainerStatMetricCard(title: title("属性", "Stat"), icon: "circle", text: $stat,
                focus: $focus, focusValue: "stat", suffix: "%", locked: false,
                supported: true, available: true, editable: false, onLock: {})
            TrainerFeatureMultiplierRow(title: title("倍率", "Multiplier"), icon: "circle",
                state: state, text: $multiplier, shortcutText: nil, action: {})
            TrainerFeatureMultiplierRow(title: title("增益倍率", "Gain multiplier"), icon: "circle",
                state: state, text: $gain, shortcutText: nil, action: {})
        }
    }
}

@main
struct Main {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        enableNativeAccessibility()
        exerciseExpandingPickerGeometry()
        exerciseDisclosureClickHandoff()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            exerciseInput(appearance: appearance)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 250),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: Fixture())
            host.frame = window.contentView!.bounds
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.10))
            host.layoutSubtreeIfNeeded()

            let rendered = Dictionary(uniqueKeysWithValues: fields(in: host).compactMap { field in
                field.placeholderString.map { ($0, field) }
            })
            check(rendered.count == 3, "SwiftUI did not materialize all three native text controls")
            guard let rounded = rendered["rounded"],
                  let plain = rendered["plain"],
                  let disabled = rendered["disabled"] else {
                fatalError("missing shared text field instance")
            }

            // A rounded input must actually draw its native bezel. AppKit's
            // bezeled and manually painted backgrounds are mutually exclusive.
            check(rounded.isBezeled && rounded.bezelStyle == .roundedBezel,
                  "rounded input has no visible bezel in \(appearance.rawValue)")
            check(!rounded.drawsBackground,
                  "rounded bezel must own its background in \(appearance.rawValue)")
            check(rounded.stringValue == "123" && rounded.bounds.height > 0,
                  "rounded input lost its displayed value or layout")

            // Metric-style fields intentionally have no box, but still show
            // their values; disabling a field does not erase its native bezel.
            check(!plain.isBezeled && !plain.drawsBackground && plain.stringValue == "456",
                  "plain metric input changed display semantics")
            check(plain.textColor != NSColor.clear, "plain metric text is transparent")
            check(disabled.isBezeled && !disabled.isEnabled && disabled.stringValue == "789",
                  "disabled numeric input lost its visible control")
            check(rounded.accessibilityLabel() == "rounded",
                  "a field without a separate semantic name lost its title fallback")
            window.close()

            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            let metricWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 850),
                styleMask: [.titled], backing: .buffered, defer: false)
            metricWindow.appearance = NSAppearance(named: appearance)
            let metrics = NSHostingView(rootView: MetricFixture().environmentObject(localization))
            metricWindow.contentView = metrics
            for language in [TrainerPresentationLanguage.zhCN, .en] {
                localization.language = language
                metrics.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.10))
                let inputs = Dictionary(uniqueKeysWithValues: fields(in: metrics).map { ($0.stringValue, $0) })
                let expected = language == .en
                    ? ["11": "Current Energy", "22": "Maximum Energy", "33": "Amount", "44": "Counter",
                       "55": "Stat", "77": "Multiplier", "88": "Gain multiplier"]
                    : ["11": "当前能量", "22": "能量上限", "33": "数量", "44": "计数",
                       "55": "属性", "77": "倍率", "88": "增益倍率"]
                check(inputs.count == expected.count, "shared metric fixture did not mount every numeric input")
                for (value, name) in expected {
                    check(inputs[value]?.accessibilityLabel() == name,
                          "numeric field \(value) exposes its placeholder instead of \(name): \(String(describing: inputs[value]?.accessibilityLabel()))")
                }
                check(inputs["11"]?.placeholderString == "—" && inputs["77"]?.placeholderString == "2",
                      "semantic field names changed the visual placeholders")
                check(inputs["55"]?.isEnabled == false, "naming a disabled field changed its capability")
            }
            let amount = fields(in: metrics).first { $0.stringValue == "33" }!
            check(metricWindow.makeFirstResponder(amount), "could not focus the named amount input")
            let editor = amount.currentEditor() as! NSTextView
            editor.selectAll(nil); editor.insertText("39", replacementRange: editor.selectedRange())
            localization.language = .zhCN
            RunLoop.current.run(until: Date().addingTimeInterval(0.10))
            check(editor.string == "39" && amount.accessibilityLabel() == "数量",
                  "live label localization replaced the focused native draft")
            metricWindow.makeFirstResponder(nil)
            metricWindow.close()
        }
        print("trainer_text_field_appearance_ok")
    }
}
'''

# TrainerCore compiles this beside the observed resource picker, which uses it:
# it reads the actual production role's allocation independently of AppKit's
# native bezel. A localized popup can be narrower inside that allocation.
ALLOCATION_PROBE = """
import AppKit
import SwiftUI

struct PickerAllocationProbe: NSViewRepresentable {
    final class Frame: NSView {}
    func makeNSView(context: Context) -> Frame { Frame() }
    func updateNSView(_ view: Frame, context: Context) {}
}
"""

with tempfile.TemporaryDirectory(prefix="mgt-field-appearance-") as temporary:
    directory = Path(temporary)
    swift = directory / "main.swift"
    binary = directory / "field_appearance"
    swift.write_text(HARNESS + NATIVE_PICKER)
    for language in ("zh-CN", "en"):
        localized = directory / f"{language}.lproj"
        localized.mkdir()
        shutil.copy2(ROOT / f"Resources/Localization/{language}.lproj/Host.strings", localized / "Host.strings")
    # Observe the real ResourceEditor picker after its production width role.
    # The background neither sizes the picker nor handles input/accessibility;
    # it exists only in this temporary compilation, with no product test hook.
    resource_source = ROOT / "Sources/Core/UI/Components/TrainerResourceControls.swift"
    resource_text = resource_source.read_text()
    allocation_anchor = "            .trainerPicker(.expanding, state: enabled && hasOptions ? .interactive : .unavailable)"
    assert resource_text.count(allocation_anchor) == 1, "actual resource picker role changed"
    observed_resource = directory / "TrainerResourceControls.swift"
    observed_resource.write_text(resource_text.replace(
        allocation_anchor,
        allocation_anchor + "\n            .background(PickerAllocationProbe().allowsHitTesting(false).accessibilityHidden(true))",
    ))
    probe = directory / "PickerAllocationProbe.swift"
    probe.write_text(ALLOCATION_PROBE)
    compile_swift_test(
        patched={resource_source: observed_resource},
        instrumentation={SWIFT_CORE_MODULE: [probe]},
        harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                         ROOT / "tests/fixtures/swift/NativeAccessibility.swift", swift],
        output=binary,
        swiftc=SWIFTC,
        cwd=ROOT,
    )
    repeat = int(os.environ.get("MGT_DIAG_REPEAT", "1"))
    failures = []
    for index in range(repeat):
        print(f"field-appearance diagnostic run {index + 1}/{repeat}", flush=True)
        try:
            launch_fixture([str(binary)], cwd=ROOT, check=True, journey='native.trainer_text_field_appearance', budgets=JOURNEY_BUDGETS)
        except subprocess.CalledProcessError as error:
            print(f"field-appearance failed: trial={index + 1} status={error.returncode}", flush=True)
            failures.append(index + 1)
    if failures:
        raise SystemExit(f"field-appearance failed in trials {failures}")
