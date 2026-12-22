import SwiftUI
import TrainerCore

struct DaveTheDiverCommonSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let section = DaveTheDiverGameModule.common
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            DaveCommonQuickGroup(model: model, definitions: DaveTheDiverCheats.commonToggles)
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

private struct DaveCommonQuickGroup: View {
    let model: DaveTheDiverModel
    let definitions: [TrainerCheatDefinition]
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focused: DaveValue?
    @State private var drafts = TrainerObservedDrafts<DaveValue>()

    private static let multiplierKeys: [DaveValue] = [.moneyMultiplier, .itemMultiplier]

    var body: some View {
        let badgeIDs = definitions.map(\.id) + Self.multiplierKeys.map(\.rawValue)
        VStack(spacing: 1) {
            ForEach(definitions) { feature in
                DaveToggleRow(model: model, feature: feature)
            }
            ForEach(Self.multiplierKeys, id: \.self) { key in
                multiplierRow(key)
            }
        }
        .trainerShortcutBadgeLane(badgeIDs.map { model.shortcutText($0) })
        .trainerGroupedRows()
        .trainerObservedDrafts($drafts, observed: readings, focused: focused)
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .trainerResetDrafts($drafts, focus: $focused, on: model.editGeneration, to: readings)
    }

    private var readings: [DaveValue: String] {
        Dictionary(uniqueKeysWithValues: Self.multiplierKeys.map { ($0, model.multiplierDisplayText($0)) })
    }

    private func multiplierRow(_ key: DaveValue) -> some View {
        let definition = key.definition
        let field = DaveWorkbenchPercent.field(key, active: model.active)!
        let issue = model.valueReason(key)
        let armable = model.connected && model.unavailableReason(.setValue) == nil && !model.readOnly.contains(key)
        let interactive = issue == nil || armable
        let enabled = model.multiplierEnabled(key)
        let observedActive = (model.values[key] ?? 1.0) > 1.0
        let canActivate = model.values[key] != nil && issue == nil
        let presentation = TrainerFeaturePresentation(
            enabled: enabled,
            supported: true,
            connected: model.connected,
            active: model.connected && observedActive,
            dormant: enabled && !observedActive,
            activationPending: false,
            canActivate: canActivate,
            canEditDesired: interactive,
            unavailableReason: interactive ? nil : issue
        )
        let state = presentation.trainerControlState(using: theme, localization: localization)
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
        let preset = model.rememberedMultipliers[key] ?? 2.0
        return TrainerCheatMultiplierRow(
            definition: toggleDefinition,
            valueDefinition: definition,
            field: boundField,
            preset: preset,
            state: state,
            text: $drafts.binding(key, default: model.multiplierDisplayText(key)),
            onCommit: { completion in
                if let parsed = try? field.parse(completion.text), parsed >= 1.0 {
                    if parsed > 1.0 {
                        model.rememberedMultipliers[key] = parsed
                    }
                    if model.valueReason(key) != nil && armable {
                        if parsed > 1.0 { model.toggleMultiplier(key) }
                        return field.editable(parsed > 1.0 ? parsed : (model.rememberedMultipliers[key] ?? 2.0))
                    }
                }
                let result = model.finishEdit(key, generation: generation, input: completion, localization: localization)
                if let value = try? field.parse(result), value > 1.0 {
                    model.rememberedMultipliers[key] = value
                }
                return enabled ? result : field.editable(model.rememberedMultipliers[key] ?? 2.0)
            },
            onEditingChanged: TrainerTextField.editingTracker($focused, equals: key),
            shortcutText: model.shortcutText(key.rawValue)
        ) {
            guard generation == model.editGeneration, interactive else { return }
            model.toggleMultiplier(key)
        }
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
            readback: model.gameSpeedReadback,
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

struct DaveTheDiverSlice3Section: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    private static let densityDefinition = TrainerCheatDefinition(
        id: "fishFarmIgnoreDensity",
        kind: .toggle,
        label: .key("daveTheDiver.slice3.fishFarmIgnoreDensity"),
        help: .key("daveTheDiver.slice3.fishFarmIgnoreDensity.help"),
        icon: .fish,
        action: .init(command: DaveTheDiverCommand.slice3Action.rawValue)
    )

    private static let waterAllDefinition = TrainerCheatDefinition(
        id: "farmWaterAll",
        kind: .oneShot,
        label: .key("daveTheDiver.slice3.farmWaterAll"),
        help: .key("daveTheDiver.slice3.farmWaterAll.help"),
        icon: .sprout,
        action: .init(command: DaveTheDiverCommand.slice3Action.rawValue)
    )

    private static let instantRipeDefinition = TrainerCheatDefinition(
        id: "farmInstantRipe",
        kind: .oneShot,
        label: .key("daveTheDiver.slice3.farmInstantRipe"),
        help: .key("daveTheDiver.slice3.farmInstantRipe.help"),
        icon: .sprout,
        action: .init(command: DaveTheDiverCommand.slice3Action.rawValue)
    )

    private static let breedHatchDefinition = TrainerCheatDefinition(
        id: "fishFarmBreedHatch",
        kind: .oneShot,
        label: .key("daveTheDiver.slice3.fishFarmBreedHatch"),
        help: .key("daveTheDiver.slice3.fishFarmBreedHatch.help"),
        icon: .fish,
        action: .init(command: DaveTheDiverCommand.slice3Action.rawValue)
    )

    var body: some View {
        let section = DaveTheDiverGameModule.slice3
        let issue = model.slice3UnavailableReason
        let enabled = issue == nil
        let densityState = TrainerFeatureControlState(
            isOn: model.fishFarmIgnoreDensityEnabled,
            isInteractive: enabled,
            canEditValue: enabled,
            opacity: enabled ? 1.0 : 0.45,
            indicatorColor: model.fishFarmIgnoreDensityEnabled ? theme.accent : theme.inactive,
            helpText: enabled
                ? localization.string("daveTheDiver.slice3.fishFarmIgnoreDensity.help")
                : (issue.map { localization.string($0) } ?? ""),
            isWarning: false
        )
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                TrainerCheatToggleRow(
                    definition: Self.densityDefinition,
                    state: densityState,
                    shortcutText: nil
                ) {
                    guard enabled else { return }
                    model.setFishFarmIgnoreDensity(!model.fishFarmIgnoreDensityEnabled)
                }
                .accessibilityIdentifier("daveTheDiver.slice3.fishFarmIgnoreDensity")
            }
            .trainerGroupedRows()

            VStack(spacing: 1) {
                actionRow(Self.waterAllDefinition, enabled: enabled, issue: issue) {
                    model.runSlice3Action("farm_water_all")
                }
                actionRow(Self.instantRipeDefinition, enabled: enabled, issue: issue, badge: model.lastRipenedCount.map(String.init)) {
                    model.runSlice3Action("farm_instant_ripe")
                }
                actionRow(Self.breedHatchDefinition, enabled: enabled, issue: issue) {
                    model.runSlice3Action("fishfarm_breed_hatch")
                }
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private func actionRow(
        _ definition: TrainerCheatDefinition,
        enabled: Bool,
        issue: TrainerTextToken?,
        badge: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let titleKey = definition.label.rawKey
        let title = definition.label.resolve(using: localization)
        let help = enabled
            ? localization.string(titleKey + ".help")
            : (issue.map { localization.string($0) } ?? "")
        let buttonTitle = badge.map { "\(localization.string(titleKey + ".action")) (\($0))" }
            ?? localization.string(titleKey + ".action")
        return TrainerCheatOneShotRow(
            definition: definition,
            tint: enabled ? theme.accent : theme.inactive
        ) {
            TrainerShortcutBadgeSlot(text: nil)
        } actionButton: {
            TrainerSecondaryActionButton(
                title: buttonTitle,
                enabled: enabled,
                helpText: help,
                accessibilityLabel: title,
                action: action
            )
            .accessibilityIdentifier(titleKey)
        }
    }
}
