import Foundation
import SwiftUI
import TrainerCore

/// The page is one view per workbench section. Each section reads only the
/// model state it shows, so a change redraws that section, not the page. The
/// Only the legacy numeric/control and multi-context fixture journeys use this page.
/// Actual management sheets are exercised through the declared Reference pack.
struct ReferenceFixtureView: View {
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            ReferenceFixtureValuesSection(model: model)
            ReferenceFixtureCommonControlsSection(model: model)
            ReferenceFixtureManagementSection()
        }
    }
}
