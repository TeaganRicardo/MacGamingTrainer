import SwiftUI
import TrainerCore

struct DaveTheDiverCommonSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.common
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DaveToggleGroup(model: model, definitions: DaveTheDiverCheats.commonToggles)
            DaveGameSpeedRow(model: model)
        }
        .trainerSectionTarget(section.id)
    }
}

struct DaveTheDiverToggleSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    let section: TrainerWorkbenchSectionItem
    let toggles: [TrainerCheatDefinition]

    var body: some View {
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DaveToggleGroup(model: model, definitions: toggles)
        }
        .trainerSectionTarget(section.id)
    }
}

struct DaveToggleGroup: View {
    let model: DaveTheDiverModel
    let definitions: [TrainerCheatDefinition]

    var body: some View {
        VStack(spacing: 1) {
            ForEach(definitions) { feature in
                DaveToggleRow(model: model, feature: feature)
            }
        }
        .trainerShortcutBadgeLane(definitions.map { model.shortcutText($0.id) })
        .trainerGroupedRows()
    }
}

private struct DaveToggleRow: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel
    let feature: TrainerCheatDefinition

    var body: some View {
        let state = model.featurePresentation(feature)
        TrainerCheatToggleRow(
            definition: feature, state: state.trainerControlState(using: theme, localization: localization),
            shortcutText: model.shortcutText(feature.id)
        ) { model.toggle(feature) }
    }
}

private struct DaveGameSpeedRow: View {
    let model: DaveTheDiverModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let generation = model.editGeneration
        let slider = TrainerTimeWarpRow.slider(generation: generation, owner: { model.editGeneration },
            value: { model.desiredSpeed }, admitted: { model.valueReason(.gameSpeed) == nil },
            set: { model.setValue(.gameSpeed, $0) })
        TrainerTimeWarpRow(DaveValue.gameSpeed.definition, field: DaveWorkbenchPercent.gameSpeed,
            owner: { model.editGeneration }, slider: slider, issue: { model.valueReason(.gameSpeed) }, readback: model.gameSpeedReadback,
            decrease: model.shortcutText("decreaseGameSpeed"), increase: model.shortcutText("increaseGameSpeed"),
            commit: { model.finishEdit(.gameSpeed, generation: generation, input: $0, localization: localization) })
    }
}
