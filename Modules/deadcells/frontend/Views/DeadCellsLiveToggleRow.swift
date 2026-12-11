import SwiftUI
import TrainerCore

struct DeadCellsLiveToggleRow: View {
    let model: DeadCellsModel
    let function: DeadCellsPlannedFunction
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerFeatureToggleRow(
            title: localization.string(function.titleKey),
            icon: function.icon,
            state: model.liveTogglePresentation(function.id)
                .trainerControlState(using: theme, localization: localization),
            shortcutText: model.runShortcutText(function.id)
        ) {
            model.toggleLiveFeature(function.id)
        }
    }
}
