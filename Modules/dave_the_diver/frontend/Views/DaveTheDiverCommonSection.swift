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

private struct DaveToggleGroup: View {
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
    @State private var editing = false
    @State private var input = DaveWorkbenchPercent.gameSpeed.editable(1)
    @State private var preview: String?

    var body: some View {
        let feature = DaveValue.gameSpeed.definition
        let generation = model.editGeneration
        let title = feature.label.resolve(using: localization)
        let help = feature.help?.resolve(using: localization) ?? ""
        let field = DaveWorkbenchPercent.gameSpeed
        let issue = model.valueReason(.gameSpeed)
        let enabled = issue == nil
        TrainerTimeWarpRow(
            title: title, icon: feature.icon, helpText: help,
            input: Binding(get: { preview ?? input }, set: {
                guard generation == model.editGeneration else { return }
                preview = nil
                input = $0
            }),
            sliderValue: Binding(get: { model.desiredSpeed }, set: { value in
                guard generation == model.editGeneration, model.valueReason(.gameSpeed) == nil else { return }
                preview = nil
                model.setValue(.gameSpeed, value)
            }),
            placeholder: field.editable(1),
            readback: .configured(reportedCoefficient: model.values[.gameSpeed].map(field.display)),
            accessibilityLabel: title, accessibilityHint: help, enabled: enabled, emphasized: enabled,
            decreaseShortcut: model.shortcutText("decreaseGameSpeed"),
            increaseShortcut: model.shortcutText("increaseGameSpeed"),
            onEditingChanged: {
                guard generation == model.editGeneration else { return }
                editing = $0
            },
            onCommit: { model.finishEdit(.gameSpeed, generation: generation, input: $0, localization: localization) },
            onPreviewValue: { value in
                guard generation == model.editGeneration else { return }
                preview = value.map(field.editable)
                if value == nil && !editing { input = field.editable(model.desiredSpeed) }
            })
        .id(generation)
        .environment(\.trainerUnavailableFieldHelp, issue.map { localization.string($0) })
        .environment(\.trainerDraftGeneration, generation)
        .onChange(of: generation) { _, _ in
            editing = false
            preview = nil
            input = field.editable(model.desiredSpeed)
        }
        .onChange(of: model.desiredSpeed, initial: true) { _, value in
            if !editing && preview == nil { input = field.editable(value) }
        }
    }
}
