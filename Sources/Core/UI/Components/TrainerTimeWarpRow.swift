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
struct TrainerTimeWarpRow: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var editing = false
    @State private var input = ""
    @State private var preview: String?

    let model: TrainerPackModel
    let row: GamePackWorkbench.Row

    init(model: TrainerPackModel, row: GamePackWorkbench.Row) {
        self.model = model
        self.row = row
    }

    private var field: TrainerPercentField { row.speedField }
    private func text() -> String { model.percentage(row)?.text ?? "" }

    private func finish(_ edit: TrainerTextField.Completion, generation: UInt64) -> String {
        guard generation == model.controlGeneration(row.id), model.unavailableReason(row) == nil else { return text() }
        return edit.finished(showing: text(), localization: localization, restoringOnRejection: true, parse: {
            if let percent = row.speedPercent { return try percent.parse($0) }
            do { return try field.parse($0) } catch let error as TrainerPercentField.InputError {
                throw TrainerPackRejection(reason: field.declaredRejection(error))
            }
        }) { model.set(row, to: $0, generation: generation) }
    }

    var body: some View {
        let generation = model.controlGeneration(row.id)
        let current = text()
        let unavailable = model.unavailableReason(row)
        let reason = unavailable.map { localization.string($0) }
        let preserveDraft = model.reportedControl(row.id)?.issue == nil && unavailable == .notReported
        let hint = row.help.map { localization.string($0) }
        let help = reason ?? [hint, model.speedReadback(row).label(localization)].compactMap { $0 }.joined(separator: " · ")
        let id = "trainer.speed.\(row.id)"
        let title = localization.string(row.title)
        TrainerLabeledControlRow(
            title: title, icon: .declared(row.icon),
            tint: reason == nil ? theme.accent : theme.inactive,
            emphasized: reason == nil, helpText: help
        ) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                TrainerNumberField(
                    numeric: .percent(field),
                    text: Binding(get: { preview ?? input }, set: { value in
                        guard generation == model.controlGeneration(row.id) else { return }
                        preview = nil
                        input = value
                    }),
                    placeholder: current.isEmpty ? "—" : field.editable(1),
                    accessibilityIdentifier: id + ".field",
                    accessibilityLabel: title,
                    width: max(74, theme.inlineFieldWidth),
                    enabled: reason == nil || (editing && preserveDraft),
                    onEditingChanged: { active in
                        guard generation == model.controlGeneration(row.id) else { return }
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
                Text("%").foregroundStyle(.secondary).fixedSize()
            }
            TrainerShortcutBadgeSlot(text: model.shortcutText(GamePackWorkbench.ReservedShortcut.decreaseGameSpeed.rawValue),
                                     actionID: GamePackWorkbench.ReservedShortcut.decreaseGameSpeed.rawValue)
            TrainerGamePageVisibilityGate { pageVisible in
                TrainerMappedSlider(
                    value: Binding(get: { model.number(row.id) ?? 1 }, set: { value in
                        guard generation == model.controlGeneration(row.id) else { return }
                        preview = nil
                        if model.unavailableReason(row) == nil, let valid = row.speedGesture(value) {
                            model.set(row, to: valid, generation: generation)
                        }
                        input = text()
                    }),
                    mapping: row.speedPercent == nil ? .wholeGameSpeed : .gameSpeed(within: field.encodedBounds),
                    identifier: id + ".slider",
                    enabled: reason == nil && pageVisible,
                    onPreviewValue: { value in
                        guard generation == model.controlGeneration(row.id) else { return }
                        preview = value.map(field.editable)
                        if value == nil && !editing { input = text() }
                    }
                )
                .frame(minWidth: 100, idealWidth: 200, maxWidth: 200)
            }
            // Before the spacer, after the title.
            .layoutPriority(0.5)
            TrainerShortcutBadgeSlot(text: model.shortcutText(GamePackWorkbench.ReservedShortcut.increaseGameSpeed.rawValue),
                                     actionID: GamePackWorkbench.ReservedShortcut.increaseGameSpeed.rawValue)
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
