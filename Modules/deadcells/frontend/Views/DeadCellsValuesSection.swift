import SwiftUI
import TrainerCore

/// Values: Health, Cells, Gold and Health Flask always show; the Scroll of
/// Power stats, Curse, Malaise, Ammo, Scroll Fragments, Time in this level,
/// Active Boss Cells (read-only) and the multipliers sit under Expand. The module
/// cannot reach the game, so every card stays mounted, shows "—" and cannot be
/// edited or locked. Each field explains why on hover, with the same reason as
/// its search result.
struct DeadCellsValuesSection: View {
    private enum Field: Hashable {
        case healthCurrent, healthMax
        case value(String)
    }

    @Bindable var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focusedField: Field?

    var body: some View {
        let section = DeadCellsWorkbenchSection.values
        TrainerSection(title: text(section.titleKey), icon: section.icon) {
            TrainerDisclosureButton(
                isExpanded: $model.numericControlsExpanded,
                expandTitle: text("deadcells.section.expand"),
                collapseTitle: text("deadcells.section.collapse")
            )
            .accessibilityIdentifier("deadcells.numericDisclosure")
        } content: {
            VStack(spacing: 0) {
                TrainerMetricGrid { primaryValues }
                TrainerDisclosure(isExpanded: model.numericControlsExpanded) {
                    TrainerMetricGrid { expandedValues }.padding(.top, 12)
                }
            }
        }
        .trainerSectionTarget(section.id)
    }

    @ViewBuilder
    private var primaryValues: some View {
        let planned = DeadCellsPlannedFunctions.self
        TrainerVitalMetricCard(
            title: text(planned.health.titleKey),
            icon: planned.health.icon,
            tint: theme.metricTint(.vitality),
            current: .constant(""),
            maximum: .constant(""),
            focus: $focusedField,
            currentField: .healthCurrent,
            maximumField: .healthMax,
            locked: false,
            editable: false,
            maximumFieldEnabled: false,
            lockEditable: false,
            currentObserved: false,
            maximumObserved: false,
            onLock: {}
        )
        .unavailable(planned.health, localization)
        amountCard(planned.cells, tint: theme.accent)
        amountCard(planned.gold, tint: theme.metricTint(.currency))
        amountCard(planned.flasks, tint: theme.metricTint(.recovery))
    }

    @ViewBuilder
    private var expandedValues: some View {
        let planned = DeadCellsPlannedFunctions.self
        statCard(planned.brutality, tint: theme.metricTint(.impact))
        statCard(planned.tactics, tint: theme.metricTint(.precision))
        statCard(planned.survival, tint: theme.metricTint(.resistance))
        counterCard(planned.curse, tint: theme.metricTint(.charge))
        counterCard(planned.malaise, tint: theme.metricTint(.duration))
        counterCard(planned.ammo, tint: theme.metricTint(.reach))
        counterCard(planned.scrollFragments, tint: theme.metricTint(.economy))
        counterCard(planned.levelTime, tint: theme.metricTint(.tempo))
        counterCard(planned.activeBossCells, tint: theme.metricTint(.stability))
        multiplierCard(planned.damageMultiplier, tint: theme.metricTint(.impact))
        multiplierCard(planned.cellsMultiplier, tint: theme.accent)
        multiplierCard(planned.goldMultiplier, tint: theme.metricTint(.currency))
        multiplierCard(planned.movementSpeed, tint: theme.metricTint(.mobility))
    }

    private func amountCard(_ function: DeadCellsPlannedFunction, tint: Color) -> some View {
        TrainerAmountMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: .constant(""),
            focus: $focusedField,
            focusValue: .value(function.id),
            locked: false,
            editable: false,
            lockEditable: false,
            observed: false,
            onLock: {}
        )
        .unavailable(function, localization)
    }

    private func statCard(_ function: DeadCellsPlannedFunction, tint: Color) -> some View {
        TrainerStatMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: .constant(""),
            focus: $focusedField,
            focusValue: .value(function.id),
            suffix: "",
            locked: false,
            supported: true,
            available: false,
            editable: false,
            lockEnabled: false,
            observed: false,
            onLock: {}
        )
        .unavailable(function, localization)
    }

    private func counterCard(_ function: DeadCellsPlannedFunction, tint: Color) -> some View {
        TrainerCounterMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: .constant(""),
            focus: $focusedField,
            focusValue: .value(function.id),
            detail: nil,
            editable: false,
            observed: false
        )
        .unavailable(function, localization)
    }

    private func multiplierCard(_ function: DeadCellsPlannedFunction, tint: Color) -> some View {
        TrainerMultiplierMetricCard(
            title: text(function.titleKey),
            icon: function.icon,
            tint: tint,
            text: .constant(""),
            focus: $focusedField,
            focusValue: .value(function.id),
            suffix: "×",
            editable: false
        )
        .unavailable(function, localization)
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }
}

private extension View {
    /// The hover reason a disabled field gives, the same as its search result.
    func unavailable(_ function: DeadCellsPlannedFunction, _ localization: TrainerLocalizationStore) -> some View {
        environment(\.trainerUnavailableFieldHelp, localization.string(function.reason))
    }
}
