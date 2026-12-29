import SwiftUI

/// Source of the ordinary Game Speed hover detail. The editable setting and
/// the game's reported coefficient are deliberately distinct.
package enum TrainerValueReadback: Equatable {
    case setting, coefficient, previous, unavailable
    case configured(reportedCoefficient: String?)

    @MainActor func label(_ strings: TrainerLocalizationStore) -> String {
        switch self {
        case .unavailable: strings.string("host.readback.unavailable")
        case .setting: strings.string("host.readback.setting")
        case .coefficient: strings.string("host.readback.coefficient")
        case .previous: strings.string("host.readback.previous")
        case .configured(let reading): strings.string("host.readback.settingReported", arguments: [reading ?? "—"])
        }
    }
}

/// Game Speed owns one draft and one drag preview. Neither is a readback.
/// Each module supplies its observation, admission and write operation.
package struct TrainerTimeWarpRow: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var editing = false
    @State private var input = ""
    @State private var preview: String?

    private let definition: TrainerCheatDefinition
    private let field: TrainerPercentField
    private let mapping: TrainerSliderMapping
    private let owner: () -> UInt64
    private let text: () -> String
    private let slider: Binding<Double>
    private let issue: () -> TrainerTextToken?
    private let preserveDraft: Bool
    private let readback: TrainerValueReadback

    private let decrease: String?
    private let increase: String?
    private let commit: ((TrainerTextField.Completion) -> String)?

    package static var defaultMapping: TrainerSliderMapping { .gameSpeed }

    package init(
        _ definition: TrainerCheatDefinition,
        field: TrainerPercentField = .gameSpeed,
        mapping: TrainerSliderMapping = TrainerTimeWarpRow.defaultMapping,
        owner: @escaping () -> UInt64,
        slider: Binding<Double>,
        text: (() -> String)? = nil,
        issue: @escaping () -> TrainerTextToken?,
        preserveDraft: Bool = false,
        readback: TrainerValueReadback = .setting,

        decrease: String?,
        increase: String?,
        commit: ((TrainerTextField.Completion) -> String)? = nil
    ) {
        self.definition = definition
        self.field = field
        self.mapping = mapping
        self.owner = owner
        self.text = text ?? { field.editable(slider.wrappedValue) }
        self.slider = slider
        self.issue = issue
        self.preserveDraft = preserveDraft
        self.readback = readback
                self.decrease = decrease
        self.increase = increase
        self.commit = commit
    }

    /// A pointer-up can arrive after a profile switch or a loss of support,
    /// before SwiftUI has dismantled the old gesture recognizer.
    package static func slider(
        generation: UInt64, owner: @escaping () -> UInt64,
        value: @escaping () -> Double, admitted: @escaping () -> Bool,
        set: @escaping (Double) -> Void
    ) -> Binding<Double> {
        Binding(get: value, set: { next in
            guard owner() == generation, admitted() else { return }
            set(next)
        })
    }

    private func finish(_ edit: TrainerTextField.Completion, generation: UInt64) -> String {
        guard generation == owner(), issue() == nil else { return text() }
        if let commit { return commit(edit) }
        guard edit.changed else { return text() }
        do {
            let value = try field.parse(edit.text)
            if value != slider.wrappedValue { slider.wrappedValue = value }
            return field.editable(value)
        } catch {
            let token = field.rejection(error as? TrainerPercentField.InputError ?? .invalid)
            return edit.rejected(message: localization.string(token), restoring: text())
        }
    }

    package var body: some View {
        let generation = owner()
        let current = text()
        let title = localization.string(definition.label.rawKey)
        let reason = issue().map { localization.string($0) }
        let hint = definition.help.map { localization.string($0.rawKey) }
        let help = reason ?? [hint, readback.label(localization)].compactMap { $0 }.joined(separator: " · ")
        TrainerLabeledControlRow(
            title: title, icon: definition.icon,
            tint: reason == nil ? theme.accent : theme.inactive,
            emphasized: reason == nil, helpText: help
        ) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                TrainerNumberField(
                    numeric: .percent(field),
                    text: Binding(get: { preview ?? input }, set: { value in
                        guard generation == owner() else { return }
                        preview = nil
                        input = value
                    }),
                    placeholder: current.isEmpty ? "—" : field.editable(1),
                    accessibilityIdentifier: definition.id + ".field",
                    width: max(74, theme.inlineFieldWidth),
                    enabled: reason == nil || (editing && preserveDraft),
                    onEditingChanged: { active in
                        guard generation == owner() else { return }
                        editing = active
                        if !active {
                            // Escape and unchanged blur restore the initial draft.
                            // A newer reading may have arrived while it owned focus.
                            preview = nil
                            input = text()
                        }
                    },
                    onCommit: { finish($0, generation: generation) }
                )
                Text("%").foregroundStyle(.secondary)
            }
            TrainerShortcutBadgeSlot(text: decrease)
            TrainerGamePageVisibilityGate { pageVisible in
                TrainerMappedSlider(
                    value: Binding(get: { slider.wrappedValue }, set: { value in
                        guard generation == owner() else { return }
                        preview = nil
                        slider.wrappedValue = value
                        input = text()
                    }),
                    mapping: mapping, identifier: definition.id + ".slider",
                    enabled: reason == nil && pageVisible,
                    onPreviewValue: { value in
                        guard generation == owner() else { return }
                        preview = value.map(field.editable)
                        if value == nil && !editing { input = text() }
                    }
                )
                .frame(width: 200)
            }
            TrainerShortcutBadgeSlot(text: increase)
        }
        .trainerGroupedRows()
        .id(generation)
        .environment(\.trainerDraftGeneration, generation)
        .environment(\.trainerUnavailableFieldHelp, reason)
        .onChange(of: generation) { _, _ in
            editing = false
            preview = nil
            input = text()
        }
        .onChange(of: current, initial: true) { _, value in
            if value.isEmpty {
                if !preserveDraft { editing = false }
                preview = nil
            }
            if !editing && preview == nil { input = value }
        }
    }
}
