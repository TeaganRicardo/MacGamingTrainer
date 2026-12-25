import SwiftUI

struct TrainerPackRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let title = localization.string(row.title)
        let reason = model.unavailableReason(row).map { localization.string($0) }
        let help = row.help.map { localization.string($0) } ?? ""
        let tint = reason == nil ? theme.accent : theme.inactive
        let generation = model.controlGeneration(row.id)
        switch row.kind {
        case .toggle:
            TrainerFeatureToggleRow(
                title: title, icon: .declared(row.icon),
                state: model.togglePresentation(row).trainerControlState(using: theme, localization: localization),
                helpText: help, shortcutText: model.shortcutText(row.id), toggleID: row.id
            ) { model.toggle(row, generation: generation) }
        case .select:
            TrainerLabeledControlRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: false, helpText: reason ?? help) {
                TrainerPackPicker(title: title, choices: model.choices(row.id), selected: model.state?.controls[row.id]?.value,
                                  identifier: "trainer.select.\(row.id)", reason: reason) {
                    model.select($0, in: row, generation: generation)
                }
                .trainerPicker(.rowValue, state: reason == nil ? .interactive : .unavailable)
            }
        case .percent(let percent):
            TrainerPackPercentRow(model: model, row: row, percent: percent, reason: reason, generation: generation)
                .id(generation)
                .environment(\.trainerDraftGeneration, generation)
        case .action(let button, let inputs):
            let hint = reason ?? help
            if inputs.count == 2 {
                TrainerDualPickerActionRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: false, helpText: hint) {
                    TrainerPackInput(model: model, row: row, input: inputs[0], role: .layoutAllocated)
                } secondPicker: {
                    TrainerPackInput(model: model, row: row, input: inputs[1], role: .layoutAllocated)
                } shortcut: {
                    TrainerShortcutBadgeSlot(text: model.shortcutText(row.id))
                } action: {
                    action(button, enabled: reason == nil, hint: hint)
                }
            } else {
                TrainerLabeledControlRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: false, helpText: hint,
                                         layout: inputs.isEmpty ? .natural : .pickerAction) {
                    ForEach(inputs) { TrainerPackInput(model: model, row: row, input: $0, role: .rowAction) }
                    TrainerShortcutBadgeSlot(text: model.shortcutText(row.id))
                    action(button, enabled: reason == nil, hint: hint)
                }
            }
        case .speed: EmptyView() // In a card of its own.
        }
    }

    private func action(_ button: String, enabled: Bool, hint: String) -> some View {
        let generation = model.controlGeneration(row.id)
        return TrainerSecondaryActionButton(title: localization.string(button), enabled: enabled, helpText: hint) {
            model.perform(row, generation: generation)
        }
        .accessibilityIdentifier("trainer.action.\(row.id)")
    }
}

/// Options the Worker listed, by the game's own names.
struct TrainerPackPicker: View {
    let title: String
    let choices: [WorkbenchState.Choice]
    let selected: BackendValue?
    let identifier: String
    var empty = "—"
    /// Shown on the closed control when no option brings its own description.
    var reason: String?
    let onSelect: (String) -> Void
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let current = choices.first { .string($0.id) == selected }
        TrainerNestedPopupButton(
            title: current.map(label) ?? TrainerPopupLabel(primary: choices.isEmpty ? empty : localization.localized("host.workbench.choose")),
            entries: choices.map {
                .item(id: $0.id, label: label($0), enabled: $0.isEnabled, selected: $0.id == current?.id,
                      toolTip: $0.help?[localization.language.rawValue])
            },
            menuTitle: title, accessibilityIdentifier: identifier, toolTip: current == nil ? reason : nil, onSelect: onSelect
        )
    }

    private func label(_ choice: WorkbenchState.Choice) -> TrainerPopupLabel {
        TrainerPopupLabel(primary: localization.name(of: choice), metadata: (choice.detail ?? []).map { localization.string($0.token) })
    }
}

extension TrainerLocalizationStore {
    /// Never a name in another language.
    func name(of choice: WorkbenchState.Choice) -> String {
        choice.names?[language.rawValue] ?? choice.title.map { string($0.token) } ?? choice.id
    }
}

/// Setting an input sends nothing, so it stays usable while its action is not.
private struct TrainerPackInput: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    let input: GamePackWorkbench.Input
    let role: TrainerPickerWidthRole
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let title = localization.string(input.title), identifier = "trainer.input.\(input.id)"
        let generation = model.controlGeneration(row.id)
        switch input.kind {
        case .choice:
            let choices = model.choices(input, in: row)
            TrainerPackPicker(title: title, choices: choices, selected: model.value(of: input, in: row), identifier: identifier,
                              reason: model.unavailableReason(row).map { localization.string($0) }) {
                model.choose($0, for: input, in: row, generation: generation)
            }
            .trainerPicker(role, state: choices.isEmpty ? .unavailable : .interactive)
        case .number(let count):
            let start = model.startText(input)
            TrainerNumberField(
                numeric: .count(basis: "declared by the pack"),
                text: Binding(get: { model.drafts[input.id] ?? start }, set: {
                    model.type($0, for: input, in: row, generation: generation)
                }),
                placeholder: "—", accessibilityIdentifier: identifier, width: theme.inlineFieldWidth, enabled: !start.isEmpty,
                onCommit: { edit in
                    guard edit.changed else { return edit.text }
                    guard generation == model.controlGeneration(row.id) else { return model.startText(input) }
                    guard let value = try? count.parse(edit.text) else {
                        return edit.rejected(message: localization.string(count.rejection()), restoring: model.startText(input))
                    }
                    return TrainerJSONNumericInput.plainNumberText(value)
                }
            )
            .environment(\.trainerDraftGeneration, generation) // Ends an edit that was meant for another item.
            .help(title)
            .environment(\.trainerUnavailableFieldHelp, model.unavailableReason(row).map { localization.string($0) })
        }
    }
}

private struct TrainerPackPercentRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    let percent: GamePackWorkbench.Percent
    let reason: String?
    let generation: UInt64
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var draft: String?
    @State private var editing = false

    var body: some View {
        let value = model.number(row.id)
        TrainerPercentageSettingRow(
            title: localization.string(row.title), identifier: "trainer.percent.\(row.id)", icon: .declared(row.icon),
            input: Binding(get: { draft ?? reading }, set: { draft = $0 }),
            hasOverride: !reading.isEmpty, enabled: reason == nil,
            nativeLabel: value == nil ? "—" : localization.localized("host.percent.native"),
            resetLabel: localization.localized("host.percent.restoreNative"),
            probabilityHelp: reason ?? row.help.map { localization.string($0) } ?? "",
            onEditingChanged: { editing = $0 },
            onCommit: { edit in
                guard !edit.changed || generation == model.controlGeneration(row.id) else { return reading }
                return edit.finished(showing: reading, localization: localization, parse: percent.parse) {
                    model.set(row, to: $0, generation: generation)
                }
            },
            onReset: {
                draft = nil
                if let reset = percent.reset { model.set(row, to: reset, generation: generation) }
            }
        )
        .onChange(of: value) { if !editing { draft = nil } }
    }

    /// Empty while the game's own percentage applies.
    private var reading: String {
        guard let value = model.number(row.id), value != percent.reset else { return "" }
        return percent.field.editable(value)
    }
}

struct TrainerPackSpeedRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let field = TrainerPercentField.wholeGameSpeed
        let owner = { model.controlGeneration(row.id) }, generation = owner()
        let text = { model.number(row.id).map(field.editable) ?? "" }
        TrainerTimeWarpRow(
            .init(id: "trainer.speed.\(row.id)", kind: .value, label: .key(row.title), help: row.help.map(TrainerCheatLabel.key),
                  icon: .declared(row.icon), action: .init(command: "")),
            field: field, mapping: .wholeGameSpeed, owner: owner,
            slider: TrainerTimeWarpRow.slider(
                generation: generation, owner: owner, value: { model.number(row.id) ?? 1 },
                admitted: { model.unavailableReason(row) == nil }, set: { model.set(row, to: $0, generation: generation) }),
            text: text, issue: { model.unavailableReason(row) },
            readback: model.number(row.id) == nil ? .unavailable : model.connected ? .coefficient : .setting,
            decrease: model.shortcutText(GamePackWorkbench.ReservedShortcut.decreaseGameSpeed.rawValue),
            increase: model.shortcutText(GamePackWorkbench.ReservedShortcut.increaseGameSpeed.rawValue),
            commit: { edit in
                edit.finished(showing: text(), localization: localization, parse: {
                    do { return try field.parse($0) } catch let error as TrainerPercentField.InputError {
                        throw TrainerPackRejection(reason: field.rejection(error))
                    }
                }) { model.set(row, to: $0, generation: generation) }
            }
        )
    }
}

struct TrainerPackAcquisition: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var search = ""

    var body: some View {
        if case .action(let button, let inputs) = row.kind, let item = inputs.last {
            let reason = model.unavailableReason(row).map { localization.string($0) }
            let all = model.choices(item, in: row), matches = matches(in: all)
            let generation = model.controlGeneration(row.id)
            TrainerAcquisitionPanel(
                title: localization.string(row.title), icon: .declared(row.icon), search: $search,
                searchPlaceholder: localization.localized("host.workbench.searchChoices"), clearLabel: localization.localized("host.search.clear")
            ) {
                HStack(spacing: TrainerTheme.inlineGroupSpacing) {
                    ForEach(inputs.dropLast()) { input in
                        HStack(spacing: TrainerTheme.inlinePairSpacing) {
                            Text(localization.string(input.title)).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                            TrainerPackInput(model: model, row: row, input: input, role: .compactValue)
                        }
                    }
                }
            } rows: {
                HStack(spacing: theme.rowContentSpacing) {
                    TrainerPackPicker(
                        title: localization.string(item.title), choices: matches, selected: model.value(of: item, in: row),
                        identifier: "trainer.input.\(item.id)", empty: all.isEmpty ? "—" : localization.localized("host.resource.noMatches"),
                        reason: reason
                    ) { model.choose($0, for: item, in: row, generation: generation) }
                    .trainerPicker(.expanding, state: matches.isEmpty ? .unavailable : .interactive)
                    TrainerSecondaryActionButton(title: localization.string(button), enabled: reason == nil, widthRole: .compactRow,
                                                 helpText: reason ?? row.help.map { localization.string($0) }) {
                        model.perform(row, generation: generation, keepingInputs: true)
                    }
                    .accessibilityIdentifier("trainer.action.\(row.id)")
                }
            }
            // An item the search hides cannot be taken by accident.
            .onChange(of: matches.map(\.id)) { _, ids in
                if let pick = model.drafts[item.id], !ids.contains(pick) { model.drafts[item.id] = nil }
            }
            .onChange(of: generation) { search = "" }
        }
    }

    /// The Worker orders the items; the search only hides some, in either language.
    private func matches(in choices: [WorkbenchState.Choice]) -> [WorkbenchState.Choice] {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return choices }
        return TrainerWorkbenchSearch.matches(search, entries: choices) { choice in
            (choice.names.map { Array($0.values) } ?? []) + TrainerPresentationLanguage.allCases.compactMap { language in
                choice.title.map { localization.string($0.key, arguments: $0.arguments ?? [], language: language) }
            }
        }
    }
}

struct TrainerPackShortcutSettings: View {
    let model: TrainerPackModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: Bindable(model).shortcutSettingsPresented,
            entries: model.shortcuts.entries.map {
                TrainerShortcutSettingsEntry(id: $0.action.rawValue, title: localization.string($0.title), icon: $0.icon,
                                             chordText: model.shortcuts.store.chord($0.action).displayText,
                                             isEditable: !model.shortcuts.isFixed($0))
            },
            registrationFailure: model.shortcutRegistrationFailure,
            editingUnavailableReason: model.shortcuts.store.canEdit ? nil : localization.localized("host.hotkeys.layoutUnavailable"),
            resetTitle: localization.localized("host.hotkeys.resetDefaults"), onReset: model.resetShortcuts,
            onAssign: { model.setShortcut($0, chord: $1) }
        )
    }
}
