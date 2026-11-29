import AppKit

/// Inspect the synthetic app's actual accessibility nodes. SwiftUI's nodes
/// implement AppKit's documented selectors without adopting the full modern
/// NSAccessibility protocol, so its protocol cast discards real controls.
struct NativeAccessibilityControl {
    let object: NSObject

    private func value(_ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func boolean(_ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }

    var role: String? { value("accessibilityRole") as? String }
    var label: String? { value("accessibilityLabel") as? String }
    // AppKit exposes static text through AXValue, including its authored
    // accessibility label. Interactive controls retain their separate label.
    var text: String? { label ?? value("accessibilityValue") as? String }
    var valueText: String? { value("accessibilityValue") as? String }
    var help: String? { value("accessibilityHelp") as? String }
    var identifier: String? { value("accessibilityIdentifier") as? String }
    var enabled: Bool { boolean("isAccessibilityEnabled") }
    var selected: Bool { boolean("isAccessibilitySelected") }
    func press() -> Bool { boolean("accessibilityPerformPress") }
    var children: [Any] { value("accessibilityChildren") as? [Any] ?? [] }
    var frame: NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Getter = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }
}

func nativeAccessibilityControls(_ root: Any) -> [NativeAccessibilityControl] {
    var seen = Set<ObjectIdentifier>()
    func visit(_ value: Any) -> [NativeAccessibilityControl] {
        guard let object = value as? NSObject,
              seen.insert(ObjectIdentifier(object)).inserted else { return [] }
        let control = NativeAccessibilityControl(object: object)
        return [control] + control.children.flatMap(visit)
    }
    return visit(root)
}

func namedNativeControl(_ root: Any, role: String, name: String) -> NativeAccessibilityControl? {
    nativeAccessibilityControls(root).first {
        $0.role == role && (role == "AXStaticText" ? $0.text : $0.label) == name
    }
}

func enableNativeAccessibility() {
    // Activate lazy SwiftUI AX nodes in this fixture process only. This neither
    // enables VoiceOver nor changes a user preference or another application.
    NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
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
