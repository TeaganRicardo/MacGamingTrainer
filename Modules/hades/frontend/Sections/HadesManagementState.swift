import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class HadesManagementState {
    @ObservationIgnored var shortcuts: HadesShortcutStore
    let saveRecovery = TrainerSaveRecoveryState()
    var shortcutSettingsPresented = false
    var shortcutRegistrationFailure: TrainerHotkeyRegistrationFailure?
    var shortcutRevision = 0
    var diagnosticsPresented = false
    var diagnostics: [TrainerDiagnosticCheck] = []
    fileprivate(set) var profileDraftGeneration: UInt64 = 0

    /// Compatibility only: old Workers emitted raw factors and an old
    /// presentation key. Current Workers declare their own typed arguments.
    func installDiagnostics(_ checks: [TrainerDiagnosticCheck], report: [String: Any]?) {
        if !TrainerDiagnosticReport.isLegacy(report) { diagnostics = checks; return }
        diagnostics = checks.map { check in
            let keys = ["hades.diagnostics.detail.speedDesired", "hades.diagnostics.detail.speedObserved"]
            guard check.detailPresentation == nil, keys.contains(check.detail.key) else { return check }
            let arguments: [BackendDiagnosticPresentation.Argument] = check.detail.arguments.map { raw in
                if let factor = Double(raw), factor.isFinite { return .init(kind: "factor", number: factor) }
                return .init(kind: "text", text: raw)
            }
            return .init(id: check.id, name: check.name, ok: check.ok, detail: check.detail, status: check.status,
                         namePresentation: check.namePresentation,
                         detailPresentation: .init(key: check.detail.key + "Percent", arguments: arguments))
        }
    }

    init(defaults: UserDefaults) {
        shortcuts = HadesShortcutStore(defaults: defaults)
    }
}

extension HadesModel {
    /// Use Core's live-session reason even while detached: only the owner
    /// can reset durable settings for this target.
    var disableAllUnavailableReason: TrainerTextToken? {
        backendAccess.admission.issue(for: HadesCommand.disableAll, connected: connected)
            ?? (hostActionsEnabled ? nil : Self.workbenchUnavailable)
    }
    var canDisableAll: Bool { disableAllUnavailableReason == nil }
    func disableAll(completion: ((Bool) -> Void)? = nil) {
        guard canDisableAll else {
            completion?(false)
            return
        }
        management.profileDraftGeneration &+= 1
        send(.disableAll, operation: "host.disableAll", completion: completion)
    }

    func makeSaveEditorModel(snapshotID: String? = nil) -> HadesSaveEditorModel {
        HadesSaveEditorModel(session: session, snapshotID: snapshotID, repairState: management.saveRecovery)
    }
    func listProfiles() { send(.listProfiles, operation: "host.profile.title", announceSuccess: false) }
    func saveProfile(_ name: String, completion: ((Bool) -> Void)? = nil) {
        send(.saveProfile(name: name, shortcuts: management.shortcuts.payload()), operation: "host.profile.save", completion: completion)
    }
    func loadProfile(_ name: String) {
        profileSection.clearWarning()
        management.profileDraftGeneration &+= 1
        send(.loadProfile(name: name), operation: "host.profile.load")
    }
    func deleteProfile(_ name: String) { send(.deleteProfile(name: name), operation: "host.delete") }
    func manageNewerProfile(_ action: TrainerNewerProfileAction, _ id: String, _ name: String?,
                            _ completion: @escaping (String?, Bool) -> Void) {
        let command = HadesCommand.manageNewerProfile
        session.manageNewerProfile(action, id: id, name: name, command: command.rawValue,
                                   timeout: command.timeout, completion: completion)
    }
    func runDiagnostics() { send(diagnosticsRequest, operation: "host.diagnostics.title", announceSuccess: false) }
    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        send(diagnosticsRequest, reply: { [weak self] reply in
            self?.services.exportDiagnosticReply(reply,
                                                  saveHandler: saveHandler)
        }, operation: "host.diagnostics.export", announceSuccess: false)
    }

    /// The originating field shows the same rejection inline; this is only the
    /// transient page notice, never retained as a current issue.
    func rejectInvalidValue() { presentFeedback(TrainerTextToken(key: "hades.error.invalidValue"), tone: .warning) }

    func presentFeedback(_ text: TrainerTextToken, tone: TrainerFeedbackTone) {
        services.feedback.present(text, tone: tone)
    }

    /// Consume only the transient presentation event; current issues keep
    /// their owner state.
    func dismissFeedback(_ id: UUID) { services.feedback.dismiss(id) }

    func showFeedbackDetails(for noticeID: UUID? = nil) {
        services.feedback.showDetails(for: noticeID)
    }

    func closeFeedbackDetails() {
        services.feedback.closeDetails()
    }

    func shortcutText(_ action: HadesShortcutAction) -> String {
        _ = management.shortcutRevision
        return management.shortcuts.chord(action).displayText
    }
    @discardableResult
    func setShortcut(_ action: HadesShortcutAction, chord: HotkeyChord) -> TrainerShortcutAssignmentResult {
        switch management.shortcuts.set(action, chord: chord) {
        case .applied:
            management.shortcutRevision += 1
            installShortcuts()
            return .applied
        case .conflict(let conflict):
            return .conflict(actionID: conflict.rawValue)
        case .storageUnavailable:
            return .rejected(messageKey: "host.hotkeys.layoutUnavailable")
        }
    }
    func resetShortcuts() {
        guard management.shortcuts.reset() else { return }
        management.shortcutRevision += 1
        installShortcuts()
    }
    var shortcutEditingUnavailableKey: String? {
        _ = management.shortcutRevision
        return management.shortcuts.canEdit ? nil : "host.hotkeys.layoutUnavailable"
    }
}
