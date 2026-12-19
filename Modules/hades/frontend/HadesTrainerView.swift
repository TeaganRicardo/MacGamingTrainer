import SwiftUI
import TrainerCore

struct HadesTrainerView: View {
    let model: HadesTrainerModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        @Bindable var management = model.management
        @Bindable var profiles = model.profileSection
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            HadesValuesSection(model: model)
            HadesCommonControlsSection(model: model)
            HadesBoonsSection(model: model)
            HadesResourcesSection(model: model)
            HadesRoomsPanel(model: model).trainerSectionTarget(HadesWorkbenchSection.rooms.id)
            HadesManagementSection()
        }
        .sheet(isPresented: $management.shortcutSettingsPresented) { HadesShortcutSettingsView(model: model) }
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
        .sheet(isPresented: $management.diagnosticsPresented) { HadesDiagnosticsView(model: model) }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    if model.management.shortcutSettingsPresented { model.management.shortcutSettingsPresented = false }
                    if profiles.isPresented { profiles.isPresented = false }
                    if model.management.diagnosticsPresented { model.management.diagnosticsPresented = false }
                }
            }
        }
    }
}
