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
    var speedCommand = "set_desired"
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
    private var eventNumber = 0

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
        let initial = snapshot()
        origin = initial
        let expected = TrainerPercentField.gameSpeed.editable(target.start)
        guard initial.text == expected, initial.accessibility == expected + "%",
              initial.model == target.start else {
            fail("invalid origin: expected=\(expected) snapshot=\(initial) frame=\(sliderFrame) down=\(down)")
            return
        }
        print("HOSTED_SPEED_PREVIEW_DELIVERY window=\(window.windowNumber) active=\(NSApp.isActive) key=\(window.isKeyWindow) down=\(down) away=\(moved)")
        post(.leftMouseDown, down)
        after(0.12) { self.move(from: down, to: moved, returning: false) }
    }

    private func move(from start: NSPoint, to destination: NSPoint, returning: Bool) {
        guard NSApp.isActive, window.isKeyWindow else {
            fail("preview window lost focus before drag: start=\(start) destination=\(destination)")
            return
        }
        post(.leftMouseDragged, destination)
        after(0.10) {
            self.observeMovement(from: start, to: destination, returning: returning, remaining: 24)
        }
    }

    private func observeMovement(from start: NSPoint, to destination: NSPoint, returning: Bool, remaining: Int) {
        let current = snapshot()
        let expected = TrainerPercentField.gameSpeed.editable(returning ? target.start : target.away)
        let phase = returning ? "return" : "away"
        func failPhase(_ reason: String) {
            let frame = slider()?.frame ?? .zero
            fail("\(phase) preview \(reason): expected=\(expected), observed=\(current), "
                 + "origin=\(String(describing: self.origin)), away=\(String(describing: self.away)), "
                 + "frame=\(frame), start=\(start), destination=\(destination), "
                 + "active=\(NSApp.isActive), key=\(window.isKeyWindow)")
        }
        guard NSApp.isActive, window.isKeyWindow else {
            failPhase("lost window focus")
            return
        }
        guard let origin, current.model == origin.model, current.writes == origin.writes else {
            failPhase("changed the model or wrote before release")
            return
        }
        let observed = current.text == expected && current.accessibility == expected + "%"
        if !observed {
            guard remaining > 0 else {
                // A failed return must not be turned into a different value
                // by mouse-up. Let XCTest terminate the isolated fixture.
                failPhase("did not reach the requested value")
                return
            }
            // Keep the pointer at the same destination if AppKit coalesces a
            // local drag update. Never use the mouse-up as a return witness.
            if remaining.isMultiple(of: 6) { post(.leftMouseDragged, destination) }
            after(0.10) {
                self.observeMovement(from: start, to: destination, returning: returning, remaining: remaining - 1)
            }
            return
        }
        if !returning {
            away = current
            move(from: start, to: start, returning: true)
            return
        }
        returned = current
        post(.leftMouseUp, start)
        after(0.25) {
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
        eventNumber += 1
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1)!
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
            $0["command"] as? String == target.speedCommand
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
