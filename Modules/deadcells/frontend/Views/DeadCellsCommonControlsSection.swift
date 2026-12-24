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

    var body: some View {
        TrainerTimeWarpRow(DeadCellsCheats.gameSpeed, field: .wholeGameSpeed, mapping: .wholeGameSpeed,
            owner: { model.editGeneration }, slider: sliderValue(generation: model.editGeneration),
            text: { model.gameSpeedEditorText }, issue: { model.desiredUnavailableReason },
            preserveDraft: model.canKeepLiveDraft,
            readback: model.gameSpeedEditorText.isEmpty ? .unavailable
                : model.numericObservationDelayed ? .previous : (model.liveReady ? .coefficient : .setting),
            decrease: model.shortcutText(.decreaseGameSpeed), increase: model.shortcutText(.increaseGameSpeed),
            commit: { model.gameSpeedCompletion($0, localization: localization) })
    }

    func sliderValue(generation: UInt64) -> Binding<Double> {
        TrainerTimeWarpRow.slider(generation: generation, owner: { model.editGeneration }, value: { model.gameSpeed },
            admitted: { model.desiredUnavailableReason == nil }, set: { model.setGameSpeed($0) })
    }
}
