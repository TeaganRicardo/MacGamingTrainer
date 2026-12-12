import Foundation
import SwiftUI
import TrainerCore

/// The page is one view per workbench section. Each section reads only the
/// model state it shows, so a change redraws that section, not the page. The
/// page itself reads only the sheet flags from the model.
struct ReferenceFixtureContent: View {
    @Environment(\.trainerTheme) private var theme
    @Bindable var model: ReferenceFixtureModel

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            ReferenceFixtureValuesSection(model: model)
            ReferenceFixtureCommonControlsSection(model: model)
            ReferenceFixtureManagementSection()
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) {
            ReferenceFixtureShortcutSettingsView(model: model)
        }
        .sheet(isPresented: $model.profilesPresented) {
            ReferenceFixtureProfileManagerView(model: model)
        }
        .sheet(isPresented: $model.diagnosticsPresented) {
            ReferenceFixtureDiagnosticsView(model: model)
        }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    model.shortcutSettingsPresented = false
                    model.profilesPresented = false
                    model.diagnosticsPresented = false
                }
            }
        }
    }
}
