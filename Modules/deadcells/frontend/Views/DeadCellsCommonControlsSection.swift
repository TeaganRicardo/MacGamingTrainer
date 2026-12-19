import SwiftUI
import TrainerCore

/// Common Controls uses one numbered group, followed by Game Speed.
struct DeadCellsCommonControlsSection: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = DeadCellsWorkbenchSection.common
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DeadCellsToggleGroup(model: model, definitions: DeadCellsCheats.commonToggles)
            DeadCellsGameSpeedRow(model: model)
        }
        .trainerSectionTarget(section.id)
    }
}

/// Game Speed is a desired setting, so it stays editable without the game.
private struct DeadCellsGameSpeedRow: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    @State private var editing = false
    @State private var input = TrainerPercentField.wholeGameSpeed.editable(DeadCellsGameSpeed.defaultValue)
    @State private var preview: String?

    var body: some View {
        let definition = DeadCellsCheats.gameSpeed
        let enabled = model.desiredUnavailableReason == nil
        let generation = model.editGeneration
        TrainerTimeWarpRow(
            title: definition.label.resolve(using: localization),
            icon: definition.icon,
            helpText: definition.help?.resolve(using: localization) ?? "",
            input: inputBinding,
            sliderValue: sliderValue(generation: generation),
            mapping: .anchoredLogarithmic(
                values: [0.25, 0.5, 1, 2, 3],
                step: 0.05,
                detents: [0.5, 1, 2],
                magnetDistance: 0.10,
                settleDistance: 0.04
            ),
            placeholder: TrainerPercentField.wholeGameSpeed.editable(DeadCellsGameSpeed.defaultValue),
            accessibilityLabel: localization.string("deadcells.feature.gameSpeed"),
            accessibilityHint: localization.string("deadcells.feature.gameSpeed.help"),
            enabled: enabled || (editing && model.canKeepLiveDraft),
            emphasized: enabled,
            decreaseShortcut: model.shortcutText(.decreaseGameSpeed),
            increaseShortcut: model.shortcutText(.increaseGameSpeed),
            onEditingChanged: { editing = $0 },
            onCommit: { editing in
                guard generation == model.editGeneration else { return model.gameSpeedText(model.gameSpeed) }
                return model.gameSpeedCompletion(editing, localization: localization)
            },
            onPreviewValue: { value in
                guard generation == model.editGeneration else { return }
                preview = value.map(model.gameSpeedText)
                if value == nil && !editing { input = model.gameSpeedText(model.gameSpeed) }
            }
        )
        .id(generation)
        .environment(\.trainerDraftGeneration, generation)
        .onChange(of: generation) { _, _ in
            editing = false
            preview = nil
            input = model.gameSpeedText(model.gameSpeed)
        }
        .onChange(of: model.gameSpeed, initial: true) { _, value in
            if preview == nil && !editing { input = model.gameSpeedText(value) }
        }
    }

    private var inputBinding: Binding<String> {
        Binding(
            get: { preview ?? input },
            set: {
                preview = nil
                input = $0
            }
        )
    }

    private func sliderValue(generation: UInt64) -> Binding<Double> {
        Binding(
            get: { (try? TrainerPercentField.wholeGameSpeed.parse(input)) ?? model.gameSpeed },
            set: { value in
                preview = nil
                guard generation == model.editGeneration, model.desiredUnavailableReason == nil else { return }
                model.setGameSpeed(value)
                input = model.gameSpeedText(model.gameSpeed)
            }
        )
    }
}
