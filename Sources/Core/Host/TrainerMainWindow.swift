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
    @AppStorage("sidebarVisible") private var sidebarPreferred = true
    @State private var room = TrainerSidebarRoom()

    package init(application: TrainerApplicationCoordinator) {
        self.application = application
    }

    package var body: some View {
        let available = !application.terminationRequested && !application.contexts.isEmpty
        let sidebar = TrainerSidebarRoom.sidebar($sidebarPreferred, in: $room)
        TrainerGamePages(application: application, sidebarVisible: sidebar, room: $room)
            .focusedSceneValue(\.trainerSidebar, available ? sidebar : nil)
    }
}
