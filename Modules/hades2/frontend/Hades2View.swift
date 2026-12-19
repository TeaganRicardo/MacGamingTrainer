import SwiftUI
import TrainerCore

struct Hades2TrainerView: View {
    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        @Bindable var profiles = model.profileSection
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            Hades2ValuesSection(model: model)
            Hades2CommonControlsSection(model: model)
            Hades2BoonsSection(model: model)
            Hades2ResourcesSection(model: model)
            Hades2RoomsSection(model: model)
            Hades2ManagementSection()
        }
        .sheet(isPresented: Bindable(model.management).shortcutSettingsPresented) { Hades2ShortcutSettingsView(model: model) }
        .sheet(isPresented: $profiles.isPresented) {
            Hades2ProfileManagerView(
                section: profiles,
                activity: { .init(busy: model.busy, error: model.errorText, backendError: model.backendErrorText) },
                enabled: { model.canUseLocalManagement }, loadEnabled: { model.canEditDesired },
                actions: .init(refresh: model.listProfiles,
                    save: { name, completion in model.saveProfile(name, completion: completion) },
                    load: model.loadProfile, delete: model.deleteProfile, manageNewer: model.manageNewerProfile,
                    dismiss: { profiles.isPresented = false })
            )
        }
        .sheet(isPresented: Bindable(model.management).diagnosticsPresented) { Hades2DiagnosticsView(model: model, isPresented: Bindable(model.management).diagnosticsPresented) }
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
