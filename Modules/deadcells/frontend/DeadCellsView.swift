import SwiftUI
import TrainerCore

/// The page is one view per workbench section. Each section reads only the
/// model state it shows, so a change redraws that section, not the page. The
/// page itself reads only the sheet flags from the model.
struct DeadCellsView: View {
    let model: DeadCellsModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        @Bindable var profiles = model.profileSection
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            DeadCellsValuesSection(model: model)
            DeadCellsCommonControlsSection(model: model)
            DeadCellsRunActionsSection(model: model)
            DeadCellsMutationsSection(model: model)
            DeadCellsEquipmentSection(model: model)
            DeadCellsProgressionSection(model: model)
            DeadCellsManagementSection()
        }
        .sheet(isPresented: Bindable(model.management).shortcutSettingsPresented) {
            DeadCellsShortcutSettingsView(model: model)
        }
        .sheet(isPresented: $profiles.isPresented) {
            DeadCellsProfileManagerView(
                section: profiles,
                enabled: { model.hostActionsEnabled && model.canAcceptRuntimeAction },
                loadEnabled: { model.unavailableReason(.loadProfile) == nil },
                actions: .init(
                    refresh: model.listProfiles,
                    save: { name, completion in model.saveProfile(name, completion: completion) },
                    load: model.loadProfile,
                    delete: model.deleteProfile,
                    dismiss: { profiles.isPresented = false }
                )
            )
        }
        .sheet(isPresented: Bindable(model.management).diagnosticsPresented) {
            DeadCellsDiagnosticsView(model: model)
        }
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
