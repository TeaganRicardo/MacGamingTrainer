import SwiftUI
import TrainerCore

struct HadesValuesSection: View {
    let model: HadesModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    private enum EditField: Hashable {
        case value(HadesHeroValue), feature(HadesFeature)
    }

    @State private var focusedField: EditField?
    @State private var drafts = TrainerObservedDrafts<EditField>()

    private static let heroValues: [HadesHeroValue] = [.health, .maxHealth, .money, .rerolls, .godGauge]
    private static let multipliers = HadesFeature.allCases.filter {
        !$0.isToggle && $0 != .gameSpeed && $0 != .moneyMultiplier && $0 != .resourceMultiplier
    }

    private func text(_ key: String) -> String { localization.string(key) }

    var body: some View {
        TrainerSection(
            title: text(HadesWorkbenchSection.values.titleKey),
            icon: HadesWorkbenchSection.values.icon
        ) {
            TrainerDisclosureButton(isExpanded: Bindable(model.values).numericControlsExpanded,
                expandTitle: text("hades.section.expand"), collapseTitle: text("hades.section.collapse"))
                .accessibilityIdentifier("hades.numericDisclosure")
        } content: {
            let observesHero = model.connected && model.heroReady
            VStack(spacing: 0) {
                TrainerMetricGrid {
                    TrainerVitalMetricCard(
                        title: text("hades.health"), icon: HadesCheatCatalog.definition(id: "health")!.icon, tint: .pink,
                        current: draft(.value(.health)), maximum: draft(.value(.maxHealth)),
                        focus: $focusedField, currentField: .value(.health),
                        onCurrentCommit: model.workbenchCompletion(.value(.health), localization: localization),
                        onMaximumCommit: model.workbenchCompletion(.value(.maxHealth), localization: localization),
                        maximumField: .value(.maxHealth),
                        locked: observesHero && model.values.healthLocked, editable: canEdit(.health),
                        maximumFieldEnabled: canEdit(.maxHealth), lockEditable: model.canMutate,
                        currentObserved: isObserved(.health), maximumObserved: isObserved(.maxHealth),
                        onLock: { model.lockHealth(!model.values.healthLocked) }
                    )
                    .trainerValueReadback(model.values.source(for: [.health, .maxHealth], ready: observesHero))
                    .environment(\.trainerLockAwaitingEffect, !observesHero && model.values.healthLocked)
                    TrainerAmountMetricCard(
                        title: text("hades.money"), icon: HadesCheatCatalog.definition(id: "money")!.icon, tint: .yellow,
                        text: draft(.value(.money)), focus: $focusedField, focusValue: .value(.money),
                        locked: observesHero && model.values.moneyLocked, editable: canEdit(.money),
                        lockEnabled: !model.settings.isEnabled(.infiniteMoney) || (observesHero && model.values.moneyLocked),
                        lockEditable: model.canMutate, observed: isObserved(.money),
                        onLock: { model.lockMoney(!model.values.moneyLocked) },
                        onCommit: model.workbenchCompletion(.value(.money), localization: localization)
                    )
                    .trainerValueReadback(model.values.source(for: [.money], ready: observesHero))
                    .environment(\.trainerLockAwaitingEffect, !observesHero && model.values.moneyLocked)
                    TrainerAmountMetricCard(
                        title: text("hades.rerolls"), icon: HadesCheatCatalog.definition(id: "rerolls")!.icon, tint: theme.accent,
                        text: draft(.value(.rerolls)), focus: $focusedField, focusValue: .value(.rerolls),
                        locked: observesHero && model.values.rerollsLocked, editable: canEdit(.rerolls),
                        lockEnabled: !model.settings.isEnabled(.infiniteRerolls) || (observesHero && model.values.rerollsLocked),
                        lockEditable: model.canMutate, observed: isObserved(.rerolls),
                        onLock: { model.lockRerolls(!model.values.rerollsLocked) },
                        onCommit: model.workbenchCompletion(.value(.rerolls), localization: localization)
                    )
                    .trainerValueReadback(model.values.source(for: [.rerolls], ready: observesHero))
                    .environment(\.trainerLockAwaitingEffect, !observesHero && model.values.rerollsLocked)
                    let gaugeFeature = HadesFeature.fullGodGauge
                    TrainerCounterMetricCard(
                        title: text("hades.godGauge"), icon: HadesCheatCatalog.definition(id: "godGauge")!.icon, tint: theme.accent,
                        text: draft(.value(.godGauge)), focus: $focusedField, focusValue: .value(.godGauge),
                        detail: nil,
                        feature: TrainerMetricFeatureLock(
                            title: text(gaugeFeature.key),
                            state: model.featurePresentation(gaugeFeature),
                            help: text(gaugeFeature.helpKey)
                        ) {
                            model.setFeature(gaugeFeature, value: !model.settings.isEnabled(gaugeFeature))
                        },
                        onCommit: model.workbenchCompletion(.value(.godGauge), localization: localization),
                        editable: canEdit(.godGauge), observed: isObserved(.godGauge)
                    )
                    .trainerValueReadback(model.values.source(for: [.godGauge], ready: observesHero))
                }
                .environment(\.trainerDraftGeneration, runtimeDraftGeneration)
                .environment(\.trainerUnavailableFieldHelp, model.liveEditUnavailableReason.map { localization.string($0) })
                TrainerDisclosure(isExpanded: model.values.numericControlsExpanded) {
                    TrainerMetricGrid {
                        ForEach(Self.multipliers) { feature in
                            featureCard(feature)
                                .help(feature.cheatDefinition.help?.resolve(using: localization) ?? "")
                                .environment(\.trainerUnavailableFieldHelp,
                                    model.intentUnavailableReason.map { localization.string($0) })
                        }
                    }
                    .trainerValueReadback(.setting)
                    .environment(\.trainerDraftGeneration, model.profileDraftGeneration)
                    .padding(.top, 12)
                }
            }
        }
        .trainerSectionTarget(HadesWorkbenchSection.values.id)
        .trainerObservedDrafts($drafts, observed: observedRuntimeDrafts, focused: validRuntimeFocus)
        .trainerObservedDrafts($drafts, observed: observedFeatureDrafts, focused: focusedField)
        .trainerResetDrafts($drafts, focus: $focusedField, on: model.runtimeOwnerGeneration, to: observedRuntimeDrafts) {
            if case .feature = $0 { return true }
            return false
        }
        .trainerResetDrafts(
            $drafts, focus: $focusedField, on: model.profileDraftGeneration,
            to: observedRuntimeDrafts.merging(observedFeatureDrafts) { _, feature in feature }
        )
    }

    @ViewBuilder
    private func featureCard(_ feature: HadesFeature) -> some View {
        let definition = feature.cheatDefinition
        let edit = EditField.feature(feature)
        if feature == .dashBonus {
            TrainerCounterMetricCard(
                title: definition.label.resolve(using: localization), icon: definition.icon, tint: theme.accent,
                text: draft(edit), focus: $focusedField, focusValue: edit, detail: nil,
                onCommit: model.workbenchCompletion(.feature(feature), localization: localization), editable: model.canEditIntent
            )
        } else {
            TrainerCheatMultiplierCard(
                definition: definition,
                text: draft(edit), focus: $focusedField, focusValue: edit,
                field: HadesWorkbenchPercent.fields[feature.rawValue]!, editable: model.canEditIntent,
                reset: model.workbenchMultiplierReset(feature, editing: focusedField != nil, localization: localization),
                onCommit: model.workbenchCompletion(.feature(feature), localization: localization)
            )
        }
    }

    private func currentReading(_ field: HadesHeroValue) -> Double? {
        model.values.editorValue(field, ready: model.connected && model.heroReady)
    }

    private func isObserved(_ field: HadesHeroValue) -> Bool {
        currentReading(field) != nil
    }

    private func canEdit(_ field: HadesHeroValue) -> Bool {
        model.canMutate && isObserved(field)
    }

    private var validRuntimeFocus: EditField? {
        guard model.connected && model.heroReady, let focusedField,
              case let .value(value) = focusedField, isObserved(value) else { return nil }
        return focusedField
    }

    private var observedRuntimeDrafts: [EditField: String] {
        Dictionary(uniqueKeysWithValues: Self.heroValues.map { value in
            (.value(value), currentReading(value).map(HadesModel.displayText) ?? "")
        })
    }

    private var observedFeatureDrafts: [EditField: String] {
        Dictionary(uniqueKeysWithValues: Self.multipliers.map { feature in
            let value = model.settings.number(feature)
            return (.feature(feature), feature == .dashBonus
                ? HadesModel.displayText(value)
                : HadesWorkbenchPercent.fields[feature.rawValue]!.editable(value))
        })
    }

    private var runtimeDraftGeneration: UInt64 {
        model.runtimeOwnerGeneration &+ model.profileDraftGeneration
    }

    private func draft(_ field: EditField) -> Binding<String> {
        $drafts.binding(field)
    }
}
