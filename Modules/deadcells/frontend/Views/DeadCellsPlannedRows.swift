import SwiftUI
import TrainerCore

/// A planned picker. It lists its known choices, or says the choices are not
/// read from the game yet, and never accepts a choice.
struct DeadCellsPlannedPicker: View {
    let labelKey: String
    var optionKeys: [String] = []
    let identifier: String
    var role: TrainerPickerWidthRole = .layoutAllocated
    let reason: String
    /// Shown instead of "not read from the game yet" where a caption names the
    /// picker and the space is narrow.
    var emptyTitle: String?
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let first = optionKeys.first
        TrainerNestedPopupButton(
            title: TrainerPopupLabel(
                primary: first.map { localization.string($0) } ?? emptyTitle ?? localization.string("deadcells.status.notLoaded")
            ),
            entries: optionKeys.map { key in
                .item(id: key, label: TrainerPopupLabel(primary: localization.string(key)),
                      enabled: false, selected: key == first)
            },
            accessibilityLabel: localization.string(labelKey),
            accessibilityIdentifier: "deadcells.\(identifier)"
        ) { _ in }
        .trainerPicker(role, state: .unavailable)
        .help(reason)
    }
}

/// A planned one-shot action, optionally after one picker. It is dimmed like
/// Core's unsupported rows, disabled, and gives the same reason as search.
struct DeadCellsPlannedActionRow<Picker: View>: View {
    let model: DeadCellsModel
    let function: DeadCellsPlannedFunction
    let picker: Picker
    private let hasPicker: Bool
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    init(model: DeadCellsModel, function: DeadCellsPlannedFunction, @ViewBuilder picker: () -> Picker) {
        self.model = model
        self.function = function
        self.picker = picker()
        hasPicker = true
    }

    var body: some View {
        let reason = localization.string(function.reason)
        TrainerLabeledControlRow(
            title: localization.string(function.titleKey),
            icon: function.icon,
            tint: theme.inactive,
            emphasized: false,
            opacity: model.plannedPresentation(function)
                .trainerControlState(using: theme, localization: localization).opacity,
            helpText: reason,
            layout: hasPicker ? .pickerAction : .natural
        ) {
            picker
            TrainerShortcutBadgeSlot(text: DeadCellsShortcutStore.plannedShortcutText(function))
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: false,
                helpText: reason,
                accessibilityLabel: localization.string(function.titleKey)
            ) {}
        }
    }
}

extension DeadCellsPlannedActionRow where Picker == EmptyView {
    init(model: DeadCellsModel, function: DeadCellsPlannedFunction) {
        self.model = model
        self.function = function
        picker = EmptyView()
        hasPicker = false
    }
}

/// A planned action after two pickers, such as a slot and a value.
struct DeadCellsPlannedDualPickerRow: View {
    let model: DeadCellsModel
    let function: DeadCellsPlannedFunction
    let first: (labelKey: String, options: [String])
    let second: (labelKey: String, options: [String])
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let reason = localization.string(function.reason)
        TrainerDualPickerActionRow(
            title: localization.string(function.titleKey),
            icon: function.icon,
            tint: theme.inactive,
            emphasized: false,
            helpText: reason
        ) {
            DeadCellsPlannedPicker(labelKey: first.labelKey, optionKeys: first.options,
                                   identifier: "\(function.id).first", reason: reason)
        } secondPicker: {
            DeadCellsPlannedPicker(labelKey: second.labelKey, optionKeys: second.options,
                                   identifier: "\(function.id).second", reason: reason)
        } shortcut: {
            TrainerShortcutBadgeSlot(text: nil)
        } action: {
            TrainerSecondaryActionButton(
                title: localization.string(function.titleKey + ".action"),
                enabled: false,
                helpText: reason,
                accessibilityLabel: localization.string(function.titleKey)
            ) {}
        }
        .opacity(model.plannedPresentation(function).trainerControlState(using: theme, localization: localization).opacity)
    }
}

/// A disabled toggle showing its proposed default shortcut.
struct DeadCellsPlannedToggleRow: View {
    let model: DeadCellsModel
    let function: DeadCellsPlannedFunction
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        TrainerFeatureToggleRow(
            title: localization.string(function.titleKey),
            icon: function.icon,
            state: model.plannedPresentation(function).trainerControlState(using: theme, localization: localization),
            helpText: localization.string("deadcells.shortcut.plannedUnavailable"),
            shortcutText: DeadCellsShortcutStore.plannedShortcutText(function),
            action: {}
        )
    }
}
