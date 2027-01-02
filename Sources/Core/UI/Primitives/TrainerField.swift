import SwiftUI

package struct TrainerNumberField: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Binding var text: String
    let placeholder: String

    let accessibilityIdentifier: String?
    let accessibilityLabel: String?
    let width: CGFloat
    let enabled: Bool
    let alignment: TextAlignment
    let onCommit: (TrainerTextField.Completion) -> String
    let onEditingChanged: (Bool) -> Void

    package enum NumericContract {
        case count(basis: String)
        case percent(TrainerPercentField)
    }

    /// Custom module editors must declare their meaning. The existing editor
    /// owns validation, display, and conversion; this field only renders it.
    package init(numeric _: NumericContract, text: Binding<String>, placeholder: String = "host.value", accessibilityIdentifier: String? = nil, accessibilityLabel: String? = nil, width: CGFloat = 90, enabled: Bool = true, alignment: TextAlignment = .center, onEditingChanged: @escaping (Bool) -> Void = { _ in }, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }) {
        self.init(text: text, placeholder: placeholder,
                  accessibilityIdentifier: accessibilityIdentifier, accessibilityLabel: accessibilityLabel, width: width, enabled: enabled,
                  alignment: alignment, onEditingChanged: onEditingChanged, onCommit: onCommit)
    }

    init(text: Binding<String>, placeholder: String = "host.value", accessibilityIdentifier: String? = nil, accessibilityLabel: String? = nil, width: CGFloat = 90, enabled: Bool = true, alignment: TextAlignment = .center, onEditingChanged: @escaping (Bool) -> Void = { _ in }, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }) {
        self._text = text
        self.placeholder = placeholder

        self.accessibilityIdentifier = accessibilityIdentifier
        self.accessibilityLabel = accessibilityLabel
        self.width = width
        self.enabled = enabled
        self.alignment = alignment
        self.onCommit = onCommit
        self.onEditingChanged = onEditingChanged
    }

    package var body: some View {
        TrainerTextField(title: localization.presentation(placeholder), text: $text,
            accessibilityIdentifier: accessibilityIdentifier, accessibilityLabel: accessibilityLabel,
            onEditingChanged: onEditingChanged, onCommit: onCommit,
            alignment: alignment == .leading ? .left : (alignment == .trailing ? .right : .center))
            .trainerLocalizedFields(localization)
            .frame(width: width)
            .disabled(!enabled)
    }
}
