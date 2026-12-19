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

private struct Hades2GameSpeedPanel: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    @State private var editing = false
    @State private var gameSpeedInput = TrainerPercentField.gameSpeed.editable(Hades2MultiplierKey.gameSpeed.defaultValue)
    @State private var gameSpeedPreview: String?

    var body: some View {
        let definition = Hades2CheatCatalog.definition(id: "gameSpeed")!
        let generation = model.editGeneration
        return TrainerTimeWarpRow(
            title: definition.label.resolve(using: localization),
            icon: definition.icon,
            helpText: definition.help?.resolve(using: localization) ?? "",
            input: gameSpeedInputBinding(generation: generation),
            sliderValue: gameSpeedSliderValue,
            mapping: gameSpeedMapping,
            placeholder: TrainerPercentField.gameSpeed.editable(Hades2MultiplierKey.gameSpeed.defaultValue),
            accessibilityLabel: text("hades2.gameSpeed.a11y"),
            accessibilityHint: text("hades2.gameSpeed.hint"),
            enabled: model.canEditDesired && model.settings.featureSupport["gameSpeed"] == true,
            emphasized: model.canEditDesired,
            decreaseShortcut: model.shortcutText(.decreaseGameSpeed),
            increaseShortcut: model.shortcutText(.increaseGameSpeed),
            onEditingChanged: { active in
                guard generation == model.editGeneration else { return }
                editing = active
            },
            onCommit: model.textCompletion(.gameSpeed, localization: localization),
            onPreviewValue: { preview in
                guard generation == model.editGeneration else { return }
                gameSpeedPreview = preview.map(speedNumber)
                if preview == nil && !editing {
                    gameSpeedInput = speedNumber(model.settings.gameSpeed)
                }
            }
        )
        // A slider drag is an unfinished draft too: replace the row so that
        // releasing the old drag cannot apply it.
        .id(model.editGeneration)
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .onChange(of: model.settings.gameSpeed, initial: true) { _, value in
            if gameSpeedPreview == nil && !editing { gameSpeedInput = speedNumber(value) }
        }
        .onChange(of: model.editGeneration) { _, _ in
            editing = false
            gameSpeedPreview = nil
            gameSpeedInput = speedNumber(model.settings.gameSpeed)
        }
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private var gameSpeedMapping: TrainerSliderMapping {
        TrainerTimeWarpRow.defaultMapping
    }

    private func gameSpeedInputBinding(generation: UInt64) -> Binding<String> {
        Binding(
            get: { gameSpeedPreview ?? gameSpeedInput },
            set: {
                guard generation == model.editGeneration else { return }
                gameSpeedPreview = nil
                gameSpeedInput = $0
            }
        )
    }

    private var gameSpeedSliderValue: Binding<Double> {
        let generation = model.editGeneration
        return Binding(
            get: { model.settings.gameSpeed },
            set: {
                guard generation == model.editGeneration, model.canEditDesired,
                      model.settings.featureSupport["gameSpeed"] == true else { return }
                gameSpeedPreview = nil
                gameSpeedInput = speedNumber($0)
                model.setGameSpeedValue($0)
            }
        )
    }

    private func speedNumber(_ value: Double) -> String {
        TrainerPercentField.gameSpeed.editable(value)
    }
}
