import SwiftUI
import TrainerCore

struct Hades2CommonControlsSection: View {
    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let toggles = Hades2CheatCatalog.commonToggleDefinitions
        return TrainerSection(title: text("hades2.section.common"), icon: Hades2WorkbenchSection.common.icon) {
            VStack(spacing: 1) {
                ForEach(toggles) { definition in
                    if let key = Hades2FeatureKey(rawValue: definition.id) {
                        let enabled = model.isFeatureEnabled(key)
                        let shortcut = ShortcutAction(rawValue: definition.shortcutID ?? definition.id)
                        TrainerCheatToggleRow(
                            definition: definition,
                            state: model.featurePresentation(key, enabled: enabled)
                                .trainerControlState(using: theme, localization: localization),
                            shortcutText: shortcut.map { model.shortcutText($0) }
                        ) {
                            model.feature(key, value: !model.isFeatureEnabled(key))
                        }
                    }
                }
            }
            .trainerShortcutBadgeLane(toggles.map { definition in
                ShortcutAction(rawValue: definition.shortcutID ?? definition.id).map(model.shortcutText)
            })
            .trainerGroupedRows()
            Hades2GameSpeedPanel(model: model)
        }
        .trainerSectionTarget(Hades2WorkbenchSection.common.id)
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }
}

struct Hades2GameSpeedPanel: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        if let definition = Hades2CheatCatalog.definition(id: "gameSpeed") {
            TrainerTimeWarpRow(definition, owner: { model.editGeneration }, slider: gameSpeedSliderValue,
                issue: { model.speedUnavailableReason }, decrease: model.shortcutText(.decreaseGameSpeed),
                increase: model.shortcutText(.increaseGameSpeed), commit: model.textCompletion(.gameSpeed, localization: localization))
        }
    }

    var gameSpeedSliderValue: Binding<Double> {
        TrainerTimeWarpRow.slider(generation: model.editGeneration, owner: { model.editGeneration },
            value: { model.settings.gameSpeed }, admitted: { model.speedUnavailableReason == nil },
            set: { model.setGameSpeedValue($0) })
    }
}
