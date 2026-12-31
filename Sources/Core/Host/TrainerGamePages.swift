import AppKit
import SwiftUI

package struct TrainerGamePages: View {
    @ObservedObject var application: TrainerApplicationCoordinator
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    package init(application: TrainerApplicationCoordinator) {
        self.application = application
    }

    package var body: some View {
        HStack(spacing: 0) {
            TrainerSidebar {
                ForEach(application.contexts) { context in
                    TrainerHostSidebarCard(context: context, selected: context.id == application.selectedGameID) { [weak context] in
                        // A retained button may outlive the page or a version with the same ID.
                        guard let context, !application.terminationRequested, application.selectedGameID != context.id,
                              application.context(id: context.id) === context else { return }
                        application.selectedGameID = context.id
                    }
                    .disabled(context.id == application.stoppingGameID)
                    // Another version of a game keeps its ID but is a new page.
                    .id(ObjectIdentifier(context))
                }
            }
            Rectangle()
                .fill(theme.separator)
                .frame(width: 1)
                .ignoresSafeArea(edges: .top)
            ZStack(alignment: .topLeading) {
                if application.contexts.isEmpty {
                    ContentUnavailableView(localization.localized("host.noModules"), systemImage: "gamecontroller")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(application.contexts.filter { application.mountedGameIDs.contains($0.id) }) { context in
                    TrainerRetainedGamePage(game: context, selected: context.id == application.selectedGameID)
                        .frame(minWidth: theme.contentMinWidth + 2 * theme.pagePadding,
                               maxWidth: .infinity, maxHeight: .infinity)
                        .disabled(context.id == application.stoppingGameID)
                        .id(ObjectIdentifier(context))
                }
            }
            // A removed page has lost its text. SwiftUI can keep such a page
            // mounted for good when its removal animates.
            .transaction(value: application.contexts.map(ObjectIdentifier.init)) { $0.animation = nil }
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

        var body: some View {
            game.content
                .trainerTheme(theme)
                .environmentObject(localization)
                .environment(\.trainerUnifiedTopBar, unifiedTopBar)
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
        Content(game: game, localization: localization, theme: theme, unifiedTopBar: unifiedTopBar, enabled: enabled)
    }

    func makeNSView(context: Context) -> Page { Page(content) }

    func updateNSView(_ view: Page, context: Context) {
        let current = view.host.rootView
        if current.game !== game || current.localization !== localization || current.unifiedTopBar != unifiedTopBar
            || current.enabled != enabled || current.theme != theme {
            view.host.rootView = content
        }
        view.select(selected)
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
