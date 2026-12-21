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
struct DeadCellsGameSpeedRow: View {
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
            input: inputBinding(generation: generation),
            sliderValue: sliderValue(generation: generation),
            mapping: .wholeGameSpeed,
            placeholder: model.liveReady ? "—" : TrainerPercentField.wholeGameSpeed.editable(DeadCellsGameSpeed.defaultValue),
            readback: model.gameSpeedEditorText.isEmpty ? .unavailable
                : model.numericObservationDelayed ? .previous : (model.liveReady ? .coefficient : .setting),
            accessibilityLabel: localization.string("deadcells.feature.gameSpeed"),
            accessibilityHint: localization.string("deadcells.feature.gameSpeed.help"),
            enabled: enabled || (editing && model.canKeepLiveDraft),
            emphasized: enabled,
            decreaseShortcut: model.shortcutText(.decreaseGameSpeed),
            increaseShortcut: model.shortcutText(.increaseGameSpeed),
            onEditingChanged: { active in
                guard generation == model.editGeneration else { return }
                editing = active
            },
            onCommit: { editing in
                guard generation == model.editGeneration else { return model.gameSpeedEditorText }
                return model.gameSpeedCompletion(editing, localization: localization)
            },
            onPreviewValue: { value in
                guard generation == model.editGeneration else { return }
                preview = value.map(model.gameSpeedText)
                if value == nil && !editing { input = model.gameSpeedEditorText }
            }
        )
        .id(generation)
        .id(model.gameSpeedEditorText.isEmpty)
        .environment(\.trainerDraftGeneration, generation)
        .onChange(of: generation) { _, _ in
            editing = false
            preview = nil
            input = model.gameSpeedEditorText
        }
        .onChange(of: model.gameSpeedEditorText, initial: true) { _, value in
            if value.isEmpty {
                editing = false
                preview = nil
                input = ""
            } else if preview == nil && !editing {
                input = value
            }
        }
    }

    private func inputBinding(generation: UInt64) -> Binding<String> {
        Binding(
            get: { preview ?? input },
            set: {
                guard generation == model.editGeneration else { return }
                preview = nil
                input = $0
            }
        )
    }

    func sliderValue(generation: UInt64) -> Binding<Double> {
        Binding(
            get: { model.gameSpeed },
            set: { value in
                guard generation == model.editGeneration, model.desiredUnavailableReason == nil else { return }
                preview = nil
                model.setGameSpeed(value)
                input = model.gameSpeedEditorText
            }
        )
    }
}
