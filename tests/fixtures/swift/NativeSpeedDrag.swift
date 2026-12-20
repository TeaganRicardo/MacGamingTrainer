import AppKit
@testable import TrainerCore

@MainActor
private enum FixtureSpeedPointer {
    static var eventNumber = 0
}

var canActivateHostedSpeedFixture: Bool {
    let environment = ProcessInfo.processInfo.environment
    return environment["GITHUB_ACTIONS"] == "true" && environment["RUNNER_ENVIRONMENT"] == "github-hosted"
}

/// Route one complete pointer gesture to a disposable AppKit fixture window.
/// No device event is posted. The caller observes both in-progress previews
/// before the pointer is released at the original, unchanged position.
@MainActor
func previewNativeSpeedDrag(in window: NSWindow, sliderFrame: () -> NSRect,
                            from start: Double, to destination: Double,
                            describe: () -> String,
                            verifyAway: () -> Void, verifyReturn: () -> Void) {
    precondition(canActivateHostedSpeedFixture, "only a disposable hosted fixture may become active")
    let origin = window.frame.origin
    let wasVisible = window.isVisible
    let originalPolicy = NSApp.activationPolicy()
    let offscreen = NSPoint(x: -10_000, y: -10_000)
    precondition(NSApp.setActivationPolicy(.accessory), "could not promote the fixture activation policy")
    window.setFrameOrigin(offscreen)
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.setFrameOrigin(offscreen)
    let focusDeadline = Date().addingTimeInterval(2)
    while (!NSApp.isActive || !window.isKeyWindow) && Date() < focusDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    precondition(NSApp.isActive && window.isKeyWindow, "offscreen fixture did not become the active key window")
    window.contentView?.layoutSubtreeIfNeeded()
    defer {
        if !wasVisible { window.orderOut(nil) }
        window.setFrameOrigin(origin)
        _ = NSApp.setActivationPolicy(originalPolicy)
    }
    let frame = sliderFrame()
    precondition(!frame.isEmpty, "the native speed slider has no frame")
    let geometry = TrainerSliderGeometry(width: Double(frame.width), thumbDiameter: 20)
    func point(_ position: Double) -> NSPoint {
        window.convertPoint(fromScreen: NSPoint(
            x: frame.minX + CGFloat(geometry.x(at: position)), y: frame.midY
        ))
    }
    let down = point(start), away = point(destination)
    FixtureSpeedPointer.eventNumber += 1
    let sequence = FixtureSpeedPointer.eventNumber
    @Sendable nonisolated func trace(_ message: String) {
        FileHandle.standardError.write(Data("NATIVE_SPEED_PREVIEW \(message)\n".utf8))
    }
    let host = window.contentView
    let hitPoint = host?.superview?.convert(down, from: nil) ?? down
    let hit = host?.hitTest(hitPoint).map { String(describing: type(of: $0)) } ?? "none"
    trace("window=\(window.frame) slider=\(frame) down=\(down) away=\(away) inside=\(window.contentLayoutRect.contains(down)) hit=\(hit) key=\(window.isKeyWindow) active=\(NSApp.isActive)")
    let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
        trace("delivered type=\(event.type.rawValue) window=\(event.windowNumber) location=\(event.locationInWindow)")
        return event
    }
    defer { if let monitor { NSEvent.removeMonitor(monitor) } }
    func send(_ type: NSEvent.EventType, at point: NSPoint) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: sequence, clickCount: 1, pressure: 1)!
        // Use only this process's AppKit queue. Dequeuing records the
        // current event before normal responder dispatch.
        let masks: [NSEvent.EventType: NSEvent.EventTypeMask] = [
            .leftMouseDown: .leftMouseDown, .leftMouseDragged: .leftMouseDragged, .leftMouseUp: .leftMouseUp,
        ]
        NSApp.postEvent(event, atStart: true)
        guard let dequeued = NSApp.nextEvent(matching: masks[type]!, until: Date().addingTimeInterval(1),
                                             inMode: .default, dequeue: true),
              dequeued.windowNumber == window.windowNumber && dequeued.eventNumber == sequence else {
            preconditionFailure("fixture event was not dequeued to its own window")
        }
        NSApp.sendEvent(dequeued)
    }
    send(.leftMouseDown, at: down)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    send(.leftMouseDragged, at: away)
    RunLoop.main.run(until: Date().addingTimeInterval(0.10))
    trace("away \(describe())")
    verifyAway()
    send(.leftMouseDragged, at: down)
    RunLoop.main.run(until: Date().addingTimeInterval(0.10))
    trace("return \(describe())")
    verifyReturn()
    send(.leftMouseUp, at: down)
}
