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

struct DaveTheDiverRestaurantSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.restaurant
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DaveToggleGroup(model: model, definitions: DaveTheDiverCheats.restaurantToggles)
        }
        .trainerSectionTarget(section.id)
    }
}

private struct DaveToggleGroup: View {
    let model: DaveTheDiverModel
    let definitions: [TrainerCheatDefinition]

    var body: some View {
        VStack(spacing: 1) {
            ForEach(definitions) { feature in
                if let control = model.switches[feature.id] {
                    DaveToggleRow(model: model, feature: feature, control: control)
                }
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
    let control: DaveSwitch

    var body: some View {
        let state = control.presentation(connected: model.connected, issue: model.featureReason(feature.id))
        TrainerCheatToggleRow(
            definition: feature, state: state.trainerControlState(using: theme, localization: localization),
            shortcutText: model.shortcutText(feature.id)
        ) { model.toggle(feature) }
    }
}

private struct DaveGameSpeedRow: View {
    let model: DaveTheDiverModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var editing = false
    @State private var input = "1"
    @State private var preview: String?

    var body: some View {
        let feature = DaveValue.gameSpeed.definition
        let generation = model.editGeneration
        let title = feature.label.resolve(using: localization)
        let help = feature.help?.resolve(using: localization) ?? ""
        let speed = model.desiredSpeed
        let enabled = model.valueReason(.gameSpeed) == nil
        TrainerTimeWarpRow(
            title: title, icon: feature.icon, helpText: help,
            input: Binding(get: { preview ?? input }, set: { preview = nil; input = $0 }),
            sliderValue: Binding(get: { speed }, set: { value in
                guard generation == model.editGeneration else { return }
                preview = nil
                model.setValue(.gameSpeed, value)
            }),
            accessibilityLabel: title, accessibilityHint: help, enabled: enabled, emphasized: enabled,
            decreaseShortcut: model.shortcutText("decreaseGameSpeed"),
            increaseShortcut: model.shortcutText("increaseGameSpeed"),
            onEditingChanged: { editing = $0 },
            onCommit: { model.finishEdit(.gameSpeed, generation: generation, input: $0, localization: localization) },
            onPreviewValue: { value in
                guard generation == model.editGeneration else { return }
                preview = value.map { DaveTheDiverModel.numberText($0) }
                if value == nil && !editing { input = DaveTheDiverModel.numberText(speed) }
            })
        .environment(\.trainerDraftGeneration, generation)
        .onChange(of: generation) { _, _ in
            editing = false
            preview = nil
            input = DaveTheDiverModel.numberText(speed)
        }
        .onChange(of: speed, initial: true) { _, value in
            if !editing && preview == nil { input = DaveTheDiverModel.numberText(value) }
        }
    }
}
