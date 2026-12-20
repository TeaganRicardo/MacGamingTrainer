import SwiftUI
import Observation

/// Presentation only: identify the exact button awaiting its own reply.
@MainActor @Observable
package final class TrainerMetricLockRequests<Key: Hashable> {
    private var requests: [Key: (owner: UInt64, id: UUID)] = [:]

    package init() {}

    package func contains(_ key: Key, owner: UInt64) -> Bool { requests[key]?.owner == owner }

    package func begin(_ key: Key, owner: UInt64) -> () -> Void {
        let id = UUID()
        requests[key] = (owner, id)
        return { [weak self] in
            guard self?.requests[key]?.id == id else { return }
            self?.requests.removeValue(forKey: key)
        }
    }
}

/// A named feature can share the header with a numeric value without implying a fixed target.
package struct TrainerMetricFeatureLock: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let title: String
    let state: TrainerFeaturePresentation
    let help: String
    let action: () -> Void

    package init(title: String, state: TrainerFeaturePresentation, help: String, action: @escaping () -> Void) {
        self.title = title
        self.state = state
        self.help = help
        self.action = action
    }

    package var body: some View {
        let hint = [title, help, state.helpText(using: localization)].filter { !$0.isEmpty }.joined(separator: "\n")
        TrainerLockButton(title: title, locked: state.enabled, enabled: state.isInteractive, action: action)
            .environment(\.trainerLockAwaitingEffect, state.supported && state.enabled && state.phase != .active)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: localization.string(state.enabled ? "host.metricLock.selected" : "host.metricLock.notSelected")))
            .accessibilityHint(Text(verbatim: hint))
            .help(hint)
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
    let locked: Bool
    let editable: Bool
    let maximumEditable: Bool
    let maximumFieldEnabled: Bool
    let lockEditable: Bool
    let feature: TrainerMetricFeatureLock?
    let currentObserved: Bool?
    let maximumObserved: Bool?
    let onLock: (() -> Void)?

    package init(title: String, icon: TrainerSemanticIcon, tint: Color, current: Binding<String>, maximum: Binding<String>, focus: Binding<Field?>, currentField: Field, onCurrentCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, onMaximumCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, maximumField: Field, locked: Bool = false, editable: Bool, maximumEditable: Bool = true, maximumFieldEnabled: Bool? = nil, lockEditable: Bool? = nil, feature: TrainerMetricFeatureLock? = nil, currentObserved: Bool? = nil, maximumObserved: Bool? = nil, onLock: (() -> Void)? = nil) {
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
        self.locked = locked
        self.editable = editable
        self.maximumEditable = maximumEditable
        self.maximumFieldEnabled = maximumFieldEnabled ?? editable
        self.lockEditable = lockEditable ?? editable
        self.feature = feature
        self.currentObserved = currentObserved
        self.maximumObserved = maximumObserved
        self.onLock = onLock
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            if let feature {
                feature
            } else if let onLock {
                TrainerLockButton(title: title, locked: locked, enabled: lockEditable, action: onLock)
            } else {
                TrainerLockSlot()
            }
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
    let detail: String?
    let feature: TrainerMetricFeatureLock?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }
    let editable: Bool
    let observed: Bool?

    package init(title: String, icon: TrainerSemanticIcon, tint: Color, text: Binding<String>, focus: Binding<Field?>, focusValue: Field, detail: String?, feature: TrainerMetricFeatureLock? = nil, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, editable: Bool, observed: Bool? = nil) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.detail = detail
        self.feature = feature
        self.onCommit = onCommit
        self.editable = editable
        self.observed = observed
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            if let feature {
                feature
            } else {
                ZStack(alignment: .trailing) {
                    // Reserve the same header footprint on cards without a feature.
                    TrainerLockSlot()
                    if let detail {
                        Text(detail).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        } content: {
            TrainerTextField(title: "—", text: observed == false ? .constant("") : $text, accessibilityLabel: title, onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue), onCommit: onCommit, style: .plain, alignment: .center, font: TrainerTextField.metricFont(size: 20))
                .frame(maxWidth: .infinity, alignment: .center)
                .disabled(!editable)
                .id(observed)
        }
    }
}

/// The editor declares its unit; an observed reading is a separate annotation.
package enum TrainerStatMetricUnit {
    case count, capacity(Int), seconds, perSecond, percent(TrainerPercentField)

    @MainActor func suffix(using localization: TrainerLocalizationStore) -> String {
        switch self {
        case .count: ""
        case .capacity(let maximum): "/ \(maximum)"
        case .seconds: localization.string("host.unit.seconds")
        case .perSecond: "/s"
        case .percent(let field): field.meaning == .addedPoints ? localization.string("host.percent.points") : "%"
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
    let unit: TrainerStatMetricUnit
    let observedReading: String?
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let accessibilityIdentifier: String?
    let accessibilityLabel: String?
    let locked: Bool
    let supported: Bool
    let available: Bool
    let editable: Bool
    let lockEnabled: Bool
    let feature: TrainerMetricFeatureLock?
    let observed: Bool?
    let onLock: (() -> Void)?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    package init(title: String, icon: TrainerSemanticIcon, tint: Color? = nil, text: Binding<String>,
                 focus: Binding<Field?>, focusValue: Field, unit: TrainerStatMetricUnit,
                 observedReading: String? = nil, accessibilityIdentifier: String? = nil,
                 accessibilityLabel: String? = nil, locked: Bool = false, supported: Bool, available: Bool,
                 editable: Bool, lockEnabled: Bool = true, feature: TrainerMetricFeatureLock? = nil,
                 observed: Bool? = nil, onLock: (() -> Void)? = nil,
                 onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.unit = unit
        self.observedReading = observedReading
        self.accessibilityIdentifier = accessibilityIdentifier
        self.accessibilityLabel = accessibilityLabel
        self.locked = locked
        self.supported = supported
        self.available = available
        self.editable = editable
        self.lockEnabled = lockEnabled
        self.feature = feature
        self.observed = observed
        self.onLock = onLock
        self.onCommit = onCommit
    }

    private var isEditable: Bool { editable && supported && available }

    package var body: some View {
        let suffix = unit.suffix(using: localization)
        TrainerMetricCard(title: title, icon: icon, tint: tint ?? theme.accent) {
            if let feature {
                feature
            } else if let onLock {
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
                suffix: observedReading.map { suffix + " → " + $0 } ?? suffix,
                accessibilityIdentifier: accessibilityIdentifier,
                accessibilityLabel: accessibilityLabel,
                enabled: isEditable,
                onCommit: onCommit
            )
            .id(observed)
        }
        // A named feature can be armed while its live amount is unavailable.
        .opacity(supported ? (available || feature != nil ? 1 : theme.unavailableOpacity) : theme.disabledOpacity)
    }
}

/// Numeric multiplier metric. Same card geometry, typography and suffix
/// treatment as `TrainerStatMetricCard`, without the lock accessory: a
/// multiplier carries no lock, so the header row is the label alone.
struct TrainerMultiplierMetricCard<Field: Hashable>: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color?
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let meaning: TrainerPercentField.Meaning
    let accessibilityIdentifier: String
    let editable: Bool
    let reset: (label: String, enabled: Bool, action: () -> Void)?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    init(title: String, icon: TrainerSemanticIcon, tint: Color? = nil, text: Binding<String>, focus: Binding<Field?>, focusValue: Field, meaning: TrainerPercentField.Meaning, accessibilityIdentifier: String, editable: Bool,
         reset: (label: String, enabled: Bool, action: () -> Void)?, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.meaning = meaning
        self.accessibilityIdentifier = accessibilityIdentifier
        self.editable = editable
        self.reset = reset
        self.onCommit = onCommit
    }

    @MainActor private var suffix: String {
        if case .addedPoints = meaning { return localization.string("host.percent.points") }
        return "%"
    }

    var body: some View {
        let suffix = self.suffix
        TrainerMetricCard(title: title, icon: icon, tint: tint ?? theme.accent) {
            if let reset {
                TrainerResetButton(title: reset.label, enabled: editable && reset.enabled, action: reset.action)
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
                accessibilityIdentifier: accessibilityIdentifier,
                accessibilityLabel: suffix == "%"
                    ? localization.localized("host.percent.accessibility", arguments: [title]) : nil,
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
    let accessibilityIdentifier: String?
    let accessibilityLabel: String?
    let enabled: Bool
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    var body: some View {
        HStack(spacing: TrainerTheme.inlinePairSpacing) {
            TrainerTextField(
                title: "—",
                text: $text,
                accessibilityLabel: accessibilityLabel ?? title,
                accessibilityIdentifier: accessibilityIdentifier,
                onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue),
                onCommit: onCommit,
                style: .plain,
                alignment: .center,
                font: TrainerTextField.metricFont(size: 20)
            )
            .frame(width: suffix == "%" ? theme.resourceFieldWidth : theme.compactFieldWidth)
            .disabled(!enabled)
            if !suffix.isEmpty {
                Text(suffix).font(.caption).foregroundStyle(.secondary).accessibilityHidden(suffix == "%")
            }
        }
    }
}
