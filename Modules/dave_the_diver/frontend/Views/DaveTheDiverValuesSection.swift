import SwiftUI
import TrainerCore

struct DaveTheDiverValuesSection: View {
    let model: DaveTheDiverModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focused: DaveValue?
    @State private var drafts = TrainerObservedDrafts<DaveValue>()

    var body: some View {
        let section = DaveTheDiverGameModule.values
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerDisclosureButton(
                isExpanded: Bindable(model).numericControlsExpanded,
                expandTitle: localization.string("daveTheDiver.section.expand"),
                collapseTitle: localization.string("daveTheDiver.section.collapse"))
                .accessibilityIdentifier("daveTheDiver.numericDisclosure")
        } content: {
            VStack(spacing: 0) {
                TrainerMetricGrid {
                    vital(.oxygenLevel, .oxygenCapacity, lock: .oxygen, tint: theme.metricTint(.vitality))
                    vital(.rounds, .magazine, lock: .ammo, tint: theme.metricTint(.charge))
                    metric(.swimSpeed, theme.metricTint(.mobility))
                    metric(.drones, theme.metricTint(.capacity))
                }
                TrainerDisclosure(isExpanded: model.numericControlsExpanded) {
                    TrainerMetricGrid {
                        metric(.traps, theme.metricTint(.precision))
                        metric(.depthBonus, theme.metricTint(.reach))
                        metric(.hitGrace, theme.metricTint(.protection))
                        metric(.breathTime, theme.metricTint(.duration))
                    }
                    .padding(.top, 12)
                }
            }
        }
        .trainerSectionTarget(section.id)
        .trainerObservedDrafts($drafts, observed: readings, focused: focused)
        .environment(\.trainerDraftGeneration, model.editGeneration)
        .trainerResetDrafts($drafts, focus: $focused, on: model.editGeneration, to: readings)
    }

    private var readings: [DaveValue: String] {
        Dictionary(uniqueKeysWithValues: DaveValue.allCases.map { ($0, model.observedText($0)) })
    }

    private func draft(_ key: DaveValue) -> Binding<String> {
        $drafts.binding(key, default: model.observedText(key))
    }

    private func completion(_ key: DaveValue) -> (TrainerTextField.Completion) -> String {
        let generation = model.editGeneration
        return { model.finishEdit(key, generation: generation, input: $0, localization: localization) }
    }

    private func vital(_ key: DaveValue, _ max: DaveValue, lock: DaveShortcut, tint: Color) -> some View {
        let toggle = DaveTheDiverCheats.catalog.definition(id: lock.rawValue)!
        let generation = model.editGeneration
        return TrainerVitalMetricCard(
            title: key.definition.label.resolve(using: localization), icon: key.icon, tint: tint,
            current: draft(key), maximum: draft(max), focus: $focused,
            currentField: key, onCurrentCommit: completion(key), onMaximumCommit: completion(max), maximumField: max,
            locked: model.active.contains(toggle.id), editable: model.valueReason(key) == nil,
            maximumFieldEnabled: model.valueReason(max) == nil, lockEditable: model.featureReason(toggle.id) == nil,
            toggleTitle: toggle.label.resolve(using: localization), currentObserved: model.values[key] != nil,
            maximumObserved: model.values[max] != nil,
            onLock: { if generation == model.editGeneration { model.toggle(toggle) } })
        .environment(\.trainerUnavailableFieldHelp, model.valueReason(key).map { localization.string($0) })
    }

    private func metric(_ key: DaveValue, _ tint: Color) -> some View {
        TrainerCounterMetricCard(
            title: key.definition.label.resolve(using: localization), icon: key.icon, tint: tint,
            text: draft(key), focus: $focused, focusValue: key, detail: nil, onCommit: completion(key),
            editable: model.valueReason(key) == nil, observed: model.values[key] != nil)
        .environment(\.trainerUnavailableFieldHelp, model.valueReason(key).map { localization.string($0) })
        .help(key.definition.help?.resolve(using: localization) ?? "")
    }
}
