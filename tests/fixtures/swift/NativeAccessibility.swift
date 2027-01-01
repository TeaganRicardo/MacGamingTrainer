import AppKit

/// Inspect the synthetic app's actual accessibility nodes. SwiftUI's nodes
/// implement AppKit's documented selectors without adopting the full modern
/// NSAccessibility protocol, so its protocol cast discards real controls.
struct NativeAccessibilityControl {
    private enum Selectors {
        static let role = NSSelectorFromString("accessibilityRole")
        static let label = NSSelectorFromString("accessibilityLabel")
        static let value = NSSelectorFromString("accessibilityValue")
        static let help = NSSelectorFromString("accessibilityHelp")
        static let identifier = NSSelectorFromString("accessibilityIdentifier")
        static let enabled = NSSelectorFromString("isAccessibilityEnabled")
        static let selected = NSSelectorFromString("isAccessibilitySelected")
        static let press = NSSelectorFromString("accessibilityPerformPress")
        static let children = NSSelectorFromString("accessibilityChildren")
        static let frame = NSSelectorFromString("accessibilityFrame")
    }

    let object: NSObject

    private func value(_ selector: Selector) -> Any? {
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func boolean(_ selector: Selector) -> Bool {
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }

    var role: String? { value(Selectors.role) as? String }
    var label: String? { value(Selectors.label) as? String }
    // AppKit exposes native static text through AXValue; controls have a native label.
    var text: String? { label ?? value(Selectors.value) as? String }
    var valueText: String? { value(Selectors.value) as? String }
    var help: String? { value(Selectors.help) as? String }
    var identifier: String? { value(Selectors.identifier) as? String }
    var enabled: Bool { boolean(Selectors.enabled) }
    var selected: Bool { boolean(Selectors.selected) }
    func press() -> Bool { boolean(Selectors.press) }
    var children: [Any] { value(Selectors.children) as? [Any] ?? [] }
    var frame: NSRect {
        guard object.responds(to: Selectors.frame) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: Selectors.frame), to: Getter.self)(object, Selectors.frame)
    }
}

/// Whether each digit of a field's value is drawn. Changing a digit that is cut
/// off, or left out behind an ellipsis, does not change the picture.
@MainActor
func showsEveryDigit(_ field: NSTextField, showing expected: String? = nil) -> Bool {
    let original = field.stringValue
    let value = expected ?? original
    defer { field.stringValue = original }
    func picture(_ text: String) -> Data? {
        field.stringValue = text
        guard let bitmap = field.bitmapImageRepForCachingDisplay(in: field.bounds) else { return nil }
        field.cacheDisplay(in: field.bounds, to: bitmap)
        return bitmap.tiffRepresentation
    }
    guard let actual = picture(original), let shown = picture(value), actual == shown else { return false }
    return value.indices.filter { value[$0].isNumber }.allSatisfy { index in
        guard let changed = picture(value.replacingCharacters(in: index...index, with: value[index] == "1" ? "8" : "1")) else { return false }
        return changed != shown
    }
}

func nativeAccessibilityControls(_ root: Any) -> [NativeAccessibilityControl] {
    var seen = Set<ObjectIdentifier>()
    var controls: [NativeAccessibilityControl] = []
    func visit(_ value: Any) {
        guard let object = value as? NSObject,
              seen.insert(ObjectIdentifier(object)).inserted else { return }
        let control = NativeAccessibilityControl(object: object)
        controls.append(control)
        for child in control.children { visit(child) }
    }
    visit(root)
    return controls
}

func namedNativeControl(_ root: Any, role: String, name: String) -> NativeAccessibilityControl? {
    nativeAccessibilityControls(root).first {
        $0.role == role && ((role == "AXStaticText" ? $0.text : $0.label) == name || $0.identifier == name)
    }
}

extension NSPopUpButton {
    /// What the player would see in the menu now. Core makes its items when AppKit announces that the menu
    /// opens, before AppKit places it. A closed menu can show old ones or none.
    @MainActor var openedItems: [NSMenuItem] {
        NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: self)
        return itemArray
    }
}

extension NSMenuItem {
    /// The ID of the choice that the item offers. The key of a pack's choice can also name its group.
    var choiceID: String? { (representedObject as? String).map { String($0.prefix { $0 != "\u{1F}" }) } }
}

@MainActor
func prepareNativeFixture() {
    // Match the shipped App's native appearance for controls and attached sheets.
    // Keep activation and input ownership local to the fixture process.
    NSApp.appearance = NSAppearance(named: .darkAqua)
    // Activate native control inspection within this fixture process only.
    NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
}

// Shared native journey watchdog uses the existing per-process marker file.
func recordPhase(_ stage: String) {
    guard let path = ProcessInfo.processInfo.environment["MGT_FIXTURE_PHASE_FILE"], !path.isEmpty else { return }
    let line = "\(Date().timeIntervalSince1970) \(stage)\n"
    try? line.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
}

/// Dispatch only to the fixture's attached AppKit sheet or its blocked
/// parent. No foreground activation or system-wide input is needed.
enum FixtureSheetGesture {
    case returnKey, escape, parentClick

    @MainActor func send(toSheetOf parent: NSWindow) {
        guard let sheet = parent.attachedSheet, sheet.isVisible else { fatalError("Missing native sheet") }
        let target = self == .parentClick ? parent : sheet
        let timestamp = ProcessInfo.processInfo.systemUptime
        let event: NSEvent?
        switch self {
        case .returnKey, .escape:
            recordPhase("sheet.\(self).focus")
            // Let AppKit route a genuine default/cancel key to its own
            // sheet even when the fixture lives behind an inactive window.
            if !sheet.isKeyWindow { sheet.makeKey() }
            let value = self == .escape ? "\u{1b}" : "\r"
            event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: timestamp,
                                     windowNumber: target.windowNumber, context: nil, characters: value,
                                     charactersIgnoringModifiers: value, isARepeat: false, keyCode: self == .escape ? 53 : 36)
        case .parentClick:
            Self.click(in: target)
            return
        }
        guard let event, event.window === target else { fatalError("Lost fixture input target") }
        recordPhase("sheet.\(self).dispatch")
        NSApp.sendEvent(event)
        recordPhase("sheet.\(self).returned")
    }

    /// A complete native click in a fixture-owned window, without foreground
    /// activation or system-wide input. AppKit can synchronously track a down
    /// event until its up event, so queue the release *before* dispatching down.
    @MainActor static func click(in window: NSWindow, at point: NSPoint = NSPoint(x: 10, y: 10)) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        @MainActor func event(_ type: NSEvent.EventType, time: TimeInterval, pressure: Float) -> NSEvent {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: time, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: pressure), event.window === window else {
                fatalError("Lost fixture click target")
            }
            return event
        }
        let down = event(.leftMouseDown, time: timestamp, pressure: 1)
        let up = event(.leftMouseUp, time: timestamp + 0.001, pressure: 0)
        NSApp.postEvent(up, atStart: true)
        recordPhase("click.down.dispatch window=\(window.windowNumber)")
        NSApp.sendEvent(down)
        recordPhase("click.down.returned window=\(window.windowNumber)")
        // A blocked parent may never start tracking. In that case dispatch the
        // remaining release normally, without consuming anyone else's input.
        if let queued = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false),
           queued.windowNumber == up.windowNumber, queued.eventNumber == up.eventNumber,
           abs(queued.timestamp - up.timestamp) < 0.000001 {
            guard let release = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true),
                  release.windowNumber == up.windowNumber, release.eventNumber == up.eventNumber,
                  abs(release.timestamp - up.timestamp) < 0.000001 else { fatalError("Lost fixture click release") }
            recordPhase("click.up.dispatch window=\(window.windowNumber)")
            NSApp.sendEvent(release)
        }
        recordPhase("click.complete window=\(window.windowNumber)")
    }
}

/// A fixture can assert control behavior only while its window and input
/// episode remain owned. Unexpected input produces a nonpassing attempt.
@MainActor
final class NativeInputOwnership {
    private struct EventIdentity {
        let type: NSEvent.EventType
        let timestamp: TimeInterval
        let windowNumber: Int
        let detail: Int

        init(_ event: NSEvent) {
            type = event.type
            timestamp = event.timestamp
            windowNumber = event.windowNumber
            detail = type == .keyDown || type == .keyUp ? Int(event.keyCode) : event.eventNumber
        }

        func matches(_ other: Self) -> Bool {
            // Posting can copy an NSEvent through the native event queue.
            // Its floating-point timestamp is a value, not a stable string ID.
            type == other.type && windowNumber == other.windowNumber && detail == other.detail
                && abs(timestamp - other.timestamp) < 0.000001
        }

        var diagnostic: String {
            "type=\(type.rawValue) timestamp=\(timestamp) window=\(windowNumber) detail=\(detail)"
        }
    }

    private weak var window: NSWindow?
    private var monitor: Any?
    private var expected: [EventIdentity] = []
    private var received: [EventIdentity] = []
    private(set) var interruption: String?
    var delivered: Int { received.count }

    init(window: NSWindow) {
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .keyDown, .keyUp]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                let identity = EventIdentity(event)
                if let index = self.expected.firstIndex(where: { $0.matches(identity) }) {
                    self.received.append(self.expected.remove(at: index))
                } else if !self.received.contains(where: { $0.matches(identity) }), self.interruption == nil {
                    self.interruption = "unexpected input \(identity.diagnostic); pending=\(self.expected.map(\.diagnostic))"
                }
            }
            return event
        }
    }

    func expect(_ event: NSEvent) { expected.append(EventIdentity(event)) }
    func didReceive(_ event: NSEvent) -> Bool { received.contains { $0.matches(EventIdentity(event)) } }

    func issue(allowingKeyWindows: [NSWindow] = []) -> String? {
        if let interruption { return interruption }
        guard monitor != nil else { return "input monitor unavailable" }
        guard let window, window.isVisible else { return "fixture window unavailable" }
        guard NSApp.isActive else { return "fixture application lost foreground" }
        guard window.isKeyWindow || allowingKeyWindows.contains(where: \.isKeyWindow) else {
            return "fixture window lost keyboard ownership"
        }
        return nil
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

@MainActor
func nativeInputInconclusive(_ episode: String, reason: String, context: [String: Any] = [:]) -> Never {
    var details = context
    details["episode"] = episode
    details["reason"] = reason
    let payload = (try? JSONSerialization.data(withJSONObject: details, options: [.sortedKeys]))
        ?? Data(String(describing: details).utf8)
    FileHandle.standardError.write(Data("NATIVE_INPUT_INCONCLUSIVE ".utf8) + payload + Data("\n".utf8))
    exit(77)
}
