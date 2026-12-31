import AppKit
import SwiftUI

/// Route a precise wheel delta through AppKit's local monitors to this
/// offscreen viewport. No event is posted to the system or another window.
private final class SectionWheelEvent: NSEvent, @unchecked Sendable {
    private weak var recipient: NSWindow?
    private var number = 0
    private var point = NSPoint.zero
    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { recipient }
    override var windowNumber: Int { number }
    override var locationInWindow: NSPoint { point }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var scrollingDeltaX: CGFloat { 0 }
    override var scrollingDeltaY: CGFloat { -42 }
    override var phase: NSEvent.Phase { [] }
    override var momentumPhase: NSEvent.Phase { [] }

    @MainActor func send(in scroll: NSScrollView, outside: Bool = false) {
        guard let window = scroll.window else { fail("missing wheel recipient") }
        recipient = window
        number = window.windowNumber
        let x = outside ? scroll.bounds.minX - 12 : scroll.bounds.midX
        point = scroll.convert(NSPoint(x: x, y: scroll.bounds.midY), to: nil)
        NSApp.sendEvent(self)
    }
}

@MainActor
func verifySectionScrollInterruptions() {
    recordPhase("section-scroll.interruptions")
    let navigation = TrainerSectionNavigation()
    let host = NSHostingView(rootView: TrainerWorkbenchViewport(navigation: navigation) {
        VStack(spacing: 0) {
            Color.clear.frame(height: 1_000).trainerSectionTarget("top")
            Color.clear.frame(height: 100).trainerSectionTarget("bottom")
        }
    } feedback: { EmptyView() }.padding(.leading, 48).trainerTheme(.standard))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 480, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func probe(_ view: NSView) -> TrainerSectionViewportProbe.Probe? {
        (view as? TrainerSectionViewportProbe.Probe) ?? view.subviews.lazy.compactMap(probe).first
    }
    waitWindow(host, message: "mounted navigation viewport") { probe(host)?.enclosingScrollView != nil }
    let viewport = probe(host)!, scroll = viewport.enclosingScrollView!, owner = viewport.owner!
    let clip = scroll.contentView

    // The user can scroll in the same turn as the request, before the
    // viewport task has resumed or registered a newly revealed target.
    navigation.navigate(to: "bottom")
    let queued = navigation.request!
    let initial = clip.bounds.minY
    SectionWheelEvent().send(in: scroll, outside: true)
    check(navigation.request == queued, "an unrelated wheel event cancelled the jump")
    SectionWheelEvent().send(in: scroll)
    check(navigation.request == nil, "the queued jump survived a wheel event")
    owner.scroll(queued, navigation: navigation)
    waitWindow(host, message: "wheel reached the viewport") { clip.bounds.minY > initial }
    pump(0.25)
    check(navigation.selection == nil && abs(clip.bounds.minY - initial - 42) < 1,
          "a delayed viewport task overrode manual scrolling")

    // Cancelling an active jump must also drop a newer, unconsumed request.
    navigation.navigate(to: "bottom")
    owner.scroll(navigation.request!, navigation: navigation)
    check(navigation.selection == "bottom", "could not retry the interrupted jump")
    navigation.navigate(to: "top")
    let interrupted = clip.bounds.minY
    SectionWheelEvent().send(in: scroll)
    check(navigation.request == nil, "the queued replacement survived an interruption")
    pump(0.25)
    check(abs(clip.bounds.minY - interrupted - 42) < 1, "the old jump or its replacement took back the viewport")
    navigation.navigate(to: "bottom")
    waitWindow(host, message: "retry reached the last section") {
        abs(clip.bounds.maxY - scroll.documentView!.bounds.maxY) < 1
    }
}
