import SwiftUI
import TrainerCore

struct HadesTrainerView: View {
    @Bindable var model: HadesTrainerModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            HadesValuesSection(model: model)
            HadesCommonControlsSection(model: model)
            HadesBoonsSection(model: model)
            HadesResourcesSection(model: model)
            HadesRoomsPanel(model: model).trainerSectionTarget(HadesWorkbenchSection.rooms.id)
            HadesManagementSection()
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) { HadesShortcutSettingsView(model: model) }
        .sheet(isPresented: $model.profilesPresented) { HadesProfileManagerView(model: model) }
        .sheet(isPresented: $model.diagnosticsPresented) { HadesDiagnosticsView(model: model) }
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
