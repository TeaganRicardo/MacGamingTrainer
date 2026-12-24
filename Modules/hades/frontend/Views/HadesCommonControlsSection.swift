import SwiftUI
import TrainerCore

struct HadesCommonControlsSection: View {
    let model: HadesModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    private func text(_ key: String) -> String { localization.string(key) }

    private func featureState(_ feature: HadesFeature) -> TrainerFeatureControlState {
        model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)
    }

    var body: some View {
        let toggles = HadesFeature.allCases.filter {
            $0.isToggle && $0 != .boonRarityEnabled
                && $0 != .moneyMultiplierEnabled && $0 != .resourceMultiplierEnabled
        }
        return TrainerSection(title: text(HadesWorkbenchSection.common.titleKey),
                              icon: HadesWorkbenchSection.common.icon) {
            VStack(spacing: 1) {
                ForEach(toggles) { feature in
                    TrainerCheatToggleRow(
                        definition: feature.cheatDefinition,
                        state: featureState(feature),
                        shortcutText: HadesShortcutAction(rawValue: feature.rawValue).map(model.shortcutText)
                    ) {
                        model.setFeature(feature, value: !model.settings.isEnabled(feature))
                    }
                }
            }
            .trainerShortcutBadgeLane(toggles.map { feature in
                HadesShortcutAction(rawValue: feature.rawValue).map(model.shortcutText)
            })
            .trainerGroupedRows()
            gameSpeedPanel
        }
        .trainerSectionTarget(HadesWorkbenchSection.common.id)
    }

    var gameSpeedSliderValue: Binding<Double> {
        TrainerTimeWarpRow.slider(generation: model.gameSpeedDraftGeneration, owner: { model.gameSpeedDraftGeneration },
            value: { model.settings.number(.gameSpeed) }, admitted: { model.canEditIntent },
            set: { model.setFeature(.gameSpeed, value: $0) })
    }

    private var gameSpeedPanel: some View {
        TrainerTimeWarpRow(HadesFeature.gameSpeed.cheatDefinition,
            owner: { model.gameSpeedDraftGeneration }, slider: gameSpeedSliderValue, issue: { model.intentUnavailableReason },
            decrease: model.shortcutText(.decreaseGameSpeed), increase: model.shortcutText(.increaseGameSpeed))
    }
}
