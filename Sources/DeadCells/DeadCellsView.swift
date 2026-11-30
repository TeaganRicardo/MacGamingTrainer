import Foundation
import SwiftUI
import TrainerCore

struct DeadCellsTrainerView: View {
    @ObservedObject var model: DeadCellsTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerManagementGroups) private var managementGroups
    @State private var focusedField: DeadCellsRunField?
    @State private var drafts = TrainerObservedDrafts<DeadCellsRunField>()
    @State private var speedPreview: Double?

    private static let speedMapping = TrainerSliderMapping.anchoredLogarithmic(
        values: [0.25, 0.5, 1, 2, 3], step: 0.05, detents: [0.5, 1, 2]
    )

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            valuesSection.trainerSectionTarget(DeadCellsWorkbenchSection.values.id)
            commonSection.trainerSectionTarget(DeadCellsWorkbenchSection.common.id)
            TrainerSection(title: text(DeadCellsWorkbenchSection.mutations.titleKey),
                           icon: DeadCellsWorkbenchSection.mutations.icon) {
                DeadCellsMutationPanel(model: model)
            }
            .trainerSectionTarget(DeadCellsWorkbenchSection.mutations.id)
            TrainerSection(title: text(DeadCellsWorkbenchSection.equipment.titleKey),
                           icon: DeadCellsWorkbenchSection.equipment.icon) {
                DeadCellsEquipmentPanel(model: model)
                DeadCellsAffixPanel(model: model)
            }
            .trainerSectionTarget(DeadCellsWorkbenchSection.equipment.id)
            TrainerSection(title: text(DeadCellsWorkbenchSection.encounters.titleKey),
                           icon: DeadCellsWorkbenchSection.encounters.icon) {
                DeadCellsEncounterPanel(model: model)
            }
            .trainerSectionTarget(DeadCellsWorkbenchSection.encounters.id)
            TrainerSection(title: text(DeadCellsWorkbenchSection.management.titleKey),
                           icon: DeadCellsWorkbenchSection.management.icon) {
                TrainerManagementGroups(groups: managementGroups).trainerPanel()
            }
            .trainerSectionTarget(DeadCellsWorkbenchSection.management.id)
        }
        .trainerObservedDrafts($drafts, observed: observedDrafts, focused: focusedField)
        .onChange(of: model.targetScope) {
            focusedField = nil
            speedPreview = nil
            drafts.reset(to: observedDrafts)
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) { DeadCellsShortcutSettings(model: model) }
        .sheet(isPresented: $model.diagnosticsPresented) {
            TrainerDiagnosticsView(
                labels: .init(title: text("deadcells.diagnostics.title"), explanation: text("deadcells.diagnostics.explanation"),
                              refresh: text("host.refreshStatus"), export: text("deadcells.diagnostics.export")),
                checks: model.diagnostics.map { .init(check: $0, localization: localization) },
                busy: !model.hostActionsEnabled && model.backendReady, canRefresh: model.hostActionsEnabled,
                canExport: model.canExportDiagnostics,
                error: model.diagnosticIssue.map { localization.string($0) } ?? "",
                actions: .init(refresh: model.runDiagnostics, export: model.exportDiagnostics,
                               dismiss: { model.diagnosticsPresented = false })
            )
            .onAppear(perform: model.runDiagnostics)
        }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    model.shortcutSettingsPresented = false
                    model.diagnosticsPresented = false
                }
            }
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }

    private var observedDrafts: [DeadCellsRunField: String] {
        Dictionary(uniqueKeysWithValues: DeadCellsRunField.allCases.map { field in
            (field, displayValue(field))
        })
    }

    private func displayValue(_ field: DeadCellsRunField) -> String {
        guard let value = model.field(field)?.value else { return "" }
        if field == .gameTimeS, let seconds = Double(value.display), seconds.isFinite {
            return Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
        }
        if field == .gameSpeed, let number = Double(value.display), number.isFinite { return speedText(number) }
        if case .number(let number) = value { return String(format: "%g", number) }
        return value.display
    }

    private var valuesSection: some View {
        let section = DeadCellsWorkbenchSection.values
        return TrainerSection(title: text(section.titleKey), icon: section.icon) {
            TrainerDisclosureButton(isExpanded: $model.numericControlsExpanded,
                                    expandTitle: text("deadcells.section.expand"),
                                    collapseTitle: text("deadcells.section.collapse"))
                .accessibilityIdentifier("deadcells.numericDisclosure")
        } content: {
            VStack(spacing: 0) {
                TrainerMetricGrid {
                    let life = DeadCellsRunField.life
                    TrainerVitalMetricCard(
                        title: text("deadcells.field.health"), icon: life.icon, tint: life.tint,
                        current: $drafts.binding(.life), maximum: $drafts.binding(.maxLife),
                        focus: $focusedField, currentField: .life, onCurrentCommit: completing(.life),
                        maximumField: .maxLife, locked: model.enabled(.lifeLock), editable: model.canEdit(.life),
                        maximumEditable: false, onLock: { model.toggle(.lifeLock) }
                    )
                    .trainerSectionTarget("deadcells-control-life")
                    metric(.money)
                    metric(.cells)
                    metric(.gameTimeS)
                }
                TrainerDisclosure(isExpanded: model.numericControlsExpanded) {
                    TrainerMetricGrid {
                        ForEach(DeadCellsRunField.details) { field in
                            metric(field)
                        }
                    }
                    .padding(.top, theme.compactControlSpacing)
                }
            }
        }
    }

    private func metric(_ field: DeadCellsRunField) -> some View {
        TrainerCounterMetricCard(title: text(field.titleKey), icon: field.icon, tint: field.tint,
                                 text: $drafts.binding(field), focus: $focusedField, focusValue: field,
                                 detail: nil, onCommit: completing(field),
                                 editable: model.canEdit(field))
            .help(field == .heroInfection && model.live?.phase == .ready && model.field(field) == nil
                  ? text("deadcells.live.malaiseUnavailable") : "")
            .trainerSectionTarget("deadcells-control-\(field.rawValue)")
    }

    private func completing(_ key: DeadCellsRunField) -> (TrainerTextField.Completion) -> String {
        let scope = model.targetScope
        return { completion in
            let observed = model.field(key)
            let display = displayValue(key)
            guard completion.changed, let observed, scope == model.targetScope else { return display }
            guard let next = observed.parse(completion.text) else {
                return completion.rejected(message: text("deadcells.fields.invalid"), restoring: display)
            }
            model.change(key, value: next, scope: scope)
            return display
        }
    }

    private var commonSection: some View {
        let section = DeadCellsWorkbenchSection.common
        return TrainerSection(title: text(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                toggle(.lifeLock, shortcut: .lifeLock)
                    .trainerSectionTarget("deadcells-control-lifeLock")
                toggle(.stopGameTime, shortcut: .stopGameTime)
                    .trainerSectionTarget("deadcells-control-stopGameTime")
            }
            .trainerGroupedRows()
            speedControl
                .trainerGroupedRows()
                .trainerSectionTarget("deadcells-control-gameSpeed")
        }
    }

    private func toggle(_ field: DeadCellsRunField, shortcut: DeadCellsShortcut) -> some View {
        let enabled = model.enabled(field)
        let state = TrainerFeaturePresentation(
            enabled: enabled, supported: model.live?.phase != .ready || model.field(field) != nil,
            connected: model.connected, active: enabled,
            dormant: false, activationPending: false, canActivate: model.canEdit(field), canEditDesired: model.canEdit(field)
        )
        return TrainerCheatToggleRow(definition: field.cheat, state: state.trainerControlState(using: theme, localization: localization),
                                     shortcutText: model.shortcutText(shortcut)) { model.toggle(field) }
            .help(field == .lifeLock ? text("deadcells.live.healthLockHint") : "")
    }

    private func speedText(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.1f", value) : String(format: "%g", value)
    }

    private var speedControl: some View {
        let field = DeadCellsRunField.gameSpeed
        let title = text(field.titleKey)
        let scope = model.targetScope
        let preview = Binding(
            get: { speedPreview.map(speedText) ?? drafts[field] },
            set: { speedPreview = nil; drafts[field] = $0 }
        )
        let speed = Binding(
            get: { Double(model.field(field)?.value.display ?? "") ?? 1 },
            set: { model.change(field, value: .number($0), scope: scope) }
        )
        return TrainerLabeledControlRow(title: title, icon: field.icon,
                                         tint: model.canEdit(field) ? theme.accent : theme.inactive,
                                         emphasized: model.canEdit(field),
                                         helpText: text("deadcells.live.speedHint")) {
            TrainerNumberField(text: preview, placeholder: "1.0", accessibilityLabel: title,
                               width: theme.inlineFieldWidth, enabled: model.canEdit(field),
                               onEditingChanged: TrainerTextField.editingTracker($focusedField, equals: field),
                               onCommit: completing(field))
            Text("×").foregroundStyle(.secondary)
            TrainerGamePageVisibilityGate { visible in
                TrainerMappedSlider(value: speed, mapping: Self.speedMapping, accessibilityLabel: title,
                                    accessibilityHint: text("deadcells.live.speedHint"),
                                    enabled: visible && model.canEdit(field), onPreviewValue: { speedPreview = $0 })
                    .frame(width: 200)
            }
        }
    }
}

private struct DeadCellsEquipmentPanel: View {
    private struct Item: Identifiable { let id: String }

    @ObservedObject var model: DeadCellsTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var query = ""
    @State private var selection = ""
    @State private var level = "1"

    private func text(_ key: String) -> String { localization.string(key) }

    private func name(_ id: String) -> String {
        model.catalog?.itemName(id, language: localization.language) ?? id
    }

    private var choices: [Item] {
        guard let catalog = model.catalog else { return [] }
        let matches = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = model.connected && model.live?.ownedDlc != nil ? model.spawnableEquipment : catalog.equipment
        return ids.filter { id in
            matches.isEmpty || id.localizedStandardContains(matches) || TrainerPresentationLanguage.allCases.contains {
                catalog.itemName(id, language: $0).localizedStandardContains(matches)
            }
        }.sorted {
            let order = name($0).localizedStandardCompare(name($1))
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }.map { Item(id: $0) }
    }

    var body: some View {
        let items = choices
        let scope = model.targetScope
        let permitted = model.canMutate && model.spawnableEquipment.contains(selection)
        let validLevel = Int(level).map { (1...50).contains($0) } == true
        TrainerAcquisitionPanel(title: text("deadcells.live.equipment"), icon: TrainerSemanticIcon.Action.generate,
                                search: $query, searchPlaceholder: text("deadcells.live.searchEquipment"),
                                clearLabel: text("host.search.clear")) {
            HStack(spacing: theme.compactControlSpacing) {
                Text(text("deadcells.live.level")).fixedSize()
                TrainerNumberField(text: $level, placeholder: "1", accessibilityLabel: text("deadcells.field.itemLevel"),
                                   width: theme.inlineFieldWidth, onCommit: { completed in
                    guard let parsed = Int(completed.text), (1...50).contains(parsed) else {
                        return completed.rejected(message: text("deadcells.fields.invalid"), restoring: "1")
                    }
                    return String(parsed)
                })
            }
        } rows: {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                TrainerGroupedOptionPicker(
                    title: text("deadcells.live.equipmentItem"), icon: TrainerSemanticIcon.Concept.item,
                    pickerLabel: text("deadcells.live.equipment"), selection: $selection,
                    sections: [.init(id: 0, title: text("deadcells.live.equipment"), items: items)],
                    enabled: !items.isEmpty, actionEnabled: permitted && validLevel, inline: true,
                    emptyLabel: text(query.isEmpty ? "deadcells.live.selectEquipment" : "host.resource.noMatches"),
                    actionTitle: text("deadcells.live.generate"),
                    actionAccessibilityLabel: text("deadcells.live.spawnEquipment"), shortcutText: nil, itemLabel: { name($0.id) }
                ) { id in
                    if model.targetScope == scope, let parsed = Int(level), (1...50).contains(parsed) {
                        model.spawnEquipment(id, level: parsed)
                    }
                }
                if model.connected, let drop = model.lastEquipmentDrop {
                    TrainerInlineNotice(color: theme.accent) {
                        Label(localization.string("deadcells.live.spawned", arguments: [name(drop.id), String(drop.level)]),
                              systemImage: TrainerSemanticIcon.Feedback.success)
                    }
                }
            }
        }
        .trainerSectionTarget("deadcells-control-equipmentDrop")
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            if !ids.contains(selection) { selection = ids.first ?? "" }
        }
    }
}

private struct DeadCellsShortcutSettings: View {
    @ObservedObject var model: DeadCellsTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: $model.shortcutSettingsPresented,
            entries: DeadCellsShortcut.allCases.map { action in
                TrainerShortcutSettingsEntry(id: action.rawValue, title: localization.string(action.titleKey),
                                             icon: action.icon, chordText: model.shortcutText(action),
                                             isEditable: action != .disableAll)
            },
            registrationFailure: model.shortcutRegistrationFailure,
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: model.resetShortcuts,
            onAssign: { id, chord in
                guard let action = DeadCellsShortcut(rawValue: id) else {
                    return .rejected(messageKey: "host.hotkeys.unrecognized")
                }
                return model.setShortcut(action, chord: chord)
            }
        )
    }
}
