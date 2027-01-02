import SwiftUI

enum TrainerFeaturePhase: Equatable {
    case unsupported
    case off
    case active
    case pending
    case waiting
    case detached
    case mismatch
}

/// Desired-versus-observed state of one durable feature intent. A game module
/// supplies its own observations (support, activity, dormancy, an in-flight
/// intent and whether its runtime can apply one now); Core derives the shared
/// phase, tint and help so the same state reads the same in every game.
///
/// `activationPending` is request-scoped: true only while an explicit desired
/// intent request is in flight awaiting reply/observation (never a wall-clock timer).
package struct TrainerFeaturePresentation: Equatable {
    let enabled: Bool
    let supported: Bool
    let connected: Bool
    let active: Bool
    let dormant: Bool
    let activationPending: Bool
    let canActivate: Bool
    let canEditDesired: Bool
    private let unavailableReason: TrainerTextToken?

    package init(
        enabled: Bool,
        supported: Bool,
        connected: Bool,
        active: Bool,
        dormant: Bool,
        activationPending: Bool,
        canActivate: Bool,
        canEditDesired: Bool,
        unavailableReason: TrainerTextToken? = nil
    ) {
        self.enabled = enabled
        self.supported = supported
        self.connected = connected
        self.active = active
        self.dormant = dormant
        self.activationPending = activationPending
        self.canActivate = canActivate
        self.canEditDesired = canEditDesired
        self.unavailableReason = unavailableReason
    }

    /// A queued edit affects the switch and pending phase only. Activity
    /// always comes from the module's observation of the connected target.
    package init(
        acknowledged: Bool,
        pending: TrainerDesiredIntents<Bool>?,
        supported: Bool = true,
        connected: Bool,
        observedActive: Bool,
        dormant: Bool = false,
        canActivate: Bool,
        unavailableReason: TrainerTextToken?
    ) {
        self.init(
            enabled: supported && (pending?.visible ?? acknowledged),
            supported: supported,
            connected: connected,
            active: supported && connected && observedActive,
            dormant: dormant,
            activationPending: supported && pending != nil,
            canActivate: canActivate,
            canEditDesired: unavailableReason == nil,
            unavailableReason: unavailableReason
        )
    }

    var phase: TrainerFeaturePhase {
        guard supported else { return .unsupported }
        guard enabled else { return .off }
        guard connected else { return .detached }
        if active { return .active }
        if activationPending { return .pending }
        if dormant || !canActivate { return .waiting }
        return .mismatch
    }

    var isInteractive: Bool { supported && canEditDesired }
    var opacity: Double { supported ? 1 : TrainerTheme.standard.disabledOpacity }

    func tint(using theme: TrainerTheme) -> Color {
        switch phase {
        case .waiting, .mismatch: return theme.warning
        case .detached: return theme.warning
        case .active, .pending: return theme.accent
        case .unsupported, .off: return .secondary
        }
    }

    /// Language-neutral help copy. The Host resolves it, so this value stays
    /// comparable (no localized string inside a presentation struct) and a
    /// language switch re-renders without rebuilding the model.
    var helpToken: TrainerTextToken? {
        if !isInteractive, let unavailableReason { return unavailableReason }
        switch phase {
        case .waiting: return TrainerTextToken(key: "host.feature.phase.waiting")
        case .detached: return TrainerTextToken(key: "host.feature.phase.detached")
        case .mismatch: return TrainerTextToken(key: "host.feature.phase.mismatch")
        default: return nil
        }
    }

    /// Resolved help copy for call sites that already hold the Host store.
    @MainActor
    func helpText(using localization: TrainerLocalizationStore) -> String {
        guard let helpToken else { return "" }
        return localization.string(helpToken)
    }

    @MainActor
    package func trainerControlState(using theme: TrainerTheme, localization: TrainerLocalizationStore) -> TrainerFeatureControlState {
        TrainerFeatureControlState(
            isOn: enabled,
            isInteractive: isInteractive,
            canEditValue: canEditDesired,
            opacity: opacity,
            indicatorColor: tint(using: theme),
            helpText: helpText(using: localization),
            isWarning: phase == .waiting || phase == .mismatch
        )
    }
}

/// Pure presentation state for a feature control. Game modules translate their
/// own runtime/desired-state semantics into this visual state; Core never knows
/// why a feature is waiting, detached, unsupported, etc.
package struct TrainerFeatureControlState {
    package let isOn: Bool
    package let isInteractive: Bool
    let canEditValue: Bool
    package let opacity: Double
    package let indicatorColor: Color
    package let helpText: String
    let isWarning: Bool

    package init(isOn: Bool, isInteractive: Bool, canEditValue: Bool, opacity: Double, indicatorColor: Color, helpText: String, isWarning: Bool) {
        self.isOn = isOn
        self.isInteractive = isInteractive
        self.canEditValue = canEditValue
        self.opacity = opacity
        self.indicatorColor = indicatorColor
        self.helpText = helpText
        self.isWarning = isWarning
    }
}

struct TrainerFeatureToggleRow: View {
    let title: String
    let icon: TrainerSemanticIcon
    let state: TrainerFeatureControlState
    /// What the feature does. It belongs to the label: help on the whole row
    /// would replace the switch's own phase help.
    var helpText: String = ""
    let shortcutText: String?
    let toggleID: String
    let action: () -> Void

    init(title: String, icon: TrainerSemanticIcon, state: TrainerFeatureControlState, helpText: String = "", shortcutText: String?, toggleID: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.state = state
        self.helpText = helpText
        self.shortcutText = shortcutText
        self.toggleID = toggleID
        self.action = action
    }

    var body: some View {
        TrainerLabeledControlRow(title: title, icon: icon, tint: state.indicatorColor,
                                emphasized: state.isOn, opacity: state.opacity, helpText: helpText) {
            TrainerShortcutBadgeSlot(text: shortcutText, actionID: toggleID)
            TrainerToggleControl(
                title: title,
                isOn: state.isOn,
                enabled: state.isInteractive,
                helpText: state.helpText,
                tint: state.indicatorColor,
                identifier: "trainer.toggle." + toggleID,
                action: action
            )
        }
    }
}

struct TrainerFeatureMultiplierRow: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    let state: TrainerFeatureControlState
    let helpText: String
    @Binding var text: String
    let valueID: String
    let valueAccessibilityLabel: String?
    let toggleID: String
    let percentPreset: String
    let reset: (label: String, enabled: Bool, action: () -> Void)?
    var onCommit: (TrainerTextField.Completion) -> String = { $0.text }
    var onEditingChanged: (Bool) -> Void = { _ in }
    let shortcutText: String?
    let action: () -> Void

    init(title: String, icon: TrainerSemanticIcon, state: TrainerFeatureControlState, helpText: String = "",
         text: Binding<String>,
         valueID: String, valueAccessibilityLabel: String? = nil, toggleID: String, percentPreset: String,
         reset: (label: String, enabled: Bool, action: () -> Void)?, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, onEditingChanged: @escaping (Bool) -> Void = { _ in }, shortcutText: String?, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.state = state
        self.helpText = helpText
        self._text = text
        self.valueID = valueID
        self.valueAccessibilityLabel = valueAccessibilityLabel
        self.toggleID = toggleID
        self.percentPreset = percentPreset
        self.reset = reset
        self.onCommit = onCommit
        self.onEditingChanged = onEditingChanged
        self.shortcutText = shortcutText
        self.action = action
    }

    var body: some View {
        let fieldLabel = valueAccessibilityLabel ?? title
        TrainerLabeledControlRow(title: title, icon: icon, tint: state.indicatorColor,
                                emphasized: state.isOn, opacity: state.opacity, helpText: helpText) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                TrainerNumberField(text: $text, placeholder: percentPreset,
                    accessibilityIdentifier: valueID, accessibilityLabel: fieldLabel,
                    width: theme.resourceFieldWidth,
                    enabled: state.canEditValue,
                    onEditingChanged: onEditingChanged, onCommit: onCommit)
                Text("%").foregroundStyle(.secondary).fixedSize()
            }
            if let reset {
                let resetAccessibilityLabel = reset.label.localizedCaseInsensitiveContains(fieldLabel)
                    ? reset.label : "\(reset.label) · \(fieldLabel)"
                TrainerResetButton(title: reset.label, enabled: state.canEditValue && reset.enabled,
                                   accessibilityLabel: resetAccessibilityLabel, action: reset.action)
            }
            TrainerShortcutBadgeSlot(text: shortcutText, actionID: toggleID)
            TrainerToggleControl(
                title: title,
                isOn: state.isOn,
                enabled: state.isInteractive,
                helpText: state.helpText,
                tint: state.indicatorColor,
                identifier: "trainer.toggle." + toggleID,
                action: action
            )
        }
    }
}
