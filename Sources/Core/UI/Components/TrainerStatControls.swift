import SwiftUI

/// Metric headers distinguish a fixed numeric target from a named feature shared with another row.
package enum TrainerMetricControl {
    case none
    case lock(locked: Bool, enabled: Bool, action: () -> Void)
    case feature(title: String, state: TrainerFeatureControlState, help: String, action: () -> Void)

    @MainActor @ViewBuilder
    func view(title: String) -> some View {
        switch self {
        case .none:
            TrainerLockSlot()
        case let .lock(locked, enabled, action):
            TrainerLockButton(title: title, locked: locked, enabled: enabled, action: action)
        case let .feature(label, state, help, action):
            let hint = [label, help, state.helpText].filter { !$0.isEmpty }.joined(separator: "\n")
            TrainerCheckboxControl(title: label, isOn: state.isOn, enabled: state.isInteractive, tint: state.indicatorColor) { _ in action() }
                .labelsHidden()
                .accessibilityLabel(label)
                .accessibilityHelp(hint)
                .help(hint)
                .frame(width: 26, height: 24)
        }
    }
}

package struct TrainerVitalMetricCard<Field: Hashable>: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    @Binding var current: String
    @Binding var maximum: String
    let focus: Binding<Field?>
    let currentField: Field
    var onCurrentCommit: (TrainerTextField.Completion) -> String = { $0.text }
    var onMaximumCommit: (TrainerTextField.Completion) -> String = { $0.text }
    let maximumField: Field
    let control: TrainerMetricControl
    let editable: Bool
    let maximumEditable: Bool
    let maximumFieldEnabled: Bool
    let currentObserved: Bool?
    let maximumObserved: Bool?

    package init(title: String, icon: TrainerSemanticIcon, tint: Color, current: Binding<String>, maximum: Binding<String>, focus: Binding<Field?>, currentField: Field, onCurrentCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, onMaximumCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, maximumField: Field, control: TrainerMetricControl, editable: Bool, maximumEditable: Bool = true, maximumFieldEnabled: Bool? = nil, currentObserved: Bool? = nil, maximumObserved: Bool? = nil) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._current = current
        self._maximum = maximum
        self.focus = focus
        self.currentField = currentField
        self.onCurrentCommit = onCurrentCommit
        self.onMaximumCommit = onMaximumCommit
        self.maximumField = maximumField
        self.control = control
        self.editable = editable
        self.maximumEditable = maximumEditable
        self.maximumFieldEnabled = maximumFieldEnabled ?? editable
        self.currentObserved = currentObserved
        self.maximumObserved = maximumObserved
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            control.view(title: title)
        } content: {
            HStack(spacing: 2) {
                TrainerTextField(title: "—", text: currentObserved == false ? .constant("") : $current, accessibilityLabel: localization.localized("host.input.currentValue", arguments: [title]), onEditingChanged: TrainerTextField.editingTracker(focus, equals: currentField), onCommit: onCurrentCommit, style: .plain, alignment: .center, font: TrainerTextField.metricFont(size: 19))
                    .frame(width: 54)
                    .disabled(!editable)
                    .id(currentObserved)
                Text("/").foregroundStyle(.secondary)
                if maximumEditable {
                    TrainerTextField(title: "—", text: maximumObserved == false ? .constant("") : $maximum, accessibilityLabel: localization.localized("host.input.maximumValue", arguments: [title]), onEditingChanged: TrainerTextField.editingTracker(focus, equals: maximumField), onCommit: onMaximumCommit, style: .plain, alignment: .center, font: TrainerTextField.metricFont(size: 19))
                        .frame(width: 54)
                        .disabled(!maximumFieldEnabled)
                        .id(maximumObserved)
                } else {
                    Text(maximum.isEmpty ? "—" : maximum)
                        .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 54)
                        .accessibilityLabel(localization.localized("host.input.maximumValue", arguments: [title]))
                }
            }
        }
    }
}

package struct TrainerAmountMetricCard<Field: Hashable>: View {
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let locked: Bool
    let editable: Bool
    let lockEnabled: Bool
    let placeholder: String
    let observed: Bool?
    let onLock: () -> Void
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        text: Binding<String>,
        focus: Binding<Field?>,
        focusValue: Field,
        locked: Bool,
        editable: Bool,
        lockEnabled: Bool = true,
        lockEditable: Bool? = nil,
        placeholder: String = "—",
        observed: Bool? = nil,
        onLock: @escaping () -> Void,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.locked = locked
        self.editable = editable
        self.lockEnabled = lockEnabled && (lockEditable ?? editable)
        self.placeholder = placeholder
        self.observed = observed
        self.onLock = onLock
        self.onCommit = onCommit
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            TrainerLockButton(title: title, locked: locked, enabled: lockEnabled, action: onLock)
        } content: {
            TrainerTextField(title: placeholder, text: observed == false ? .constant("") : $text, accessibilityLabel: title, onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue), onCommit: onCommit, style: .plain, alignment: .center, font: TrainerTextField.metricFont(size: 20))
                .frame(maxWidth: .infinity, alignment: .center)
                .disabled(!editable)
                .id(observed)
        }
    }
}

package struct TrainerCounterMetricCard<Field: Hashable>: View {
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let control: TrainerMetricControl
    let detail: String?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }
    let editable: Bool
    let observed: Bool?

    package init(title: String, icon: TrainerSemanticIcon, tint: Color, text: Binding<String>, focus: Binding<Field?>, focusValue: Field, detail: String?, control: TrainerMetricControl = .none, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, editable: Bool, observed: Bool? = nil) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.control = control
        self.detail = detail
        self.onCommit = onCommit
        self.editable = editable
        self.observed = observed
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            if let detail {
                ZStack(alignment: .trailing) {
                    TrainerLockSlot()
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                control.view(title: title)
            }
        } content: {
            TrainerTextField(title: "—", text: observed == false ? .constant("") : $text, accessibilityLabel: title, onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue), onCommit: onCommit, style: .plain, alignment: .center, font: TrainerTextField.metricFont(size: 20))
                .frame(maxWidth: .infinity, alignment: .center)
                .disabled(!editable)
                .id(observed)
        }
    }
}

package struct TrainerStatMetricCard<Field: Hashable>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color?
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let suffix: String
    let locked: Bool
    let supported: Bool
    let available: Bool
    let editable: Bool
    let lockEnabled: Bool
    let observed: Bool?
    let onLock: (() -> Void)?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    package init(title: String, icon: TrainerSemanticIcon, tint: Color? = nil, text: Binding<String>, focus: Binding<Field?>, focusValue: Field, suffix: String, locked: Bool = false, supported: Bool, available: Bool, editable: Bool, lockEnabled: Bool = true, observed: Bool? = nil, onLock: (() -> Void)? = nil, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.suffix = suffix
        self.locked = locked
        self.supported = supported
        self.available = available
        self.editable = editable
        self.lockEnabled = lockEnabled
        self.observed = observed
        self.onLock = onLock
        self.onCommit = onCommit
    }

    private var isEditable: Bool { editable && supported && available }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint ?? theme.accent) {
            if let onLock {
                TrainerLockButton(title: title, locked: locked, enabled: isEditable && lockEnabled, action: onLock)
            } else {
                TrainerLockSlot()
            }
        } content: {
            TrainerMetricStatField(
                title: title,
                text: $text,
                focus: focus,
                focusValue: focusValue,
                suffix: suffix,
                enabled: isEditable,
                onCommit: onCommit
            )
            .id(observed)
        }
        .opacity(supported ? (available ? 1 : theme.unavailableOpacity) : theme.disabledOpacity)
    }
}

/// Numeric multiplier metric. Same card geometry, typography and suffix
/// treatment as `TrainerStatMetricCard`, without the lock accessory: a
/// multiplier carries no lock, so the header row is the label alone.
struct TrainerMultiplierMetricCard<Field: Hashable>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color?
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let suffix: String
    let editable: Bool
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    init(title: String, icon: TrainerSemanticIcon, tint: Color? = nil, text: Binding<String>, focus: Binding<Field?>, focusValue: Field, suffix: String, editable: Bool, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.suffix = suffix
        self.editable = editable
        self.onCommit = onCommit
    }

    var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint ?? theme.accent) {
            // Reserve the lock button's footprint so this card keeps the same
            // header height as its locked siblings in the same grid row.
            TrainerLockSlot()
        } content: {
            TrainerMetricStatField(
                title: title,
                text: $text,
                focus: focus,
                focusValue: focusValue,
                suffix: suffix,
                enabled: editable,
                onCommit: onCommit
            )
        }
    }
}

/// Shared centered numeric value field and unit suffix for stat and multiplier cards.
private struct TrainerMetricStatField<Field: Hashable>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let suffix: String
    let enabled: Bool
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    var body: some View {
        HStack(spacing: TrainerTheme.inlinePairSpacing) {
            TrainerTextField(
                title: "—",
                text: $text,
                accessibilityLabel: title,
                onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue),
                onCommit: onCommit,
                style: .plain,
                alignment: .center,
                font: TrainerTextField.metricFont(size: 20)
            )
            .frame(width: theme.compactFieldWidth)
            .disabled(!enabled)
            if !suffix.isEmpty {
                Text(suffix).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
