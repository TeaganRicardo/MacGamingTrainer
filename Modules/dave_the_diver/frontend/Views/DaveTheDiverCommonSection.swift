import SwiftUI
import TrainerCore

struct DaveTheDiverCommonSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.common
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DaveToggleGroup(model: model, definitions: DaveTheDiverCheats.commonToggles)
            DaveMultiplierGroup(model: model)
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

private struct DaveMultiplierGroup: View {
    let model: DaveTheDiverModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focused: DaveValue?
    @State private var drafts = TrainerObservedDrafts<DaveValue>()
    @State private var rememberedRates: [DaveValue: Double] = [
        .moneyMultiplier: 2.0,
        .itemMultiplier: 2.0
    ]

    private static let keys: [DaveValue] = [.moneyMultiplier, .itemMultiplier]

    var body: some View {
        VStack(spacing: 1) {
            ForEach(Self.keys, id: \.self) { key in
                row(key)
            }
        }
        .trainerGroupedRows()
        .trainerObservedDrafts($drafts, observed: readings, focused: focused)
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .trainerResetDrafts($drafts, focus: $focused, on: model.editGeneration, to: readings)
    }

    private var readings: [DaveValue: String] {
        Dictionary(uniqueKeysWithValues: Self.keys.map { ($0, model.observedText($0)) })
    }

    private func row(_ key: DaveValue) -> some View {
        let definition = key.definition
        let field = DaveWorkbenchPercent.field(key, active: model.active)!
        let issue = model.valueReason(key)
        let current = model.values[key] ?? 1.0
        let enabled = issue == nil && current > 1.0
        let state = TrainerFeatureControlState(
            isOn: enabled,
            isInteractive: issue == nil,
            canEditValue: issue == nil,
            opacity: issue == nil ? 1.0 : 0.45,
            indicatorColor: enabled ? theme.accent : theme.inactive,
            helpText: issue.map { localization.string($0) } ?? (definition.help?.resolve(using: localization) ?? ""),
            isWarning: false
        )
        let generation = model.editGeneration
        let toggleID = "\(definition.id)Toggle"
        let toggleDefinition = TrainerCheatDefinition(
            id: toggleID,
            kind: .toggle,
            label: definition.label,
            help: definition.help,
            icon: definition.icon,
            action: definition.action
        )
        let boundField = TrainerPercentField(
            field.meaning,
            encodedAs: field.unit,
            basis: field.basis,
            percent: field.bounds,
            step: field.step,
            reset: field.reset,
            binding: .init(valueID: definition.id, toggleID: toggleID)
        )
        return TrainerCheatMultiplierRow(
            definition: toggleDefinition,
            valueDefinition: definition,
            field: boundField,
            preset: rememberedRates[key] ?? 2.0,
            state: state,
            text: $drafts.binding(key, default: model.observedText(key)),
            onCommit: { completion in
                let result = model.finishEdit(key, generation: generation, input: completion, localization: localization)
                if let value = try? field.parse(result), value > 1.0 {
                    rememberedRates[key] = value
                }
                return result
            },
            onEditingChanged: TrainerTextField.editingTracker($focused, equals: key),
            shortcutText: nil
        ) {
            guard generation == model.editGeneration, model.valueReason(key) == nil else { return }
            if current > 1.0 {
                rememberedRates[key] = current
                model.setValue(key, 1.0)
            } else {
                model.setValue(key, max(2.0, rememberedRates[key] ?? 2.0))
            }
        }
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
