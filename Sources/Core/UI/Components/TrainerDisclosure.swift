import AppKit
import SwiftUI

/// Retain the child hierarchy and drafts while animating structural visibility.
/// Capability changes take effect immediately, independently of the layout phase.
package struct TrainerDisclosure<Content: View>: View {

    @Environment(\.trainerGamePageVisibility) private var pageVisibility
    @Environment(\.trainerDisclosureExpanded) private var parentExpanded
    @Environment(\.trainerSectionScroll) private var sectionScroll
    let isExpanded: Bool
    let content: Content
    let forwardsHeightProposal: Bool
    @State private var layoutExpanded: Bool
    @State private var expandedHeight: CGFloat?
    @State private var transition = TrainerDisclosureTransition()

    package init(isExpanded: Bool, forwardsHeightProposal: Bool = false, @ViewBuilder content: () -> Content) {
        self.isExpanded = isExpanded
        self.content = content()
        self.forwardsHeightProposal = forwardsHeightProposal
        _layoutExpanded = State(initialValue: isExpanded)
    }

    private func measuring(_ child: some View) -> some View {
        // Measure at full height, even while clipped.
        child.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            guard height.isFinite, height != expandedHeight else { return }
            if !forwardsHeightProposal && isExpanded && layoutExpanded && transition.inFlight {
                animate(transition.retarget()) { expandedHeight = height }
            } else {
                expandedHeight = height
            }
        }
    }

    @ViewBuilder private var clippedContent: some View {
        if forwardsHeightProposal {
            TrainerDisclosureClipLayout(progress: layoutExpanded ? 1 : 0) { measuring(content) }
        } else {
            measuring(content.fixedSize(horizontal: false, vertical: true))
                .frame(height: layoutExpanded ? expandedHeight : 0, alignment: .top)
        }
    }

    package var body: some View {
        clippedContent
            .clipped()
            .contentShape(Rectangle())
            .opacity(layoutExpanded ? 1 : 0)
            .allowsHitTesting(isExpanded && parentExpanded)
            .disabled(!isExpanded || !parentExpanded)
            .environment(\.trainerDisclosureExpanded, isExpanded && parentExpanded)
            .background(TrainerDisclosureLayoutProbe(anchor: transition).allowsHitTesting(false))
            .onChange(of: isExpanded) { _, expanded in
                if expanded, !transition.inFlight, let height = expandedHeight, let probe = transition.probe,
                   sectionScroll?.prepareOffscreenReveal(probe, height: height) == true {
                    layoutExpanded = true
                    return
                }
                animate(transition.begin(visible: pageVisibility?.isVisible ?? true)) {
                    layoutExpanded = expanded
                }
            }
            .background {
                TrainerGamePageVisibilityObserver { visible in
                    if !visible { transition.cancel() }
                }
            }
            .onDisappear { transition.cancel() }
    }

    private func animate(_ generation: UInt, _ update: () -> Void) {
        var transaction = TrainerMotion.transaction(.disclosure)
        // A spring keeps moving past logical completion. Follow the editor
        // through its last frame, including any reversal or retarget.
        transaction.addAnimationCompletion(criteria: .removed) { transition.finish(generation) }
        withTransaction(transaction, update)
    }
}

/// Continued metric rows need the same height on each side of a disclosure.
/// Measure and place the full child with its parent's row-height proposal;
/// animate only the clipped fraction, without replacing the retained editor.
private struct TrainerDisclosureClipLayout: Layout {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = subviews[0].sizeThatFits(proposal)
        return CGSize(width: natural.width, height: max(0, progress) * natural.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                         proposal: .init(width: bounds.width, height: proposal.height))
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .trainerContinuationHeight else { return nil }
        return subviews[0].dimensions(in: .init(width: bounds.width, height: nil))[explicit: guide]
    }
}

package struct TrainerDisclosureButton: View {

    @Environment(\.isEnabled) private var enabled
    @Environment(\.trainerDisclosureExpanded) private var parentExpanded
    @Environment(\.trainerGamePageVisibility) private var pageVisibility
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Binding var isExpanded: Bool
    @State private var button = TrainerDisclosureClickIntent.Anchor()
    let expandTitle: String?
    let collapseTitle: String?

    package init(isExpanded: Binding<Bool>, expandTitle: String? = nil, collapseTitle: String? = nil) {
        self._isExpanded = isExpanded
        self.expandTitle = expandTitle
        self.collapseTitle = collapseTitle
    }

    package var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack(spacing: 5) {
                Text(isExpanded ? collapseTitle ?? localization.localized("host.disclosure.collapse")
                    : expandTitle ?? localization.localized("host.disclosure.expand"))
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .animation(button.probe?.rotationAnimation, value: isExpanded)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(TrainerDisclosureClickIntent(isCollapse: isExpanded && enabled && parentExpanded,
                pageVisibility: pageVisibility, anchor: button).allowsHitTesting(false))
        }
        .buttonStyle(.plain)
    }
}

/// The click-away observer runs before a SwiftUI button's action. Describe the
/// collapse hit region there, so the existing disclosure update can suspend its
/// field's draft. A cancelled press leaves the original editor untouched.
struct TrainerDisclosureClickIntent: NSViewRepresentable {
    let isCollapse: Bool
    let pageVisibility: TrainerGamePageVisibility?
    let anchor: Anchor
    private static let probes = NSHashTable<Probe>.weakObjects()

    final class Anchor {
        weak var probe: Probe?
    }

    final class Probe: NSView {
        var isCollapse = false
        weak var pageVisibility: TrainerGamePageVisibility?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // Rotating even an offscreen chevron makes SwiftUI update the
        // workbench on every frame of the jump. Check the existing button
        // probe at the toggle, without tracking geometry throughout a scroll.
        var rotationAnimation: Animation? {
            guard window != nil, pageVisibility?.isVisible != false, !isHiddenOrHasHiddenAncestor,
                  bounds.intersects(visibleRect) else { return nil }
            return TrainerMotion.animation(.disclosure)
        }
    }

    static func contains(_ event: NSEvent) -> Bool {
        probes.allObjects.contains { probe in
            guard probe.isCollapse, probe.window === event.window,
                  probe.pageVisibility?.isVisible != false, !probe.isHiddenOrHasHiddenAncestor else { return false }
            let point = probe.convert(event.locationInWindow, from: nil)
            return probe.bounds.contains(point) && probe.visibleRect.contains(point)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        Self.probes.add(probe)
        return probe
    }
    func updateNSView(_ probe: Probe, context: Context) {
        anchor.probe = probe
        probe.isCollapse = isCollapse
        probe.pageVisibility = pageVisibility
    }
}

/// A structural transition keeps an existing outside editor in view. This
/// short-lived anchor never grabs focus, survives only its current animation,
/// and yields immediately to pointer scrolling or another explicit click.
private final class TrainerDisclosureTransition {
    weak var probe: TrainerDisclosureLayoutProbe.Probe?
    private weak var field: NSTextField?
    private var generation: UInt = 0

    private(set) var inFlight = false

    func begin(visible: Bool) -> UInt {
        releaseEditor()
        if visible, let probe, let scroll = probe.enclosingScrollView,
           let editor = probe.window?.firstResponder as? NSTextView, editor.isFieldEditor,
           let candidate = editor.delegate as? NSTextField, candidate.enclosingScrollView === scroll {
            field = candidate
            probe.monitorInput()
        }
        return retarget()
    }

    func retarget() -> UInt {
        generation &+= 1
        inFlight = true
        return generation
    }

    func keepVisible() {
        guard let field, field.isEnabled, field.currentEditor() != nil,
              let scroll = field.enclosingScrollView, scroll === probe?.enclosingScrollView else { return }
        // Leave the focus ring clear of the edge as the clip view rounds
        // intermediate positions to backing pixels.
        let margin = min(TrainerTheme.standard.compactControlSpacing,
                         max(0, (scroll.contentView.bounds.height - field.bounds.height) / 2))
        let rect = field.bounds.insetBy(dx: 0, dy: -margin)
        if !scroll.contentView.bounds.contains(field.convert(rect, to: scroll.contentView)) {
            _ = field.scrollToVisible(rect)
        }
    }

    func finish(_ completed: UInt) {
        guard completed == generation else { return }
        keepVisible()
        cancel()
    }

    func cancel() {
        generation &+= 1
        inFlight = false
        releaseEditor()
    }

    func releaseEditor() {
        field = nil
        probe?.stop()
    }
}

private struct TrainerDisclosureLayoutProbe: NSViewRepresentable {
    let anchor: TrainerDisclosureTransition
    final class Probe: NSView {
        weak var anchor: TrainerDisclosureTransition?
        private var monitor: Any?
        override func layout() { super.layout(); anchor?.keepVisible() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { anchor?.cancel() }
        }
        func monitorInput() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown]) { [weak self] event in
                guard let self, event.window === self.window, let scroll = self.enclosingScrollView,
                      scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return event }
                self.anchor?.releaseEditor()
                return event
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        deinit { stop() }
    }
    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.anchor = anchor
        anchor.probe = view
        return view
    }
    func updateNSView(_ view: Probe, context: Context) {}
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }
}
