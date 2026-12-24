import Foundation
import SwiftUI
import TrainerCore

/// The page is one view per workbench section. Each section reads only the
/// model state it shows, so a change redraws that section, not the page. The
/// page itself reads only the sheet flags from the model.
struct ReferenceFixtureContent: View {
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            ReferenceFixtureValuesSection(model: model)
            ReferenceFixtureCommonControlsSection(model: model)
            ReferenceFixtureManagementSection()
        }
        .sheet(isPresented: Bindable(model.management).shortcutSettingsPresented) {
            ReferenceFixtureShortcutSettingsView(model: model)
        }
        .sheet(isPresented: Bindable(model.management).profilesPresented) {
            ReferenceFixtureProfileManagerView(model: model)
        }
        .sheet(isPresented: Bindable(model.management).diagnosticsPresented) {
            ReferenceFixtureDiagnosticsView(model: model)
        }
        .trainerDismissOnPageHidden([
            Bindable(model.management).shortcutSettingsPresented,
            Bindable(model.management).profilesPresented,
            Bindable(model.management).diagnosticsPresented,
        ])
    }
}
