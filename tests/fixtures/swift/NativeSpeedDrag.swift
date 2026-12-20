import AppKit
@testable import TrainerCore

@MainActor
private enum FixtureSpeedPointer {
    static var eventNumber = 0
}

/// Route one complete pointer gesture to a disposable AppKit fixture window.
/// No device event is posted. The caller observes both in-progress previews
/// before the pointer is released at the original, unchanged position.
@MainActor
func previewNativeSpeedDrag(in window: NSWindow, sliderFrame: () -> NSRect,
                            from start: Double, to destination: Double,
                            verifyAway: () -> Void, verifyReturn: () -> Void) {
    let origin = window.frame.origin
    let wasVisible = window.isVisible
    let offscreen = NSPoint(x: -10_000, y: -10_000)
    window.setFrameOrigin(offscreen)
    window.orderBack(nil)
    window.setFrameOrigin(offscreen)
    window.contentView?.layoutSubtreeIfNeeded()
    defer {
        if !wasVisible { window.orderOut(nil) }
        window.setFrameOrigin(origin)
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
    func send(_ type: NSEvent.EventType, at point: NSPoint) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: sequence, clickCount: 1, pressure: 1)!
        NSApp.sendEvent(event)
    }
    send(.leftMouseDown, at: down)
    send(.leftMouseDragged, at: away)
    verifyAway()
    send(.leftMouseDragged, at: down)
    verifyReturn()
    send(.leftMouseUp, at: down)
}
