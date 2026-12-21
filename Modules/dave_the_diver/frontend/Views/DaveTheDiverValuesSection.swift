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
                    vital(.oxygenLevel, .oxygenCapacity, toggle: .oxygen, tint: theme.metricTint(.vitality))
                    vital(.rounds, .magazine, toggle: .ammo, tint: theme.metricTint(.charge))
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
                        metric(.wasabi, theme.metricTint(.recovery), toggle: .infiniteWasabi)
                        metric(.stamina, theme.metricTint(.energy), toggle: .infiniteStamina)
                        metric(.drones, theme.metricTint(.capacity), toggle: .infiniteDrones)
                        metric(.traps, theme.metricTint(.precision), toggle: .infiniteTraps)
                        metric(.battery, theme.metricTint(.energy), toggle: .infiniteBattery)
                        metric(.itemCount, theme.metricTint(.capacity), toggle: .infiniteItems)
                        metric(.damageMultiplier, theme.metricTint(.impact))
                        metric(.swimSpeed, theme.metricTint(.mobility))
                        metric(.depthBonus, theme.metricTint(.reach))
                        metric(.hitGrace, theme.metricTint(.protection))
                        metric(.breathTime, theme.metricTint(.duration))
                        metric(.lootPrice, theme.metricTint(.economy))
                        metric(.cargoPrice, theme.metricTint(.economy))
                    }
                    .padding(.top, 12)
                }
            }
        }
        .trainerSectionTarget(section.id)
        .onChange(of: readings, initial: true) { _, next in
            var activeFocus = focused
            if let current = activeFocus, next[current] == nil || next[current] == "" {
                self.focused = nil
                activeFocus = nil
            }
            drafts.observe(next, focused: activeFocus)
        }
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

    private func featureControl(_ action: DaveShortcut) -> TrainerMetricFeatureLock {
        let toggle = DaveTheDiverCheats.catalog.definition(id: action.rawValue)!
        let generation = model.editGeneration
        let state = model.featurePresentation(toggle)
        return TrainerMetricFeatureLock(title: toggle.label.resolve(using: localization), state: state,
                                          help: toggle.help?.resolve(using: localization) ?? "") {
            guard generation == model.editGeneration else { return }
            model.toggle(toggle)
        }
    }

    private func vital(_ key: DaveValue, _ max: DaveValue, toggle action: DaveShortcut, tint: Color) -> some View {
        return TrainerVitalMetricCard(
            title: key.definition.label.resolve(using: localization), icon: key.icon, tint: tint,
            current: draft(key), maximum: draft(max), focus: $focused,
            currentField: key, onCurrentCommit: completion(key), onMaximumCommit: completion(max), maximumField: max,
            editable: model.valueReason(key) == nil, maximumFieldEnabled: model.valueReason(max) == nil,
            feature: featureControl(action),
            currentObserved: model.values[key] != nil, maximumObserved: model.values[max] != nil)
        .trainerValueReadback(.sample)
        .environment(\.trainerUnavailableFieldHelp, model.valueReason(key).map { localization.string($0) })
    }

    private func metric(_ key: DaveValue, _ tint: Color, toggle action: DaveShortcut? = nil) -> some View {
        let generation = model.editGeneration
        let title = key.definition.label.resolve(using: localization)
        let issue = model.valueReason(key)
        let observed = model.values[key] != nil
        let enabled = model.unavailableReason(.setLock) == nil
        let onLock = {
            guard generation == model.editGeneration else { return }
            model.toggleLock(key)
        }
        return Group {
            if let field = DaveWorkbenchPercent.field(key, active: model.active) {
                TrainerStatMetricCard(
                    title: title, icon: key.icon, tint: tint,
                    text: observed ? draft(key) : .constant(""), focus: $focused, focusValue: key, unit: .percent(field),
                    accessibilityIdentifier: key.definition.label.rawKey,
                    accessibilityLabel: localization.string("host.percent.accessibility", arguments: [title]),
                    locked: model.locked.contains(key), supported: true, available: observed, editable: issue == nil,
                    lockEnabled: enabled, feature: action.map(featureControl), observed: observed,
                    onLock: action == nil ? onLock : nil, onCommit: completion(key))
            } else if let action {
                TrainerCounterMetricCard(
                    title: title, icon: key.icon, tint: tint, text: draft(key), focus: $focused, focusValue: key,
                    detail: nil, feature: featureControl(action), onCommit: completion(key),
                    editable: issue == nil, observed: observed)
            } else {
                TrainerAmountMetricCard(
                    title: title, icon: key.icon, tint: tint,
                    text: draft(key), focus: $focused, focusValue: key, locked: model.locked.contains(key),
                    editable: issue == nil, lockEnabled: enabled, observed: observed,
                    onLock: onLock, onCommit: completion(key))
            }
        }
        .environment(\.trainerUnavailableFieldHelp, issue.map { localization.string($0) })
        .trainerValueReadback(key.readback)
        .help(key.definition.help?.resolve(using: localization) ?? "")
    }
}

private extension DaveValue {
    // These snapshots report coefficients, not final damage, velocity or prices.
    // damageMultiplier reports the trainer's own recorded damage.rate (or 1), not an in-game attack buff coefficient.
    var readback: TrainerValueReadback {
        if self == .damageMultiplier { return .setting }
        return isCoefficient ? .coefficient : .sample
    }
}
