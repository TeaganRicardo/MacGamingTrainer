import AppKit
import SwiftUI

/// Keep a single handle mounted through both presentations. While dragging,
/// only the guide moves continuously. The workbench reflows at the snap point.
struct TrainerSidebarDivider: View {
    // The native zoom button ends at 79 pt in the standard unified title
    // bar. Wider configurations are measured after window attachment.
    static let standardRailWidth: CGFloat = 88

    @Environment(\.trainerTheme) private var theme
    @Binding var expanded: Bool
    @Binding var railWidth: CGFloat
    @State private var guide: CGFloat?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(theme.separator)
            .frame(width: 1)
            .ignoresSafeArea(edges: .top)
            .overlay {
                if let guide {
                    Rectangle()
                        .fill(theme.accent)
                        .frame(width: 2)
                        .offset(x: guide - (expanded ? theme.sidebarWidth : railWidth))
                        .allowsHitTesting(false)
                } else if hovering {
                    Rectangle().fill(theme.accent.opacity(0.7)).frame(width: 2)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                Input(expanded: $expanded, railWidth: $railWidth, fullWidth: theme.sidebarWidth,
                      guide: $guide)
                    // Grow into the page padding, away from the scrollbar.
                    .frame(width: 10)
                    .onHover { hovering = $0 }
                    .trainerTextEditingCancelRegion()
                    .offset(x: 4)
            }
    }

    private struct Input: NSViewRepresentable {
        @Binding var expanded: Bool
        @Binding var railWidth: CGFloat
        let fullWidth: CGFloat
        @Binding var guide: CGFloat?

        func makeNSView(context: Context) -> Handle { Handle(frame: .zero) }

        func updateNSView(_ view: Handle, context: Context) {
            view.enabled = context.environment.isEnabled
            view.rail = railWidth
            view.full = fullWidth
            view.expanded = expanded
            view.onChange = { if expanded != $0 { expanded = $0 } }
            view.onGuide = { guide = $0 }
            view.onMeasure = { if railWidth != $0 { railWidth = $0 } }
        }
    }

    final class Handle: NSView {
        var enabled = true
        var rail = standardRailWidth
        var full: CGFloat = 0
        var expanded = false
        var onChange: ((Bool) -> Void)?
        var onGuide: ((CGFloat?) -> Void)?
        var onMeasure: ((CGFloat) -> Void)?
        private var origin: (x: CGFloat, width: CGFloat)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { enabled }
        override var mouseDownCanMoveWindow: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            origin = nil
            // The toolbar settles after the first window attachment.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, !window.styleMask.contains(.fullScreen),
                      let zoom = window.standardWindowButton(.zoomButton), !zoom.isHiddenOrHasHiddenAncestor else { return }
                let edge = zoom.convert(zoom.bounds, to: nil).maxX
                onMeasure?(max(standardRailWidth, ceil(edge) + 9))
            }
        }

        override func resetCursorRects() {
            if enabled { addCursorRect(visibleRect, cursor: .resizeLeftRight) }
        }

        // A native field editor can own the responder chain while scene
        // focus is changing. Keep the shortcut local to this window.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard enabled, let window, event.window === window, window.attachedSheet == nil,
                  event.modifierFlags.intersection([.control, .command, .shift, .option]) == [.control, .command],
                  event.charactersIgnoringModifiers?.lowercased() == "s" else {
                return super.performKeyEquivalent(with: event)
            }
            if !event.isARepeat { onChange?(!expanded) }
            return true
        }

        override func mouseDown(with event: NSEvent) {
            guard enabled else { return }
            if event.clickCount == 2 {
                finish()
                onChange?(!expanded)
            } else {
                origin = (event.locationInWindow.x, expanded ? full : rail)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard enabled, let origin else { finish(); return }
            let delta = event.locationInWindow.x - origin.x
            let width = min(full, max(rail, origin.width + delta))
            onGuide?(width)
            // Separate the two thresholds so a small hand movement at the
            // midpoint cannot keep expanding and collapsing the sidebar.
            let middle = (rail + full) / 2
            if width < middle - 8 { onChange?(false) }
            if width > middle + 8 { onChange?(true) }
        }

        override func mouseUp(with event: NSEvent) { finish() }
        override func cancelOperation(_ sender: Any?) { finish() }

        private func finish() {
            origin = nil
            onGuide?(nil)
        }
    }
}
