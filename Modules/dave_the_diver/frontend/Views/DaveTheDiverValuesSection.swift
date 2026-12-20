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
                    metric(.carryCapacity, theme.metricTint(.capacity))
                    metric(.gold, theme.metricTint(.currency))
                }
                TrainerDisclosure(isExpanded: model.numericControlsExpanded) {
                    TrainerMetricGrid {
                        metric(.bei, theme.metricTint(.currency))
                        metric(.chefFlame, theme.metricTint(.impact))
                        metric(.followers, theme.metricTint(.chance))
                        metric(.research, theme.metricTint(.precision))
                        metric(.trust, theme.metricTint(.reach))
                        metric(.likes, theme.metricTint(.chance))
                        metric(.tips, theme.metricTint(.currency))
                        metric(.otherSales, theme.metricTint(.economy))
                        metric(.serving, theme.metricTint(.mobility))
                        metric(.charm, theme.metricTint(.chance))
                        amount(.wasabi, lock: .infiniteWasabi, tint: theme.metricTint(.recovery))
                        amount(.stamina, lock: .infiniteStamina, tint: theme.metricTint(.energy))
                        amount(.drones, lock: .infiniteDrones, tint: theme.metricTint(.capacity))
                        amount(.traps, lock: .infiniteTraps, tint: theme.metricTint(.precision))
                        amount(.battery, lock: .infiniteBattery, tint: theme.metricTint(.energy))
                        amount(.itemCount, lock: .infiniteItems, tint: theme.metricTint(.capacity))
                        multiplier(.damageMultiplier, theme.metricTint(.impact))
                        multiplier(.swimSpeed, theme.metricTint(.mobility))
                        metric(.depthBonus, theme.metricTint(.reach))
                        metric(.hitGrace, theme.metricTint(.protection))
                        multiplier(.breathTime, theme.metricTint(.duration))
                        multiplier(.lootPrice, theme.metricTint(.economy))
                        multiplier(.cargoPrice, theme.metricTint(.economy))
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
            locked: model.switches[toggle.id]?.active == true, editable: model.valueReason(key) == nil,
            maximumFieldEnabled: model.valueReason(max) == nil, lockEditable: model.values[key] != nil && model.featureReason(toggle.id) == nil,
            currentObserved: model.values[key] != nil,
            maximumObserved: model.values[max] != nil,
            onLock: { if generation == model.editGeneration { model.toggle(toggle) } })
        .environment(\.trainerUnavailableFieldHelp, model.valueReason(key).map { localization.string($0) })
    }

    private func amount(_ key: DaveValue, lock: DaveShortcut, tint: Color) -> some View {
        let toggle = DaveTheDiverCheats.catalog.definition(id: lock.rawValue)!
        let generation = model.editGeneration
        let issue = model.valueReason(key)
        return TrainerAmountMetricCard(
            title: key.definition.label.resolve(using: localization), icon: key.icon, tint: tint,
            text: draft(key), focus: $focused, focusValue: key, locked: model.switches[toggle.id]?.active == true,
            editable: issue == nil, lockEditable: model.values[key] != nil && model.featureReason(toggle.id) == nil, observed: model.values[key] != nil,
            onLock: { if generation == model.editGeneration { model.toggle(toggle) } }, onCommit: completion(key))
        .environment(\.trainerUnavailableFieldHelp, issue.map { localization.string($0) })
        .help(key.definition.help?.resolve(using: localization) ?? "")
    }

    private func multiplier(_ key: DaveValue, _ tint: Color) -> some View {
        let issue = model.valueReason(key)
        let generation = model.editGeneration
        return TrainerStatMetricCard(
            title: key.definition.label.resolve(using: localization), icon: key.icon, tint: tint,
            text: model.values[key] == nil ? .constant("") : draft(key), focus: $focused, focusValue: key,
            suffix: "×", locked: model.locked.contains(key), supported: true,
            available: model.values[key] != nil, editable: issue == nil,
            lockEnabled: model.unavailableReason(.setLock) == nil, observed: model.values[key] != nil,
            onLock: { if generation == model.editGeneration { model.toggleLock(key) } }, onCommit: completion(key))
        .environment(\.trainerUnavailableFieldHelp, issue.map { localization.string($0) })
        .help(key.definition.help?.resolve(using: localization) ?? "")
    }

    private func metric(_ key: DaveValue, _ tint: Color) -> some View {
        let generation = model.editGeneration
        let issue = model.valueReason(key)
        return TrainerAmountMetricCard(
            title: key.definition.label.resolve(using: localization), icon: key.icon, tint: tint,
            text: draft(key), focus: $focused, focusValue: key, locked: model.locked.contains(key),
            editable: issue == nil, lockEditable: issue == nil && model.unavailableReason(.setLock) == nil,
            observed: model.values[key] != nil,
            onLock: { if generation == model.editGeneration { model.toggleLock(key) } }, onCommit: completion(key))
        .environment(\.trainerUnavailableFieldHelp, issue.map { localization.string($0) })
        .help(key.definition.help?.resolve(using: localization) ?? "")
    }
}
