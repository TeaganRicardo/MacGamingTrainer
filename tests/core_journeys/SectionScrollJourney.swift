import AppKit
import Combine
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
private func viewportProbe(_ view: NSView) -> TrainerSectionViewportProbe.Probe? {
    (view as? TrainerSectionViewportProbe.Probe) ?? view.subviews.lazy.compactMap(viewportProbe).first
}

@MainActor
func verifySectionScrollInterruptions() {
    verifyOffscreenSectionReveal()
    verifySearchControlDestinations()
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
    waitWindow(host, message: "mounted navigation viewport") { viewportProbe(host)?.enclosingScrollView != nil }
    let viewport = viewportProbe(host)!, scroll = viewport.enclosingScrollView!, owner = viewport.owner!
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

@MainActor
private func verifySearchControlDestinations() {
    recordPhase("section-scroll.control-destination")
    final class Layout: ObservableObject {
        @Published var expanded = false
        @Published var subjectSelected = false
    }
    struct Page: View {
        let navigation: TrainerSectionNavigation
        @ObservedObject var layout: Layout
        var body: some View {
            TrainerWorkbenchViewport(navigation: navigation) {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 320)
                        TrainerDisclosure(isExpanded: layout.expanded) {
                            Color.clear.frame(height: 50).trainerControlTarget("metric")
                        }
                        Color.clear.frame(height: 300)
                        Color.clear.frame(height: 40).trainerControlTarget("editor")
                        Color.clear.frame(height: 120)
                        if layout.subjectSelected {
                            Color.clear.frame(height: 50).trainerControlTarget("adjust")
                        }
                    }.trainerSectionTarget("values")
                    Color.clear.frame(height: 600).trainerSectionTarget("after")
                }
            } feedback: { EmptyView() }
        }
    }
    let navigation = TrainerSectionNavigation(), layout = Layout()
    let host = NSHostingView(rootView: Page(navigation: navigation, layout: layout)
        .trainerTheme(.standard).environmentObject(TrainerLocalizationStore(defaults: InMemoryDefaults())))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 480, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    waitWindow(host, message: "mounted search target viewport") { viewportProbe(host)?.enclosingScrollView != nil }
    let scroll = viewportProbe(host)!.enclosingScrollView!, clip = scroll.contentView
    layout.expanded = true
    navigation.navigate(to: "values", control: "metric", fallback: nil)
    waitWindow(host, message: "search reveals the actual collapsed metric, not the section header") {
        navigation.selection == "values" && clip.bounds.minY > 300 && clip.bounds.minY < 400
    }
    navigation.navigate(to: "values", control: "adjust", fallback: "editor")
    waitWindow(host, message: "unreachable adjustment falls back to its editor") {
        clip.bounds.minY > 650 && clip.bounds.minY < 750
    }
    check(!layout.subjectSelected && navigation.selection == "values", "search changed the subject or sidebar section")
    let beforeSelection = scroll.documentView!.bounds.height
    layout.subjectSelected = true
    // The same result now has an actual row; no subject is picked by navigation.
    waitWindow(host, message: "selected subject adds its adjustment") {
        scroll.documentView!.bounds.height >= beforeSelection + 49
    }
    navigation.navigate(to: "values", control: "adjust", fallback: "editor")
    waitWindow(host, message: "mounted adjustment is preferred over the editor fallback") {
        clip.bounds.minY > 810 && clip.bounds.minY < 910
    }
    navigation.navigate(to: "values")
    waitWindow(host, message: "sidebar still navigates to the section itself") {
        clip.bounds.minY < 50 && navigation.selection == "values"
    }
}

@MainActor
private func verifyOffscreenSectionReveal() {
    recordPhase("section-scroll.reveal")
    @MainActor final class Layout: ObservableObject {
        @Published var expanded = false
        var firstOffset: CGFloat?
    }
    struct Page: View {
        let navigation: TrainerSectionNavigation
        @ObservedObject var layout: Layout
        var body: some View {
            TrainerWorkbenchViewport(navigation: navigation) {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TrainerDisclosureButton(isExpanded: $layout.expanded).frame(height: 40)
                        TrainerDisclosure(isExpanded: layout.expanded) { Color.clear.frame(height: 220) }
                    }.trainerSectionTarget("above")
                    Color.clear.frame(height: 1_300)
                    // An unrelated change below the viewport must not count
                    // toward the adjustment for the newly expanded section.
                    Color.clear.frame(height: layout.expanded ? 100 : 10)
                }
            } feedback: { EmptyView() }
        }
    }
    let navigation = TrainerSectionNavigation(), layout = Layout(), visibility = TrainerGamePageVisibility()
    let host = NSHostingView(rootView: Page(navigation: navigation, layout: layout)
        .trainerTheme(.standard)
        .environmentObject(TrainerLocalizationStore(defaults: InMemoryDefaults()))
        .environment(\.trainerGamePageVisibility, visibility))
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 480, height: 260),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.contentView = nil; window.close() }
    func disclosureButton(_ view: NSView) -> TrainerDisclosureClickIntent.Probe? {
        (view as? TrainerDisclosureClickIntent.Probe) ?? view.subviews.lazy.compactMap(disclosureButton).first
    }
    waitWindow(host, message: "mounted collapsed section") {
        (viewportProbe(host)?.enclosingScrollView?.documentView?.bounds.height ?? 0) > 1_300
            && (disclosureButton(host)?.bounds.height ?? 0) > 0
    }
    let scroll = viewportProbe(host)!.enclosingScrollView!, clip = scroll.contentView
    let button = disclosureButton(host)!
    let motion = TrainerMotion.animation(.disclosure)
    check(motion != nil && button.rotationAnimation == motion, "visible disclosure lost its rotation")
    clip.scroll(to: NSPoint(x: 0, y: button.convert(button.bounds, to: clip).midY))
    scroll.reflectScrolledClipView(clip)
    check(!button.visibleRect.contains(button.bounds) && button.rotationAnimation == motion,
          "part of the disclosure was visible but its rotation was disabled")
    clip.scroll(to: NSPoint(x: 0, y: 700))
    scroll.reflectScrolledClipView(clip)
    pump()
    let initial = clip.bounds.minY, height = scroll.documentView!.bounds.height
    let observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                          object: clip, queue: .main) { _ in
        MainActor.assumeIsolated {
            if layout.firstOffset == nil, clip.bounds.minY != initial { layout.firstOffset = clip.bounds.minY }
        }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    check(!button.isCollapse && button.rotationAnimation == nil, "an offscreen toggle would animate during the jump")
    layout.expanded = true
    navigation.navigate(to: "above")
    waitWindow(host, message: "revealed and reached the section") {
        navigation.selection == "above" && clip.bounds.minY < 50
            && abs(scroll.documentView!.bounds.height - height - 310) < 1
    }
    check(abs((layout.firstOffset ?? -1) - initial - 220) < 1,
          "revealing an offscreen section jumped the rows in view before navigation began")
    check(button.isCollapse && button.rotationAnimation == motion, "returning to the heading did not restore rotation")
    visibility.setVisible(false)
    check(button.rotationAnimation == nil, "a retained page kept animating before its viewport was hidden")
    waitWindow(host, message: "hidden workbench") { scroll.isHidden }
    visibility.setVisible(true)
    waitWindow(host, message: "visible workbench recovered its disclosure rotation") {
        !scroll.isHidden && button.rotationAnimation == motion
    }
}
