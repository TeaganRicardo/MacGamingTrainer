import SwiftUI

package struct TrainerTimeWarpRow: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    let title: String
    let icon: String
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
    let actualValue: Double?
    let desiredValue: Double
    let onEditingChanged: (Bool) -> Void
    let onCommit: (TrainerTextField.Completion) -> String
    let onPreviewValue: (Double?) -> Void

    package static var defaultMapping: TrainerSliderMapping {
        .anchoredLogarithmic(
            values: [0.1, 0.5, 1.0, 2.0, 5.0],
            step: 0.1,
            detents: [0.5, 1.0, 2.0],
            magnetDistance: 0.10,
            settleDistance: 0.04
        )
    }

    package init(
        title: String,
        icon: String,
        helpText: String,
        input: Binding<String>,
        sliderValue: Binding<Double>,
        mapping: TrainerSliderMapping = TrainerTimeWarpRow.defaultMapping,
        placeholder: String = "1.0",
        accessibilityLabel: String,
        accessibilityHint: String,
        enabled: Bool,
        emphasized: Bool,
        decreaseShortcut: String?,
        increaseShortcut: String?,
        actualValue: Double?,
        desiredValue: Double,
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
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
        self.enabled = enabled
        self.emphasized = emphasized
        self.decreaseShortcut = decreaseShortcut
        self.increaseShortcut = increaseShortcut
        self.actualValue = actualValue
        self.desiredValue = desiredValue
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
        self.onPreviewValue = onPreviewValue
    }

    private func formattedSpeed(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TrainerLabeledControlRow(
                title: title,
                icon: icon,
                tint: emphasized ? theme.accent : theme.inactive,
                emphasized: emphasized,
                helpText: helpText
            ) {
                TrainerNumberField(
                    text: $input,
                    placeholder: placeholder,
                    accessibilityLabel: accessibilityLabel,
                    width: theme.inlineFieldWidth,
                    enabled: enabled,
                    onEditingChanged: onEditingChanged,
                    onCommit: onCommit
                )
                Text("×").foregroundStyle(.secondary)
                TrainerShortcutBadgeSlot(text: decreaseShortcut)
                TrainerGamePageVisibilityGate { pageVisible in
                    TrainerMappedSlider(
                        value: $sliderValue,
                        mapping: mapping,
                        accessibilityLabel: accessibilityLabel,
                        accessibilityHint: accessibilityHint,
                        enabled: enabled && pageVisible,
                        onPreviewValue: onPreviewValue
                    )
                    .frame(width: 200)
                }
                TrainerShortcutBadgeSlot(text: increaseShortcut)
            }
            if let actual = actualValue {
                let key = abs(actual - desiredValue) < 0.000001
                    ? "host.timeWarp.actual" : "host.timeWarp.pending"
                Text(localization.presentation(key, arguments: [formattedSpeed(actual)]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, theme.rowHorizontalPadding)
                    .padding(.bottom, theme.inlineRowVerticalPadding)
            }
        }
        .trainerGroupedRows()
    }
}
