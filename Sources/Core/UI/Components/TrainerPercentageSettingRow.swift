import AppKit
import SwiftUI

/// Shared percentage-override row: empty input indicates native behavior,
/// explicit numbers stage overrides with a reset button and optional trailing action.
package struct TrainerPercentageSettingRow: View {
    @Environment(\.trainerTheme) private var theme
    @Environment(\.isEnabled) private var rowEnabled
    @Environment(\.trainerGamePageVisibility) private var pageVisibility
    @StateObject private var pairedAction: TrainerPairedTextAction

    let title: String
    let identifier: String
    let icon: TrainerSemanticIcon
    @Binding var input: String
    let hasOverride: Bool
    let enabled: Bool
    let nativeLabel: String
    let resetLabel: String
    let probabilityHelp: String
    let onEditingChanged: (Bool) -> Void
    let onCommit: (TrainerTextField.Completion) -> String
    let onReset: () -> Void
    let actionLabel: String?
    let actionShortcutText: String?
    let actionShortcutID: String?
    let actionHelp: String
    let actionEnabled: Bool
    let onAction: (() -> Void)?
    // Supplying an ownership check opts the trailing action into synchronous
    // completion of this row's own focused field. Other rows keep click-away.
    let actionEditIsCurrent: (() -> Bool)?

    package init(
        title: String,
        identifier: String,
        icon: TrainerSemanticIcon,
        input: Binding<String>,
        hasOverride: Bool,
        enabled: Bool,
        nativeLabel: String,
        resetLabel: String,
        probabilityHelp: String,
        onEditingChanged: @escaping (Bool) -> Void,
        onCommit: @escaping (TrainerTextField.Completion) -> String,
        onReset: @escaping () -> Void,
        actionLabel: String? = nil,
        actionShortcutText: String? = nil,
        actionShortcutID: String? = nil,
        actionHelp: String = "",
        actionEnabled: Bool = false,
        onAction: (() -> Void)? = nil,
        actionEditIsCurrent: (() -> Bool)? = nil
    ) {
        self.title = title
        self.identifier = identifier
        self._pairedAction = StateObject(wrappedValue: TrainerPairedTextAction(fieldID: identifier + ".field"))
        self.icon = icon
        self._input = input
        self.hasOverride = hasOverride
        self.enabled = enabled
        self.nativeLabel = nativeLabel
        self.resetLabel = resetLabel
        self.probabilityHelp = probabilityHelp
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
        self.onReset = onReset
        self.actionLabel = actionLabel
        self.actionShortcutText = actionShortcutText
        self.actionShortcutID = actionShortcutID
        self.actionHelp = actionHelp
        self.actionEnabled = actionEnabled
        self.onAction = onAction
        self.actionEditIsCurrent = actionEditIsCurrent
    }

    package var body: some View {
        let paired = actionEditIsCurrent == nil ? nil : pairedAction
        return TrainerLabeledControlRow(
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
                    accessibilityIdentifier: identifier + ".field",
                    accessibilityLabel: title,
                    width: theme.occurrenceFieldWidth,
                    enabled: enabled,
                    onEditingChanged: onEditingChanged,
                    onCommit: { completion in
                        paired?.complete(completion, perform: onCommit) ?? onCommit(completion)
                    }
                )
                .help(probabilityHelp)
                Text(input.isEmpty ? "" : "%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
            }
            if hasOverride {
                let resetAccessibilityLabel = resetLabel.localizedCaseInsensitiveContains(title) ? resetLabel : "\(resetLabel) · \(title)"
                TrainerResetButton(title: resetLabel, enabled: enabled, accessibilityLabel: resetAccessibilityLabel, action: onReset)
            } else {
                TrainerLockSlot()
            }
            if let onAction, let actionLabel {
                TrainerShortcutBadgeSlot(text: actionShortcutText, actionID: actionShortcutID)
                TrainerSecondaryActionButton(
                    title: actionLabel,
                    enabled: actionEnabled,
                    helpText: actionHelp
                ) {
                    if let paired, let actionEditIsCurrent {
                        paired.perform(whileCurrent: actionEditIsCurrent, action: onAction)
                    } else {
                        onAction()
                    }
                }
                .accessibilityIdentifier(identifier + ".action")
                .background {
                    if let paired {
                        TrainerPairedTextActionIntent(owner: paired, enabled: rowEnabled && actionEnabled,
                                                       pageVisibility: pageVisibility)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }
}

/// Complete only the named active field, inside the dependent button action.
/// Nothing commits when a user presses the button then releases outside it.
@MainActor
private final class TrainerPairedTextAction: ObservableObject {
    let fieldID: String

    init(fieldID: String) { self.fieldID = fieldID }
    weak var hitRegion: NSView?
    private var completing = false
    private var completionAccepted = false
    private var releaseMonitor: Any?
    private var pressedEdit: (down: NSEvent, id: UUID)?
    private var deferredRelease: (eventID: UUID, editID: UUID)?

    /// Observe only a press for which this row actually deferred its editor.
    /// AppKit still owns hit tracking, cancellation and the native button.
    func awaitRelease(after down: NSEvent, of editID: UUID) -> Bool {
        if releaseMonitor == nil {
            releaseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                self?.trackPress(event)
                return event
            }
        }
        guard releaseMonitor != nil else { return false }
        pressedEdit = (down, editID)
        return true
    }

    private func stopTrackingPress() {
        pressedEdit = nil
        if let releaseMonitor {
            self.releaseMonitor = nil
            NSEvent.removeMonitor(releaseMonitor)
        }
    }

    private func trackPress(_ event: NSEvent) {
        guard let pressedEdit else { return }
        if event.type == .leftMouseDown {
            // A later press supersedes an interrupted gesture whose mouse-up
            // never reached this app. The current down may also reach this monitor.
            if event !== pressedEdit.down { stopTrackingPress() }
            return
        }
        stopTrackingPress()
        guard let hitRegion, hitRegion.window === event.window,
              hitRegion.bounds.contains(hitRegion.convert(event.locationInWindow, from: nil)) else { return }
        let release = UUID()
        deferredRelease = (release, pressedEdit.id)
        // If the native Button cancels, this event owns no later activation.
        DispatchQueue.main.async { [weak self] in
            if self?.deferredRelease?.eventID == release { self?.deferredRelease = nil }
        }
    }

    isolated deinit {
        if let releaseMonitor { NSEvent.removeMonitor(releaseMonitor) }
    }

    func complete(_ completion: TrainerTextField.Completion, perform: (TrainerTextField.Completion) -> String) -> String {
        if completing { completion.markPairedAction() }
        let value = perform(completion)
        if completing { completionAccepted = completion.validationMessage == nil }
        return value
    }

    func perform(whileCurrent: () -> Bool, action: () -> Void) {
        let pressedEditID = deferredRelease?.editID
        deferredRelease = nil
        let window = hitRegion?.window
        let editor = window?.firstResponder as? NSTextView
        let field = editor?.isFieldEditor == true ? editor?.delegate as? NSTextField : nil
        // A barrier may retire the editor or refocus the same native field
        // between mouse-down and mouse-up. Neither can adopt this press.
        if let pressedEditID,
           (field?.delegate as? TrainerTextField.Coordinator)?.activeNativeEditID != pressedEditID { return }
        if let window, let editor, field?.identifier?.rawValue == fieldID {
            guard !editor.hasMarkedText(), whileCurrent() else { return }
            completing = true
            completionAccepted = false
            defer { completing = false }
            guard window.makeFirstResponder(nil), completionAccepted else { return }
        }
        action()
    }
}

/// The parent click-away monitor owns earlier AppKit mouse-down processing.
/// Defer it only for this row's field and its own button hit region.
struct TrainerPairedTextActionIntent: NSViewRepresentable {
    fileprivate let owner: TrainerPairedTextAction
    let enabled: Bool
    let pageVisibility: TrainerGamePageVisibility?
    private static let probes = NSHashTable<Probe>.weakObjects()

    final class Probe: NSView {
        fileprivate weak var owner: TrainerPairedTextAction?
        var enabled = false
        weak var pageVisibility: TrainerGamePageVisibility?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    static func contains(_ event: NSEvent, field: NSTextField) -> Bool {
        guard let identity = field.identifier?.rawValue, !identity.isEmpty,
              let editID = (field.delegate as? TrainerTextField.Coordinator)?.activeNativeEditID else { return false }
        return probes.allObjects.contains { probe in
            guard probe.window === event.window, probe.enabled, probe.owner?.fieldID == identity,
                  probe.pageVisibility?.isVisible != false, !probe.isHiddenOrHasHiddenAncestor else { return false }
            let point = probe.convert(event.locationInWindow, from: nil)
            return probe.bounds.contains(point) && probe.visibleRect.contains(point)
                && probe.owner?.awaitRelease(after: event, of: editID) == true
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        Self.probes.add(probe)
        updateNSView(probe, context: context)
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.owner = owner
        probe.enabled = enabled
        probe.pageVisibility = pageVisibility
        owner.hitRegion = probe
    }
}
