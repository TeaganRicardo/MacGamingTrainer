import AppKit
import Foundation
@testable import TrainerCore

@MainActor
struct HostedSpeedPreviewTarget {
    let mapping: TrainerSliderMapping
    let start: Double
    let away: Double
    let ledger: URL
    let observe: () -> Double
    let busy: () -> Bool
    let refresh: () -> Void
}

/// An AppKit-only pointer rehearsal in the signed XCTest fixture. Posting to
/// NSApp leaves the runner's device input untouched and lets its normal event
/// loop route each local event to this already-active window.
@MainActor
final class HostedSpeedPreview {
    private struct Snapshot: Encodable {
        let text: String
        let accessibility: String
        let model: Double
        let writes: Int
    }

    private struct Evidence: Encodable {
        let origin: Snapshot
        let away: Snapshot
        let returned: Snapshot
        let refreshed: Snapshot
        let refreshedStatus: Bool
    }

    private let window: NSWindow
    private let field: () -> NSTextField?
    private let slider: () -> NativeAccessibilityControl?
    private let target: HostedSpeedPreviewTarget
    private let output: URL
    private var origin: Snapshot?
    private var away: Snapshot?
    private var returned: Snapshot?
    private var statusBefore = 0

    init(window: NSWindow, field: @escaping () -> NSTextField?, slider: @escaping () -> NativeAccessibilityControl?,
         target: HostedSpeedPreviewTarget, output: URL) {
        self.window = window
        self.field = field
        self.slider = slider
        self.target = target
        self.output = output
    }

    func run() {
        let sliderFrame = slider()?.frame ?? .zero
        let geometry = TrainerSliderGeometry(width: Double(sliderFrame.width), thumbDiameter: 20)
        func point(_ value: Double) -> NSPoint {
            window.convertPoint(fromScreen: NSPoint(
                x: sliderFrame.minX + CGFloat(geometry.x(at: target.mapping.position(for: value))),
                y: sliderFrame.midY
            ))
        }
        let down = point(target.start), moved = point(target.away)
        guard NSApp.isActive, window.isKeyWindow, !sliderFrame.isEmpty,
              window.contentLayoutRect.contains(down), window.contentLayoutRect.contains(moved) else {
            fail("invalid start: active=\(NSApp.isActive) key=\(window.isKeyWindow) frame=\(sliderFrame) down=\(down) away=\(moved)")
            return
        }
        origin = snapshot()
        print("HOSTED_SPEED_PREVIEW_DELIVERY window=\(window.windowNumber) active=\(NSApp.isActive) key=\(window.isKeyWindow) down=\(down) away=\(moved)")
        post(.leftMouseDown, down)
        after(0.12) { self.post(.leftMouseDragged, moved) }
        after(0.50) { self.away = self.snapshot() }
        after(0.70) { self.post(.leftMouseDragged, down) }
        after(1.00) { self.returned = self.snapshot() }
        after(1.19) { self.post(.leftMouseUp, down) }
        after(1.45) {
            self.statusBefore = self.requests().filter { $0["command"] as? String == "status" }.count
            self.target.refresh()
            self.finish(remaining: 40)
        }
    }

    private func after(_ seconds: Double, _ block: @escaping @MainActor @Sendable () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { block() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    private func post(_ type: NSEvent.EventType, _ point: NSPoint) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        NSApp.postEvent(event, atStart: false)
    }

    private func requests() -> [[String: Any]] {
        let journal = (try? String(contentsOf: target.ledger, encoding: .utf8)) ?? ""
        return journal.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    private func snapshot() -> Snapshot {
        let name = NSSelectorFromString("accessibilityValueDescription")
        let control = slider()?.object
        let description = control?.responds(to: name) == true
            ? control?.perform(name)?.takeUnretainedValue() as? String : nil
        let writes = requests().filter {
            $0["command"] as? String == "set_desired"
                && ($0["params"] as? [String: Any])?["feature"] as? String == "gameSpeed"
        }.count
        return Snapshot(text: field()?.stringValue ?? "", accessibility: description ?? "",
                        model: target.observe(), writes: writes)
    }

    private func finish(remaining: Int) {
        let completed = requests().filter { $0["command"] as? String == "status" }.count > statusBefore
            && !target.busy()
        guard completed else {
            if remaining > 0 { after(0.10) { self.finish(remaining: remaining - 1) } }
            else { fail("no completed passive status after pointer-up") }
            return
        }
        guard let origin, let away, let returned else {
            fail("not all pointer phases produced a native snapshot")
            return
        }
        let evidence = Evidence(origin: origin, away: away, returned: returned,
                                refreshed: snapshot(), refreshedStatus: true)
        do { try JSONEncoder().encode(evidence).write(to: output, options: .atomic) }
        catch { fail("could not record preview: \(error)") }
    }

    private func fail(_ message: String) {
        try? "ERROR: \(message)".write(to: output, atomically: true, encoding: .utf8)
    }
}
