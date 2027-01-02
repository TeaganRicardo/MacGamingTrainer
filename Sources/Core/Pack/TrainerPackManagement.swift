import SwiftUI

/// What the Worker last answered for Core's own sheets.
/// Each sheet, and the page that presents them, reads only its own part.
@MainActor @Observable
final class TrainerPackManagement {
    var profilesPresented = false
    fileprivate(set) var profiles: [TrainerProfileEntry] = []
    fileprivate(set) var profileRevisionProtection: Bool?
    /// Why a loaded profile left the shortcuts alone, or where a damaged one was kept.
    fileprivate(set) var profileWarning: TrainerTextToken?

    var diagnosticsPresented = false
    /// An empty report is valid. A nil report means the latest checks
    /// could not be read, so an earlier pass must not remain on screen.
    var diagnosticReport: [TrainerDiagnosticCheck]? = []
    var checks: [TrainerDiagnosticCheck] { diagnosticReport ?? [] }

    let saveRecovery = TrainerSaveRecoveryState()

    /// The work on the stopped game that waits for the player's agreement, and the reading it started from.
    struct Question: Identifiable {
        let id = UUID()
        let entry: GamePackWorkbench.Management.Maintenance
        let generation: UInt64
    }
    fileprivate(set) var confirming: Question?
}

extension TrainerPackModel {
    private struct ProfileReply: Decodable {
        let profiles: [TrainerProfileEntry]?
        let profileRecoveryPath: String?
        let profileRevisionProtection: Bool?
    }

    /// Profiles are files, so their list and shortcuts hold for any game process. Checks do not.
    func applyManagementReply(_ reply: BackendReply) {
        let command = BackendManagementCommand(rawValue: reply.command)
        let passive = workbench.management?.diagnostics?.passive?.live.command
        // A passive route can also be the ordinary status command.
        // A status reply without a report leaves the last checks alone.
        if command == .diagnostics || (reply.command == passive && reply.hasDiagnosticReport) {
            guard reply.success, services.session.acceptsCurrentReply(reply) else { return }
            // The shared decoder accepts both a flat legacy report and
            // a nested one. Never count a subset as the complete result.
            management.diagnosticReport = reply.decodeManagementResult(BackendDiagnosticSummary.self).flatMap { report in
                let checks = report.checks.compactMap(TrainerDiagnosticCheck.init(wire:))
                return checks.count == report.checks.count ? checks : nil
            }
            return
        }
        guard let command else { return }
        if let answer = reply.decodeManagementResult(ProfileReply.self) {
            if let profiles = answer.profiles { management.profiles = profiles }
            if command == .listProfiles, reply.success, answer.profiles != nil {
                management.profileRevisionProtection = answer.profileRevisionProtection == true
            }
            if let path = answer.profileRecoveryPath {
                management.profileWarning = TrainerTextToken(key: "host.profile.damagedCopy", arguments: [path])
            }
        }
        guard command == .loadProfile else { return }
        if let values = (reply.success ? reply.result : reply.state)?["shortcuts"] as? [String: Any] {
            applyCommittedProfileShortcuts(values)
        } else if reply.success {
            // A profile without a shortcut object still replaces the earlier settings.
            retireEdits()
        }
    }

    /// A Worker may have committed the durable profile even if its native
    /// replay failed or the process was replaced. Its returned shortcut
    /// object owns that independent part of the receipt.
    private func applyCommittedProfileShortcuts(_ values: [String: Any]) {
        retireEdits()
        let outcome = shortcuts.applyProfile(values)
        management.profileWarning = outcome.warningToken
        if outcome == .applied { shortcutsChanged() }
    }

    /// Why one of Core's own sheets cannot send this command now.
    func issue(_ command: BackendManagementCommand) -> TrainerTextToken? {
        issue(command == .diagnostics ? diagnosticsRequest().command : command.rawValue, afterBarrier: true)
    }

    // MARK: Maintenance

    /// These actions change files that a running game holds.
    func unavailableReason(_ entry: GamePackWorkbench.Management.Maintenance) -> TrainerTextToken? {
        if following.ending { return .busy }
        if services.targetObservation.isRunning || services.launch.isPending { return TrainerTextToken(key: "host.workbench.quitFirst") }
        return unavailableReason(entry.id, entry.action, hasReading: true)
    }

    func ask(_ entry: GamePackWorkbench.Management.Maintenance, generation: UInt64) {
        guard generation == controlGeneration(entry.id), unavailableReason(entry) == nil else { return }
        if entry.confirm != nil {
            management.confirming = .init(entry: entry, generation: generation)
        } else {
            cancelMaintenance()
            performMaintenance(entry, generation: generation)
        }
    }

    /// An answer belongs to one presentation, even if the same question is asked again.
    func answerMaintenance(_ id: UUID, approved: Bool) {
        guard let question = management.confirming, question.id == id else { return }
        management.confirming = nil
        if approved { performMaintenance(question.entry, generation: question.generation) }
    }

    /// The Host may not have noticed yet that the game started, so it looks once more.
    private func performMaintenance(_ entry: GamePackWorkbench.Management.Maintenance, generation: UInt64) {
        let stillAllowed: () -> Bool = { [weak self] in
            guard let self else { return false }
            return generation == self.controlGeneration(entry.id) && self.unavailableReason(entry) == nil
        }
        guard stillAllowed() else { return }
        services.refreshTargetPresence()
        guard stillAllowed() else { return }
        // A launch can begin while this command waits behind a read.
        send(entry.action, with: binding(entry.id), operation: entry.title, canDispatch: stillAllowed)
    }

    func cancelMaintenance() { if management.confirming != nil { management.confirming = nil } }

    // MARK: Profiles

    func openProfiles() {
        guard issue(.listProfiles) == nil else { return }
        management.profileWarning = nil
        management.profileRevisionProtection = nil
        management.profilesPresented = true
        listProfiles()
    }

    func listProfiles() { readProfiles { _ in } }

    /// Nothing when this read failed: the list from before does not say what is stored now.
    private func readProfiles(_ completion: @escaping (TrainerProfileInventory?) -> Void) {
        var current: TrainerProfileInventory?
        manage(.listProfiles, params: ["profileRevisionProtection": true], operation: "host.profile.title", announceSuccess: false, reply: { reply in
            if reply.success, let answer = reply.decodeManagementResult(ProfileReply.self), let entries = answer.profiles {
                current = TrainerProfileInventory(entries: entries, revisionProtection: answer.profileRevisionProtection == true)
            }
        }, completion: { completion($0 ? current : nil) })
    }

    /// The Worker saves its own settings; the shortcuts are Core's.
    func saveProfile(_ name: String, expectedRevision: String? = nil, completion: @escaping (Bool) -> Void) {
        management.profileWarning = nil
        var params: [String: Any] = ["name": name, "shortcuts": shortcuts.store.payload()]
        if let expectedRevision { params["expectedProfileRevision"] = expectedRevision }
        manage(.saveProfile, params: params, operation: "host.profile.save", completion: completion)
    }

    func loadProfile(_ name: String) {
        guard issue(.loadProfile) == nil else { return }
        management.profileWarning = nil
        send(BackendManagementCommand.loadProfile.rawValue, params: ["name": name], operation: "host.profile.load",
             receiptExpectation: .profile(name))
    }

    func deleteProfile(_ name: String, expectedRevision: String? = nil) {
        var params: [String: Any] = ["name": name]
        if let expectedRevision { params["expectedProfileRevision"] = expectedRevision }
        manage(.deleteProfile, params: params, operation: "host.delete")
    }

    private func manageNewerProfile(_ action: TrainerNewerProfileAction, id: String, name: String?,
                                    expectedRevision: String?, completion: @escaping (String?, Bool) -> Void) {
        let command = BackendManagementCommand.manageNewerProfile.rawValue
        guard let rule = commands.rule(for: command) else { completion(nil, false); return }
        services.session.manageNewerProfile(action, id: id, name: name, expectedRevision: expectedRevision, command: command,
                                            connected: connected, timeout: rule.timeoutSeconds, completion: completion)
    }

    var profileIssues: [BackendManagementCommand: TrainerTextToken] {
        let used: [BackendManagementCommand] = [.listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile]
        return Dictionary(uniqueKeysWithValues: used.compactMap { command in issue(command).map { (command, $0) } })
    }

    var profileActions: TrainerProfileManagerActions {
        TrainerProfileManagerActions(refresh: listProfiles, read: readProfiles,
                                     save: { self.saveProfile($0, expectedRevision: $1, completion: $2) },
                                     load: loadProfile, delete: { self.deleteProfile($0, expectedRevision: $1) },
                                     manageNewer: manageNewerProfile, dismiss: { self.management.profilesPresented = false })
    }

    // MARK: Diagnostics

    func openDiagnostics() {
        guard issue(.diagnostics) == nil else { return }
        management.diagnosticsPresented = true
        runDiagnostics()
    }

    func runDiagnostics() { manageDiagnostics(operation: "host.diagnostics.title") }

    private func manageDiagnostics(operation: String, reply: ((BackendReply) -> Void)? = nil) {
        let request = diagnosticsRequest()
        guard issue(request.command, afterBarrier: true) == nil else { return }
        services.session.send(commandName: request.command, using: commands, connected: connected,
                              params: request.params.mapValues(\.foundation), operation: operation,
                              announceSuccess: false, reply: { [weak self] answer in
            self?.finishDiagnostics(answer)
            reply?(answer)
        })
    }

    /// Unlike a routine poll, an explicit refresh must account for a
    /// successful passive reply that omitted the report entirely.
    func finishDiagnostics(_ reply: BackendReply) {
        guard reply.success, services.session.acceptsCurrentReply(reply), !reply.hasDiagnosticReport else { return }
        management.diagnosticReport = nil
    }

    func exportDiagnostics(saveHandler: TrainerDiagnosticsService.ExportSaveHandler? = nil) {
        manageDiagnostics(operation: "host.diagnostics.export") { [weak self] reply in
            self?.services.exportDiagnosticReply(reply, saveHandler: saveHandler)
        }
    }

    // MARK: Save Editor

    /// The editor starts with the list of saves.
    var saveEditorIssue: TrainerTextToken? { issue("save_editor_inventory", afterBarrier: true) }

    func makeSaveEditorModel(snapshotID: String? = nil) -> TrainerSaveEditorModel {
        let editor = TrainerSaveEditorModel(
            session: services.session, snapshotID: snapshotID, repairState: management.saveRecovery,
            offersRecovery: GamePackWorkbench.Management.saveRecoveryCommands.allSatisfy { commands.rule(for: $0) != nil },
            connected: { [weak self] in self?.connected ?? true }
        )
        editor.saveManager = services.saveManager
        management.saveRecovery.saveManager = services.saveManager
        return editor
    }

    func makeSaveEditor(snapshotID: String? = nil) -> TrainerToolWindowContent {
        makeSaveEditorModel(snapshotID: snapshotID).windowContent(
            domainIcons: (workbench.management?.saveEditor?.icons ?? [:]).mapValues { .declared($0) }
        )
    }

    /// These commands change nothing on the page, so their replies need no state.
    private func manage(
        _ command: BackendManagementCommand, params: [String: Any] = [:], operation: String, announceSuccess: Bool = true,
        reply: ((BackendReply) -> Void)? = nil, completion: ((Bool) -> Void)? = nil
    ) {
        services.session.send(commandName: command.rawValue, using: commands, connected: connected, params: params,
                              operation: operation, announceSuccess: announceSuccess, reply: reply, completion: completion)
    }
}

struct TrainerPackProfiles: View {
    let model: TrainerPackModel
    let help: String
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerProfileManagerView(
            labels: .init(localization: localization, explanation: localization.string(help)),
            entries: model.management.profiles, busy: model.isBusy, enabled: model.transportActionsEnabled,
            revisionProtection: model.management.profileRevisionProtection,
            issues: model.profileIssues.mapValues { localization.string($0) },
            warning: model.management.profileWarning.map { localization.string($0) } ?? "",
            error: model.requestError.map { localization.string($0) } ?? "",
            actions: model.profileActions
        )
    }
}

struct TrainerPackDiagnostics: View {
    let model: TrainerPackModel
    let help: String
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let issue = model.management.diagnosticReport == nil
            ? localization.localized("host.diagnostics.unreadable") : ""
        TrainerDiagnosticsView(
            labels: .init(localization: localization, explanation: localization.string(help)),
            checks: model.management.checks.map {
                TrainerDiagnosticEntry(check: $0, localization: localization, replacesNativeDetailOnChange: true)
            },
            busy: model.isBusy, canRefresh: model.issue(.diagnostics) == nil, canExport: model.issue(.diagnostics) == nil,
            error: model.requestError.map { localization.string($0) } ?? issue,
            actions: .init(refresh: model.runDiagnostics, export: { model.exportDiagnostics() },
                           dismiss: { model.management.diagnosticsPresented = false })
        )
    }
}
