import SwiftUI

/// Game modules supply their own ordered actions, translated labels, icon
/// semantics, live chord values and storage callbacks. This view knows none of
/// their action identities, validation rules or persistence formats.
package struct TrainerShortcutSettingsEntry: Identifiable {
    package let id: String
    let title: String
    let icon: String
    let chordText: String
    let isEditable: Bool

    package init(id: String, title: String, icon: String, chordText: String, isEditable: Bool) {
        self.id = id
        self.title = title
        self.icon = icon
        self.chordText = chordText
        self.isEditable = isEditable
    }
}

package struct TrainerShortcutSettingsView: View {
    @Binding private var isPresented: Bool
    let entries: [TrainerShortcutSettingsEntry]
    let registrationFailure: TrainerHotkeyRegistrationFailure?
    let editingUnavailableReason: String?
    let resetTitle: String?
    let onReset: (() -> Void)?
    let onAssign: (String, HotkeyChord) -> TrainerShortcutAssignmentResult

    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerGamePageVisibility) private var pageVisibility
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @StateObject private var capture = TrainerShortcutCaptureController()
    @State private var lifetime = TrainerSheetLifetime()
    @State private var issueActionID: String?

    package init(
        isPresented: Binding<Bool>,
        entries: [TrainerShortcutSettingsEntry],
        registrationFailure: TrainerHotkeyRegistrationFailure? = nil,
        editingUnavailableReason: String? = nil,
        resetTitle: String? = nil,
        onReset: (() -> Void)? = nil,
        onAssign: @escaping (String, HotkeyChord) -> TrainerShortcutAssignmentResult
    ) {
        _isPresented = isPresented
        self.entries = entries
        self.registrationFailure = registrationFailure
        self.editingUnavailableReason = editingUnavailableReason
        self.resetTitle = resetTitle
        self.onReset = onReset
        self.onAssign = onAssign
    }

    package var body: some View {
        let presentationID = lifetime.id
        let canEdit = editingUnavailableReason == nil
        let baseHelp = editingUnavailableReason ?? localization.localized("host.hotkeys.help")
        TrainerSheetScaffold(
            title: localization.localized("host.shortcutSettings"),
            icon: TrainerSemanticIcon.Tool.shortcuts, width: 560, minimumWidth: 360
        ) {
            if let resetTitle, let onReset {
                Button(resetTitle) {
                    guard canEdit, lifetime.accepts(presentationID), isPresented,
                          pageVisibility?.isVisible ?? true else { return }
                    capture.cancel()
                    issueActionID = nil
                    onReset()
                }
                .disabled(!canEdit)
                .help(baseHelp)
            }
        } content: {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.sheetSpacing) {
                    ForEach(entries) { entry in
                        let rowIssue = rowIssueText(for: entry.id)
                        let buttonHelp = [baseHelp, rowIssue]
                            .compactMap { $0 }
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                        HStack {
                            Label(entry.title, systemImage: entry.icon)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(rowIssue ?? "")
                            Spacer()
                            if entry.isEditable {
                                Button {
                                    guard canEdit, lifetime.accepts(presentationID), isPresented,
                                          pageVisibility?.isVisible ?? true else { return }
                                    issueActionID = entry.id
                                    capture.begin(actionID: entry.id, onAssign: onAssign)
                                } label: {
                                    shortcutLabel(
                                        capture.capturingActionID == entry.id
                                        ? localization.localized("host.hotkeys.pressNew") : entry.chordText
                                    )
                                    .contentTransition(.opacity)
                                    .animation(TrainerMotion.animation(.selection, reduceMotion: reduceMotion),
                                               value: capture.capturingActionID == entry.id)
                                }
                                .buttonStyle(.bordered)
                                .disabled(!canEdit)
                                .help(buttonHelp)
                                .accessibilityIdentifier("trainer.shortcut.capture." + entry.id)
                            } else {
                                // Fixed panic bindings are displayed, not clickable.
                                shortcutLabel(entry.chordText)
                                    .foregroundStyle(.secondary)
                                    .help(rowIssue ?? "")
                                    .accessibilityIdentifier("trainer.shortcut.fixed." + entry.id)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 560)
        } footer: {
            HStack {
                Spacer()
                Button(localization.localized("host.done"), action: finishSheet)
                    .disabled(capture.capturingActionID != nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .trainerSheetDoneGestures(
            enabled: lifetime.accepts(presentationID) && isPresented && capture.capturingActionID == nil,
            perform: finishSheet
        )
        .onAppear { lifetime.appear() }
        .onDisappear { lifetime.invalidate(); capture.cancel(); issueActionID = nil }
        .onExitCommand {
            // During capture the hotkey controller owns Esc and must not close the sheet.
            if capture.capturingActionID != nil { capture.cancel(); issueActionID = nil }
        }
        .onChange(of: isPresented) { _, visible in
            if visible { lifetime.appear() }
            else { lifetime.invalidate(); capture.cancel(); issueActionID = nil }
        }
        .onChange(of: canEdit) { _, canEdit in
            if !canEdit { capture.cancel(); issueActionID = nil }
        }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    lifetime.invalidate()
                    capture.cancel()
                    issueActionID = nil
                    isPresented = false
                }
            }
        }
        .onChange(of: entries.map(\.id)) { _, ids in
            if let selected = capture.capturingActionID, !ids.contains(selected) {
                capture.cancel()
            }
            if let issueActionID, !ids.contains(issueActionID) {
                self.issueActionID = nil
            }
        }
    }

    private func finishSheet() {
        guard lifetime.isActive, isPresented, capture.capturingActionID == nil else { return }
        lifetime.invalidate()
        capture.cancel()
        issueActionID = nil
        isPresented = false
    }

    private func shortcutLabel(_ value: String) -> some View {
        Text(value)
            .font(.system(.body, design: .monospaced))
            .frame(width: theme.shortcutCaptureWidth, alignment: .center)
    }

    private func rowIssueText(for actionID: String) -> String? {
        if let issue = capture.issue {
            let activeTarget = capture.capturingActionID ?? issueActionID
            let matchesTarget = activeTarget == nil || activeTarget == actionID
            let matchesConflict: Bool
            if case .conflict(_, let conflictID) = issue {
                matchesConflict = conflictID == actionID
            } else {
                matchesConflict = false
            }
            if matchesTarget || matchesConflict {
                return captureIssueText(issue)
            }
        }
        guard let failure = registrationFailure else { return nil }
        switch failure {
        case .listenerInitialization(let status):
            return localization.localized("host.hotkeys.listenerFailed", arguments: [String(status)])
        case .registrationConflicts(let conflicts):
            guard conflicts.contains(where: { $0.actionID == actionID }) else { return nil }
            let details = conflicts.map { conflict in
                let title = entries.first(where: { $0.id == conflict.actionID })?.title ?? conflict.actionID
                return "\(conflict.chordText) \(title) (\(conflict.status))"
            }.joined(separator: ", ")
            return localization.localized("host.hotkeys.registrationFailed", arguments: [details])
        }
    }

    private func captureIssueText(_ issue: TrainerShortcutCaptureIssue) -> String {
        switch issue {
        case .unrecognized:
            return localization.localized("host.hotkeys.unrecognized")
        case .conflict(let chord, let actionID):
            let title = entries.first(where: { $0.id == actionID })?.title ?? actionID
            return localization.localized("host.hotkeys.conflict", arguments: [chord, title])
        case .rejected(let key):
            return localization.string(key)
        }
    }
}
