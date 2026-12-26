import SwiftUI

/// The page of a game whose workbench its pack declares, built from the same
/// components as every other page.
struct TrainerPackView: View {
    let model: TrainerPackModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        @Bindable var sheets = model
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            ForEach(model.workbench.sections) { TrainerPackSection(model: model, section: $0) }
        }
        .sheet(isPresented: $sheets.shortcutSettingsPresented) { TrainerPackShortcutSettings(model: model) }
        .sheet(isPresented: $sheets.management.profilesPresented) {
            TrainerPackProfiles(model: model, help: model.workbench.management?.profiles?.help ?? "")
        }
        .sheet(isPresented: $sheets.management.diagnosticsPresented) {
            TrainerPackDiagnostics(model: model, help: model.workbench.management?.diagnostics?.help ?? "")
        }
        .trainerDismissOnPageHidden([$sheets.shortcutSettingsPresented, $sheets.management.profilesPresented,
                                     $sheets.management.diagnosticsPresented])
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
                    if let speed = rows.first, speed.kind == .speed {
                        // This row draws its own card.
                        TrainerPackSpeedRow(model: model, row: speed)
                    } else {
                        VStack(spacing: 1) {
                            ForEach(rows) { TrainerPackRow(model: model, row: $0) }
                        }
                        .trainerShortcutBadgeLane(rows.map { model.shortcutText($0.id) })
                        .trainerGroupedRows()
                    }
                case .acquisition(let row): TrainerPackAcquisition(model: model, row: row)
                case .resourceEditor(let editor): TrainerPackResourceEditor(model: model, editor: editor).trainerPanel()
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
        let generations = Dictionary(uniqueKeysWithValues: metrics.map { ($0.id, model.controlGeneration($0.id)) })
        TrainerMetricGrid { ForEach(metrics, content: card) }
            .trainerObservedDrafts($drafts, observed: observed, releasingLostFocus: $focused)
            .onChange(of: generations) { previous, next in
                for (id, generation) in next where previous[id] != generation {
                    drafts[id] = observed[id] ?? ""
                    if focused == id { focused = nil }
                }
            }
    }

    private func card(_ metric: GamePackWorkbench.Metric) -> some View {
        let reason = model.unavailableReason(metric).map { localization.string($0) }
        let generation = model.controlGeneration(metric.id)
        return card(metric, generation: generation, editable: metric.edit != nil && reason == nil)
            .environment(\.trainerDraftGeneration, generation)
            .environment(\.trainerUnavailableFieldHelp, reason)
    }

    @ViewBuilder
    private func card(_ metric: GamePackWorkbench.Metric, generation: UInt64, editable: Bool) -> some View {
        let control = model.state?.controls[metric.id], observed = model.reading(metric) != nil
        let title = localization.string(metric.title), icon = TrainerSemanticIcon.declared(metric.icon)
        let tint = metric.tint.flatMap(TrainerMetricTint.init(rawValue:)).map(theme.metricTint) ?? theme.accent
        let draft = observed ? $drafts.binding(metric.id, default: text(metric)) : .constant("")
        let commit = { commit($0, metric, generation: generation) }
        switch metric.style {
        case .vital:
            TrainerVitalMetricCard(
                title: title, icon: icon, tint: tint, current: draft,
                maximum: .constant(control?.maximum?.numberText ?? ""),
                focus: $focused, currentField: metric.id, onCurrentCommit: commit, maximumField: metric.id + ".maximum",
                editable: editable, maximumEditable: false, feature: feature(metric), currentObserved: observed
            )
        case .percent:
            if case .percent(let percent)? = metric.edit?.bounds {
                let help = metric.help.map { localization.string($0) }
                TrainerCheatMultiplierCard(
                    definition: .init(id: "trainer.metric." + metric.id, kind: .value, label: .key(metric.title), icon: icon,
                                      action: .init(command: "")),
                    tint: tint, text: draft, focus: $focused, focusValue: metric.id, field: percent.field, editable: editable,
                    placeholder: observed ? percent.reset.map(percent.field.editable) ?? "—" : "—",
                    fieldHelp: help, onCommit: commit
                )
                .help(help ?? "")
            }
        case .count:
            if let capacity = control?.capacity {
                TrainerStatMetricCard(
                    title: title, icon: icon, tint: tint, text: draft, focus: $focused, focusValue: metric.id,
                    unit: .capacity(capacity), supported: true, available: observed, editable: editable,
                    feature: feature(metric), observed: observed, onCommit: commit
                )
            } else {
                TrainerCounterMetricCard(
                    title: title, icon: icon, tint: tint, text: draft, focus: $focused, focusValue: metric.id, detail: nil,
                    feature: feature(metric), onCommit: commit, editable: editable, observed: observed
                )
            }
        }
    }

    private func feature(_ metric: GamePackWorkbench.Metric) -> TrainerMetricFeatureLock? {
        guard let row = metric.feature.flatMap({ id in model.workbench.toggles.first { $0.id == id } }) else { return nil }
        let generation = model.controlGeneration(row.id)
        return TrainerMetricFeatureLock(
            title: localization.string(row.title), state: model.togglePresentation(row),
            help: row.help.map { localization.string($0) } ?? "",
            accessibilityIdentifier: "trainer.lock.\(row.id)"
        ) { model.toggle(row, generation: generation) }
    }

    private func text(_ metric: GamePackWorkbench.Metric) -> String {
        guard case .percent(let percent)? = metric.edit?.bounds else { return model.readingText(metric) ?? "" }
        return model.reading(metric).flatMap(percent.field.reading)?.text ?? ""
    }

    private func commit(_ input: TrainerTextField.Completion, _ metric: GamePackWorkbench.Metric, generation: UInt64) -> String {
        guard !input.changed || generation == model.controlGeneration(metric.id), let edit = metric.edit else {
            return text(metric)
        }
        return input.finished(showing: text(metric), localization: localization, parse: {
            switch edit.bounds {
            case .count(let count): try count.parse($0, capacity: model.state?.controls[metric.id]?.capacity)
            case .percent(let percent): try percent.parse($0)
            }
        }) { model.set(metric, to: $0, generation: generation) }
    }
}

extension TrainerTextField.Completion {
    /// Send a changed number and show the reading again: only a new report from
    /// the Worker changes it. What cannot be sent stays in the field with the reason.
    @MainActor
    func finished(showing reading: String, localization: TrainerLocalizationStore,
                  parse: (String) throws -> Double, send: (Double) -> Void) -> String {
        guard changed else { return text }
        do { send(try parse(text)) } catch {
            let reason = (error as? TrainerPackRejection)?.reason ?? TrainerTextToken(key: "host.percent.invalid")
            return rejected(message: localization.string(reason))
        }
        return reading
    }
}

extension TrainerSemanticIcon {
    /// A pack is validated before it loads, so its icon names are known.
    static func declared(_ name: String) -> TrainerSemanticIcon { TrainerSemanticIcon(rawValue: name) ?? .question }
}
