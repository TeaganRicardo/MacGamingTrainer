import AppKit
import SwiftUI

/// An open sidebar needs a wider window than the icon rail. Keep the player's
/// choice while there is no room for it, and widen the window only on request.
package struct TrainerSidebarRoom {
    fileprivate(set) var available = true
    fileprivate(set) var requests = 0

    package init() {}

    /// Whether the sidebar is open now. Setting it is the player's choice.
    package static func sidebar(_ preferred: Binding<Bool>, in room: Binding<Self>) -> Binding<Bool> {
        Binding(get: { preferred.wrappedValue && room.wrappedValue.available }, set: { open in
            preferred.wrappedValue = open
            if open && !room.wrappedValue.available { room.wrappedValue.requests += 1 }
        })
    }
}

package struct TrainerGamePages: View {
    let application: TrainerApplicationCoordinator
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerUnifiedTopBar) private var unifiedTopBar

    @Binding private var sidebarVisible: Bool
    @Binding private var room: TrainerSidebarRoom
    @State private var topBarHidden = false
    @State private var short = false
    @State private var compact = false
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle
    @State private var railWidth = TrainerSidebarDivider.standardRailWidth
    private let minimumHeight: CGFloat = 360

    /// `sidebarVisible` is the binding that `TrainerSidebarRoom` derives.
    package init(application: TrainerApplicationCoordinator, sidebarVisible: Binding<Bool> = .constant(true),
                 room: Binding<TrainerSidebarRoom> = .constant(TrainerSidebarRoom())) {
        self.application = application
        _sidebarVisible = sidebarVisible
        _room = room
    }

    private var sidebar: some View {
        TrainerSidebar(selection: application.selectedGameID,
                       heightLimit: short ? minimumHeight : theme.contentMinHeight) {
            ForEach(application.sidebarGames) { context in
                TrainerHostSidebarCard(context: context, selected: context.id == application.selectedGameID) { [weak context] in
                    if let context { application.selectFromSidebar(context) }
                }
                .trainerOrderableGame(context, in: application)
                .disabled(context.id == application.stoppingGameID)
                // Another version of a game keeps its ID but is a new page.
                .id(ObjectIdentifier(context))
            }
        }
    }

    package var body: some View {
        let hasGames = !application.contexts.isEmpty
        let shown = sidebarVisible && hasGames
        let reserved = hasGames ? (shown ? theme.sidebarWidth : railWidth) + 1 : 0
        // Always leave space for a permanent vertical scroller, so the window
        // has one minimum in every scroll bar setting.
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let pageMinimum = theme.contentMinWidth + 2 * theme.compactPagePadding + scroller
        let pageRegular = theme.contentRegularWidth + 2 * theme.pagePadding + (scrollerStyle == .legacy ? scroller : 0)
        let required = theme.sidebarWidth + 1 + pageMinimum
        ZStack(alignment: .leading) {
            ZStack(alignment: .topLeading) {
                if application.contexts.isEmpty {
                    ContentUnavailableView {
                        Label(localization.localized("host.noModules"), systemImage: "gamecontroller")
                    } description: {
                        Text(localization.localized("host.noModules.hint"))
                    } actions: {
                        TrainerDownloadsLink()
                    }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(application.contexts.filter { application.mountedGameIDs.contains($0.id) }) { context in
                    TrainerRetainedGamePage(game: context, selected: context.id == application.selectedGameID,
                                            compact: compact)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .disabled(context.id == application.stoppingGameID)
                        .id(ObjectIdentifier(context))
                }
            }
            // A removed page has lost its text. SwiftUI can keep such a page
            // mounted for good when its removal animates.
            .transaction(value: application.contexts.map(ObjectIdentifier.init)) { $0.animation = nil }
            // Change the workbench width once. Do not send every sidebar
            // animation frame through all the AppKit fields and row layouts.
            .onGeometryChange(for: Bool.self) { $0.size.width < pageRegular } action: { compact = $0 }
            .padding(.leading, reserved)
            if hasGames {
                HStack(spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        // A snap changes the clip width immediately. Animate
                        // only the new contents so a sliced card cannot linger
                        // underneath the icons or intercept the next click.
                        if shown {
                            sidebar.transition(.asymmetric(
                                insertion: .opacity.combined(with: .offset(x: -12)), removal: .identity))
                        } else {
                            TrainerGameRail(application: application, width: railWidth)
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                        }
                    }
                    .animation(TrainerMotion.animation(.disclosure), value: shown)
                    .frame(width: shown ? theme.sidebarWidth : railWidth, alignment: .leading)
                    .clipped()
                    .trainerSurface(.sidebar)
                    TrainerSidebarDivider(expanded: $sidebarVisible, railWidth: $railWidth)
                }
            }
        }
        // The same minimum with an open sidebar lets the window reach the
        // width where the icon rail replaces it.
        .frame(minWidth: railWidth + 1 + pageMinimum, maxWidth: .infinity, minHeight: shown ? nil : minimumHeight)
        // Full screen hides the top bar until the pointer reaches the top
        // edge. The pages then need their own margin there.
        .environment(\.trainerUnifiedTopBar, unifiedTopBar && !topBarHidden)
        .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.top == 0 } action: { topBarHidden = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.width >= required } action: { room.available = $0 }
        .background(TrainerSidebarWindow(requiredWidth: required, requests: room.requests)
            .allowsHitTesting(false))
        .onGeometryChange(for: Bool.self) { $0.size.height < theme.contentMinHeight } action: { short = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
        .trainerSurface(.canvas)
        .background(TrainerGameSelectionFocus(gameID: application.selectedGameID)
            .allowsHitTesting(false))
        .trainerDismissTextEditingOnClickAway()
        .disabled(application.terminationRequested)
    }
}

/// Keep each retained workbench in its own layout graph. Changing the
/// selection must not run the other pages' layouts for every animation tick.
private struct TrainerRetainedGamePage: NSViewRepresentable {
    let game: TrainerGameContext
    let selected: Bool
    let compact: Bool
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerUnifiedTopBar) private var unifiedTopBar
    @Environment(\.isEnabled) private var enabled

    struct Content: View {
        let game: TrainerGameContext
        let localization: TrainerLocalizationStore
        let theme: TrainerTheme
        let unifiedTopBar: Bool
        let enabled: Bool
        let compact: Bool

        var body: some View {
            game.content
                .trainerTheme(theme)
                .environmentObject(localization)
                .environment(\.trainerUnifiedTopBar, unifiedTopBar)
                .environment(\.trainerWorkbenchCompact, compact)
                .disabled(!enabled)
        }
    }

    final class Page: NSView {
        let host: NSHostingView<Content>
        private var selected: Bool?

        init(_ content: Content) {
            host = NSHostingView(rootView: content)
            super.init(frame: .zero)
            host.sizingOptions = []
            host.wantsLayer = true
            addSubview(host)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? {
            selected == true ? super.hitTest(point) : nil
        }

        override func resizeSubviews(withOldSize oldSize: NSSize) {
            // Resizing the window should lay out only the foreground game.
            if selected == true { host.frame = bounds }
        }

        func select(_ value: Bool) {
            guard selected != value else { return }
            selected = value
            // The viewport still retires native focus, scrolling and help.
            // Only composite the incoming layer. Fading the entire stack
            // from black made a quick A → B → A look like a flash.
            host.layer?.removeAnimation(forKey: "page")
            host.alphaValue = value ? 1 : 0
            guard value else { return }
            if host.frame != bounds { host.frame = bounds }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = TrainerMotion.pageEntryOpacity
            fade.toValue = 1
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.duration = TrainerMotion.duration(.selection)
            host.layer?.add(fade, forKey: "page")
        }
    }

    private var content: Content {
        Content(game: game, localization: localization, theme: theme, unifiedTopBar: unifiedTopBar,
                enabled: enabled, compact: compact)
    }

    func makeNSView(context: Context) -> Page { Page(content) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Page, context: Context) -> CGSize? {
        // The outer frame owns the workbench minimum. A concrete viewport
        // fills that frame without fitting every retained AppKit subtree.
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateNSView(_ view: Page, context: Context) {
        let current = view.host.rootView
        if current.game !== game || current.localization !== localization || current.unifiedTopBar != unifiedTopBar
            || current.enabled != enabled || current.theme != theme || (selected && current.compact != compact) {
            view.host.rootView = content
        }
        view.select(selected)
    }
}

/// Makes room for a sidebar the player opened in a narrow window. A window at
/// the right edge of its screen moves left to fit.
private struct TrainerSidebarWindow: NSViewRepresentable {
    let requiredWidth: CGFloat
    let requests: Int

    final class Anchor: NSView {
        var requests = 0

        func widen(to width: CGFloat) {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let visible = window.screen?.visibleFrame
            var frame = window.frame
            let target = min(width, visible?.width ?? .infinity, window.contentMaxSize.width)
            guard frame.width < target else { return }
            frame.size.width = target
            if let visible, frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - target) }
            window.setFrame(frame, display: true)
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.requests = requests
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        guard view.requests != requests else { return }
        view.requests = requests
        let width = requiredWidth
        DispatchQueue.main.async { [weak view] in view?.widen(to: width) }
    }
}

/// End the old page's native edit in this window only. Keep keyboard focus on
/// the sidebar selection, and never resign an independent tool window's editor.
private struct TrainerGameSelectionFocus: NSViewRepresentable {
    let gameID: String?

    final class Observer: NSView {
        var gameID: String?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Observer {
        Observer()
    }
    func updateNSView(_ view: Observer, context: Context) {
        let previous = view.gameID
        view.gameID = gameID
        guard let previous, previous != gameID, let window = view.window,
              let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSTextField else { return }
        DispatchQueue.main.async { [weak window, weak editor, weak field] in
            guard let window, let editor, let field, window.firstResponder === editor,
                  editor.delegate as? NSTextField === field else { return }
            window.makeFirstResponder(nil)
        }
    }
}
