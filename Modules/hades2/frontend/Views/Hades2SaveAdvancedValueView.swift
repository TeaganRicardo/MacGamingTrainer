import AppKit
import SwiftUI
import TrainerCore

/// Explicit structure/type editing for Advanced. Ordinary scalar controls stay
/// inline; this editor preserves table key types and non-UTF8 Lua strings.
struct Hades2SaveAdvancedValueView: View {
    @ObservedObject var model: Hades2SaveEditorModel
    let entry: Hades2SaveEditorEntry
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var detail: Hades2SaveAdvancedDetail?
    @State private var loading = false
    @State private var loaded = false
    @State private var failure: TrainerTextToken?
    @State private var lifetime = TrainerSheetLifetime()
    @State private var activeLoadID = UUID()
    @State private var valueDraft = ""
    @State private var typedStage = TypedStage.idle
    @State private var completingTypedField = false
    @State private var nativeSheet = AdvancedValueFooterRegion.Location()

    private enum TypedStage { case idle, pending, finishWhenAccepted }

    private func typedDraft(for presentationID: UUID) -> Binding<String> {
        Binding(get: { valueDraft }, set: { text in
            // A retired native field may still publish while its sheet closes.
            guard lifetime.accepts(presentationID) else { return }
            valueDraft = text
            if completingTypedField {
                // The field publishes its normalized display immediately after
                // onCommit. Keep the raw draft recorded by completeTypedEdit
                // until the backend accepts it.
                completingTypedField = false
                return
            }
            let observed = model.pendingActions.first(where: { $0.entryID == entry.id })?.typedAfter
                ?? entry.typedValue ?? detail?.value
            model.retainTypedDraft(text, for: entry, observed: observed?.json)
        })
    }

    private var membershipDraft: Hades2SaveAdvancedMembershipDraft {
        model.membershipDrafts[entry.id] ?? Hades2SaveAdvancedMembershipDraft()
    }
    private func membershipBinding(_ path: WritableKeyPath<Hades2SaveAdvancedMembershipDraft, String>) -> Binding<String> {
        Binding(get: { membershipDraft[keyPath: path] }, set: { value in
            var draft = membershipDraft
            draft[keyPath: path] = value
            model.retainMembershipDraft(draft, for: entry.id, baseline: entry.baselineGeneration)
        })
    }

    private func text(_ key: String) -> String {
        localization.string(key)
    }
    private var mutations: [String] { detail?.mutationKinds ?? entry.mutationKinds }
    private var ownsEntry: Bool { model.ownsEntry(entry) }
    private var editable: Bool {
        lifetime.isActive && loaded && (detail?.editable ?? entry.editable) && !model.busy && ownsEntry
    }

    private var impactNotice: String {
        detail?.warning ?? entry.warning ?? text("hades2.saveEditor.advanced.unknownImpact")
    }

    private var typedFieldHelp: String {
        [
            detail?.readOnlyReason,
            loaded ? text("hades2.saveEditor.advanced.typedHint") : nil,
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    var body: some View {
        let presentationID = lifetime.id
        return TrainerSheetScaffold(title: entry.displayName, icon: .edit, width: 780) {
            if loading { TrainerLoadingIndicator() }
        } content: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                TrainerInlineNotice(color: theme.warning) {
                    Text(impactNotice)
                        .font(.caption)
                        .foregroundStyle(theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let failure {
                    TrainerInlineNotice(color: theme.warning) {
                        HStack(spacing: theme.compactControlSpacing) {
                            Text(localization.string(failure))
                                .font(.caption)
                                .foregroundStyle(theme.warning)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            TrainerSecondaryActionButton(
                                title: text("hades2.saveEditor.advanced.retry"),
                                enabled: lifetime.isActive && !model.busy && ownsEntry,
                                widthRole: .sheet
                            ) {
                                guard lifetime.accepts(presentationID) else { return }
                                load(preservingDraft: loaded)
                            }
                        }
                    }
                }
                if loaded {
                    TrainerTextField(
                        title: text("hades2.saveEditor.advanced.typedValue"), text: typedDraft(for: presentationID),
                        accessibilityLabel: entry.displayName + " · " + text("hades2.saveEditor.advanced.typedValue"),
                        helpText: typedFieldHelp,
                        onCommit: { edit in
                            completingTypedField = true
                            guard edit.changed, lifetime.accepts(presentationID) else { return edit.text }
                            let canStart = !model.busy
                            let normalized = model.completeTypedEdit(entry, text: edit.text) { token in
                                _ = edit.rejected(message: localization.string(token))
                            }
                            if canStart && model.busy { typedStage = .pending }
                            return normalized
                        }
                    )
                    .disabled(!editable || !mutations.contains("set"))
                    if let reason = detail?.readOnlyReason {
                        Text(reason).font(.caption).foregroundStyle(theme.warning)
                    }
                    if let correction = model.editFailures[entry.id] {
                        TrainerInlineNotice(color: theme.warning) {
                            Text(localization.string(correction))
                                .font(.caption)
                                .foregroundStyle(theme.warning)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if mutations.contains("addMembership") || mutations.contains("removeMembership") {
                        Divider()
                        Text(text("hades2.saveEditor.advanced.membership")).font(.callout.weight(.medium))
                        HStack(spacing: theme.compactControlSpacing) {
                            Picker(text("hades2.saveEditor.advanced.keyType"), selection: membershipBinding(\.keyType)) {
                                Text(text("hades2.saveEditor.advanced.type.string")).tag("string")
                                Text(text("hades2.saveEditor.advanced.type.number")).tag("number")
                                Text(text("hades2.saveEditor.advanced.type.boolean")).tag("boolean")
                            }
                            .labelsHidden()
                            .trainerPicker(.rowValue, state: editable ? .interactive : .unavailable)
                            .help(detail?.readOnlyReason ?? "")
                            TrainerTextField(
                                title: text("hades2.saveEditor.advanced.key"),
                                text: membershipBinding(\.key),
                                helpText: detail?.readOnlyReason
                            )
                            .disabled(!editable)
                        }
                        TrainerTextField(
                            title: text("hades2.saveEditor.advanced.memberValue"),
                            text: membershipBinding(\.value),
                            helpText: detail?.readOnlyReason
                        )
                        .disabled(!editable)
                        HStack(spacing: theme.compactControlSpacing) {
                            TrainerSecondaryActionButton(
                                title: text("hades2.saveEditor.advanced.addMember"),
                                enabled: editable && mutations.contains("addMembership"),
                                widthRole: .sheet,
                                helpText: detail?.readOnlyReason
                            ) {
                                guard lifetime.accepts(presentationID) else { return }
                                membership("addMembership")
                            }
                            TrainerSecondaryActionButton(
                                title: text("hades2.saveEditor.advanced.removeMember"),
                                enabled: editable && mutations.contains("removeMembership"),
                                widthRole: .sheet,
                                helpText: detail?.readOnlyReason
                            ) {
                                guard lifetime.accepts(presentationID) else { return }
                                membership("removeMembership")
                            }
                        }
                        if let memberFailure = membershipDraft.failure {
                            TrainerInlineNotice(color: theme.warning) {
                                Text(localization.string(memberFailure))
                                    .font(.caption)
                                    .foregroundStyle(theme.warning)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if mutations.contains("unset") {
                        TrainerSecondaryActionButton(
                            title: text("hades2.saveEditor.advanced.removeField"),
                            enabled: editable,
                            widthRole: .sheet,
                            helpText: detail?.readOnlyReason ?? impactNotice
                        ) {
                            guard lifetime.accepts(presentationID) else { return }
                            model.stage(entryID: entry.id, operation: "unset", value: nil, baseline: entry.baselineGeneration)
                        }
                    }
                }
            }
        } footer: {
            HStack {
                TrainerSecondaryActionButton(
                    title: localization.localized("host.cancel"),
                    enabled: lifetime.isActive && !model.busy,
                    widthRole: .sheet,
                    action: cancelSheet
                )
                .background(AdvancedValueFooterRegion(location: nativeSheet, role: .cancel)
                    .allowsHitTesting(false).accessibilityHidden(true))
                Spacer()
                TrainerPrimaryActionButton(
                    title: localization.localized("host.done"),
                    enabled: lifetime.isActive && !model.busy,
                    widthRole: .sheet
                ) {
                    finishSheet()
                }
                .keyboardShortcut(.defaultAction)
                .help(typedFieldHelp)
                .background(AdvancedValueFooterRegion(location: nativeSheet, role: .done)
                    .allowsHitTesting(false).accessibilityHidden(true))
            }
        }
        .interactiveDismissDisabled(model.busy)
        // Ending the native field can start a stage before the shared
        // Return/parent-click monitor delivers its deferred Done callback.
        .trainerSheetDoneGestures(
            enabled: lifetime.accepts(presentationID) && (!model.busy || typedStage != .idle),
            perform: finishSheet
        )
        .onChange(of: model.busy) { _, busy in
            guard !busy else { return }
            let requestedDone = typedStage == .finishWhenAccepted
            typedStage = .idle
            // A failed or unconfirmed stage retains its draft. Only the
            // acknowledgement for the current entry may complete Done.
            guard requestedDone, ownsEntry,
                  model.typedDrafts[entry.id] == nil else { return }
            finishSheet()
        }
        .onAppear {
            lifetime.appear()
            load(preservingDraft: false)
        }
        .onDisappear {
            lifetime.invalidate()
            activeLoadID = UUID()
        }
        .onChange(of: ownsEntry) { _, owns in
            if !owns { expireLoad() }
        }
        .onChange(of: localization.language) { _, _ in load(preservingDraft: loaded) }
        .onChange(of: model.editRevision) { _, _ in
            guard model.reconciledEntryIDs == nil || model.reconciledEntryIDs?.contains(entry.id) == true else { return }
            load(preservingDraft: false)
        }
    }

    private func finishSheet() {
        guard lifetime.isActive else { return }
        if !ownsEntry {
            closeSheet()
            return
        }
        // Pointer and keyboard gestures normally resign the editor first;
        // a footer accessibility action can invoke Done directly.
        if let window = nativeSheet.cancel?.window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            guard !editor.hasMarkedText(), window.makeFirstResponder(nil) else { return }
        }
        if model.busy {
            if typedStage == .pending { typedStage = .finishWhenAccepted }
            return
        }
        guard model.typedDrafts[entry.id] == nil || model.editFailures[entry.id] == nil else { return }
        closeSheet()
    }

    private func cancelSheet() {
        guard lifetime.isActive, !model.busy else { return }
        closeSheet()
        model.discardTypedDraft(entry)
    }

    private func closeSheet() {
        lifetime.invalidate()
        activeLoadID = UUID()
        dismiss()
    }

    private func expireLoad() {
        activeLoadID = UUID()
        loading = false
        typedStage = .idle
        failure = TrainerTextToken(key: "host.save.error.workspaceExpired")
    }

    private func load(preservingDraft: Bool) {
        guard ownsEntry else { expireLoad(); return }
        let presentationID = lifetime.id
        if !preservingDraft, let retained = model.typedDrafts[entry.id] {
            valueDraft = retained
        }
        if let current = model.pendingActions.first(where: { $0.entryID == entry.id })?.typedAfter ?? entry.typedValue {
            if !preservingDraft && model.typedDrafts[entry.id] == nil { valueDraft = current.json }
            loaded = true
            return
        }
        let request = UUID()
        activeLoadID = request
        loading = true
        failure = nil
        model.loadAdvancedValue(entry, language: localization.language) { value, error in
            guard lifetime.accepts(presentationID), activeLoadID == request else { return }
            loading = false
            failure = error
            guard let value else { return }
            detail = value
            if !preservingDraft { valueDraft = model.typedDrafts[entry.id] ?? value.value.json }
            loaded = true
        }
    }

    private func membership(_ operation: String) {
        var draft = membershipDraft
        let rawKey: Any
        switch draft.keyType {
        case "number":
            guard let number = TrainerJSONNumericInput.number(draft.key, allowsInfinity: true), !number.isNaN else { invalidMembership(); return }
            rawKey = number
        case "boolean":
            guard ["true", "false"].contains(draft.key) else { invalidMembership(); return }
            rawKey = draft.key == "true"
        default: rawKey = draft.key
        }
        let key: [String: Any]
        if draft.keyType == "number", let number = rawKey as? Double, number.isInfinite {
            key = ["luaType": "number", "encoding": "nonfinite", "value": number.sign == .minus ? "-inf" : "inf"]
        } else {
            key = ["luaType": draft.keyType, "value": rawKey]
        }
        var payload: [String: Any] = ["key": Hades2SaveTypedValue(key)!.object]
        if operation == "addMembership" {
            guard let value = Hades2SaveTypedValue(text: draft.value) else { invalidMembership(); return }
            payload["value"] = value.object
        }
        draft.failure = nil
        model.retainMembershipDraft(draft, for: entry.id, baseline: entry.baselineGeneration)
        model.stage(entryID: entry.id, operation: operation, value: payload, baseline: entry.baselineGeneration)
    }

    private func invalidMembership() {
        var draft = membershipDraft
        draft.failure = TrainerTextToken(key: "hades2.saveEditor.invalidDraft")
        model.retainMembershipDraft(draft, for: entry.id, baseline: entry.baselineGeneration)
    }
}

// Ordinary clicks complete the field on blur. Footer actions instead own
// completion: Cancel discards, and Done commits once after button activation.
private struct AdvancedValueFooterRegion: NSViewRepresentable {
    let location: Location
    let role: Role

    enum Role { case cancel, done }

    final class Location {
        weak var cancel: Anchor?
        weak var done: Anchor?
    }

    final class Anchor: NSView {
        weak var location: Location?
        var observesClicks = false
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard observesClicks, window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !self.contains(event), self.location?.done?.contains(event) != true,
                      let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                      let field = editor.delegate as? NSTextField else { return event }
                if !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
                    window.makeFirstResponder(nil)
                }
                return event
            }
        }

        private func contains(_ event: NSEvent) -> Bool {
            let point = convert(event.locationInWindow, from: nil)
            return window === event.window && !isHiddenOrHasHiddenAncestor
                && bounds.contains(point) && visibleRect.contains(point)
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { stop() }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        if role == .cancel {
            anchor.observesClicks = true
            anchor.location = location
            location.cancel = anchor
        } else {
            location.done = anchor
        }
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {}
    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.stop() }
}
