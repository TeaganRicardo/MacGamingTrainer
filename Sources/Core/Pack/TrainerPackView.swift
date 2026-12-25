import SwiftUI

/// The page of a game whose workbench its pack declares, built from the same
/// components as every other page.
struct TrainerPackView: View {
    let model: TrainerPackModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            ForEach(model.workbench.sections) { TrainerPackSection(model: model, section: $0) }
        }
    }
}

private struct TrainerPackSection: View {
    let model: TrainerPackModel
    let section: GamePackWorkbench.Section
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerManagementGroups) private var managementGroups

    private var expanded: Binding<Bool> {
        Binding(get: { model.expandedSections.contains(section.id) }, set: {
            if $0 { model.expandedSections.insert(section.id) } else { model.expandedSections.remove(section.id) }
        })
    }

    var body: some View {
        TrainerSection(title: localization.string(section.title), icon: .declared(section.icon)) {
            if section.isExpandable { TrainerDisclosureButton(isExpanded: expanded) }
        } content: {
            ForEach(section.groups.indices, id: \.self) { index in
                switch section.groups[index] {
                case .metrics(let metrics, let collapsed):
                    if collapsed {
                        TrainerDisclosure(isExpanded: expanded.wrappedValue) { TrainerPackMetrics(model: model, metrics: metrics) }
                    } else {
                        TrainerPackMetrics(model: model, metrics: metrics)
                    }
                case .rows(let rows):
                    VStack(spacing: 1) {
                        ForEach(rows) { TrainerPackRow(model: model, row: $0) }
                    }
                    .trainerGroupedRows()
                case .management:
                    TrainerManagementGroups(groups: managementGroups).trainerPanel()
                }
            }
        }
        .trainerSectionTarget(section.id)
    }
}

private struct TrainerPackMetrics: View {
    let model: TrainerPackModel
    let metrics: [GamePackWorkbench.Metric]
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focused: String?
    @State private var drafts = TrainerObservedDrafts<String>()

    var body: some View {
        let observed = Dictionary(uniqueKeysWithValues: metrics.map { ($0.id, text($0)) })
        TrainerMetricGrid { ForEach(metrics, content: card) }
            .trainerObservedDrafts($drafts, observed: observed, releasingLostFocus: $focused)
            .environment(\.trainerDraftGeneration, model.generation)
            .trainerResetDrafts($drafts, focus: $focused, on: model.generation, to: observed)
    }

    private func card(_ metric: GamePackWorkbench.Metric) -> some View {
        let reason = model.unavailableReason(metric.id, metric.edit?.action)
        let generation = model.generation
        return TrainerCounterMetricCard(
            title: localization.string(metric.title),
            icon: .declared(metric.icon),
            tint: metric.tint.flatMap(TrainerMetricTint.init(rawValue:)).map(theme.metricTint) ?? theme.accent,
            text: $drafts.binding(metric.id, default: text(metric)),
            focus: $focused,
            focusValue: metric.id,
            detail: nil,
            feature: feature(metric),
            onCommit: { commit($0, metric, generation: generation) },
            editable: metric.edit != nil && reason == nil && model.reading(metric) != nil,
            observed: model.reading(metric) != nil
        )
        .environment(\.trainerUnavailableFieldHelp, reason.map { localization.string($0) })
    }

    private func feature(_ metric: GamePackWorkbench.Metric) -> TrainerMetricFeatureLock? {
        guard let row = metric.feature.flatMap({ id in model.workbench.toggles.first { $0.id == id } }) else { return nil }
        return TrainerMetricFeatureLock(
            title: localization.string(row.title), state: model.togglePresentation(row),
            help: row.help.map { localization.string($0) } ?? "",
            accessibilityIdentifier: "trainer.lock.\(row.id)"
        ) { model.toggle(row) }
    }

    private func text(_ metric: GamePackWorkbench.Metric) -> String {
        guard let value = model.reading(metric) else { return "" }
        return value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)
            .precision(.fractionLength(0 ... 2)))
    }

    /// Only a new report from the Worker changes the shown value.
    private func commit(_ input: TrainerTextField.Completion, _ metric: GamePackWorkbench.Metric, generation: UInt64) -> String {
        guard input.changed else { return input.text }
        guard generation == model.generation, let count = metric.edit?.count else { return text(metric) }
        let bounds = count.minimum ... count.maximum
        guard let value = TrainerCountField.number(input.text, bounds: bounds, whole: count.whole) else {
            return input.rejected(message: localization.string(TrainerCountField.rejection(bounds, whole: count.whole)))
        }
        model.set(metric, to: value)
        return text(metric)
    }
}

private struct TrainerPackRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let title = localization.string(row.title)
        let help = row.help.map { localization.string($0) } ?? ""
        switch row.kind {
        case .toggle:
            TrainerFeatureToggleRow(
                title: title, icon: .declared(row.icon),
                state: model.togglePresentation(row).trainerControlState(using: theme, localization: localization),
                helpText: help, shortcutText: nil, toggleID: row.id
            ) { model.toggle(row) }
        case .action(let button):
            let reason = model.unavailableReason(row.id, row.action)
            let hint = reason.map { localization.string($0) } ?? help
            let generation = model.generation
            TrainerLabeledControlRow(title: title, icon: .declared(row.icon),
                                     tint: reason == nil ? theme.accent : theme.inactive,
                                     emphasized: false, helpText: hint) {
                TrainerSecondaryActionButton(title: localization.string(button), enabled: reason == nil, helpText: hint) {
                    if generation == model.generation { model.perform(row) }
                }
                .accessibilityIdentifier("trainer.action.\(row.id)")
            }
        }
    }
}

extension TrainerSemanticIcon {
    /// A pack is validated before it loads, so its icon names are known.
    static func declared(_ name: String) -> TrainerSemanticIcon { TrainerSemanticIcon(rawValue: name) ?? .question }
}
