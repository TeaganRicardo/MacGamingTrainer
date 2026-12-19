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
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel
    let definitions: [TrainerCheatDefinition]

    var body: some View {
        let generation = model.editGeneration
        VStack(spacing: 1) {
            ForEach(definitions) { feature in
                let issue = model.featureReason(feature.id)
                let enabled = model.active.contains(feature.id)
                let presentation = TrainerFeaturePresentation(
                    enabled: enabled, supported: true, connected: model.connected, active: enabled,
                    dormant: false, activationPending: false, canActivate: issue == nil,
                    canEditDesired: issue == nil, unavailableReason: issue
                )
                TrainerCheatToggleRow(
                    definition: feature,
                    state: presentation.trainerControlState(using: theme, localization: localization),
                    shortcutText: model.shortcutText(feature.id)
                ) {
                    if generation == model.editGeneration { model.toggle(feature) }
                }
            }
        }
        .trainerShortcutBadgeLane(definitions.map { model.shortcutText($0.id) })
        .trainerGroupedRows()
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
        let speed = model.values[.gameSpeed] ?? 1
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
