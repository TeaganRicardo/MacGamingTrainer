import SwiftUI
import TrainerCore

struct HadesCommonControlsSection: View {
    let model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var gameSpeedInput = "1.0"
    @State private var gameSpeedPreview: Double?
    @State private var gameSpeedEditing = false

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

    private var gameSpeedMapping: TrainerSliderMapping {
        TrainerTimeWarpRow.defaultMapping
    }

    private func speedNumber(_ value: Double) -> String { String(format: "%.1f", value) }

    private var gameSpeedInputBinding: Binding<String> {
        let generation = model.gameSpeedDraftGeneration
        return Binding(
            get: { gameSpeedPreview.map(speedNumber) ?? gameSpeedInput },
            set: { value in
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedPreview = nil
                gameSpeedInput = value
            }
        )
    }

    var gameSpeedSliderValue: Binding<Double> {
        let generation = model.gameSpeedDraftGeneration
        return Binding(
            get: {
                guard let value = Double(gameSpeedInput), value.isFinite else {
                    return model.settings.number(.gameSpeed)
                }
                return value
            },
            set: { value in
                // A gesture that ends before the old row is dismantled still
                // belongs to the profile and process it started with.
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedPreview = nil
                gameSpeedInput = speedNumber(value)
                model.setFeature(.gameSpeed, value: (value * 10).rounded() / 10)
            }
        )
    }

    private var gameSpeedPanel: some View {
        let definition = HadesFeature.gameSpeed.cheatDefinition
        let title = definition.label.resolve(using: localization)
        let generation = model.gameSpeedDraftGeneration
        let unavailableHelp = model.intentUnavailableReason.map { localization.string($0) }
        let help = unavailableHelp ?? localization.localized("host.timeWarp.hint")
        return TrainerTimeWarpRow(
            title: title,
            icon: definition.icon,
            helpText: help,
            input: gameSpeedInputBinding,
            sliderValue: gameSpeedSliderValue,
            mapping: gameSpeedMapping,
            placeholder: "1.0",
            accessibilityLabel: title,
            accessibilityHint: help,
            enabled: model.canEditIntent,
            emphasized: model.canEditIntent,
            decreaseShortcut: model.shortcutText(.decreaseGameSpeed),
            increaseShortcut: model.shortcutText(.increaseGameSpeed),
            onEditingChanged: { active in
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedEditing = active
                if !active { gameSpeedPreview = nil }
            },
            onCommit: { completed in
                guard completed.changed else { return completed.text }
                guard generation == model.gameSpeedDraftGeneration else {
                    return speedNumber(model.settings.number(.gameSpeed))
                }
                guard let value = Double(completed.text), value.isFinite, (0...10).contains(value) else {
                    model.rejectInvalidValue()
                    return completed.rejected(message: text("hades.error.invalidValue"))
                }
                let normalized = speedNumber((value * 10).rounded() / 10)
                gameSpeedInput = normalized
                model.setFeature(.gameSpeed, value: (value * 10).rounded() / 10)
                return normalized
            },
            onPreviewValue: { preview in
                guard generation == model.gameSpeedDraftGeneration else { return }
                gameSpeedPreview = preview
                if preview == nil && !gameSpeedEditing {
                    gameSpeedInput = speedNumber(model.settings.number(.gameSpeed))
                }
            }
        )
        .id(generation)
        .environment(\.trainerDraftGeneration, generation)
        .onChange(of: generation) { _, _ in
            gameSpeedEditing = false
            gameSpeedPreview = nil
            gameSpeedInput = speedNumber(model.settings.number(.gameSpeed))
        }
        .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
        .onChange(of: model.settings.number(.gameSpeed), initial: true) { _, value in
            if !gameSpeedEditing && gameSpeedPreview == nil { gameSpeedInput = speedNumber(value) }
        }
    }

}
