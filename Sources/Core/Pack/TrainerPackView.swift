import AppKit
import Combine
import SwiftUI

/// The page of a game whose workbench its pack declares, built from the same
/// components as every other page.
struct TrainerPackView: View {
    let model: TrainerPackModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            ForEach(model.workbench.sections) { TrainerPackSection(model: model, section: $0) }
        }
        .trainerLocalizedFields(localization)
        .modifier(TrainerPackPresentations(model: model))
    }
}

/// The page's sheets and questions. Opening one does not touch the page itself.
private struct TrainerPackPresentations: ViewModifier {
    let model: TrainerPackModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerGamePageVisibility) private var pageVisibility
    @Environment(\.trainerSectionScroll) private var sectionScroll
    private var shortcutCapture: TrainerShortcutCaptureController { model.inlineShortcutCapture }

    private func beginCapture(_ id: String) {
        let current = { [weak model = model, weak pageVisibility = pageVisibility] in
            guard let model else { return false }
            return pageVisibility?.isVisible != false && !model.shortcutSettingsPresented && model.canAssignShortcut(id)
        }
        guard current(), let window = sectionScroll?.workbenchWindow else { return }
        shortcutCapture.begin(actionID: id, in: window, visibility: pageVisibility?.$isVisible.eraseToAnyPublisher(),
                              whileCurrent: { [weak sectionScroll = sectionScroll, weak window] in
            current() && window != nil && sectionScroll?.workbenchWindow === window
        }, onAssign: { [weak model = model] action, chord in
            model?.setShortcut(action, chord: chord) ?? .rejected(messageKey: "host.hotkeys.captureUnavailable")
        })
    }

    func body(content: Content) -> some View {
        @Bindable var sheets = model
        @Bindable var management = model.management
        let confirming = management.confirming
        let question = confirming.map { localization.string($0.entry.title) } ?? ""
        content
        .environment(\.trainerShortcutBadgeEditing, TrainerShortcutBadgeEditing(
            capture: shortcutCapture, canEdit: model.canAssignShortcut, begin: beginCapture))
        .onReceive(shortcutCapture.$issue) { issue in
            guard let issue else { return }
            model.services.feedback.present(issue.text { actionID in
                model.shortcuts.entries.first { $0.action.rawValue == actionID }.map { localization.string($0.title) } ?? actionID
            }, tone: .warning)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in shortcutCapture.cancel() }
        .onChange(of: sheets.shortcutSettingsPresented) { _, visible in if visible { shortcutCapture.cancel() } }
        .onDisappear { shortcutCapture.cancel() }
        .sheet(isPresented: $sheets.shortcutSettingsPresented) { TrainerPackShortcutSettings(model: model) }
        .sheet(isPresented: $management.profilesPresented) {
            TrainerPackProfiles(model: model, help: model.workbench.management?.profiles?.help ?? "")
        }
        .sheet(isPresented: $management.diagnosticsPresented) {
            TrainerPackDiagnostics(model: model, help: model.workbench.management?.diagnostics?.help ?? "")
        }
        // Both buttons resolve their own question. SwiftUI can dismiss the alert before the action runs.
        .alert(question, isPresented: .constant(confirming != nil), presenting: confirming) { asked in
            Button(question) { model.answerMaintenance(asked.id, approved: true) }
            Button(localization.string("host.cancel"), role: .cancel) { model.answerMaintenance(asked.id, approved: false) }
        } message: { asked in
            Text(asked.entry.confirm.map { localization.string($0) } ?? "")
        }
        .trainerDismissOnPageHidden([$sheets.shortcutSettingsPresented, $management.profilesPresented,
                                     $management.diagnosticsPresented]) {
            model.cancelMaintenance()
            model.cancelActionQuestion()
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

    /// Collapsed cards directly below visible ones.
    private func hiddenMetrics(after index: Int) -> (metrics: [GamePackWorkbench.Metric], columns: Int)? {
        guard index + 1 < section.groups.count, case .metrics(_, false, _) = section.groups[index],
              case .metrics(let hidden, true, let columns) = section.groups[index + 1] else { return nil }
        return (hidden, columns)
    }

    var body: some View {
        // These stacks align their immediate children by their bounds. Pin
        // the same guides here so a changed reading does not make SwiftUI
        // look through every control on the page for an explicit alignment.
        TrainerSection(title: localization.string(section.title), icon: .declared(section.icon)) {
            if section.isExpandable { TrainerDisclosureButton(isExpanded: expanded) }
        } content: {
            ForEach(section.groups.indices, id: \.self) { index in
                switch section.groups[index] {
                case .metrics(let metrics, let collapsed, let columns):
                    if let hidden = hiddenMetrics(after: index) {
                        TrainerPackContinuedMetrics(model: model, visible: metrics, columns: columns, hidden: hidden.metrics,
                                                    hiddenColumns: hidden.columns, isExpanded: expanded.wrappedValue)
                    } else if collapsed {
                        if index == 0 || hiddenMetrics(after: index - 1) == nil {
                            TrainerDisclosure(isExpanded: expanded.wrappedValue) {
                                TrainerPackMetrics(model: model, metrics: metrics, columns: columns)
                            }
                        }
                    } else {
                        TrainerPackMetrics(model: model, metrics: metrics, columns: columns)
                    }
                case .rows(let rows):
                    if let speed = rows.first, speed.kind == .speed {
                        // This row draws its own card.
                        TrainerTimeWarpRow(model: model, row: speed).trainerControlTarget(speed.id)
                    } else {
                        VStack(spacing: 1) {
                            ForEach(rows) { TrainerPackRow(model: model, row: $0).trainerControlTarget($0.id) }
                                .alignmentGuide(HorizontalAlignment.center) { $0.width / 2 }
                        }
                        .trainerShortcutBadgeLane(rows.map { model.shortcutText($0.pairedAction?.id ?? $0.id) })
                        .trainerGroupedRows()
                    }
                case .acquisition(let row): TrainerPackAcquisition(model: model, row: row).trainerControlTarget(row.id)
                case .resourceEditor(let editor): TrainerPackResourceEditor(model: model, editor: editor).trainerPanel().trainerControlTarget(editor.id)
                case .editor(let editor): TrainerPackChoiceEditor(model: model, editor: editor).trainerControlTarget(editor.id)
                case .management:
                    TrainerManagementGroups(groups: managementGroups).trainerPanel()
                }
            }
            .alignmentGuide(.leading) { _ in 0 }
        }
        .trainerSectionTarget(section.id)
        .alignmentGuide(.leading) { _ in 0 }
    }
}

private struct TrainerPackMetrics: View {
    let model: TrainerPackModel
    let metrics: [GamePackWorkbench.Metric]
    let columns: Int
    var neighbor: TrainerMetricGrid.Neighbor?
    @Environment(\.trainerWorkbenchCompact) private var compact

    var body: some View {
        TrainerMetricGrid(columns: columns, minimumCardWidth: compact ? TrainerMetricCardSize.compactMinimum : 0,
                          neighbor: neighbor) {
            ForEach(metrics) { TrainerPackMetric(model: model, metric: $0).trainerControlTarget($0.id) }
        }
    }
}

/// The visible cards and the ones their section expands, which read as one
/// grid: the first expanded card follows the last visible one.
private struct TrainerPackContinuedMetrics: View {
    let model: TrainerPackModel
    let visible: [GamePackWorkbench.Metric]
    let columns: Int
    let hidden: [GamePackWorkbench.Metric]
    let hiddenColumns: Int
    let isExpanded: Bool
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        TrainerContinuedMetricLayout(spacing: theme.sectionSpacing) {
            TrainerPackMetrics(model: model, metrics: visible, columns: columns, neighbor: .after(columns: hiddenColumns))
                .zIndex(1)
            TrainerDisclosure(isExpanded: isExpanded, forwardsHeightProposal: true) {
                TrainerPackMetrics(model: model, metrics: hidden, columns: hiddenColumns,
                                   neighbor: .before(columns: columns, cards: visible.count))
            }
        }
    }
}

/// Keep a vital and its optional maximum together. Other cards neither
/// observe their readings nor share the native editor's draft or focus.
private struct TrainerPackMetric: View {
    let model: TrainerPackModel
    let metric: GamePackWorkbench.Metric
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var focused: String?
    @State private var drafts = TrainerObservedDrafts<String>()

    var body: some View {
        var observed = [metric.id: text(metric)]
        if let maximum = metric.maximumEdit { observed[maximum.id] = maximumText(maximum.id) }
        let generations = observed.keys.reduce(into: [String: UInt64]()) { $0[$1] = model.controlGeneration($1) }
        return card(metric)
            .trainerObservedDrafts($drafts, observed: observed, releasingLostFocus: $focused,
                                   usesReadingDefaults: true, canEditEmpty: { id in
                if id == metric.id { return model.metricEditIssue(metric) == nil }
                guard let maximum = metric.maximumEdit, id == maximum.id else { return false }
                return model.maximumIssue(maximum) == nil
            })
            .onChange(of: generations) { previous, next in
                for (id, generation) in next where previous[id] != generation {
                    drafts[id] = observed[id] ?? ""
                    if focused == id { focused = nil }
                }
            }
    }

    private func card(_ metric: GamePackWorkbench.Metric) -> some View {
        let reason = model.unavailableReason(metric).map { localization.string($0) }
        let editIssue = model.metricEditIssue(metric).map { localization.string($0) }
        let generation = model.controlGeneration(metric.id)
        let detail: String? = {
            guard let relative = metric.relative, case .percent(let percent)? = metric.edit?.bounds else { return nil }
            let value = model.reportedControl(metric.id)?.readback?.value
            let measured = value.flatMap(percent.field.readingText).map { $0 + "%" } ?? "—"
            return localization.string(relative.measurement, arguments: [measured])
        }()
        let labelHelp = [localization.string(metric.title), reason ?? detail ?? metric.help.map { localization.string($0) }]
            .compactMap { $0 }.joined(separator: "\n")
        return card(metric, generation: generation, editable: metric.edit != nil && editIssue == nil, detail: detail,
                    labelHelp: labelHelp)
            .environment(\.trainerDraftGeneration, generation)
            .environment(\.trainerUnavailableFieldHelp, editIssue ?? reason)
    }

    @ViewBuilder
    private func card(_ metric: GamePackWorkbench.Metric, generation: UInt64, editable: Bool, detail: String?, labelHelp: String) -> some View {
        let control = model.reportedControl(metric.id), observed = model.reading(metric) != nil
        let title = localization.string(metric.title), icon = TrainerSemanticIcon.declared(metric.icon)
        let tint = metric.tint.flatMap(TrainerMetricTint.init(rawValue:)).map(theme.metricTint) ?? theme.accent
        let draft = $drafts.binding(metric.id, default: text(metric))
        let cardAccessory = accessory(metric)
        let lockedDetail: String? = if case .feature = cardAccessory, metric.style == .count {
            control?.detail.map { localization.string($0.token) }
        } else { nil }
        let commit = { commit($0, metric, generation: generation) }
        let resetTarget = model.pendingMetricTarget(metric.id) ?? model.newestNumeric(metric.id)?.number
        let resetAction: TrainerMetricResetAction? = {
            guard let label = metric.resetTitle, case .percent(let percent)? = metric.edit?.bounds, let reset = percent.reset else { return nil }
            return TrainerMetricResetAction(label: localization.string(label, arguments: [title]),
                enabled: editable && focused != metric.id && resetTarget != reset) {
                    model.set(metric, to: reset, generation: generation)
                }
        }()
        switch metric.style {
        case .vital:
            let maxEdit = metric.maximumEdit
            let maxID = maxEdit?.id ?? metric.id + ".maximum"
            let maxGeneration = model.controlGeneration(maxID)
            let maxIssue = maxEdit.flatMap(model.maximumIssue)
            let maxText = maxEdit.map { maximumText($0.id) }
            TrainerVitalMetricCard(
                title: title, icon: icon, tint: tint, labelHelp: labelHelp, current: draft,
                maximum: maxEdit == nil ? .constant(control?.maximum?.readingText ?? "") : $drafts.binding(maxID, default: maxText ?? ""),
                focus: $focused, currentField: metric.id, onCurrentCommit: commit,
                onMaximumCommit: { input in
                    guard let maxEdit, model.controlGeneration(maxID) == maxGeneration else { return maximumText(maxID) }
                    let report = model.reportedControl(maxID)
                    return input.finished(showing: maximumText(maxID), localization: localization, parse: {
                        try maxEdit.count.parse($0, capacity: report?.capacity, floor: report?.minimum, ceiling: report?.ceiling)
                    }) { model.set(maxEdit, to: $0, title: metric.title, generation: maxGeneration) }
                }, maximumField: maxID,
                editable: editable, maximumEditable: maxEdit != nil, maximumFieldEnabled: maxIssue == nil,
                maximumGeneration: maxEdit == nil ? nil : maxGeneration, maximumIssue: maxIssue.map { localization.string($0) },
                accessory: cardAccessory
            )
        case .percent:
            if case .percent(let percent)? = metric.edit?.bounds {
                let help = metric.help.map { localization.string($0) }
                TrainerStatMetricCard(
                    title: title, icon: icon, tint: tint, labelHelp: labelHelp, text: draft, focus: $focused, focusValue: metric.id,
                    unit: .percent(percent.field), accessibilityIdentifier: "trainer.metric." + metric.id,
                    supported: true, available: true, editable: editable,
                    placeholder: observed ? percent.reset.map(percent.field.editable) ?? "—" : "—",
                    fieldHelp: help, accessory: cardAccessory, resetAction: resetAction, onCommit: commit
                )
            }
        case .stat, .clock:
            let unit: TrainerStatMetricUnit = {
                if case .percent(let percent)? = metric.edit?.bounds { return .percent(percent.field) }
                switch metric.unit {
                case .seconds: return .seconds
                case .perSecond: return .perSecond
                case .count, nil: return control?.capacity.map(TrainerStatMetricUnit.capacity) ?? .count
                }
            }()
            let stat = TrainerStatMetricCard(
                title: title, icon: icon, tint: tint, labelHelp: labelHelp, text: draft, focus: $focused, focusValue: metric.id,
                unit: unit, accessibilityIdentifier: "trainer.metric." + metric.id, supported: true, available: observed,
                editable: editable, accessory: cardAccessory, resetAction: resetAction, onCommit: commit
            )
            if let relative = metric.relative, let detail, case .percent(let percent)? = metric.edit?.bounds, let reset = percent.reset {
                let clearGeneration = model.controlGeneration(relative.clear.id)
                stat.contextMenu {
                    Text(detail)
                    Divider()
                    Button(localization.string(relative.resetTitle)) {
                        model.set(metric, to: reset, generation: generation)
                    }.disabled(!editable || focused == metric.id || resetTarget == reset)
                    Button(localization.string(relative.clearTitle)) {
                        model.clear(relative, title: metric.title, generation: clearGeneration)
                    }.disabled(model.clearIssue(relative) != nil)
                }
            } else {
                stat
            }
        case .count:
            if let capacity = control?.capacity {
                TrainerStatMetricCard(
                    title: title, icon: icon, tint: tint, labelHelp: labelHelp, text: draft, focus: $focused, focusValue: metric.id,
                    unit: .capacity(capacity), supported: true, available: observed, editable: editable,
                    accessory: cardAccessory, onCommit: commit
                )
            } else {
                TrainerCounterMetricCard(
                    title: title, icon: icon, tint: tint, labelHelp: labelHelp, text: draft, focus: $focused, focusValue: metric.id,
                    accessory: cardAccessory, detail: lockedDetail, onCommit: commit, editable: editable
                )
            }
        }
    }

    private func accessory(_ metric: GamePackWorkbench.Metric) -> TrainerMetricAccessory {
        if let featureLock = feature(metric) {
            return .feature(featureLock)
        }
        let detail = metric.style == .count ? model.reportedControl(metric.id)?.detail.map { localization.string($0.token) } : nil
        return .readOnly(detail: detail)
    }

    private func feature(_ metric: GamePackWorkbench.Metric) -> TrainerMetricFeatureLock? {
        guard model.reportedControl(metric.id)?.lockVisible != false else { return nil }
        let metricGeneration = model.controlGeneration(metric.id)
        if let lock = metric.lock {
            let generation = model.controlGeneration(lock.id)
            return TrainerMetricFeatureLock(title: localization.string(metric.title), state: model.lockPresentation(lock),
                                           help: localization.localized("host.lock.currentValue"), accessibilityIdentifier: "trainer.lock." + lock.id) {
                guard model.controlGeneration(metric.id) == metricGeneration, model.reportedControl(metric.id)?.lockVisible != false else { return }
                model.toggle(lock, title: metric.title, generation: generation)
            }
        }
        guard let row = metric.feature.flatMap({ id in model.declaredRows.first { $0.kind == .toggle && $0.id == id } }) else { return nil }
        let generation = model.controlGeneration(row.id)
        return TrainerMetricFeatureLock(
            title: localization.string(row.title), state: model.togglePresentation(row),
            help: row.help.map { localization.string($0) } ?? "",
            accessibilityIdentifier: "trainer.lock.\(row.id)"
        ) {
            guard model.controlGeneration(metric.id) == metricGeneration, model.reportedControl(metric.id)?.lockVisible != false else { return }
            model.toggle(row, generation: generation)
        }
    }

    private func maximumText(_ id: String) -> String {
        if let pending = model.pendingMetricTarget(id) { return BackendValue(number: pending).numberText ?? "" }
        return model.reading(id)?.numberText ?? ""
    }

    private func text(_ metric: GamePackWorkbench.Metric) -> String {
        if metric.style == .clock, let seconds = model.pendingMetricTarget(metric.id) ?? model.number(metric.id),
           seconds.isFinite, abs(seconds) <= 999_999 {
            let whole = Int(seconds.rounded(.down)), magnitude = abs(whole)
            return String(format: "%@%02d:%02d", whole < 0 ? "-" : "", magnitude / 60, magnitude % 60)
        }
        if case .percent(let percent)? = metric.edit?.bounds {
            if let staged = model.pendingMetricTarget(metric.id) {
                return percent.field.editable(staged)
            }
            if let live = model.reading(metric) {
                return percent.field.reading(live)?.text ?? ""
            }
            return ""
        }
        if let staged = model.pendingMetricTarget(metric.id) {
            return BackendValue(number: staged).numberText ?? ""
        }
        return model.reading(metric)?.numberText ?? ""
    }

    private func commit(_ input: TrainerTextField.Completion, _ metric: GamePackWorkbench.Metric, generation: UInt64) -> String {
        guard !input.changed || generation == model.controlGeneration(metric.id), let edit = metric.edit else {
            return text(metric)
        }
        let limits = model.metricDraftLimits(metric)
        return input.finished(showing: text(metric), localization: localization, parse: {
            switch edit.bounds {
            case .count(let count):
                if metric.style == .clock {
                    guard let seconds = TrainerCountField.seconds($0, maximum: Int(count.maximum)),
                          count.accepts(Double(seconds), capacity: limits.capacity, floor: limits.floor, ceiling: limits.ceiling) else {
                        throw TrainerPackRejection(reason: TrainerCountField.secondsRejection(maximum: Int(count.maximum)))
                    }
                    return Double(seconds)
                }
                return try count.parse($0, capacity: limits.capacity, floor: limits.floor, ceiling: limits.ceiling)
            case .percent(let percent): return try percent.parse($0, floor: limits.floor)
            }
        }) { model.set(metric, to: $0, generation: generation) }
    }
}

extension TrainerTextField.Completion {
    /// Send a changed number and show the reading again: only a new report from
    /// the Worker changes it. What cannot be sent stays in the field with the reason.
    @MainActor
    func finished(showing reading: @autoclosure () -> String, localization: TrainerLocalizationStore,
                  restoringOnRejection: Bool = false,
                  parse: (String) throws -> Double, send: (Double) -> Void) -> String {
        guard changed else { return text }
        do { send(try parse(text)) } catch {
            let reason = (error as? TrainerPackRejection)?.reason ?? TrainerTextToken(key: "host.percent.invalid")
            return rejected(reason, localization: localization, restoring: restoringOnRejection ? reading() : nil)
        }
        return reading()
    }
}
