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
                    TrainerRetainedGamePage(context: context).equatable()
                        .opacity(context.id == application.selectedGameID ? 1 : 0)
                        .allowsHitTesting(context.id == application.selectedGameID)
                        .zIndex(context.id == application.selectedGameID ? 1 : 0)
                        .disabled(context.id == application.stoppingGameID)
                        .id(ObjectIdentifier(context))
                }
            }
            // A removed page has lost its text. SwiftUI can keep such a page
            // mounted for good when its removal animates.
            .transaction(value: application.contexts.map(ObjectIdentifier.init)) { $0.animation = nil }
            // On the stack, so a page built on its first selection fades in too.
            .animation(TrainerMotion.animation(.selection), value: application.selectedGameID)
        }
        .trainerSurface(.canvas)
        .background(TrainerGameSelectionFocus(gameID: application.selectedGameID)
            .allowsHitTesting(false))
        .trainerDismissTextEditingOnClickAway()
        .disabled(application.terminationRequested)
    }
}

/// Coordinator changes concern the shell, not every retained workbench.
private struct TrainerRetainedGamePage: View, Equatable {
    let context: TrainerGameContext
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.context === rhs.context }
    var body: some View { context.content }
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
