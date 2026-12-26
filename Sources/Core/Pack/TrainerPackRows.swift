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
                TrainerPackPicker(title: title, choices: model.choices(row.id), sorted: row.sorted,
                                  selected: model.state?.controls[row.id]?.value,
                                  identifier: "trainer.select.\(row.id)", reason: reason) {
                    model.select($0, in: row, generation: generation)
                }
                .trainerPicker(.rowValue, state: reason == nil ? .interactive : .unavailable)
            }
        case .percent(let percent):
            TrainerPackPercentRow(model: model, row: row, percent: percent, reason: reason, generation: generation)
                .id(generation)
                .environment(\.trainerDraftGeneration, generation)
        case .action(_, let inputs):
            let intent = model.actionIntent(row)
            let hint = reason ?? help
            if inputs.count == 2 && inputs.allSatisfy({ $0.kind == .choice }) {
                TrainerDualPickerActionRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: intent.latched, helpText: hint) {
                    TrainerPackInput(model: model, row: row, input: inputs[0], role: .layoutAllocated)
                } secondPicker: {
                    TrainerPackInput(model: model, row: row, input: inputs[1], role: .layoutAllocated)
                } shortcut: {
                    TrainerShortcutBadgeSlot(text: model.shortcutText(row.id))
                } action: {
                    action(intent, enabled: reason == nil, hint: hint)
                }
            } else {
                TrainerLabeledControlRow(title: title, icon: .declared(row.icon), tint: tint, emphasized: intent.latched, helpText: hint,
                                         layout: inputs.first?.kind == .choice ? .pickerAction : .natural) {
                    if inputs.isEmpty, let subject = model.state?.controls[row.id]?.subject {
                        Text(localization.label(of: subject).plainText)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                            .accessibilityIdentifier("trainer.subject.\(row.id)")
                    }
                    ForEach(inputs) { TrainerPackInput(model: model, row: row, input: $0, role: .rowAction) }
                    TrainerShortcutBadgeSlot(text: model.shortcutText(row.id))
                    action(intent, enabled: reason == nil, hint: hint)
                }
            }
        case .speed: EmptyView() // In a card of its own.
        }
    }

    private func action(_ intent: TrainerPackModel.ActionIntent, enabled: Bool, hint: String) -> some View {
        let generation = model.controlGeneration(row.id)
        return TrainerSecondaryActionButton(title: localization.string(intent.button), enabled: enabled, latched: intent.latched,
                                            subduedLatched: true, helpText: hint, role: intent.role) {
            model.perform(row, intent: intent, generation: generation)
        }
        .accessibilityIdentifier("trainer.action.\(row.id)")
    }
}

extension TrainerPackModel.ActionIntent {
    var role: ButtonRole? { destructive ? .destructive : nil }
}

/// Options the Worker listed, by the game's own names.
struct TrainerPackPicker: View {
    let title: String
    let choices: [WorkbenchState.Choice]
    let sorted: Bool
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
            title: current.map(localization.label) ?? TrainerPopupLabel(primary: choices.isEmpty ? empty : localization.localized("host.workbench.choose")),
            entries: entries(current?.id),
            menuTitle: title, accessibilityIdentifier: identifier, toolTip: current == nil ? reason : nil, onSelect: onSelect
        )
    }

    /// Headings in the order in which the Worker first uses them.
    private func entries(_ selected: String?) -> [TrainerPopupMenuEntry] {
        var sections: [(heading: WorkbenchState.Text?, choices: [WorkbenchState.Choice])] = []
        for choice in choices {
            if let index = sections.firstIndex(where: { $0.heading == choice.section }) { sections[index].choices.append(choice) }
            else { sections.append((choice.section, [choice])) }
        }
        return sections.flatMap { heading, choices in
            (heading.map { [.sectionHeader(localization.string($0.token))] } ?? [])
                + (sorted ? localization.sortedByName(choices) : choices).map {
                    .item(id: $0.id, label: localization.label(of: $0), enabled: $0.isEnabled, selected: $0.id == selected,
                          toolTip: $0.help?[localization.language.rawValue])
                }
        }
    }
}

extension TrainerLocalizationStore {
    func label(of choice: WorkbenchState.Choice) -> TrainerPopupLabel {
        TrainerPopupLabel(primary: name(of: choice), metadata: (choice.detail ?? []).map { string($0.token) }, multiplicity: choice.count)
    }

    func sortedByName(_ choices: [WorkbenchState.Choice]) -> [WorkbenchState.Choice] {
        let locale = Locale(identifier: language.rawValue)
        return choices.map { ($0, name(of: $0)) }.sorted { first, second in
            let order = first.1.compare(second.1, options: [.caseInsensitive, .numeric], locale: locale)
            return order == .orderedSame ? first.0.id < second.0.id : order == .orderedAscending
        }.map(\.0)
    }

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
            TrainerPackPicker(title: title, choices: choices, sorted: input.sorted, selected: model.value(of: input, in: row), identifier: identifier,
                              reason: model.unavailableReason(row).map { localization.string($0) }) {
                // Keep the displayed choice's group with its ID.
                let id = $0
                if let choice = choices.first(where: { $0.id == id }) {
                    model.choose(choice.identity, for: input, in: row, generation: generation)
                }
            }
            .trainerPicker(role, state: model.canChoose(input, in: row) ? .interactive : .unavailable)
        case .number(let count):
            let start = model.startText(input)
            TrainerNumberField(
                numeric: .count(basis: "declared by the pack"),
                text: Binding(get: { model.drafts[input.id] ?? start }, set: {
                    model.type($0, for: input, in: row, generation: generation)
                }),
                placeholder: "—", accessibilityIdentifier: identifier, width: theme.inlineFieldWidth, enabled: model.canEdit(input),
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
        let value = model.reading(row.id)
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
        model.number(row.id) == percent.reset ? "" : model.percentage(row)?.text ?? ""
    }
}

struct TrainerPackSpeedRow: View {
    let model: TrainerPackModel
    let row: GamePackWorkbench.Row
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let field = TrainerPercentField.wholeGameSpeed
        let owner = { model.controlGeneration(row.id) }, generation = owner()
        let text = { model.percentage(row)?.text ?? "" }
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

    var body: some View {
        if case .action(_, let inputs) = row.kind, let item = inputs.last {
            let reason = model.unavailableReason(row).map { localization.string($0) }
            let choices = model.choices(item, in: row)
            let search = Binding(get: { model.searches[item.id]?.text ?? "" }, set: { model.search($0, for: item, names: localization) })
            let generation = model.controlGeneration(row.id), intent = model.actionIntent(row)
            TrainerAcquisitionPanel(
                title: localization.string(row.title), icon: .declared(row.icon), search: search,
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
                        title: localization.string(item.title), choices: choices, sorted: item.sorted, selected: model.value(of: item, in: row),
                        identifier: "trainer.input.\(item.id)", empty: search.wrappedValue.isEmpty ? "—" : localization.localized("host.resource.noMatches"),
                        reason: reason
                    ) { id in
                        if let choice = choices.first(where: { $0.id == id }) {
                            model.choose(choice.identity, for: item, in: row, generation: generation)
                        }
                    }
                    .trainerPicker(.expanding, state: model.canChoose(item, in: row) ? .interactive : .unavailable)
                    let title = localization.string(intent.button)
                    TrainerSecondaryActionButton(title: title, enabled: reason == nil, latched: intent.latched,
                                                 subduedLatched: true, widthRole: .compactRow,
                                                 helpText: reason ?? row.help.map { localization.string($0) }) {
                        model.perform(row, intent: intent, generation: generation, keepingInputs: true)
                    }
                    .accessibilityIdentifier("trainer.action.\(row.id)")
                }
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
