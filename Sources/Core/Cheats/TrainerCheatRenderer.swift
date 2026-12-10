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
    let suffix: String
    let editable: Bool
    let onCommit: (TrainerTextField.Completion) -> String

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
        self.definition = definition
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.suffix = suffix
        self.editable = editable
        self.onCommit = onCommit
    }

    package var body: some View {
        TrainerMultiplierMetricCard(
            title: definition.label.resolve(using: localization),
            icon: definition.icon,
            tint: tint,
            text: $text,
            focus: focus,
            focusValue: focusValue,
            suffix: suffix,
            editable: editable,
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
