import SwiftUI
import TrainerCore

struct HadesTrainerView: View {
    @Bindable var model: HadesTrainerModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        @Bindable var profiles = model.profileSection
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            HadesValuesSection(model: model)
            HadesCommonControlsSection(model: model)
            HadesBoonsSection(model: model)
            HadesResourcesSection(model: model)
            HadesRoomsPanel(model: model).trainerSectionTarget(HadesWorkbenchSection.rooms.id)
            HadesManagementSection()
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) { HadesShortcutSettingsView(model: model) }
        .sheet(isPresented: $profiles.isPresented) {
            HadesProfileManagerView(
                section: profiles,
                activity: { .init(busy: model.busy, status: model.backendStatus, observationIssue: model.observationIssue) },
                enabled: { model.canUseBackend && model.canAcceptRuntimeAction },
                actions: .init(refresh: model.listProfiles,
                    save: { name, completion in model.saveProfile(name, completion: completion) },
                    load: model.loadProfile, delete: model.deleteProfile, manageNewer: model.manageNewerProfile,
                    dismiss: { profiles.isPresented = false })
            )
        }
        .sheet(isPresented: $model.diagnosticsPresented) { HadesDiagnosticsView(model: model) }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    if model.shortcutSettingsPresented { model.shortcutSettingsPresented = false }
                    if profiles.isPresented { profiles.isPresented = false }
                    if model.diagnosticsPresented { model.diagnosticsPresented = false }
                }
            }
        }
    }
}
