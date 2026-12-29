import SwiftUI

extension TrainerCheatLabel {
    @MainActor
    package func resolve(using localization: TrainerLocalizationStore) -> String {
        localization.string(rawKey)
    }
}

package struct TrainerCheatToggleRow: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let definition: TrainerCheatDefinition
    let state: TrainerFeatureControlState
    let shortcutText: String?
    let action: () -> Void

    package init(
        definition: TrainerCheatDefinition,
        state: TrainerFeatureControlState,
        shortcutText: String? = nil,
        action: @escaping () -> Void
    ) {
        self.definition = definition
        self.state = state
        self.shortcutText = shortcutText
        self.action = action
    }

    package var body: some View {
        TrainerFeatureToggleRow(
            title: definition.label.resolve(using: localization),
            icon: definition.icon,
            state: state,
            helpText: definition.help?.resolve(using: localization) ?? "",
            shortcutText: shortcutText,
            toggleID: definition.id,
            action: action
        )
    }
}

package struct TrainerCheatMultiplierRow: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let definition: TrainerCheatDefinition
    let valueDefinition: TrainerCheatDefinition
    let percentPreset: String
    let reset: (label: String, enabled: Bool, action: () -> Void)?
    let state: TrainerFeatureControlState
    @Binding var text: String
    let onCommit: (TrainerTextField.Completion) -> String
    let onEditingChanged: (Bool) -> Void
    let shortcutText: String?
    let action: () -> Void

    package init(
        definition: TrainerCheatDefinition,
        valueDefinition: TrainerCheatDefinition,
        field: TrainerPercentField,
        preset: Double,
        reset: (label: String, enabled: Bool, action: () -> Void)? = nil,
        state: TrainerFeatureControlState,
        text: Binding<String>,
        onCommit: @escaping (TrainerTextField.Completion) -> String,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        shortcutText: String? = nil,
        action: @escaping () -> Void
    ) {
        self.definition = definition
        precondition(definition.kind == .toggle && valueDefinition.kind == .value)
        precondition(field.binding?.toggleID == definition.id && field.binding?.valueID == valueDefinition.id)
        self.valueDefinition = valueDefinition
        self.percentPreset = field.editable(preset)
        self.reset = reset
        self.state = state
        self._text = text
        self.onCommit = onCommit
        self.onEditingChanged = onEditingChanged
        self.shortcutText = shortcutText
        self.action = action
    }

    package var body: some View {
        TrainerFeatureMultiplierRow(
            title: definition.label.resolve(using: localization),
            icon: definition.icon,
            state: state,
            helpText: definition.help?.resolve(using: localization) ?? "",
            text: $text,
            valueID: valueDefinition.id,
            toggleID: definition.id,
            percentPreset: percentPreset,
            reset: reset,
            onCommit: onCommit,
            onEditingChanged: onEditingChanged,
            shortcutText: shortcutText,
            action: action
        )
    }
}

package struct TrainerCheatMultiplierCard<FocusValue: Hashable>: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let definition: TrainerCheatDefinition
    let tint: Color?
    @Binding var text: String
    let focus: Binding<FocusValue?>
    let focusValue: FocusValue
    private let meaning: TrainerPercentField.Meaning
    private let placeholder: String
    private let fieldHelp: String?

    let editable: Bool
    let accessory: TrainerMetricAccessory
    let resetAction: TrainerMetricResetAction?
    let onCommit: (TrainerTextField.Completion) -> String

    package init(
        definition: TrainerCheatDefinition,
        tint: Color? = nil,
        text: Binding<String>,
        focus: Binding<FocusValue?>,
        focusValue: FocusValue,
        field: TrainerPercentField,
        editable: Bool,
        placeholder: String = "—",
        fieldHelp: String? = nil,
        accessory: TrainerMetricAccessory,
        resetAction: TrainerMetricResetAction? = nil,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        precondition(field.binding == nil || field.binding?.valueID == definition.id)
        self.definition = definition
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.meaning = field.meaning
        self.placeholder = placeholder
        self.fieldHelp = fieldHelp
        self.editable = editable
        self.accessory = accessory
        self.resetAction = resetAction
        self.onCommit = onCommit
    }

    package var body: some View {
        let title = definition.label.resolve(using: localization)
        TrainerMultiplierMetricCard(
            title: title,
            icon: definition.icon,
            tint: tint,
            text: $text,
            focus: focus,
            focusValue: focusValue,
            meaning: meaning,
            accessibilityIdentifier: definition.id,
            editable: editable,
            placeholder: placeholder,
            fieldHelp: fieldHelp,
            accessory: accessory,
            resetAction: resetAction,
            onCommit: onCommit
        )
    }
}

package struct TrainerCheatOneShotRow<Badge: View, ActionButton: View>: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let definition: TrainerCheatDefinition
    let title: TrainerCheatLabel?
    let tint: Color
    let emphasized: Bool
    let opacity: Double
    let badge: Badge
    let actionButton: ActionButton

    package init(
        definition: TrainerCheatDefinition,
        title: TrainerCheatLabel? = nil,
        tint: Color,
        emphasized: Bool = false,
        opacity: Double = 1,
        @ViewBuilder badge: () -> Badge,
        @ViewBuilder actionButton: () -> ActionButton
    ) {
        self.definition = definition
        self.title = title
        self.tint = tint
        self.emphasized = emphasized
        self.opacity = opacity
        self.badge = badge()
        self.actionButton = actionButton()
    }

    package var body: some View {
        TrainerLabeledControlRow(
            title: (title ?? definition.label).resolve(using: localization),
            icon: definition.icon,
            tint: tint,
            emphasized: emphasized,
            opacity: opacity,
            helpText: definition.help?.resolve(using: localization) ?? ""
        ) {
            badge
            actionButton
        }
    }
}
