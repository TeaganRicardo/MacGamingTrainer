import SwiftUI
import TrainerCore

struct Hades2TrainerView: View {
    @Bindable var model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            Hades2ValuesSection(model: model)
            Hades2CommonControlsSection(model: model)
            Hades2BoonsSection(model: model)
            Hades2ResourcesSection(model: model)
            Hades2RoomsSection(model: model)
            Hades2ManagementSection()
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) { Hades2ShortcutSettingsView(model: model) }
        .sheet(isPresented: $model.profilesPresented) { Hades2ProfileManagerView(model: model, isPresented: $model.profilesPresented) }
        .sheet(isPresented: $model.diagnosticsPresented) { Hades2DiagnosticsView(model: model, isPresented: $model.diagnosticsPresented) }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    if model.shortcutSettingsPresented { model.shortcutSettingsPresented = false }
                    if model.profilesPresented { model.profilesPresented = false }
                    if model.diagnosticsPresented { model.diagnosticsPresented = false }
                }
            }
        }
    }
}
