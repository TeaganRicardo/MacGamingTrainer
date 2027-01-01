import SwiftUI

extension TrainerApplicationCoordinator {
    func selectFromSidebar(_ game: TrainerGameContext, onReselect: (() -> Void)? = nil) {
        // A retained button or menu item can outlive a game or version.
        guard !terminationRequested, context(id: game.id) === game else { return }
        if selectedGameID == game.id { onReselect?(); return }
        selectedGameID = game.id
    }
}

private struct TrainerSidebarFocus: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private extension FocusedValues {
    var trainerSidebar: Binding<Bool>? {
        get { self[TrainerSidebarFocus.self] }
        set { self[TrainerSidebarFocus.self] = newValue }
    }
}

package struct TrainerSidebarCommands: Commands {
    @ObservedObject private var localization: TrainerLocalizationStore
    @FocusedValue(\.trainerSidebar) private var sidebar

    package init(localization: TrainerLocalizationStore) {
        self.localization = localization
    }

    package var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(localization.localized(sidebar?.wrappedValue == true ? "host.sidebar.collapse" : "host.sidebar.expand")) {
                sidebar?.wrappedValue.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(sidebar == nil)
        }
    }
}

/// Only the main window owns sidebar visibility. Switching the presentation
/// leaves the selected game, its native editor and the Worker's lifetime alone.
package struct TrainerMainWindow: View {
    private let application: TrainerApplicationCoordinator
    @AppStorage("sidebarVisible") private var sidebarVisible = true

    package init(application: TrainerApplicationCoordinator) {
        self.application = application
    }

    package var body: some View {
        let available = !application.terminationRequested && !application.contexts.isEmpty
        TrainerGamePages(application: application, sidebarVisible: $sidebarVisible)
            .focusedSceneValue(\.trainerSidebar, available ? $sidebarVisible : nil)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    if !sidebarVisible, let game = application.context(id: application.selectedGameID) {
                        TrainerCompactGameTitle(game: game)
                            .id(ObjectIdentifier(game))
                            .disabled(!available)
                    } else {
                        // Keep the unified title bar at the same height.
                        Color.clear.frame(width: 1, height: 1).allowsHitTesting(false)
                    }
                }
                .sharedBackgroundVisibility(.hidden)
            }
    }
}

private struct TrainerCompactGameTitle: View {
    let game: TrainerGameContext

    var body: some View {
        HStack(spacing: 8) {
            Text(game.descriptor.displayName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(game.descriptor.displayName)
            TrainerHostSidebarSectionStack(feedback: game.feedback, diagnostics: game.services.diagnostics) {
                EmptyView()
            }
            .environment(\.trainerGamePageVisibility, game.pageVisibility)
        }
        .padding(.leading, 20)
    }
}
