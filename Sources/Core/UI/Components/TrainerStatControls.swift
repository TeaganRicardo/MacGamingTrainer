import SwiftUI

/// A named feature can share the header with a numeric value without implying a fixed target.
package struct TrainerMetricFeatureLock: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let title: String
    let state: TrainerFeaturePresentation
    let help: String
    let accessibilityIdentifier: String?
    let action: () -> Void

    package init(title: String, state: TrainerFeaturePresentation, help: String, accessibilityIdentifier: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.state = state
        self.help = help
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }

    package var body: some View {
        let selected = state.supported && state.enabled
        let hint = [title, help, state.helpText(using: localization)].filter { !$0.isEmpty }.joined(separator: "\n")
        TrainerLockButton(title: title, locked: selected, enabled: state.isInteractive, accessibilityIdentifier: accessibilityIdentifier, action: action)
            .environment(\.trainerLockAwaitingEffect, selected && state.phase != .active)
            .help(hint)
    }
}

/// Primary header-slot contract for every shared metric card.
/// Writable cards expose a unified lock (`.lock` or `.feature`); read-only
/// telemetry and editable cards without a declared real lock reserve `.readOnly`.
/// This describes the accessory, not the numeric field. Reset-to-default actions
/// are intentionally excluded from the primary slot and belong in secondary
/// context menus (`TrainerMetricResetAction`).
package enum TrainerMetricAccessory {
    case lock(locked: Bool, awaitingEffect: Bool = false, enabled: Bool, accessibilityIdentifier: String? = nil, action: () -> Void)
    case feature(TrainerMetricFeatureLock)
    case readOnly(detail: String? = nil)

    var isInteractiveLock: Bool {
        switch self {
        case .lock(_, _, let enabled, _, _): enabled
        case .feature(let feature): feature.state.isInteractive
        case .readOnly: false
        }
    }
}

/// Secondary reset-to-default action rendered inside a metric card's context menu.
package struct TrainerMetricResetAction {
    package let label: String
    package let enabled: Bool
    package let action: () -> Void

    package init(label: String, enabled: Bool, action: @escaping () -> Void) {
        self.label = label
        self.enabled = enabled
        self.action = action
    }
}

private struct TrainerMetricAccessoryView: View {
    let title: String
    let accessory: TrainerMetricAccessory

    var body: some View {
        switch accessory {
        case .feature(let feature):
            feature
        case .lock(let locked, let awaitingEffect, let enabled, let accessibilityIdentifier, let action):
            TrainerLockButton(
                title: title,
                locked: locked,
                enabled: enabled,
                accessibilityIdentifier: accessibilityIdentifier,
                action: action
            )
            .environment(\.trainerLockAwaitingEffect, awaitingEffect)
        case .readOnly(let detail):
            ZStack(alignment: .trailing) {
                // Reserve the same header footprint on read-only cards.
                TrainerLockSlot()
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func trainerMetricResetContextMenu(_ resetAction: TrainerMetricResetAction?) -> some View {
        if let resetAction {
            self.contextMenu {
                Button(resetAction.label, action: resetAction.action)
                    .disabled(!resetAction.enabled)
            }
        } else {
            self
        }
    }
}

package struct TrainerVitalMetricCard<Field: Hashable>: View {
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
    let editable: Bool
    let maximumEditable: Bool
    let maximumFieldEnabled: Bool
    let maximumGeneration: UInt64?
    let maximumIssue: String?
    let accessory: TrainerMetricAccessory
    let resetAction: TrainerMetricResetAction?

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        current: Binding<String>,
        maximum: Binding<String>,
        focus: Binding<Field?>,
        currentField: Field,
        onCurrentCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text },
        onMaximumCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text },
        maximumField: Field,
        editable: Bool,
        maximumEditable: Bool = true,
        maximumFieldEnabled: Bool? = nil,
        maximumGeneration: UInt64? = nil,
        maximumIssue: String? = nil,
        accessory: TrainerMetricAccessory,
        resetAction: TrainerMetricResetAction? = nil
    ) {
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
        self.editable = editable
        self.maximumEditable = maximumEditable
        self.maximumGeneration = maximumGeneration
        self.maximumIssue = maximumIssue
        self.maximumFieldEnabled = maximumFieldEnabled ?? editable
        self.accessory = accessory
        self.resetAction = resetAction
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            TrainerMetricAccessoryView(title: title, accessory: accessory)
        } content: {
            HStack(spacing: 2) {
                TrainerTextField(
                    title: "—",
                    text: $current,
                    accessibilityIdentifier: title + ".current",
                    onEditingChanged: TrainerTextField.editingTracker(focus, equals: currentField),
                    onCommit: onCurrentCommit,
                    style: .plain,
                    alignment: .center,
                    font: TrainerTextField.metricFont(size: 19)
                )
                .frame(minWidth: 54, maxWidth: .infinity)
                .disabled(!editable)
                Text("/")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                if maximumEditable {
                    TrainerTextField(
                        title: "—",
                        text: $maximum,
                        accessibilityIdentifier: title + ".maximum",
                        onEditingChanged: TrainerTextField.editingTracker(focus, equals: maximumField),
                        onCommit: onMaximumCommit,
                        style: .plain,
                        alignment: .center,
                        font: TrainerTextField.metricFont(size: 19)
                    )
                    .frame(minWidth: 54, maxWidth: .infinity)
                    .disabled(!maximumFieldEnabled)
                    .transformEnvironment(\.trainerDraftGeneration) { if let maximumGeneration { $0 = maximumGeneration } }
                    .transformEnvironment(\.trainerUnavailableFieldHelp) { if maximumGeneration != nil { $0 = maximumIssue } }
                } else {
                    Text(maximum.isEmpty ? "—" : maximum)
                        .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.72)
                        .truncationMode(.tail)
                        .frame(minWidth: 54, maxWidth: .infinity)
                }
            }
        }
        .trainerMetricResetContextMenu(resetAction)
    }
}

package struct TrainerAmountMetricCard<Field: Hashable>: View {
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let editable: Bool
    let placeholder: String
    let accessory: TrainerMetricAccessory
    let resetAction: TrainerMetricResetAction?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        text: Binding<String>,
        focus: Binding<Field?>,
        focusValue: Field,
        editable: Bool,
        placeholder: String = "—",
        accessory: TrainerMetricAccessory,
        resetAction: TrainerMetricResetAction? = nil,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.editable = editable
        self.placeholder = placeholder
        self.accessory = accessory
        self.resetAction = resetAction
        self.onCommit = onCommit
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            TrainerMetricAccessoryView(title: title, accessory: accessory)
        } content: {
            TrainerTextField(
                title: placeholder,
                text: $text,
                accessibilityIdentifier: title,
                onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue),
                onCommit: onCommit,
                style: .plain,
                alignment: .center,
                font: TrainerTextField.metricFont(size: 20)
            )
            .frame(maxWidth: .infinity, alignment: .center)
            .disabled(!editable)
        }
        .trainerMetricResetContextMenu(resetAction)
    }
}

package struct TrainerCounterMetricCard<Field: Hashable>: View {
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let accessory: TrainerMetricAccessory
    let detail: String?
    let resetAction: TrainerMetricResetAction?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }
    let editable: Bool

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        text: Binding<String>,
        focus: Binding<Field?>,
        focusValue: Field,
        accessory: TrainerMetricAccessory,
        detail: String? = nil,
        resetAction: TrainerMetricResetAction? = nil,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text },
        editable: Bool
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.accessory = accessory
        self.detail = detail
        self.resetAction = resetAction
        self.onCommit = onCommit
        self.editable = editable
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint) {
            TrainerMetricAccessoryView(title: title, accessory: accessory)
        } content: {
            HStack(spacing: 4) {
                TrainerTextField(
                title: "—",
                text: $text,
                accessibilityIdentifier: title,
                onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue),
                onCommit: onCommit,
                style: .plain,
                alignment: .center,
                font: TrainerTextField.metricFont(size: 20)
            )
            .frame(maxWidth: .infinity, alignment: .center)
                .disabled(!editable)
                if let detail {
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.75).truncationMode(.tail)
                        .help(detail)
                }
            }
        }
        .trainerMetricResetContextMenu(resetAction)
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
        case .perSecond: "/" + localization.string("host.unit.seconds")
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

    let supported: Bool
    let available: Bool
    let editable: Bool
    let accessory: TrainerMetricAccessory
    let resetAction: TrainerMetricResetAction?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color? = nil,
        text: Binding<String>,
        focus: Binding<Field?>,
        focusValue: Field,
        unit: TrainerStatMetricUnit,
        observedReading: String? = nil,
        accessibilityIdentifier: String? = nil,
        supported: Bool,
        available: Bool,
        editable: Bool,
        accessory: TrainerMetricAccessory,
        resetAction: TrainerMetricResetAction? = nil,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.unit = unit
        self.observedReading = observedReading
        self.accessibilityIdentifier = accessibilityIdentifier
        self.supported = supported
        self.available = available
        self.editable = editable
        self.accessory = accessory
        self.resetAction = resetAction
        self.onCommit = onCommit
    }

    private var isEditable: Bool { editable && supported }

    package var body: some View {
        let suffix = unit.suffix(using: localization)
        TrainerMetricCard(title: title, icon: icon, tint: tint ?? theme.accent) {
            TrainerMetricAccessoryView(title: title, accessory: accessory)
        } content: {
            TrainerMetricStatField(
                title: title,
                text: $text,
                focus: focus,
                focusValue: focusValue,
                suffix: observedReading.map { suffix + " → " + $0 } ?? suffix,
                accessibilityIdentifier: accessibilityIdentifier,
                enabled: isEditable,
                onCommit: onCommit
            )
        }
        .trainerMetricResetContextMenu(resetAction)
        // A pre-editable or lockable metric stays at full contrast while awaiting a live reading.
        .opacity(supported ? (available || isEditable || accessory.isInteractiveLock ? 1 : theme.unavailableOpacity) : theme.disabledOpacity)
    }
}

/// Numeric multiplier metric. Same card geometry, typography and suffix
/// treatment as `TrainerStatMetricCard`. The header slot is reserved for
/// `TrainerMetricAccessory` (unified lock); reset-to-default belongs in
/// `resetAction` (context menu).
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
    let placeholder: String
    let fieldHelp: String?
    let accessory: TrainerMetricAccessory
    let resetAction: TrainerMetricResetAction?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color? = nil,
        text: Binding<String>,
        focus: Binding<Field?>,
        focusValue: Field,
        meaning: TrainerPercentField.Meaning,
        accessibilityIdentifier: String,
        editable: Bool,
        placeholder: String,
        fieldHelp: String?,
        accessory: TrainerMetricAccessory,
        resetAction: TrainerMetricResetAction? = nil,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.meaning = meaning
        self.accessibilityIdentifier = accessibilityIdentifier
        self.editable = editable
        self.placeholder = placeholder
        self.fieldHelp = fieldHelp
        self.accessory = accessory
        self.resetAction = resetAction
        self.onCommit = onCommit
    }

    @MainActor private var suffix: String {
        if case .addedPoints = meaning { return localization.string("host.percent.points") }
        return "%"
    }

    var body: some View {
        let suffix = self.suffix
        TrainerMetricCard(title: title, icon: icon, tint: tint ?? theme.accent) {
            TrainerMetricAccessoryView(title: title, accessory: accessory)
        } content: {
            TrainerMetricStatField(
                title: title,
                text: $text,
                focus: focus,
                focusValue: focusValue,
                suffix: suffix,
                accessibilityIdentifier: accessibilityIdentifier,
                enabled: editable,
                placeholder: placeholder,
                fieldHelp: fieldHelp,
                onCommit: onCommit
            )
        }
        .trainerMetricResetContextMenu(resetAction)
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

    let enabled: Bool
    var placeholder = "—"
    var fieldHelp: String? = nil
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    var body: some View {
        HStack(spacing: TrainerTheme.inlinePairSpacing) {
            TrainerTextField(
                title: placeholder,
                text: $text,
                accessibilityIdentifier: accessibilityIdentifier ?? title,
                helpText: fieldHelp,
                onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue),
                onCommit: onCommit,
                style: .plain,
                alignment: .center,
                font: TrainerTextField.metricFont(size: 20)
            )
            .frame(
                minWidth: suffix == "%" ? theme.resourceFieldWidth : max(theme.compactFieldWidth, 72),
                maxWidth: suffix.isEmpty ? .infinity : max(theme.resourceFieldWidth, 128)
            )
            .layoutPriority(1)
            .disabled(!enabled)
            if !suffix.isEmpty {
                Text(suffix)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)
            }
        }
    }
}
