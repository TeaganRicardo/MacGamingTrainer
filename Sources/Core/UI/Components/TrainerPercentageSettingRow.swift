import SwiftUI

/// Shared percentage-override row: empty input indicates native behavior,
/// explicit numbers stage overrides with a reset button and optional trailing action.
package struct TrainerPercentageSettingRow: View {
    @Environment(\.trainerTheme) private var theme

    let title: String
    let icon: String
    @Binding var input: String
    let hasOverride: Bool
    let enabled: Bool
    let probabilityLabel: String
    let nativeLabel: String
    let resetLabel: String
    let probabilityHelp: String
    let onEditingChanged: (Bool) -> Void
    let onCommit: (TrainerTextField.Completion) -> String
    let onReset: () -> Void
    let actionLabel: String?
    let actionShortcutText: String?
    let actionHelp: String
    let actionEnabled: Bool
    let actionAccessibilityLabel: String?
    let onAction: (() -> Void)?

    package init(
        title: String,
        icon: String,
        input: Binding<String>,
        hasOverride: Bool,
        enabled: Bool,
        probabilityLabel: String,
        nativeLabel: String,
        resetLabel: String,
        probabilityHelp: String,
        onEditingChanged: @escaping (Bool) -> Void,
        onCommit: @escaping (TrainerTextField.Completion) -> String,
        onReset: @escaping () -> Void,
        actionLabel: String? = nil,
        actionShortcutText: String? = nil,
        actionHelp: String = "",
        actionEnabled: Bool = false,
        actionAccessibilityLabel: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.icon = icon
        self._input = input
        self.hasOverride = hasOverride
        self.enabled = enabled
        self.probabilityLabel = probabilityLabel
        self.nativeLabel = nativeLabel
        self.resetLabel = resetLabel
        self.probabilityHelp = probabilityHelp
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
        self.onReset = onReset
        self.actionLabel = actionLabel
        self.actionShortcutText = actionShortcutText
        self.actionHelp = actionHelp
        self.actionEnabled = actionEnabled
        self.actionAccessibilityLabel = actionAccessibilityLabel
        self.onAction = onAction
    }

    package var body: some View {
        TrainerLabeledControlRow(
            title: title,
            icon: icon,
            tint: hasOverride ? theme.accent : theme.inactive,
            emphasized: hasOverride,
            helpText: probabilityHelp
        ) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                TrainerNumberField(
                    text: $input,
                    placeholder: nativeLabel,
                    accessibilityLabel: title + " " + probabilityLabel,
                    width: theme.occurrenceFieldWidth,
                    enabled: enabled,
                    onEditingChanged: onEditingChanged,
                    onCommit: onCommit
                )
                .help(probabilityHelp)
                Text(input.isEmpty ? "" : "%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                if hasOverride {
                    TrainerResetButton(title: resetLabel, enabled: enabled, action: onReset)
                } else {
                    TrainerLockSlot()
                }
            }
            if let onAction, let actionLabel {
                TrainerShortcutBadgeSlot(text: actionShortcutText)
                TrainerSecondaryActionButton(
                    title: actionLabel,
                    enabled: actionEnabled,
                    helpText: actionHelp,
                    accessibilityLabel: actionAccessibilityLabel ?? (title + " " + actionLabel),
                    action: onAction
                )
            }
        }
    }
}
