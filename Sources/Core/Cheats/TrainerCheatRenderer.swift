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
            action: action
        )
    }
}

package struct TrainerCheatMultiplierRow: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let definition: TrainerCheatDefinition
    let valueDefinition: TrainerCheatDefinition?
    let percentPreset: String?
    let reset: (label: String, enabled: Bool, action: () -> Void)?
    let state: TrainerFeatureControlState
    @Binding var text: String
    let onCommit: (TrainerTextField.Completion) -> String
    let onEditingChanged: (Bool) -> Void
    let shortcutText: String?
    let action: () -> Void

    package init(
        definition: TrainerCheatDefinition,
        state: TrainerFeatureControlState,
        text: Binding<String>,
        onCommit: @escaping (TrainerTextField.Completion) -> String,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        shortcutText: String? = nil,
        action: @escaping () -> Void
    ) {
        self.definition = definition
        self.valueDefinition = nil
        self.percentPreset = nil
        self.reset = nil
        self.state = state
        self._text = text
        self.onCommit = onCommit
        self.onEditingChanged = onEditingChanged
        self.shortcutText = shortcutText
        self.action = action
    }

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
            text: $text,
            valueID: valueDefinition?.id,
            valueLabel: valueDefinition.map {
                localization.localized("host.percent.accessibility", arguments: [$0.label.resolve(using: localization)])
            },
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
    private let unit: NumericUnit

    private enum NumericUnit {
        case declared(TrainerPercentField.Meaning)
        case legacy(String)
    }

    @MainActor private var suffix: String {
        switch unit {
        case .declared(.addedPoints): localization.string("host.percent.points")
        case .declared: "%"
        case let .legacy(suffix): suffix
        }
    }

    let editable: Bool
    let reset: (label: String, enabled: Bool, action: () -> Void)?
    let onCommit: (TrainerTextField.Completion) -> String

    package init(
        definition: TrainerCheatDefinition,
        tint: Color? = nil,
        text: Binding<String>,
        focus: Binding<FocusValue?>,
        focusValue: FocusValue,
        field: TrainerPercentField,
        editable: Bool,
        reset: (label: String, enabled: Bool, action: () -> Void)? = nil,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        precondition(field.binding == nil || field.binding?.valueID == definition.id)
        self.init(definition: definition, tint: tint, text: text, focus: focus, focusValue: focusValue,
                  unit: .declared(field.meaning), editable: editable, reset: reset, onCommit: onCommit)
    }

    // Existing workbench shapes use this only until their percentage migration lands.
    package init(
        definition: TrainerCheatDefinition,
        tint: Color? = nil,
        text: Binding<String>,
        focus: Binding<FocusValue?>,
        focusValue: FocusValue,
        suffix: String,
        editable: Bool,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        self.init(definition: definition, tint: tint, text: text, focus: focus, focusValue: focusValue,
                  unit: .legacy(suffix), editable: editable, reset: nil, onCommit: onCommit)
    }

    private init(
        definition: TrainerCheatDefinition, tint: Color?, text: Binding<String>,
        focus: Binding<FocusValue?>, focusValue: FocusValue, unit: NumericUnit,
        editable: Bool, reset: (label: String, enabled: Bool, action: () -> Void)?,
        onCommit: @escaping (TrainerTextField.Completion) -> String
    ) {
        self.definition = definition
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.unit = unit
        self.editable = editable
        self.reset = reset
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
            suffix: suffix,
            accessibilityIdentifier: definition.id,
            accessibilityLabel: suffix == "%"
                ? localization.localized("host.percent.accessibility", arguments: [title]) : nil,
            editable: editable,
            reset: reset,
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
