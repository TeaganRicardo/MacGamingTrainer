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
                        .help(detail)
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

/// The native field of every metric card. A card adds only its text, name and
/// place, so editing, fitting and the help with the complete value are the same on all.
private struct TrainerMetricNumberField<Field: Hashable>: View {
    let accessibilityIdentifier: String
    let accessibilityLabel: String
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    var size: CGFloat = 20
    var placeholder = "—"
    var helpText: String? = nil
    let enabled: Bool
    let onCommit: (TrainerTextField.Completion) -> String

    var body: some View {
        TrainerTextField(
            title: placeholder,
            text: $text,
            accessibilityIdentifier: accessibilityIdentifier,
            accessibilityLabel: accessibilityLabel,
            helpText: helpText,
            onEditingChanged: TrainerTextField.editingTracker(focus, equals: focusValue),
            onCommit: onCommit,
            style: .plain,
            alignment: .center,
            font: TrainerTextField.metricFont(size: size), roundNumericReading: true
        )
        .disabled(!enabled)
    }
}

/// Places a current value, a separator and a maximum. The values share the
/// width equally until one needs more, then by length, so both stay one size.
private struct TrainerVitalValueLayout: Layout {
    private static let spacing: CGFloat = 2
    private static let minimumValueWidth: CGFloat = 54
    let current: CGFloat
    let maximum: CGFloat

    init(current: String, maximum: String, font: NSFont) {
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width + 4 }
        self.current = width(current)
        self.maximum = width(maximum)
    }

    private func widths(in total: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        let separator = subviews[1].sizeThatFits(.unspecified).width, floor = Self.minimumValueWidth
        guard let total else { return [max(current, floor), separator, max(maximum, floor)] }
        let values = max(0, total - separator - 2 * Self.spacing), half = values / 2
        let first = max(current, maximum) <= half || half <= floor ? half
            : min(max(values * current / (current + maximum), floor), values - floor)
        return [first, separator, values - first]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(in: proposal.width.flatMap { $0.isFinite ? $0 : nil }, subviews)
        let height = zip(subviews, widths).map { $0.sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: widths.reduce(2 * Self.spacing, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(in: bounds.width, subviews)) {
            view.place(at: CGPoint(x: x + width / 2, y: bounds.midY), anchor: .center,
                       proposal: .init(width: width, height: bounds.height))
            x += width + Self.spacing
        }
    }
}

package struct TrainerVitalMetricCard<Field: Hashable>: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    let labelHelp: String?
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

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        labelHelp: String? = nil,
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
        accessory: TrainerMetricAccessory
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.labelHelp = labelHelp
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
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint, labelHelp: labelHelp) {
            TrainerMetricAccessoryView(title: title, accessory: accessory)
        } content: {
            let size: CGFloat = 19
            TrainerVitalValueLayout(
                current: focus.wrappedValue == currentField ? current : TrainerJSONNumericInput.readingText(current),
                maximum: focus.wrappedValue == maximumField ? maximum : TrainerJSONNumericInput.readingText(maximum),
                font: TrainerTextField.metricFont(size: size)) {
                TrainerMetricNumberField(
                    accessibilityIdentifier: title + ".current",
                    accessibilityLabel: localization.localized("host.metric.currentValue", arguments: [title]),
                    text: $current, focus: focus, focusValue: currentField, size: size,
                    enabled: editable, onCommit: onCurrentCommit
                )
                Text("/")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                if maximumEditable {
                    TrainerMetricNumberField(
                        accessibilityIdentifier: title + ".maximum",
                        accessibilityLabel: localization.localized("host.metric.maximumValue", arguments: [title]),
                        text: $maximum, focus: focus, focusValue: maximumField, size: size,
                        enabled: maximumFieldEnabled, onCommit: onMaximumCommit
                    )
                    .transformEnvironment(\.trainerDraftGeneration) { if let maximumGeneration { $0 = maximumGeneration } }
                    .transformEnvironment(\.trainerUnavailableFieldHelp) { if maximumGeneration != nil { $0 = maximumIssue } }
                } else {
                    // Only released packs still have a maximum that cannot be edited.
                    Text(maximum.isEmpty ? "—" : maximum)
                        .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(TrainerTextField.minimumScale)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity)
                        .help(maximum)
                }
            }
        }
    }
}

package struct TrainerCounterMetricCard<Field: Hashable>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    let labelHelp: String?
    @Binding var text: String
    let focus: Binding<Field?>
    let focusValue: Field
    let accessory: TrainerMetricAccessory
    let detail: String?
    /// Capacity is a presentation annotation; its appearance must not replace the editor.
    let capacity: Int?
    let available: Bool
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }
    let editable: Bool

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color,
        labelHelp: String? = nil,
        text: Binding<String>,
        focus: Binding<Field?>,
        focusValue: Field,
        accessory: TrainerMetricAccessory,
        detail: String? = nil,
        capacity: Int? = nil,
        available: Bool = true,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text },
        editable: Bool
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.labelHelp = labelHelp
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.accessory = accessory
        self.detail = detail
        self.capacity = capacity
        self.available = available
        self.onCommit = onCommit
        self.editable = editable
    }

    package var body: some View {
        TrainerMetricCard(title: title, icon: icon, tint: tint, labelHelp: labelHelp) {
            TrainerMetricAccessoryView(title: title, accessory: accessory)
        } content: {
            HStack(spacing: capacity == nil ? 4 : TrainerTheme.inlinePairSpacing) {
                TrainerMetricNumberField(
                    accessibilityIdentifier: title, accessibilityLabel: title,
                    text: $text, focus: focus, focusValue: focusValue, enabled: editable, onCommit: onCommit
                )
                .frame(minWidth: capacity == nil ? nil : max(theme.compactFieldWidth, 72),
                       maxWidth: capacity == nil ? .infinity : max(theme.resourceFieldWidth, 128), alignment: .center)
                .layoutPriority(capacity == nil ? 0 : 1)
                if let annotation = capacity.map({ "/ \($0)" }) ?? detail {
                    Text(annotation).font(capacity == nil ? .caption2 : .caption).foregroundStyle(.secondary)
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.75).truncationMode(.tail)
                        .help(capacity == nil ? annotation : (labelHelp ?? title))
                }
            }
        }
        .opacity(capacity == nil || available || editable || accessory.isInteractiveLock ? 1 : theme.unavailableOpacity)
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
        case .percent: "%"
        }
    }
}

package struct TrainerStatMetricCard<Field: Hashable>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color?
    let labelHelp: String?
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
    let placeholder: String
    let fieldHelp: String?
    let accessory: TrainerMetricAccessory
    let resetAction: TrainerMetricResetAction?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        tint: Color? = nil,
        labelHelp: String? = nil,
        text: Binding<String>,
        focus: Binding<Field?>,
        focusValue: Field,
        unit: TrainerStatMetricUnit,
        observedReading: String? = nil,
        accessibilityIdentifier: String? = nil,
        supported: Bool,
        available: Bool,
        editable: Bool,
        placeholder: String = "—",
        fieldHelp: String? = nil,
        accessory: TrainerMetricAccessory,
        resetAction: TrainerMetricResetAction? = nil,
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.labelHelp = labelHelp
        self._text = text
        self.focus = focus
        self.focusValue = focusValue
        self.unit = unit
        self.observedReading = observedReading
        self.accessibilityIdentifier = accessibilityIdentifier
        self.supported = supported
        self.available = available
        self.editable = editable
        self.placeholder = placeholder
        self.fieldHelp = fieldHelp
        self.accessory = accessory
        self.resetAction = resetAction
        self.onCommit = onCommit
    }

    private var isEditable: Bool { editable && supported }

    package var body: some View {
        let suffix = unit.suffix(using: localization)
        TrainerMetricCard(title: title, icon: icon, tint: tint ?? theme.accent, labelHelp: labelHelp) {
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
                placeholder: placeholder,
                fieldHelp: fieldHelp,
                labelHelp: labelHelp ?? title,
                onCommit: onCommit
            )
        }
        .trainerMetricResetContextMenu(resetAction)
        // A pre-editable or lockable metric stays at full contrast while awaiting a live reading.
        .opacity(supported ? (available || isEditable || accessory.isInteractiveLock ? 1 : theme.unavailableOpacity) : theme.disabledOpacity)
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
    let labelHelp: String
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }

    var body: some View {
        HStack(spacing: TrainerTheme.inlinePairSpacing) {
            TrainerMetricNumberField(
                accessibilityIdentifier: accessibilityIdentifier ?? title, accessibilityLabel: title,
                text: $text, focus: focus, focusValue: focusValue,
                placeholder: placeholder, helpText: fieldHelp, enabled: enabled, onCommit: onCommit
            )
            .frame(
                minWidth: suffix == "%" ? theme.resourceFieldWidth : max(theme.compactFieldWidth, 72),
                maxWidth: suffix.isEmpty ? .infinity : max(theme.resourceFieldWidth, 128)
            )
            .layoutPriority(1)
            if !suffix.isEmpty {
                Text(suffix)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(labelHelp)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)
            }
        }
    }
}
