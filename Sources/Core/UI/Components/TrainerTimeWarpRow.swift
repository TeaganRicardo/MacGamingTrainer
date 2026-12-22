import SwiftUI

package struct TrainerTimeWarpRow: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    let title: String
    let icon: TrainerSemanticIcon
    let readback: TrainerValueReadback
    let helpText: String
    @Binding var input: String
    @Binding var sliderValue: Double
    let mapping: TrainerSliderMapping
    let placeholder: String
    let accessibilityLabel: String
    let accessibilityHint: String
    let enabled: Bool
    let emphasized: Bool
    let decreaseShortcut: String?
    let increaseShortcut: String?
    let onEditingChanged: (Bool) -> Void
    let onCommit: (TrainerTextField.Completion) -> String
    let onPreviewValue: (Double?) -> Void

    package static var defaultMapping: TrainerSliderMapping { .gameSpeed }

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        helpText: String,
        input: Binding<String>,
        sliderValue: Binding<Double>,
        mapping: TrainerSliderMapping = TrainerTimeWarpRow.defaultMapping,
        placeholder: String = "100",
        readback: TrainerValueReadback = .setting,
        accessibilityLabel: String,
        accessibilityHint: String,
        enabled: Bool,
        emphasized: Bool,
        decreaseShortcut: String?,
        increaseShortcut: String?,
        onEditingChanged: @escaping (Bool) -> Void,
        onCommit: @escaping (TrainerTextField.Completion) -> String,
        onPreviewValue: @escaping (Double?) -> Void
    ) {
        self.title = title
        self.icon = icon
        self.helpText = helpText
        self._input = input
        self._sliderValue = sliderValue
        self.mapping = mapping
        self.readback = readback
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
        self.enabled = enabled
        self.emphasized = emphasized
        self.decreaseShortcut = decreaseShortcut
        self.increaseShortcut = increaseShortcut
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
        self.onPreviewValue = onPreviewValue
    }

    package var body: some View {
        TrainerLabeledControlRow(
            title: title,
            icon: icon,
            tint: emphasized ? theme.accent : theme.inactive,
            emphasized: emphasized,
            helpText: helpText
        ) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                TrainerNumberField(
                    text: $input,
                    placeholder: placeholder,
                    accessibilityLabel: localization.string("host.percent.accessibility", arguments: [accessibilityLabel]),
                    width: max(74, theme.inlineFieldWidth),
                    enabled: enabled,
                    onEditingChanged: onEditingChanged,
                    onCommit: onCommit
                )
                Text("%").foregroundStyle(.secondary)
            }
            TrainerShortcutBadgeSlot(text: decreaseShortcut)
            TrainerGamePageVisibilityGate { pageVisible in
                TrainerMappedSlider(
                    value: $sliderValue,
                    mapping: mapping,
                    accessibilityLabel: accessibilityLabel,
                    // Like a metric card, carry the readback as accessibility
                    // metadata only, so the row keeps its height.
                    accessibilityHint: [accessibilityHint, readback.label(localization)]
                        .filter { !$0.isEmpty }.joined(separator: "\n"),
                    accessibilityValueText: TrainerPercentField.gameSpeed.display,
                    enabled: enabled && pageVisible,
                    onPreviewValue: onPreviewValue
                )
                .frame(width: 200)
            }
            TrainerShortcutBadgeSlot(text: increaseShortcut)
        }
        .trainerGroupedRows()
    }
}
