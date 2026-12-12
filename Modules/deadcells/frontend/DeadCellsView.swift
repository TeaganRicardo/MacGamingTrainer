import SwiftUI
import TrainerCore

/// The page is one view per workbench section. Each section reads only the
/// model state it shows, so a change redraws that section, not the page. The
/// page itself reads only the sheet flags from the model.
struct DeadCellsView: View {
    @Bindable var model: DeadCellsModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            DeadCellsValuesSection(model: model)
            DeadCellsCommonControlsSection(model: model)
            DeadCellsRunActionsSection(model: model)
            DeadCellsMutationsSection(model: model)
            DeadCellsEquipmentSection(model: model)
            DeadCellsProgressionSection(model: model)
            DeadCellsManagementSection()
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) {
            DeadCellsShortcutSettingsView(model: model)
        }
        .sheet(isPresented: $model.profilesPresented) {
            DeadCellsProfileManagerView(model: model)
        }
        .sheet(isPresented: $model.diagnosticsPresented) {
            DeadCellsDiagnosticsView(model: model)
        }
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
