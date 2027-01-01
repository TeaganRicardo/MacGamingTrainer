import AppKit
import SwiftUI

/// The button remains the keyboard and accessibility target. The mouse can
/// start a move from the same place without pressing a game or ending an edit.
private struct TrainerGameHeader: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private extension EnvironmentValues {
    @Entry var sidebarMoves: TrainerSidebarMoves?
}

@MainActor
private struct TrainerSidebarMoves {
    let application: TrainerApplicationCoordinator
    let game: TrainerGameContext
    let names: TrainerLocalizationStore
    let pressed: Bool
    let onReselect: (() -> Void)?

    func move(relativeTo target: TrainerGameContext, after: Bool) {
        withAnimation(TrainerMotion.animation(.selection)) {
            _ = application.moveGame(game, relativeTo: target, after: after)
        }
    }

    @ViewBuilder var commands: some View {
        let games = application.sidebarGames
        if let index = games.firstIndex(where: { $0 === game }) {
            if let onReselect, game.id == application.selectedGameID {
                Button(names.localized("host.sidebar.gameActions")) {
                    guard application.selectedGameID == game.id else { return }
                    application.selectFromSidebar(game, onReselect: onReselect)
                }
                Divider()
            }
            Button(names.localized("host.sidebar.moveUp")) {
                if index > 0 { move(relativeTo: games[index - 1], after: false) }
            }
            .disabled(index == 0)
            Button(names.localized("host.sidebar.moveDown")) {
                if index + 1 < games.count { move(relativeTo: games[index + 1], after: true) }
            }
            .disabled(index + 1 == games.count)
            Divider()
            Button(names.localized("host.sidebar.resetOrder")) {
                guard application.context(id: game.id) === game else { return }
                withAnimation(TrainerMotion.animation(.selection)) { application.resetSidebarOrder() }
            }
            .disabled(!application.hasCustomSidebarOrder)
        }
    }
}

private struct TrainerSidebarOrderActions: ViewModifier {
    @Environment(\.sidebarMoves) private var moves
    func body(content: Content) -> some View {
        content
            .opacity(moves?.pressed == true ? 0.7 : 1)
            .accessibilityActions { moves?.commands }
    }
}

extension View {
    func trainerGameDragHeader(_ selected: Bool) -> some View {
        anchorPreference(key: TrainerGameHeader.self, value: .bounds) { selected ? $0 : nil }
    }

    func trainerGameOrderActions() -> some View {
        modifier(TrainerSidebarOrderActions())
    }

    func trainerOrderableGame(_ game: TrainerGameContext, in application: TrainerApplicationCoordinator,
                              onReselect: (() -> Void)? = nil) -> some View {
        modifier(TrainerOrderableGame(game: game, application: application, onReselect: onReselect))
    }
}

private struct TrainerOrderableGame: ViewModifier {
    let game: TrainerGameContext
    let application: TrainerApplicationCoordinator
    let onReselect: (() -> Void)?
    @EnvironmentObject private var names: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var feedback: TrainerGameDrag.Feedback?

    func body(content: Content) -> some View {
        let moves = TrainerSidebarMoves(application: application, game: game, names: names,
                                        pressed: feedback == .pressed, onReselect: onReselect)
        content
            .environment(\.sidebarMoves, moves)
            .opacity(feedback == .source ? 0.5 : 1)
            .overlayPreferenceValue(TrainerGameHeader.self) { header in
                GeometryReader { geometry in
                    // The open card's action rows must stay independently clickable.
                    TrainerGameDrag(moves: moves, height: geometry.size.height, feedback: $feedback)
                        .frame(height: header.map { geometry[$0].maxY } ?? geometry.size.height)
                        .trainerTextEditingCancelRegion()
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if feedback == .before || feedback == .after {
                    Capsule().fill(theme.accent).frame(height: 2)
                        .padding(.horizontal, theme.sidebarPadding)
                        .frame(maxHeight: .infinity, alignment: feedback == .before ? .top : .bottom)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// A move is local to one scroll view. It never puts module paths on a
/// pasteboard or claims file drops intended for the pack installer.
struct TrainerGameDrag: NSViewRepresentable {
    enum Feedback { case pressed, source, before, after }
    fileprivate let moves: TrainerSidebarMoves
    let height: CGFloat
    @Binding var feedback: Feedback?

    func makeNSView(context: Context) -> Handle { Handle(moves) }

    func updateNSView(_ view: Handle, context: Context) {
        view.moves = moves
        view.enabled = context.environment.isEnabled
        view.itemHeight = height
        view.preview = { feedback = $0 }
    }

    static func dismantleNSView(_ view: Handle, coordinator: ()) { view.cancel() }

    final class Handle: NSView {
        private static let handles = NSHashTable<Handle>.weakObjects()
        fileprivate var moves: TrainerSidebarMoves

        fileprivate init(_ moves: TrainerSidebarMoves) {
            self.moves = moves
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        var itemHeight: CGFloat = 0
        var enabled = true
        var preview: ((Feedback?) -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { enabled }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        private var start: NSPoint?
        private var original: [ObjectIdentifier] = []
        private var pointer: NSPoint = .zero
        private var dragging = false
        private weak var target: Handle?
        private var after = false
        private var interruption: Any?
        private var timer: Timer?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { Self.handles.remove(self); cancel() }
            else { Self.handles.add(self) }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard enabled else { return nil }
            return NSHostingMenu(rootView: moves.commands)
        }

        override func mouseDown(with event: NSEvent) {
            cancel()
            guard enabled else { return }
            start = event.locationInWindow
            original = moves.application.sidebarGames.map(ObjectIdentifier.init)
            // The overlay owns the mouse, so mirror the button's press until
            // the pointer has actually travelled far enough to start a move.
            preview?(.pressed)
            // Escape also cancels an undecided press. A shortcut or a
            // window switch must not leave an edge scroll running.
            interruption = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                if event.keyCode == 53 { self.cancel(); return nil }
                if event.modifierFlags.contains(.command) { self.cancel() }
                return event
            }
            NotificationCenter.default.addObserver(self, selector: #selector(lostFocus(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }

        @objc private func lostFocus(_ notification: Notification) { cancel() }

        override func mouseDragged(with event: NSEvent) {
            guard enabled, let start else { cancel(); return }
            pointer = event.locationInWindow
            if !dragging {
                guard hypot(pointer.x - start.x, pointer.y - start.y) >= 5 else { return }
                guard original.count > 1 else { cancel(); return }
                dragging = true
                preview?(.source)
            }
            updateTarget()
        }

        override func mouseUp(with event: NSEvent) {
            defer { cancel() }
            guard enabled, start != nil else { return }
            pointer = event.locationInWindow
            if dragging {
                updateTarget()
                if let target {
                    moves.move(relativeTo: target.moves.game, after: after)
                }
            } else if visibleRect.contains(convert(pointer, from: nil)) {
                moves.application.selectFromSidebar(moves.game, onReselect: moves.onReselect)
            }
        }

        override func cancelOperation(_ sender: Any?) { cancel() }

        func cancel() {
            if let interruption {
                NSEvent.removeMonitor(interruption)
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            }
            interruption = nil
            timer?.invalidate()
            timer = nil
            if start != nil { preview?(nil) }
            start = nil
            original = []
            dragging = false
            target?.preview?(nil)
            target = nil
        }

        private func mark(_ view: Handle?, after: Bool = false) {
            guard view !== target || after != self.after else { return }
            target?.preview?(nil)
            target = view
            self.after = after
            target?.preview?(after ? .after : .before)
        }

        // Under a unified title bar the clip view can extend behind the
        // traffic lights. Only the usable part owns drops and edge scrolling.
        private func viewport(_ clip: NSClipView) -> NSRect {
            guard let window else { return .zero }
            return clip.bounds.intersection(clip.convert(window.contentLayoutRect, from: nil))
        }

        private func updateTarget() {
            guard dragging, let scroll = enclosingScrollView,
                  moves.application.sidebarGames.map(ObjectIdentifier.init) == original,
                  let source = original.firstIndex(of: ObjectIdentifier(moves.game)) else { cancel(); return }
            let clip = scroll.contentView
            let point = clip.convert(pointer, from: nil)
            guard viewport(clip).contains(point) else { mark(nil); stopScrolling(); return }
            // Use the complete card, including the open game's action rows.
            // Compute the insertion boundary in window coordinates so the
            // pointer stays put as a long list scrolls below it.
            var byGame: [ObjectIdentifier: Handle] = [:]
            for handle in Self.handles.allObjects where handle.enclosingScrollView === scroll {
                byGame[ObjectIdentifier(handle.moves.game)] = handle
            }
            let rows = original.compactMap { byGame[$0] }
            guard rows.count == original.count else { mark(nil); return }
            let index = rows.firstIndex {
                $0.convert(NSPoint(x: 0, y: $0.itemHeight / 2), to: nil).y <= pointer.y
            } ?? rows.count
            if index < source { mark(rows[index]) }
            else if index > source + 1 { mark(rows[index - 1], after: true) }
            else { mark(nil) }
            if edgeStep(clip) == 0 { stopScrolling() }
            else if timer == nil {
                let tick = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scrollAtEdge() }
                }
                timer = tick
                RunLoop.main.add(tick, forMode: .common)
            }
        }

        private func edgeStep(_ clip: NSClipView) -> CGFloat {
            let y = clip.convert(pointer, from: nil).y
            let visible = viewport(clip)
            return min(0, y - visible.minY - 20) + max(0, y - visible.maxY + 20)
        }

        private func stopScrolling() {
            timer?.invalidate()
            timer = nil
        }

        private func scrollAtEdge() {
            guard let scroll = enclosingScrollView else { cancel(); return }
            let clip = scroll.contentView
            let next = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: edgeStep(clip)))
            guard next.origin != clip.bounds.origin else { stopScrolling(); return }
            clip.scroll(to: next.origin)
            scroll.reflectScrolledClipView(clip)
            updateTarget()
        }
    }
}
