import AppKit
import QuartzCore
import SwiftUI

private struct TrainerDisclosureExpandedKey: EnvironmentKey {
    static let defaultValue = true
}

private struct TrainerPreserveDisabledDraftKey: EnvironmentKey {
    static let defaultValue = false
}

private struct TrainerDraftGenerationKey: EnvironmentKey {
    static let defaultValue: UInt64 = 0
}

private struct TrainerUnavailableFieldHelpKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct TrainerFieldLocalizationKey: EnvironmentKey {
    // A metric with an unchanged title and value still needs a native update
    // when the language changes on the same store.
    struct Snapshot {
        let store: TrainerLocalizationStore
        let language: TrainerPresentationLanguage
    }
    static let defaultValue: Snapshot? = nil
}

extension EnvironmentValues {
    var trainerDisclosureExpanded: Bool {
        get { self[TrainerDisclosureExpandedKey.self] }
        set { self[TrainerDisclosureExpandedKey.self] = newValue }
    }

    var trainerPreserveDisabledDraft: Bool {
        get { self[TrainerPreserveDisabledDraftKey.self] }
        set { self[TrainerPreserveDisabledDraftKey.self] = newValue }
    }

    /// Optional native tooltip for a field's disabled state.
    package var trainerUnavailableFieldHelp: String? {
        get { self[TrainerUnavailableFieldHelpKey.self] }
        set { self[TrainerUnavailableFieldHelpKey.self] = newValue }
    }

    fileprivate var trainerFieldLocalization: TrainerFieldLocalizationKey.Snapshot? {
        get { self[TrainerFieldLocalizationKey.self] }
        set { self[TrainerFieldLocalizationKey.self] = newValue }
    }

    /// A new value means the sources behind the fields were replaced: each field
    /// drops its unfinished draft without completing it.
    package var trainerDraftGeneration: UInt64 {
        get { self[TrainerDraftGenerationKey.self] }
        set { self[TrainerDraftGenerationKey.self] = newValue }
    }
}

extension View {
    func trainerLocalizedFields(_ store: TrainerLocalizationStore) -> some View {
        environment(\.trainerFieldLocalization, .init(store: store, language: store.language))
    }
}

/// The native field owns a draft until editing ends. The caller validates one
/// completed value and returns the text to display; no keystroke is a commit.
package struct TrainerTextField: NSViewRepresentable {
    package enum Style { case plain, rounded }
    // Re-render the correction when the presentation language changes, without
    // replaying the validation or commit that produced it.
    struct ValidationMessage {
        let fallback: String
        let token: TrainerTextToken?

        @MainActor func text(using localization: TrainerLocalizationStore?) -> String {
            guard let token, let localization else { return fallback }
            return localization.string(token)
        }
    }

    package struct Completion {
        package let text: String
        package let changed: Bool
        private final class Context {
            var validationMessage: ValidationMessage?
            var followsPairedAction = false
        }
        private let context = Context()

        init(text: String, changed: Bool) {
            self.text = text
            self.changed = changed
        }

        /// The game validates once at its existing completion owner. Returning
        /// the display text preserves its recovery policy while this result
        /// gives the originating field an explicit, localized rejection.
        package func rejected(message: String, restoring text: String? = nil) -> String {
            context.validationMessage = .init(fallback: message, token: nil)
            return text ?? self.text
        }

        @MainActor
        func rejected(_ token: TrainerTextToken, localization: TrainerLocalizationStore, restoring text: String? = nil) -> String {
            context.validationMessage = .init(fallback: localization.string(token), token: token)
            return text ?? self.text
        }

        var validationMessage: ValidationMessage? { context.validationMessage }

        /// This completion was explicitly requested by the field's own action,
        /// not Return, an ordinary click-away, or another control.
        package var followsPairedAction: Bool { context.followsPairedAction }
        func markPairedAction() { context.followsPairedAction = true }
    }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.trainerUnavailableFieldHelp) private var unavailableHelp
    @Environment(\.trainerFieldLocalization) private var localization

    @Environment(\.trainerDisclosureExpanded) private var disclosureExpanded
    @Environment(\.trainerPreserveDisabledDraft) private var preserveDisabledDraft
    @Environment(\.trainerDraftGeneration) private var draftGeneration
    let title: String
    @Binding var text: String

    var accessibilityIdentifier: String? = nil
    var accessibilityLabel: String? = nil
    var helpText: String? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onCommit: (Completion) -> String = { $0.text }
    var onCancel: (() -> Void)?
    var focusOnAppear = false
    var style: Style = .rounded
    var alignment: NSTextAlignment = .left
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var roundNumericReading = false

    package init(title: String, text: Binding<String>, accessibilityIdentifier: String? = nil, accessibilityLabel: String? = nil, helpText: String? = nil, onEditingChanged: @escaping (Bool) -> Void = { _ in }, onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }, onCancel: (() -> Void)? = nil, focusOnAppear: Bool = false, style: TrainerTextField.Style = .rounded, alignment: NSTextAlignment = .left, font: NSFont = .systemFont(ofSize: NSFont.systemFontSize), roundNumericReading: Bool = false) {
        self.title = title
        self._text = text

        self.accessibilityIdentifier = accessibilityIdentifier
        self.accessibilityLabel = accessibilityLabel
        self.helpText = helpText
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.focusOnAppear = focusOnAppear
        self.style = style
        self.alignment = alignment
        self.font = font
        self.roundNumericReading = roundNumericReading
    }

    package final class Coordinator: NSObject, NSTextFieldDelegate {
        private enum NativeLifetime { case live, suspending, retired }
        private struct SuspendedDraft {
            let generation: UInt
            let initial: String
            let text: String
            let preserveAcrossObservations: Bool
            var publicationPending = true
        }
        struct Edit {
            let initial: String
            let initialValidationMessage: ValidationMessage?
            let text: Binding<String>
            let onEditingChanged: (Bool) -> Void
            let onCommit: (Completion) -> String
            let onCancel: (() -> Void)?
            let id = UUID()
            var ownsNativeEditor = false
            var lastNativeDraft: String?
            var draftBeforeNativeDisable: String? = nil
            var nativeDisableDraftDiscarded = false
        }
        var parent: TrainerTextField
        var edit: Edit?
        private var nativeLifetime: NativeLifetime = .live
        private var suspensionGeneration: UInt = 0
        private var suspendedDraft: SuspendedDraft?
        private var scheduledEditorLoss: UUID?
        private var draftGeneration: UInt64?
        private static var pendingCancellations: [() -> Void] = []
        init(_ parent: TrainerTextField) { self.parent = parent }

        var activeNativeEditID: UUID? {
            guard case .live = nativeLifetime, let edit, edit.ownsNativeEditor else { return nil }
            return edit.id
        }

        var acceptsSourceObservation: Bool {
            guard case .live = nativeLifetime else { return false }
            return edit == nil && suspendedDraft?.publicationPending != true
                && suspendedDraft?.preserveAcrossObservations != true
        }

        func observeSource(_ text: String, ownsPausedDraft: Bool) {
            guard let suspendedDraft else { return }
            if suspendedDraft.preserveAcrossObservations {
                if !ownsPausedDraft { self.suspendedDraft = nil }
            } else if !suspendedDraft.publicationPending && suspendedDraft.text != text {
                self.suspendedDraft = nil
            }
        }

        func captureDraftBeforeNativeDisable(_ field: NSTextField) {
            guard case .live = nativeLifetime, edit != nil,
                  let editor = field.currentEditor(), editor.delegate as? NSTextField === field else { return }
            // SwiftUI can disable AppKit's control before updateNSView delivers
            // the collapsed disclosure environment. Read its still-owned editor
            // before AppKit discards an unfinished composition; reading a control
            // or cell value here would itself validate the edit.
            edit?.draftBeforeNativeDisable = editor.string
            edit?.nativeDisableDraftDiscarded = false
        }

        func discardDraftBeforeNativeDisable() {
            guard edit?.draftBeforeNativeDisable != nil else { return }
            edit?.draftBeforeNativeDisable = nil
            edit?.nativeDisableDraftDiscarded = true
        }

        private static func finishPendingCancellations() {
            let notifications = pendingCancellations
            pendingCancellations.removeAll()
            for notify in notifications { notify() }
        }

        func begin(validationMessage: ValidationMessage? = nil) {
            guard case .live = nativeLifetime, edit == nil else { return }
            // A replacement can acquire native focus before the queued teardown
            // callback runs. End the old edit before announcing the new one.
            Self.finishPendingCancellations()
            // Disclosure publishes its draft into the binding; a temporarily
            // disabled field keeps it only in AppKit, so the binding is the
            // comparison value from the latest observation.
            let initial = suspendedDraft.flatMap {
                !$0.preserveAcrossObservations && $0.text == parent.text ? $0.initial : nil
            } ?? parent.text
            suspendedDraft = nil
            edit = Edit(initial: initial, initialValidationMessage: validationMessage, text: parent.$text,
                onEditingChanged: parent.onEditingChanged, onCommit: parent.onCommit,
                onCancel: parent.onCancel)
            edit?.onEditingChanged(true)
        }
        func beginNativeEditing(_ field: NSTextField) {
            if let abandoned = edit, scheduledEditorLoss == abandoned.id {
                scheduledEditorLoss = nil
                finishAbandonedEdit(abandoned, in: field)
            }
            begin(validationMessage: (field as? Field)?.validationMessage)
            edit?.ownsNativeEditor = true
        }

        private func finishAbandonedEdit(_ abandoned: Edit, in field: NSTextField) {
            edit = nil
            if let lastDraft = abandoned.lastNativeDraft, abandoned.text.wrappedValue == lastDraft {
                abandoned.text.wrappedValue = abandoned.initial
            }
            let source = parent.text
            if field.currentEditor() == nil { field.stringValue = source }
            (field as? Field)?.finishEditing(validationMessage: source == abandoned.initial ? abandoned.initialValidationMessage : nil)
            abandoned.onEditingChanged(false)
        }

        func reconcileNativeEditor(_ field: NSTextField) {
            guard let current = edit, current.ownsNativeEditor, scheduledEditorLoss != current.id,
                  field.currentEditor() == nil else { return }
            let id = current.id
            scheduledEditorLoss = id
            // AppKit can discard the editor without a delegate end-editing
            // notification. Let a pending disclosure suspension take ownership
            // first, and never close a replacement's edit from this callback.
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.scheduledEditorLoss == id else { return }
                self.scheduledEditorLoss = nil
                guard case .live = self.nativeLifetime, let abandoned = self.edit,
                      abandoned.id == id, field.currentEditor() == nil else { return }
                self.finishAbandonedEdit(abandoned, in: field)
            }
        }

        package func control(_ control: NSControl, textShouldBeginEditing fieldEditor: NSText) -> Bool {
            if let field = control as? NSTextField { beginNativeEditing(field) }
            return true
        }
        package func controlTextDidBeginEditing(_ notification: Notification) {
            if let field = notification.object as? NSTextField { beginNativeEditing(field) }
        }
        package func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, let edit else { return }
            discardDraftBeforeNativeDisable()
            self.edit?.lastNativeDraft = field.stringValue
            edit.text.wrappedValue = field.stringValue
        }
        package func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, let completed = edit else { return }
            edit = nil
            let draft = field.stringValue
            let completion = Completion(text: draft, changed: draft != completed.initial)
            let normalized = completed.onCommit(completion)
            completed.text.wrappedValue = normalized
            field.stringValue = normalized
            if let field = field as? Field {
                // Revisiting a rejected draft without changing it is not a new
                // validation success. Keep its recovery cue until correction,
                // cancellation, or a replacement observation.
                let previousError = !completion.changed && normalized == draft ? field.validationMessage : nil
                field.finishEditing(validationMessage: completion.validationMessage ?? previousError)
            }
            completed.onEditingChanged(false)
        }
        package func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            if command == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText(),
               let cancelled = edit,
               let field = control as? NSTextField {
                edit = nil
                field.window?.makeFirstResponder(nil)
                cancelled.text.wrappedValue = cancelled.initial
                field.stringValue = cancelled.initial
                (field as? Field)?.finishEditing(validationMessage: cancelled.initialValidationMessage)
                cancelled.onEditingChanged(false)
                cancelled.onCancel?()
                return true
            }
            guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            // Consume Return after a real resignation; AppKit otherwise reselects
            // the field after its normal Return action and keeps the editor open.
            return control.window?.makeFirstResponder(nil) == true
        }
        func cancel(_ field: NSTextField) {
            nativeLifetime = .retired
            field.delegate = nil
            discardDraft(field)
        }

        func adoptDraftGeneration(_ generation: UInt64, in field: NSTextField) {
            let previous = draftGeneration
            draftGeneration = generation
            if let previous, previous != generation { discardDraft(field) }
        }

        private func discardDraft(_ field: NSTextField) {
            // Resigning during an input-method composition calls begin again.
            // A draft being discarded cannot start a new edit.
            if case .live = nativeLifetime { nativeLifetime = .suspending }
            defer { if case .suspending = nativeLifetime { nativeLifetime = .live } }
            suspensionGeneration &+= 1
            suspendedDraft = nil
            let cancelled = edit
            edit = nil
            (field as? Field)?.finishEditing(validationMessage: nil)
            if field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
            if let notify = cancelled?.onEditingChanged {
                // Dismantling and updating run inside a SwiftUI update. Its owner may
                // mutate State or a published model when this edit ends.
                Self.pendingCancellations.append { notify(false) }
                DispatchQueue.main.async { Self.finishPendingCancellations() }
            }
        }

        func suspendDraft(_ field: NSTextField, preserveAcrossObservations: Bool) -> Bool {
            guard case .live = nativeLifetime, let suspended = edit else { return false }
            // Resigning AppKit's editor can synchronously call becomeFirstResponder
            // or delegate begin again. That callback cannot recreate edit authority.
            nativeLifetime = .suspending
            defer { if case .suspending = nativeLifetime { nativeLifetime = .live } }
            let draft = suspended.draftBeforeNativeDisable
                ?? (suspended.nativeDisableDraftDiscarded ? suspended.text.wrappedValue : nil)
                ?? field.currentEditor()?.string
                ?? field.stringValue
            suspensionGeneration &+= 1
            let generation = suspensionGeneration
            if !preserveAcrossObservations || draft != suspended.initial {
                suspendedDraft = SuspendedDraft(generation: generation, initial: suspended.initial, text: draft,
                                                preserveAcrossObservations: preserveAcrossObservations)
            }
            edit = nil
            // Suspension keeps the native text, including an unfinished
            // composition, without completing the edit.
            if field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
            field.stringValue = draft
            if let field = field as? Field {
                field.finishEditing(validationMessage: field.validationMessage)
            }
            Self.pendingCancellations.append { [weak self] in
                // A native replacement may reuse the module's draft binding.
                // Only this still-live suspension may publish to that binding;
                // its old editing owner must end even when publication retires.
                if let self, let pending = self.suspendedDraft, pending.generation == generation {
                    if pending.preserveAcrossObservations {
                        // Keep the draft in the native field while the model's
                        // binding continues to receive read-only observations.
                        if let lastDraft = suspended.lastNativeDraft, suspended.text.wrappedValue == lastDraft {
                            suspended.text.wrappedValue = pending.initial
                        }
                    } else {
                        suspended.text.wrappedValue = pending.text
                    }
                    if self.suspendedDraft?.generation == generation { self.suspendedDraft?.publicationPending = false }
                }
                suspended.onEditingChanged(false)
            }
            DispatchQueue.main.async { Self.finishPendingCancellations() }
            return true
        }
    }

    /// Draws a card's value smaller when it outgrows the field, so no digit is
    /// cut off. The editor keeps its full size and scrolls.
    final class FittingCell: NSTextFieldCell {
        var roundNumericReading = false

        override func drawInterior(withFrame frame: NSRect, in view: NSView) {
            guard !isBezeled, !stringValue.isEmpty, let font,
                  (view as? NSTextField)?.currentEditor() == nil else {
                super.drawInterior(withFrame: frame, in: view)
                return
            }
            // AppKit keeps this much free on either side of the text.
            let inset: CGFloat = 2
            // Only the unfocused presentation is rounded. AppKit's value and
            // field editor retain the exact text, including the edit baseline.
            let rounds = roundNumericReading && (view as? Field)?.validationMessage == nil
            let shown = rounds ? TrainerJSONNumericInput.readingText(stringValue) : stringValue
            if !rounds && cellSize.width <= frame.width {
                super.drawInterior(withFrame: frame, in: view)
                return
            }
            // A scaled font can have different glyph advances from its source
            // (optical sizing). Measure the actual run at each size, with one
            // physical pixel to spare. Do not send a fitted line through a
            // second layout engine that may round its width and truncate it.
            let available = max(0, frame.width - 2 * inset - 1 / (view.window?.backingScaleFactor ?? 1))
            let minimum = font.pointSize * TrainerTextField.minimumScale
            let color = isEnabled ? textColor ?? .labelColor : .disabledControlTextColor
            func line(_ value: String, size: CGFloat) -> NSAttributedString {
                NSAttributedString(string: value, attributes: [
                    .font: NSFont(descriptor: font.fontDescriptor, size: size) ?? font,
                    .foregroundColor: color,
                ])
            }
            var size = font.pointSize
            var text = line(shown, size: size)
            let width = text.size().width
            if width > available {
                size = max(minimum, size * available / width)
                text = line(shown, size: size)
                while text.size().width > available && size > minimum {
                    size = max(minimum, size - 0.25)
                    text = line(shown, size: size)
                }
            }
            if text.size().width > available {
                var shortened = shown[...]
                repeat {
                    shortened = shortened.dropLast()
                    text = line(String(shortened) + "…", size: size)
                } while text.size().width > available && !shortened.isEmpty
                guard text.size().width <= available else { return }
            }
            let dimensions = text.size()
            let x: CGFloat = switch alignment {
                case .right: frame.maxX - inset - dimensions.width
                case .center: frame.midX - dimensions.width / 2
                default: frame.minX + inset
            }
            text.draw(at: NSPoint(x: x, y: frame.midY - dimensions.height / 2))
        }
    }

    final class Field: NSTextField {
        override class var cellClass: AnyClass? {
            get { FittingCell.self }
            set {}
        }

        enum Presentation: Equatable { case idle, hovered, focused, invalid, disabled }
        var focusOnAppear = false
        var onFocus: (() -> Void)?
        private(set) var validationMessage: ValidationMessage?
        weak var localization: TrainerLocalizationStore?
        var defaultHelpText: String?
        var unavailableHelpText: String?
        private(set) var presentation = Presentation.idle
        private var editing = false
        private var hovered = false
        private var tracking: NSTrackingArea?
        private let emphasis = CAShapeLayer()
        private var didRequestFocus = false
        private var changingNativeAvailability = false
        private var measuredSize: NSSize?

        // SwiftUI can ask this single-line editor for several widths during
        // the same layout pass. AppKit owns the lifetime of its natural size.
        fileprivate var layoutSize: NSSize {
            if let measuredSize { return measuredSize }
            let size = intrinsicContentSize
            measuredSize = size
            return size
        }

        override func invalidateIntrinsicContentSize() {
            measuredSize = nil
            super.invalidateIntrinsicContentSize()
        }

        override var isEnabled: Bool {
            get { super.isEnabled }
            set {
                if newValue != super.isEnabled, let owner = delegate as? Coordinator {
                    if newValue { owner.discardDraftBeforeNativeDisable() }
                    else { owner.captureDraftBeforeNativeDisable(self) }
                }
                changingNativeAvailability = true
                defer { changingNativeAvailability = false }
                super.isEnabled = newValue
            }
        }
        override func becomeFirstResponder() -> Bool {
            let acquired = super.becomeFirstResponder()
            if acquired, currentEditor() != nil {
                onFocus?()
                editing = true
                updatePresentation()
                if (cell as? FittingCell)?.roundNumericReading == true { updateHelp() }
            }
            return acquired
        }

        override func abortEditing() -> Bool {
            let aborted = super.abortEditing()
            // AppKit can abort internally while changing isEnabled. That is
            // not an independent cancellation: the disclosure update or rapid
            // re-enable still owns its edit until SwiftUI resolves the change.
            if aborted, !changingNativeAvailability {
                (delegate as? Coordinator)?.reconcileNativeEditor(self)
            }
            return aborted
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { hovered = true; updatePresentation() }
        override func mouseExited(with event: NSEvent) { hovered = false; updatePresentation() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            emphasis.frame = bounds
            emphasis.path = CGPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
                                  cornerWidth: isBezeled ? 5 : 3, cornerHeight: isBezeled ? 5 : 3,
                                  transform: nil)
            CATransaction.commit()
            if (cell as? FittingCell)?.roundNumericReading == true { updateHelp() }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updatePresentation(force: true)
        }

        func finishEditing(validationMessage: ValidationMessage?) {
            editing = false
            self.validationMessage = validationMessage
            updateHelp()
            updatePresentation()
        }

        /// The card can fit a reading by shrinking it, then by eliding digits.
        /// Keep the complete displayed reading reachable without editing it.
        private var numericReadingHelp: String? {
            guard let cell = cell as? FittingCell, cell.roundNumericReading,
                  !isBezeled, validationMessage == nil, currentEditor() == nil,
                  !stringValue.isEmpty, let font else { return nil }
            let reading = TrainerJSONNumericInput.readingText(stringValue)
            let width = (reading as NSString).size(withAttributes: [.font: font]).width
            let available = max(0, cell.drawingRect(forBounds: bounds).width - 4 - 1 / (window?.backingScaleFactor ?? 1))
            // Disabled/read-only values cannot enter the full native editor.
            // Enabled fields only need the extra help when their reading requires fitting.
            return !isEnabled || width > available ? reading : nil
        }

        func updateHelp() {
            // A disabled field cannot be corrected. Keep its error for the
            // next edit, but explain the current unavailability first.
            let reason = isEnabled ? nil : unavailableHelpText
            let message = reason ?? validationMessage?.text(using: localization) ?? defaultHelpText
            let resolvedHelp: String?
            if let reading = numericReadingHelp {
                resolvedHelp = [message, reading].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            } else {
                resolvedHelp = message
            }
            if toolTip != resolvedHelp { toolTip = resolvedHelp }
        }

        func refreshObservation() {
            // A replacement of this unfocused displayed value supersedes its
            // old input error; unrelated view updates do not hide that error.
            guard !editing else { return }
            finishEditing(validationMessage: nil)
        }

        func updatePresentation(force: Bool = false) {
            let next: Presentation = !isEnabled ? .disabled
                : validationMessage != nil ? .invalid : editing ? .focused : hovered ? .hovered : .idle
            guard force || emphasis.superlayer == nil || next != presentation else { return }
            wantsLayer = true
            if emphasis.superlayer == nil {
                emphasis.fillColor = nil
                emphasis.opacity = 0
                layer?.addSublayer(emphasis)
            }
            presentation = next
            let opacity: Float = next == .hovered || next == .invalid ? 1 : 0
            let previous = emphasis.presentation()?.opacity ?? emphasis.opacity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                emphasis.strokeColor = (next == .invalid ? NSColor.systemOrange : NSColor.separatorColor).cgColor
            }
            emphasis.lineWidth = next == .invalid ? 1.5 : 1
            emphasis.lineDashPattern = next == .invalid ? [3, 2] : nil
            emphasis.opacity = opacity
            CATransaction.commit()
            emphasis.removeAnimation(forKey: "field.emphasis")
            let duration = TrainerMotion.duration(.selection)
            // Rejection is immediately legible. Only decorative hover emphasis
            // fades; native focus rings, text, and validation never wait for it.
            if duration > 0 && previous != opacity && next != .invalid {
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = previous
                animation.toValue = opacity
                animation.duration = duration
                emphasis.add(animation, forKey: "field.emphasis")
            }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard focusOnAppear, !didRequestFocus, let window else { return }
            didRequestFocus = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    package func makeCoordinator() -> Coordinator { Coordinator(self) }
    package func makeNSView(context: Context) -> NSTextField {
        let field = Field(frame: .zero)
        field.focusOnAppear = focusOnAppear
        field.onFocus = { [weak coordinator = context.coordinator, weak field] in
            if let field { coordinator?.beginNativeEditing(field) }
        }
        field.delegate = context.coordinator
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        configure(field)
        field.stringValue = text
        field.updateHelp()
        return field
    }
    package func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.adoptDraftGeneration(draftGeneration, in: field)
        let preserveAcrossObservations = preserveDisabledDraft && !enabled
        let suspendDraft = !disclosureExpanded || preserveAcrossObservations
        if suspendDraft {
            _ = context.coordinator.suspendDraft(field, preserveAcrossObservations: preserveAcrossObservations)
        }
        configure(field)
        if !suspendDraft {
            // A disable without suspension follows normal AppKit semantics.
            context.coordinator.discardDraftBeforeNativeDisable()
            context.coordinator.reconcileNativeEditor(field)
        }
        context.coordinator.observeSource(text, ownsPausedDraft: preserveDisabledDraft)
        // A background observation can update the source without replacing the
        // native draft or the callback/target captured when editing began.
        // Keep that ownership across every update until deferred suspension
        // publication completes, including a rapid reopen before its callback.
        if context.coordinator.acceptsSourceObservation && field.stringValue != text {
            field.stringValue = text
            (field as? Field)?.refreshObservation()
        }
    }
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let size = (nsView as? Field)?.layoutSize ?? nsView.intrinsicContentSize
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }
    package static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) { coordinator.cancel(field) }

    private func configure(_ field: NSTextField) {
        // Assigning unchanged AppKit properties during a SwiftUI update can
        // invalidate layout and re-enter the AttributeGraph after edit blur.
        if field.placeholderString != title {
            field.placeholderString = title
        }
        let identifier = accessibilityIdentifier ?? title
        if field.identifier?.rawValue != identifier {
            field.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        if field.accessibilityIdentifier() != identifier {
            field.setAccessibilityIdentifier(identifier)
        }
        // AppKit exposes the cell as AXTextField, including while the
        // native editor has focus. Keep its identifier on the same owner.
        if let cell = field.cell as? NSTextFieldCell, cell.accessibilityIdentifier() != identifier {
            cell.setAccessibilityIdentifier(identifier)
        }
        // A numeric placeholder or internal identifier does not name the field.
        // Set the optional semantic label on the native control and its AX cell
        // without changing the visible placeholder or current editor.
        if let accessibilityLabel {
            if field.accessibilityLabel() != accessibilityLabel {
                field.setAccessibilityLabel(accessibilityLabel)
            }
            if let cell = field.cell as? NSTextFieldCell, cell.accessibilityLabel() != accessibilityLabel {
                cell.setAccessibilityLabel(accessibilityLabel)
            }
        }
        if field.font != font {
            field.font = font
        }
        if let cell = field.cell as? FittingCell, cell.roundNumericReading != roundNumericReading {
            cell.roundNumericReading = roundNumericReading
            field.needsDisplay = true
        }
        if field.alignment != alignment {
            field.alignment = alignment
        }
        if field.isEnabled != enabled {
            field.isEnabled = enabled
        }
        if let field = field as? Field {
            field.localization = localization?.store
            field.defaultHelpText = helpText
            field.unavailableHelpText = unavailableHelp
            field.updateHelp()
            field.updatePresentation()
        }
        // AppKit clears a bezel when isBordered is assigned, even false.
        // The native rounded bezel draws its own background.
        if field.isBezeled != (style == .rounded) {
            field.isBezeled = style == .rounded
        }
        if style == .rounded && field.bezelStyle != .roundedBezel {
            field.bezelStyle = .roundedBezel
        }
        if field.drawsBackground {
            field.drawsBackground = false
        }
        if field.textColor != .labelColor {
            field.textColor = .labelColor
        }
    }

    package static func editingTracker<Field: Hashable>(_ focus: Binding<Field?>, equals field: Field) -> (Bool) -> Void {
        { active in
            if active { focus.wrappedValue = field }
            else if focus.wrappedValue == field { focus.wrappedValue = nil }
        }
    }

    /// The smallest a card draws its value. Two 32-bit numbers fit one card at this size.
    static let minimumScale: CGFloat = 0.5

    static func metricFont(size: CGFloat) -> NSFont {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }
}

/// Observe clicks without consuming them or installing a gesture over controls.
enum TrainerTextEditingDismissal {
    static func handle(_ event: NSEvent, in window: NSWindow, preservingWindowClose: Bool = false) -> NSEvent {
        guard event.window === window, event.type == .leftMouseDown,
              let editor = window.firstResponder as? NSTextView,
              editor.isFieldEditor, let field = editor.delegate as? NSTextField else { return event }
        // A disclosure may retire its own draft; an opt-in paired button owns
        // the current edit during its action. Other clicks still commit on blur.
        if TrainerDisclosureClickIntent.contains(event)
            || TrainerPairedTextActionIntent.contains(event, field: field)
            || TrainerTextEditingCancelRegion.contains(event) { return event }
        // A guarded native close button must reach the window delegate before
        // ending the editor. Mouse-down alone can be dragged away or cancelled.
        if preservingWindowClose, let close = window.standardWindowButton(.closeButton),
           !close.isHiddenOrHasHiddenAncestor,
           close.bounds.contains(close.convert(event.locationInWindow, from: nil)) {
            return event
        }
        let point = field.convert(event.locationInWindow, from: nil)
        if !field.bounds.contains(point) { window.makeFirstResponder(nil) }
        return event
    }
}

private struct TrainerTextEditingClickObserver: NSViewRepresentable {
    let preservingWindowClose: Bool

    final class Observer: NSView {
        var preservingWindowClose = false
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self, weak window] event in
                guard let self, let window else { return event }
                return TrainerTextEditingDismissal.handle(event, in: window, preservingWindowClose: self.preservingWindowClose)
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        deinit { stop() }
    }
    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.preservingWindowClose = preservingWindowClose
        return view
    }
    func updateNSView(_ view: Observer, context: Context) {
        view.preservingWindowClose = preservingWindowClose
    }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.stop() }
}

/// A Cancel button owns draft disposal. Mouse-down alone is neither a commit
/// nor cancellation; leave the editor intact until the button activates.
private struct TrainerTextEditingCancelRegion: NSViewRepresentable {
    final class Anchor: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
    private static let anchors = NSHashTable<Anchor>.weakObjects()

    static func contains(_ event: NSEvent) -> Bool {
        anchors.allObjects.contains { anchor in
            guard anchor.window === event.window, !anchor.isHiddenOrHasHiddenAncestor else { return false }
            let point = anchor.convert(event.locationInWindow, from: nil)
            return anchor.bounds.contains(point) && anchor.visibleRect.contains(point)
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        Self.anchors.add(anchor)
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {}
}

extension View {
    package func trainerDismissTextEditingOnClickAway(preservingWindowClose: Bool = false) -> some View {
        background(TrainerTextEditingClickObserver(preservingWindowClose: preservingWindowClose).allowsHitTesting(false))
    }

    package func trainerTextEditingCancelRegion(_ active: Bool = true) -> some View {
        background {
            if active {
                TrainerTextEditingCancelRegion().allowsHitTesting(false)
            }
        }
    }
}
