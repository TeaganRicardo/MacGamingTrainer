import AppKit
import SwiftUI

/// Own the native viewport motion, including its last frame and cancellation.
/// A SwiftUI transaction completion does not track ScrollViewProxy's AppKit
/// scroll, so it cannot retire a jump that may still be moving when a page hides.
@MainActor
final class TrainerSectionScroll: ObservableObject {
    private struct Target {
        weak var view: NSView?
    }
    private struct Pending {
        let request: TrainerSectionNavigation.Request
        let navigation: TrainerSectionNavigation
    }
    @MainActor
    private final class Jump {
        let request: TrainerSectionNavigation.Request
        weak var navigation: TrainerSectionNavigation?
        weak var target: NSView?
        let targetID: String
        weak var scroll: NSScrollView?
        let origin: NSPoint
        let animation: ProgressAnimation

        init(_ pending: Pending, targetID: String, target: NSView, scroll: NSScrollView, duration: TimeInterval) {
            request = pending.request
            navigation = pending.navigation
            self.target = target
            self.targetID = targetID
            self.scroll = scroll
            origin = scroll.contentView.bounds.origin
            animation = ProgressAnimation(duration: duration, animationCurve: .easeInOut)
            animation.animationBlockingMode = .nonblocking
        }
    }
    private final class ProgressAnimation: NSAnimation {
        var update: ((CGFloat) -> Void)?
        override var currentProgress: NSAnimation.Progress {
            get { super.currentProgress }
            set {
                super.currentProgress = newValue
                update?(CGFloat(currentValue))
            }
        }
    }

    private var targets: [String: Target] = [:]
    private var pending: Pending?
    private var active: Jump?
    private var alignedSection: (id: String, offset: CGFloat)?
    private var revealAnchor: (id: String, viewport: NSRect, bottom: CGFloat)?
    private var layoutCheckScheduled = false
    private var inputMonitor: Any?
    private weak var viewportProbe: NSView?
    var workbenchWindow: NSWindow? { viewportProbe?.window }
    var workbenchViewport: NSScrollView? { viewportProbe?.enclosingScrollView }
    private weak var viewportNavigation: TrainerSectionNavigation?
    private weak var monitoredScroll: NSScrollView?
    private var viewportHidden = false
    private var pendingHide: DispatchWorkItem?

    deinit {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    }

    func register(_ view: NSView, id: String) {
        if targets[id]?.view !== view { targets[id] = Target(view: view) }
        targetDidLayout(id)
    }

    func attachViewport(_ probe: NSView, navigation: TrainerSectionNavigation? = nil) {
        if let navigation, navigation !== viewportNavigation {
            if viewportNavigation?.viewport === self { viewportNavigation?.viewport = nil }
            viewportNavigation = navigation
            navigation.viewport = self
        }
        viewportProbe = probe
        restoreRevealAnchor()
        applyViewportVisibility()
        updateInputMonitoring()
        if let alignedSection { targetDidLayout(alignedSection.id) }
    }

    /// When selecting an entirely offscreen section, make its contents
    /// ready in one layout pass. Animating its height above the viewport
    /// would otherwise relayout every row throughout the jump.
    func prepareOffscreenReveal(_ probe: NSView, height: CGFloat) -> Bool {
        guard active == nil, !viewportHidden, height > 0, probe.bounds.height == 0,
              let navigation = viewportNavigation, navigation.isVisible, let request = navigation.request,
              let target = targets[request.destination]?.view,
              let scroll = workbenchViewport, target.enclosingScrollView === scroll,
              probe.enclosingScrollView === scroll, !scroll.inLiveResize,
              let document = scroll.documentView, document.isFlipped else { return false }
        if let editor = scroll.window?.firstResponder as? NSTextView, editor.isFieldEditor,
           (editor.delegate as? NSTextField)?.enclosingScrollView === scroll { return false }
        let section = target.convert(target.bounds, to: document)
        let top = probe.convert(probe.bounds, to: document).minY
        let viewport = scroll.contentView.bounds
        guard top >= section.minY, top <= section.maxY, section.maxY + height < viewport.minY else { return false }
        revealAnchor = (request.destination, viewport, section.maxY)
        return true
    }

    /// Keep the same rows in view as the section above gains height. Match
    /// its bottom edge so unrelated changes farther down do not move us.
    private func restoreRevealAnchor() {
        guard let anchor = revealAnchor, let target = targets[anchor.id]?.view,
              let scroll = target.enclosingScrollView, let document = scroll.documentView else { return }
        let delta = target.convert(target.bounds, to: document).maxY - anchor.bottom
        guard delta > 0 else { return }
        revealAnchor = nil
        guard scroll.contentView.bounds == anchor.viewport else { return }
        var origin = anchor.viewport.origin
        origin.y += delta
        setOffset(origin, in: scroll)
    }

    /// Opacity and hit testing do not stop AppKit from tracking tooltips.
    /// Retain the views, but hide the outgoing native viewport on the next
    /// main-queue turn rather than keeping it interactive during a fade.
    func setPageVisible(_ visible: Bool) {
        pendingHide?.cancel()
        pendingHide = nil
        guard !visible else {
            viewportHidden = false
            applyViewportVisibility()
            return
        }
        cancel()
        // Run outside the SwiftUI presentation update, alongside the Host's
        // existing native-edit completion. A later selection supersedes this
        // hide even if the page becomes unselected again in the meantime.
        let hide = DispatchWorkItem { [weak self] in
            self?.pendingHide = nil
            self?.viewportHidden = true
            self?.applyViewportVisibility()
        }
        pendingHide = hide
        DispatchQueue.main.async(execute: hide)
    }

    private func applyViewportVisibility() {
        guard let scroll = workbenchViewport, scroll.isHidden != viewportHidden else { return }
        scroll.isHidden = viewportHidden
    }

    /// A newer choice can already be queued while an older one awaits
    /// layout or is animating. A user's input supersedes both.
    private var latestRequest: Pending? {
        guard let navigation = viewportNavigation, navigation.viewport === self,
              let request = navigation.request else { return pending }
        return Pending(request: request, navigation: navigation)
    }

    func detachViewport(_ probe: NSView) {
        guard viewportProbe === probe else { return }
        viewportProbe = nil
        revealAnchor = nil
        alignedSection = nil
        let cancelled = latestRequest
        if viewportNavigation?.viewport === self { viewportNavigation?.viewport = nil }
        viewportNavigation = nil
        pending = nil
        cancelActive()
        updateInputMonitoring()
        // Native dismantling can run within a SwiftUI update. The owner stops
        // immediately; retire only the matching published request afterwards.
        if let cancelled {
            DispatchQueue.main.async { cancelled.navigation.cancelRequest(cancelled.request) }
        }
    }

    func unregister(_ view: NSView, id: String) {
        guard targets[id]?.view === view else { return }
        targets.removeValue(forKey: id)
        if alignedSection?.id == id { alignedSection = nil }
        if active?.target === view { cancelActive() }
    }

    func targetDidLayout(_ id: String) {
        guard pending?.request.destination == id || pending?.request.target == id || pending?.request.fallback == id || alignedSection?.id == id,
              !layoutCheckScheduled else { return }
        layoutCheckScheduled = true
        // Native layout callbacks can run within a SwiftUI update. Consume the
        // latest request afterwards, once its newly revealed target has a frame.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutCheckScheduled = false
            self.startIfReady()
            self.realignIfNeeded()
        }
    }

    func scroll(_ request: TrainerSectionNavigation.Request, navigation: TrainerSectionNavigation) {
        // A superseded viewport task can resume before SwiftUI cancels it.
        // It must not interrupt a jump that the user chose to keep.
        guard navigation.isVisible, navigation.request == request else { return }
        restoreRevealAnchor()
        revealAnchor = nil
        alignedSection = nil
        cancelActive()
        pending = Pending(request: request, navigation: navigation)
        updateInputMonitoring()
        startIfReady()
    }

    func cancel() {
        revealAnchor = nil
        let cancelled = latestRequest
        pending = nil
        if let cancelled { cancelled.navigation.cancelRequest(cancelled.request) }
        cancelActive()
        updateInputMonitoring()
    }

    private func startIfReady() {
        guard let pending else { return }
        guard pending.navigation.isVisible, pending.navigation.request == pending.request else {
            self.pending = nil
            updateInputMonitoring()
            return
        }
        let request = pending.request
        // A conditional editor control may not exist for the current subject.
        // The editor itself is the declared fallback, not a new selection or action.
        let ready = [request.target, request.fallback].compactMap { $0 }.compactMap { id
            -> (String, NSView, NSScrollView, NSPoint)? in
            guard let target = targets[id]?.view, target.window != nil, target.bounds.height > 0,
                  let scroll = target.enclosingScrollView, scroll.contentView.bounds.height > 0,
                  let destination = destination(of: target, in: scroll) else { return nil }
            // The disclosure retains its measured children while clipped.
            // Wait until their actual section has room for the chosen row.
            if id != request.destination, let section = targets[request.destination]?.view, let document = scroll.documentView {
                let rowFrame = target.convert(target.bounds, to: document)
                let sectionFrame = section.convert(section.bounds, to: document)
                guard rowFrame.minY >= sectionFrame.minY - 1, rowFrame.maxY <= sectionFrame.maxY + 1 else { return nil }
            }
            return (id, target, scroll, destination)
        }.first
        guard let (targetID, target, scroll, destination) = ready else { return }
        guard pending.navigation.consume(request, actualTarget: targetID, finishScroll: { [weak self] in
            self?.finish(request)
        }) else { return }
        self.pending = nil
        let duration = TrainerMotion.duration(.selection)
        if duration == 0 || scroll.contentView.bounds.origin == destination {
            align(targetID, at: destination, in: scroll)
            pending.navigation.didFinishScroll(request)
            updateInputMonitoring()
            return
        }
        let jump = Jump(pending, targetID: targetID, target: target, scroll: scroll, duration: duration)
        active = jump
        updateInputMonitoring()
        jump.animation.update = { [weak self] progress in self?.advance(request, progress: progress) }
        jump.animation.start()
    }

    private func destination(of target: NSView, in scroll: NSScrollView) -> NSPoint? {
        guard target.window != nil, target.enclosingScrollView === scroll,
              let document = scroll.documentView else { return nil }
        let frame = target.convert(target.bounds, to: document)
        var proposed = scroll.contentView.bounds
        proposed.origin.y = document.isFlipped ? frame.minY : frame.maxY - proposed.height
        return scroll.contentView.constrainBoundsRect(proposed).origin
    }

    private func advance(_ request: TrainerSectionNavigation.Request, progress: CGFloat) {
        guard let jump = active, jump.request == request else { return }
        guard let scroll = jump.scroll, let target = jump.target,
              let destination = destination(of: target, in: scroll) else {
            cancelActive()
            return
        }
        // Resolve against the current document geometry every frame, so a
        // resized or asynchronously updated section still ends at its top.
        let progress = min(1, max(0, progress))
        let point = NSPoint(x: jump.origin.x + (destination.x - jump.origin.x) * progress,
                            y: jump.origin.y + (destination.y - jump.origin.y) * progress)
        if progress == 1 {
            align(jump.targetID, at: destination, in: scroll)
            retire(jump)
        } else {
            setOffset(point, in: scroll)
        }
    }

    private func finish(_ request: TrainerSectionNavigation.Request) {
        guard let jump = active, jump.request == request else { return }
        jump.animation.update = nil
        jump.animation.stop()
        if let scroll = jump.scroll, let target = jump.target,
           let destination = destination(of: target, in: scroll) {
            align(jump.targetID, at: destination, in: scroll)
        }
        retire(jump)
    }

    private func setOffset(_ point: NSPoint, in scroll: NSScrollView) {
        let clip = scroll.contentView
        let constrained = clip.constrainBoundsRect(NSRect(origin: point, size: clip.bounds.size)).origin
        clip.scroll(to: constrained)
        scroll.reflectScrolledClipView(clip)
    }

    private func align(_ id: String, at point: NSPoint, in scroll: NSScrollView) {
        setOffset(point, in: scroll)
        alignedSection = (id, scroll.contentView.bounds.minY)
    }

    /// Localized content above the selected section can change height, even
    /// on a retained page. Keep its heading in place only until the user scrolls.
    private func realignIfNeeded() {
        guard let alignedSection, let target = targets[alignedSection.id]?.view,
              let scroll = target.enclosingScrollView else { return }
        guard scroll.contentView.bounds.minY == alignedSection.offset else {
            self.alignedSection = nil
            return
        }
        guard let point = destination(of: target, in: scroll), point.y != alignedSection.offset else { return }
        align(alignedSection.id, at: point, in: scroll)
    }

    private func cancelActive() {
        guard let jump = active else { return }
        jump.animation.update = nil
        jump.animation.stop()
        retire(jump)
    }

    private func retire(_ jump: Jump) {
        guard active === jump else { return }
        active = nil
        jump.animation.update = nil
        updateInputMonitoring()
        jump.navigation?.didFinishScroll(jump.request)
    }

    func updateInputMonitoring() {
        let scroll = workbenchViewport ?? active?.scroll ?? monitoredScroll
        guard latestRequest != nil || active != nil, let scroll else {
            if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
            inputMonitor = nil
            monitoredScroll = nil
            return
        }
        guard inputMonitor == nil || monitoredScroll !== scroll else { return }
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        monitoredScroll = scroll
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .keyDown]) {
            [weak self, weak scroll] event in
            guard let scroll, event.window === scroll.window else { return event }
            let ownsInput: Bool
            if event.type == .keyDown {
                let responder = scroll.window?.firstResponder as? NSView
                let field = (responder as? NSTextView)?.delegate as? NSTextField
                ownsInput = responder?.isDescendant(of: scroll) == true || field?.enclosingScrollView === scroll
            } else {
                ownsInput = scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil))
            }
            if ownsInput {
                // The wheel delta can land after the next layout callback.
                // Do not let the previous heading take the viewport back.
                self?.alignedSection = nil
                self?.cancel()
            }
            return event
        }
    }
}

/// Unlike a section target, this probe is present while a requested section is
/// still being revealed. User input in that viewport can cancel the wait too.
struct TrainerSectionViewportProbe: NSViewRepresentable {
    let navigation: TrainerSectionNavigation
    @Environment(\.trainerSectionScroll) private var owner

    final class Probe: NSView {
        weak var owner: TrainerSectionScroll?
        override func layout() { super.layout(); owner?.attachViewport(self) }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); owner?.attachViewport(self) }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        if view.owner !== owner { view.owner?.detachViewport(view) }
        view.owner = owner
        owner?.attachViewport(view, navigation: navigation)
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.owner?.detachViewport(view) }
}

private struct TrainerSectionScrollKey: EnvironmentKey {
    static let defaultValue: TrainerSectionScroll? = nil
}

extension EnvironmentValues {
    var trainerSectionScroll: TrainerSectionScroll? {
        get { self[TrainerSectionScrollKey.self] }
        set { self[TrainerSectionScrollKey.self] = newValue }
    }
}

private struct TrainerSectionTarget: NSViewRepresentable {
    @Environment(\.trainerSectionScroll) private var owner
    let id: String

    final class TargetView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        weak var owner: TrainerSectionScroll?
        var id = ""
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); owner?.targetDidLayout(id) }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); owner?.targetDidLayout(id) }
        override func layout() { super.layout(); owner?.targetDidLayout(id) }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); owner?.targetDidLayout(id) }
    }

    func makeNSView(context: Context) -> TargetView { TargetView() }
    func updateNSView(_ view: TargetView, context: Context) {
        if view.owner !== owner || view.id != id { view.owner?.unregister(view, id: view.id) }
        view.owner = owner
        view.id = id
        owner?.register(view, id: id)
    }
    static func dismantleNSView(_ view: TargetView, coordinator: ()) {
        view.owner?.unregister(view, id: view.id)
    }
}

extension View {
    package func trainerSectionTarget(_ id: String) -> some View {
        self.id(id).background(TrainerSectionTarget(id: id).allowsHitTesting(false))
    }

    func trainerControlTarget(_ id: String, active: Bool = true) -> some View {
        modifier(TrainerControlTarget(id: id, active: active))
    }
}

private struct TrainerControlTarget: ViewModifier {
    @Environment(\.trainerDisclosureExpanded) private var expanded
    let id: String
    let active: Bool

    func body(content: Content) -> some View {
        content.background {
            if active && expanded {
                TrainerSectionTarget(id: TrainerSectionNavigation.controlTarget(id)).allowsHitTesting(false)
            }
        }
    }
}
