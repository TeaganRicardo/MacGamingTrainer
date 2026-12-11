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
            helpText: behaviorDetail,
            shortcutText: model.runShortcutText(function.id)
        ) {
            model.toggleLiveFeature(function.id)
        }
    }

    private var behaviorDetail: String {
        switch function.id {
        case "noSkillCooldowns": localization.string("deadcells.feature.noSkillCooldowns.help")
        case "noKnockback": localization.string("deadcells.feature.noKnockback.help")
        case "oneHitKills": localization.string("deadcells.feature.oneHitKills.help")
        case "invisible": localization.string("deadcells.feature.invisible.help")
        case "rapidFire": localization.string("deadcells.feature.rapidFire.help")
        case "infiniteAmmo": localization.string("deadcells.feature.infiniteAmmo.help")
        case "infiniteGold": localization.string("deadcells.feature.infiniteGold.help")
        case "infiniteCells": localization.string("deadcells.feature.infiniteCells.help")
        default: ""
        }
    }
}
