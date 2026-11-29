MGT_PLATFORM = "macos"

from macos_fixture_policy import launch_fixture
from fixture_budgets.core_ui import JOURNEY_BUDGETS
from swift_test_compiler import compile_swift_test
"""Exercise actual mouse, keyboard and accessibility input on the shared slider."""
import os
from pathlib import Path
import shutil
import sys
import tempfile

if sys.platform != "darwin":
    raise SystemExit("macOS-only native mapped-slider interaction")

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
if not SWIFTC:
    raise SystemExit("swiftc required")

HARNESS = r'''
import AppKit
import SwiftUI

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fputs(message + "\n", stderr); exit(1) }
}
func pump(_ duration: TimeInterval = 0.08) {
    let deadline = Date().addingTimeInterval(duration)
    while Date() < deadline {
        if let event = NSApp.nextEvent(matching: .any,
            until: min(deadline, Date().addingTimeInterval(0.01)),
            inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        NSApp.updateWindows()
    }
}

func waitForPaint(_ message: String, onFailure: () -> Void = {}, _ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
        if predicate() { return }
        pump(0.01)
    }
    onFailure()
    check(false, message)
}

final class Model: ObservableObject {
    @Published var value = 1.0
    @Published var enabled = false
    @Published var parentDisabled = false
    @Published var width: CGFloat = 240
    @Published var preview: Double?
    var commits = 0
}
struct SliderFixture: View {
    @ObservedObject var model: Model
    var body: some View {
        TrainerMappedSlider(value: Binding(get: { model.value }, set: {
            model.value = $0; model.commits += 1
        }), mapping: .anchoredLogarithmic(values: [0.1, 1, 10], step: 0.1),
            accessibilityLabel: "Speed fixture", accessibilityHint: "Adjust speed", enabled: model.enabled,
            onPreviewValue: { model.preview = $0 })
            .frame(width: model.width, height: 30).padding(12)
            .disabled(model.parentDisabled)
            .background(Color.black)
            .trainerTheme(.standard)
    }
}
func increment(_ control: NativeAccessibilityControl) -> Bool {
    let selector = NSSelectorFromString("accessibilityPerformIncrement")
    check(control.object.responds(to: selector), "actual accessible slider lacks Increment")
    typealias Perform = @convention(c) (AnyObject, Selector) -> Bool
    return unsafeBitCast(control.object.method(for: selector), to: Perform.self)(control.object, selector)
}
func rasterize(_ view: NSView) -> NSBitmapImageRep {
    view.layoutSubtreeIfNeeded()
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

func sampledColor(_ bitmap: NSBitmapImageRep, at point: NSPoint, in view: NSView) -> NSColor {
    let bounds = view.bounds
    let scaleX = CGFloat(bitmap.pixelsWide) / bounds.width
    let scaleY = CGFloat(bitmap.pixelsHigh) / bounds.height
    let x = max(0, min(bitmap.pixelsWide - 1, Int((point.x * scaleX).rounded())))
    let localY = view.isFlipped ? point.y : bounds.height - point.y
    let y = max(0, min(bitmap.pixelsHigh - 1, Int((localY * scaleY).rounded())))
    return bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) ?? .black
}

func trackHasColor(in view: NSView, matching: (NSColor) -> Bool) -> Bool {
    let bitmap = rasterize(view)
    // Sample near the right end so a render of the previous low value cannot
    // satisfy this check while the new full track is still settling.
    for x in stride(from: CGFloat(194), through: CGFloat(210), by: 2) {
        for y in stride(from: CGFloat(25.5), through: CGFloat(28.5), by: 0.5) {
            if matching(sampledColor(bitmap, at: NSPoint(x: x, y: y), in: view)) { return true }
        }
    }
    return false
}

func thumbCenter(_ view: NSView) -> Double {
    let bitmap = rasterize(view)
    var total = 0.0
    var count = 0
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                  min(color.redComponent, color.greenComponent, color.blueComponent) > 0.9 else { continue }
            total += Double(x); count += 1
        }
    }
    check(count > 0, "native fixture did not draw the slider thumb")
    return total / Double(count) * Double(view.bounds.width) / Double(bitmap.pixelsWide)
}

@MainActor
func deliver(_ event: NSEvent, in window: NSWindow, input: NativeInputOwnership) {
    if let interruption = input.issue() {
        nativeInputInconclusive("mapped slider input", reason: interruption)
    }
    input.expect(event)
    NSApp.sendEvent(event)
    pump()
    let context: [String: Any] = [
        "eventType": event.type.rawValue, "eventPoint": NSStringFromPoint(event.locationInWindow),
        "firstResponder": window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil",
        "delivered": input.didReceive(event)]
    if let interruption = input.issue() {
        nativeInputInconclusive("mapped slider input", reason: interruption, context: context)
    }
    if !input.didReceive(event) {
        nativeInputInconclusive("mapped slider input", reason: "synthetic event was not delivered", context: context)
    }
}

@MainActor
func mouse(_ type: NSEvent.EventType, x: Double, in window: NSWindow, input: NativeInputOwnership) {
    let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 27),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0,
        clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    deliver(event, in: window, input: input)
}

@MainActor
func key(_ code: UInt16, characters: String, in window: NSWindow, input: NativeInputOwnership) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code)!
    deliver(event, in: window, input: input)
}
@main struct Main {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        // Resolve the track's secondary tick color in the product's appearance.
        application.appearance = NSAppearance(named: .darkAqua)
        application.finishLaunching()
        application.activate(ignoringOtherApps: true)
        enableNativeAccessibility()
        let model = Model()
        let host = NSHostingView(rootView: SliderFixture(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 264, height: 54),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        application.activate(ignoringOtherApps: true)
        pump(0.3)
        func slider() -> NativeAccessibilityControl {
            guard let control = namedNativeControl(host, role: "AXSlider", name: "Speed fixture") else {
                check(false, "missing actual native accessibility slider"); fatalError()
            }
            return control
        }
        let input = NativeInputOwnership(window: window)
        defer { input.stop() }
        func inputState() -> [String: Any] {
            let control = slider()
            let selector = NSSelectorFromString("isAccessibilityFocused")
            let supportsFocus = control.object.responds(to: selector)
            typealias FocusGetter = @convention(c) (AnyObject, Selector) -> Bool
            let focused = supportsFocus
                && unsafeBitCast(control.object.method(for: selector), to: FocusGetter.self)(control.object, selector)
            return ["active": application.isActive, "key": window.isKeyWindow,
                "keyWindow": application.keyWindow?.windowNumber ?? 0,
                "firstResponder": window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil",
                "sliderFocusAvailable": supportsFocus, "sliderFocused": focused,
                "sliderEnabled": control.enabled, "sliderFrame": NSStringFromRect(control.frame),
                "windowFrame": NSStringFromRect(window.frame), "value": model.value,
                "commits": model.commits, "preview": model.preview.map { String($0) } ?? "nil",
                "eventsDelivered": input.delivered, "inputInterruption": input.issue() ?? "none"]
        }
        func reportInput(_ stage: String, before: [String: Any] = [:]) {
            let context: [String: Any] = ["stage": stage, "before": before, "current": inputState()]
            let data = try! JSONSerialization.data(withJSONObject: context, options: [.sortedKeys])
            FileHandle.standardError.write(Data("MAPPED_SLIDER_INPUT_FAILURE ".utf8) + data + Data("\n".utf8))
        }
        waitForPaint("active and key mapped slider window", onFailure: {
            reportInput("activation deadline")
            nativeInputInconclusive("mapped slider activation", reason: "fixture did not acquire foreground and keyboard ownership")
        }) { application.isActive && window.isKeyWindow && window.isVisible }
        check(!slider().enabled, "disabled visual control remained accessible as enabled")
        _ = increment(slider())
        pump()
        check(model.value == 1 && model.commits == 0, "disabled AX input committed a value")
        model.enabled = true
        pump()
        // A click far from the thumb previews while pressed and commits once.
        mouse(.leftMouseDown, x: 220, in: window, input: input)
        check(model.commits == 0 && model.preview != nil,
              "pointer-down must preview without committing")
        mouse(.leftMouseUp, x: 220, in: window, input: input)
        pump(0.3)
        check(model.value > 5 && model.commits == 1,
              "track click did not seek and commit exactly once")
        check(model.preview == nil, "committed pointer edit retained its preview")
        let mapping = TrainerSliderMapping.anchoredLogarithmic(values: [0.1, 1, 10], step: 0.1)
        func expectedThumb() -> Double { 22 + Double(model.width - 20) * mapping.position(for: model.value) }
        check(abs(thumbCenter(host) - expectedThumb()) < 1.5,
              "settled thumb differs from its quantized committed value")

        let start = thumbCenter(host) + 6
        mouse(.leftMouseDown, x: start, in: window, input: input)
        let grabbed = thumbCenter(host)
        mouse(.leftMouseDragged, x: start - 37, in: window, input: input)
        let moved = thumbCenter(host)
        if model.commits != 1 || abs(moved - (grabbed - 37)) >= 1.5 {
            fputs("mapped_slider_drag_capture start=\(start) grabbed=\(grabbed) " +
                  "observed=\(moved) target=\(grabbed - 37) " +
                  "commits=\(model.commits) preview=\(String(describing: model.preview))\n", stderr)
        }
        check(model.commits == 1 && abs(moved - (grabbed - 37)) < 1.5,
              "thumb drag lost grab offset or lagged behind pointer")
        mouse(.leftMouseDragged, x: start - 14, in: window, input: input)
        check(model.commits == 1 && abs(thumbCenter(host) - (grabbed - 14)) < 1.5,
              "rapid reversal lagged or committed prematurely")
        mouse(.leftMouseUp, x: start - 14, in: window, input: input)
        pump(0.3)
        check(model.commits == 2 && model.preview == nil,
              "thumb release did not commit once and clear its preview")
        check(abs(thumbCenter(host) - expectedThumb()) < 1.5,
              "drag release did not settle on committed value")

        let same = thumbCenter(host)
        mouse(.leftMouseDown, x: same, in: window, input: input)
        mouse(.leftMouseUp, x: same, in: window, input: input)
        check(model.commits == 2 && model.preview == nil,
              "unchanged click leaked preview or emitted another mutation")

        // Background observations preserve an active draft. Revoking input
        // cancels it and restores the latest observation, without a mutation.
        mouse(.leftMouseDown, x: thumbCenter(host), in: window, input: input)
        mouse(.leftMouseDragged, x: 170, in: window, input: input)
        let duringDrag = thumbCenter(host)
        model.value = 0.2
        pump()
        check(abs(thumbCenter(host) - duringDrag) < 1.5 && model.preview != nil,
              "external observation replaced an active pointer draft")
        model.parentDisabled = true
        pump()
        model.parentDisabled = false
        pump()
        mouse(.leftMouseUp, x: 170, in: window, input: input)
        pump(0.3)
        check(model.commits == 2 && model.value == 0.2 && model.preview == nil,
              "cancelled gesture committed after input was re-enabled")
        check(abs(thumbCenter(host) - expectedThumb()) < 1.5,
              "cancel did not restore the latest observation")

        let before = thumbCenter(host)
        check(slider().enabled && increment(slider()), "enabled AX adjustment failed")
        pump(0.3)
        check(abs(model.value - 0.3) < 0.000001 && model.commits == 3,
              "AX input did not commit one legal numeric step")
        check(thumbCenter(host) > before + 1, "AX commit left the visible thumb at the old value")
        let adjusted = thumbCenter(host)
        model.value = 0.1
        pump(0.02)
        check(thumbCenter(host) < adjusted - 5 && model.commits == 3,
              "external observation did not move the thumb or caused another commit")
        check(abs(thumbCenter(host) - expectedThumb()) < 1.5,
              "unrelated observation acquired a settling animation")

        // Exercise the native system setting as found. SwiftUI's accessibility
        // environment is read-only; this fixture never changes user preferences.
        mouse(.leftMouseDown, x: thumbCenter(host), in: window, input: input)
        mouse(.leftMouseUp, x: thumbCenter(host), in: window, input: input)
        let beforeArrow = inputState()
        key(124, characters: String(UnicodeScalar(NSRightArrowFunctionKey)!), in: window, input: input)
        pump(0.3)
        if let interruption = input.issue() {
            reportInput("right-arrow input interrupted", before: beforeArrow)
            nativeInputInconclusive("mapped slider keyboard", reason: interruption)
        }
        let arrowCommitted = abs(model.value - 0.2) < 0.000001 && model.commits == 4
        if !arrowCommitted { reportInput("focused right-arrow commit", before: beforeArrow) }
        check(arrowCommitted,
              "focused right-arrow did not commit one numeric step")
        check(abs(thumbCenter(host) - expectedThumb()) < 1.5,
              "keyboard input did not settle on its committed value")
        mouse(.leftMouseDown, x: 200, in: window, input: input)
        key(53, characters: "\u{1b}", in: window, input: input)
        mouse(.leftMouseUp, x: 200, in: window, input: input)
        check(model.value == 0.2 && model.commits == 4 && model.preview == nil,
              "Escape did not cancel pointer preview without committing")

        model.width = 80
        window.setContentSize(NSSize(width: 104, height: 54))
        pump()
        let narrowBounds = window.convertFromScreen(slider().frame)
        check(abs(narrowBounds.width - 80) < 1, "narrow fixture did not resize its actual slider")
        // The drawing's track endpoints are thumb-center positions inside the
        // control. maxX itself is outside AppKit's half-open hit-test bounds.
        let upperEndpoint = Double(narrowBounds.maxX - 10)
        let lowerEndpoint = Double(narrowBounds.minX + 10)
        mouse(.leftMouseDown, x: upperEndpoint, in: window, input: input)
        mouse(.leftMouseUp, x: upperEndpoint, in: window, input: input)
        check(model.value == 10 && model.commits == 5 && model.preview == nil,
              "narrow slider did not reach its upper endpoint")
        mouse(.leftMouseDown, x: lowerEndpoint, in: window, input: input)
        mouse(.leftMouseUp, x: lowerEndpoint, in: window, input: input)
        check(model.value == 0.1 && model.commits == 6,
              "narrow slider did not reach its lower endpoint")
        model.enabled = false
        pump()
        _ = increment(slider())
        pump()
        mouse(.leftMouseDown, x: upperEndpoint, in: window, input: input)
        mouse(.leftMouseUp, x: upperEndpoint, in: window, input: input)
        check(model.value == 0.1 && model.commits == 6 && model.preview == nil,
              "disabled pointer or AX input changed the value")
        check(slider().help == "Adjust speed",
              "mapped slider did not expose accessibilityHint as AXHelp: \(String(describing: slider().help))")

        // Verify accent-filled track, tick marks, and @Environment(\.trainerTheme) rendering.
        model.width = 240
        window.setContentSize(NSSize(width: 264, height: 54))
        model.enabled = true
        model.value = 10
        waitForPaint("filled slider track did not render TrainerTheme.standard.accent") {
            trackHasColor(in: host) { c in
                c.blueComponent > c.redComponent && c.blueComponent > c.greenComponent + 0.15
            }
        }

        do {
            let bitmap = rasterize(host)
            func maxBandLuma(centerX: CGFloat) -> CGFloat {
                var best: CGFloat = 0
                for dx in stride(from: CGFloat(-1.5), through: CGFloat(1.5), by: 0.5) {
                    for dy in [CGFloat(-3.2), CGFloat(-2.5), CGFloat(2.5), CGFloat(3.2)] {
                        let c = sampledColor(bitmap, at: NSPoint(x: centerX + dx, y: 27 + dy), in: host)
                        let luma = (c.redComponent + c.greenComponent + c.blueComponent) / 3.0
                        best = max(best, luma)
                    }
                }
                return best
            }
            let markLuma = maxBandLuma(centerX: 132)
            let offMarkLuma = maxBandLuma(centerX: 108)
            check(markLuma > offMarkLuma + 0.05,
                  "anchor tick mark did not render outside track: mark=\(markLuma) offMark=\(offMarkLuma)")
        }

        do {
            let greenTheme = TrainerTheme(
                background: TrainerTheme.standard.background,
                accent: Color(red: 0.1, green: 0.9, blue: 0.2),
                panel: TrainerTheme.standard.panel,
                panelRaised: TrainerTheme.standard.panelRaised,
                sidebarBackground: TrainerTheme.standard.sidebarBackground,
                selectedFill: TrainerTheme.standard.selectedFill,
                deferred: TrainerTheme.standard.deferred,
                warning: TrainerTheme.standard.warning,
                success: TrainerTheme.standard.success,
                mutedFill: TrainerTheme.standard.mutedFill,
                subtleFill: TrainerTheme.standard.subtleFill,
                separator: TrainerTheme.standard.separator,
                info: TrainerTheme.standard.info,
                inactive: TrainerTheme.standard.inactive,
                panelCornerRadius: TrainerTheme.standard.panelCornerRadius,
                cardCornerRadius: TrainerTheme.standard.cardCornerRadius,
                controlCornerRadius: TrainerTheme.standard.controlCornerRadius,
                controlPadding: TrainerTheme.standard.controlPadding,
                compactControlSpacing: TrainerTheme.standard.compactControlSpacing,
                compactCornerRadius: TrainerTheme.standard.compactCornerRadius,
                contentMinWidth: TrainerTheme.standard.contentMinWidth,
                contentMinHeight: TrainerTheme.standard.contentMinHeight,
                pagePadding: TrainerTheme.standard.pagePadding,
                pageSpacing: TrainerTheme.standard.pageSpacing,
                sectionSpacing: TrainerTheme.standard.sectionSpacing,
                panelPadding: TrainerTheme.standard.panelPadding,
                rowHorizontalPadding: TrainerTheme.standard.rowHorizontalPadding,
                rowMinimumHeight: TrainerTheme.standard.rowMinimumHeight,
                inlineRowVerticalPadding: TrainerTheme.standard.inlineRowVerticalPadding,
                shortcutCaptureWidth: TrainerTheme.standard.shortcutCaptureWidth,
                connectionActionWidth: TrainerTheme.standard.connectionActionWidth,
                compactActionWidth: TrainerTheme.standard.compactActionWidth,
                shortcutBadgeMinimumWidth: TrainerTheme.standard.shortcutBadgeMinimumWidth,
                pickerCompactWidth: TrainerTheme.standard.pickerCompactWidth,
                pickerStandardWidth: TrainerTheme.standard.pickerStandardWidth,
                pickerWideWidth: TrainerTheme.standard.pickerWideWidth,
                pickerActionMaxWidth: TrainerTheme.standard.pickerActionMaxWidth,
                pickerActionLabelWidth: TrainerTheme.standard.pickerActionLabelWidth,
                sheetPadding: TrainerTheme.standard.sheetPadding,
                sheetSpacing: TrainerTheme.standard.sheetSpacing,
                emptyStatePadding: TrainerTheme.standard.emptyStatePadding,
                sidebarWidth: TrainerTheme.standard.sidebarWidth,
                sidebarPadding: TrainerTheme.standard.sidebarPadding,
                sidebarCardPadding: TrainerTheme.standard.sidebarCardPadding,
                rowContentSpacing: TrainerTheme.standard.rowContentSpacing,
                rowIconSpacing: TrainerTheme.standard.rowIconSpacing,
                rowIconSize: TrainerTheme.standard.rowIconSize,
                rowGlyphSize: TrainerTheme.standard.rowGlyphSize,
                rowGlyphActiveOpacity: TrainerTheme.standard.rowGlyphActiveOpacity,
                rowGlyphIdleOpacity: TrainerTheme.standard.rowGlyphIdleOpacity,
                listCardPadding: TrainerTheme.standard.listCardPadding,
                noticePadding: TrainerTheme.standard.noticePadding,
                noticeFillOpacity: TrainerTheme.standard.noticeFillOpacity,
                compactFieldWidth: TrainerTheme.standard.compactFieldWidth,
                inlineFieldWidth: TrainerTheme.standard.inlineFieldWidth,
                occurrenceFieldWidth: TrainerTheme.standard.occurrenceFieldWidth,
                disabledOpacity: TrainerTheme.standard.disabledOpacity,
                unavailableOpacity: TrainerTheme.standard.unavailableOpacity,
                selectionHighlightOpacity: TrainerTheme.standard.selectionHighlightOpacity,
                popoverDetailsWidth: TrainerTheme.standard.popoverDetailsWidth,
                toastMaxWidth: TrainerTheme.standard.toastMaxWidth
            )
            let greenHost = NSHostingView(
                rootView: TrainerMappedSlider(
                    value: .constant(10),
                    mapping: .anchoredLogarithmic(values: [0.1, 1, 10], step: 0.1),
                    accessibilityLabel: "Green",
                    accessibilityHint: "Green hint"
                )
                .frame(width: 240, height: 30)
                .padding(12)
                .background(Color.black)
                .trainerTheme(greenTheme)
            )
            let greenWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 264, height: 54),
                                    styleMask: [.titled], backing: .buffered, defer: false)
            greenWin.isReleasedWhenClosed = false
            greenWin.contentView = greenHost
            greenWin.orderBack(nil)
            waitForPaint("slider did not follow the environment's accent color") {
                trackHasColor(in: greenHost) { c in
                    c.greenComponent > c.redComponent + 0.3 && c.greenComponent > c.blueComponent + 0.3
                }
            }
            greenWin.contentView = nil
            greenWin.close()
        }

        window.close()
        print("mapped_slider_system_reduce_motion=\(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
        print("mapped_slider_interaction_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-slider-interaction-") as temporary:
    directory = Path(temporary)
    harness = directory / "main.swift"
    harness.write_text(HARNESS)
    binary = directory / "slider"
    compile_swift_test(
        harness_sources=[ROOT / "tests/fixtures/swift/NativeAccessibility.swift", harness],
        output=binary,
        swiftc=SWIFTC,
        cwd=ROOT,
    )
    launch_fixture([str(binary)], cwd=ROOT, env=dict(os.environ, HOME=str(directory)),
                   check=True, journey='native.mapped_slider_interaction', budgets=JOURNEY_BUDGETS)
