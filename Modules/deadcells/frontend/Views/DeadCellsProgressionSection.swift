import SwiftUI
import TrainerCore

/// Observed permanent progress for the native profile currently in use.
struct DeadCellsProgressionSection: View {
    private enum Field: Hashable {
        case value(String)
    }

    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focusedField: Field?

    var body: some View {
        let section = DeadCellsWorkbenchSection.progression
        let planned = DeadCellsPlannedFunctions.self
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerMetricGrid {
                ForEach(planned.progressionValues) { function in
                    if function.id == planned.forgeLevel.id {
                        metric("deadcells.metric.forgeInvestedPlus", field: "forgeInvestedPlus", icon: function.icon)
                        metric("deadcells.metric.forgeInvestedPlusPlus", field: "forgeInvestedPlusPlus", icon: function.icon)
                        metric("deadcells.metric.forgeInvestedS", field: "forgeInvestedS", icon: function.icon)
                    } else {
                        metric(function.titleKey, field: function.id, icon: function.icon)
                    }
                }
            }
            VStack(spacing: 1) {
                ForEach([planned.unlockBlueprint, planned.unlockRune, planned.unlockOutfit]) { function in
                    if function.id == planned.unlockRune.id, model.liveReady,
                       let rune = model.live?.vineRune, let label = rune.choice {
                        let reason = model.vineRuneUnavailable.map { localization.string($0) }
                        TrainerLabeledControlRow(
                            title: localization.string(function.titleKey), icon: function.icon,
                            tint: reason == nil ? theme.accent : theme.inactive, emphasized: false,
                            helpText: reason ?? ""
                        ) {
                            Text(label.names?[localization.language.rawValue] ?? label.title)
                            TrainerSecondaryActionButton(
                                title: localization.string("deadcells.feature.unlockRune.action"),
                                enabled: reason == nil, helpText: reason,
                                accessibilityLabel: localization.string(function.titleKey)
                            ) {
                                model.grantLiveVineRune()
                            }
                        }
                    } else {
                    DeadCellsPlannedActionRow(model: model, function: function) {
                        DeadCellsPlannedPicker(labelKey: function.titleKey, identifier: "\(function.id).choice",
                                               role: .rowAction, reason: localization.string(function.reason))
                    }
                    }
                }
                DeadCellsPlannedActionRow(model: model, function: planned.collectorProgress)
            }
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private func metric(_ titleKey: String, field: String, icon: String) -> some View {
        let observed = model.liveValue(field).flatMap(Int.init(exactly:))
        return TrainerCounterMetricCard(
            title: localization.string(titleKey), icon: icon, tint: theme.accent,
            text: .constant(observed.map(String.init) ?? ""),
            focus: $focusedField, focusValue: .value(field), detail: nil,
            editable: false, observed: observed != nil
        )
        .environment(\.trainerUnavailableFieldHelp,
                     observed == nil ? localization.string(model.liveValueUnavailableReason) : "")
    }
}
