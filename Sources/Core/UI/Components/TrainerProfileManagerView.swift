import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension TrainerBackendSession {
    package func manageNewerProfile(
        _ action: TrainerNewerProfileAction, id: String, name: String?, expectedRevision: String? = nil, command: String,
        connected: Bool = true, timeout: TimeInterval, completion: @escaping (String?, Bool) -> Void
    ) {
        let operation: String
        switch action {
        case .export: operation = "host.profile.exportOriginal"
        case .copy: operation = "host.profile.saveCopy"
        case .delete: operation = "host.delete"
        }
        var encoded: String?
        send(command, params: action.parameters(id: id, name: name, expectedRevision: expectedRevision), connected: connected, operation: operation,
             announceSuccess: action != .export, timeout: timeout, requiresTrustedTarget: false,
             reply: { encoded = $0.result?["profileBytes"] as? String },
             completion: { completion(encoded, $0) })
    }
}

package struct TrainerProfileManagerLabels {
    let title: String
    let explanation: String
    let name: String
    let picker: String
    let save: String
    let load: String
    let empty: String

    @MainActor
    package init(localization: TrainerLocalizationStore, explanation: String,
                 title: String? = nil, name: String? = nil, picker: String? = nil,
                 save: String? = nil, load: String? = nil, empty: String? = nil) {
        self.init(title: title ?? localization.localized("host.profile.title"), explanation: explanation,
                  name: name ?? localization.localized("host.profile.name"),
                  picker: picker ?? localization.localized("host.profile.picker"),
                  save: save ?? localization.localized("host.profile.save"),
                  load: load ?? localization.localized("host.profile.load"),
                  empty: empty ?? localization.localized("host.profile.empty"))
    }

    package init(title: String, explanation: String, name: String, picker: String, save: String, load: String, empty: String) {
        self.title = title
        self.explanation = explanation
        self.name = name
        self.picker = picker
        self.save = save
        self.load = load
        self.empty = empty
    }
}

package struct TrainerProfileManagerActions {
    package typealias ManageNewerProfile = (TrainerNewerProfileAction, String, String?, String?, @escaping (String?, Bool) -> Void) -> Void
    /// The profiles as they are stored now, or nothing when they could not be read.
    package typealias ReadProfiles = (@escaping (TrainerProfileInventory?) -> Void) -> Void
    let refresh: () -> Void
    let read: ReadProfiles
    let save: (String, String, @escaping (Bool) -> Void) -> Void
    let load: (String) -> Void
    let delete: (String, String) -> Void
    let manageNewer: ManageNewerProfile?
    let dismiss: () -> Void

    package init(
        refresh: @escaping () -> Void,
        read: @escaping ReadProfiles,
        save: @escaping (String, String, @escaping (Bool) -> Void) -> Void,
        load: @escaping (String) -> Void,
        delete: @escaping (String, String) -> Void,
        manageNewer: ManageNewerProfile? = nil,
        dismiss: @escaping () -> Void
    ) {
        self.refresh = refresh
        self.read = read
        self.save = save
        self.load = load
        self.delete = delete
        self.manageNewer = manageNewer
        self.dismiss = dismiss
    }
}

/// Modules provide an inventory and commands; Core owns the complete sheet
/// interaction without interpreting profile contents or application semantics.
package struct TrainerProfileManagerView: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    @State private var selection = TrainerProfileSelection()
    @State private var lifetime = TrainerSheetLifetime()
    private struct Question {
        let id = UUID()
        let entry: TrainerProfileEntry
        /// The name being saved again. Nothing when the profile is to be deleted.
        var draft: UUID?
    }

    @State private var rowID = UUID()
    /// Neither a deleted nor a replaced profile can be brought back.
    @State private var question: Question?
    @State private var exportError = false
    @State private var writeIssue: String?
    @State private var pendingDelete: UUID?

    let labels: TrainerProfileManagerLabels
    let entries: [TrainerProfileEntry]
    let busy: Bool
    let enabled: Bool
    let revisionProtection: Bool?
    /// Why a command cannot be sent, for a page whose commands do not all need the same.
    let issues: [BackendManagementCommand: String]
    var warning = ""
    var error = ""
    let actions: TrainerProfileManagerActions

    package init(labels: TrainerProfileManagerLabels, entries: [TrainerProfileEntry], busy: Bool, enabled: Bool,
                 revisionProtection: Bool? = nil, issues: [BackendManagementCommand: String] = [:],
                 warning: String = "", error: String = "", actions: TrainerProfileManagerActions) {
        self.labels = labels
        self.entries = entries
        self.busy = busy
        self.enabled = enabled
        self.revisionProtection = revisionProtection
        self.issues = issues
        self.warning = warning
        self.error = error
        self.actions = actions
    }

    private var working: Bool { busy || selection.saving || pendingDelete != nil }
    private var canAct: Bool { lifetime.isActive && enabled && !working }
    private var selectedEntry: TrainerProfileEntry? { selection.selectedEntry(in: entries) }
    private var canUseSelection: Bool { canAct && selectedEntry != nil }
    private func can(_ command: BackendManagementCommand) -> Bool { canAct && issues[command] == nil }
    private var deletion: BackendManagementCommand { selectedEntry?.isNewer == true ? .manageNewerProfile : .deleteProfile }
    private var canManageNewer: Bool { actions.manageNewer != nil && can(.manageNewerProfile) }
    private var canSave: Bool { can(.saveProfile) && revisionProtection != false }
    private var canDelete: Bool {
        revisionProtection != false && (selectedEntry?.isNewer == true ? canManageNewer : can(.deleteProfile))
    }
    private var protectionIssue: String? {
        if revisionProtection == false {
            return "host.profile.revisionUnavailable"
        }
        return writeIssue
    }

    package var body: some View {
        let presentationID = lifetime.id
        let row = rowID
        let draft = selection.draftID
        let displayed = selectedEntry
        let acceptsRow = { lifetime.accepts(presentationID) && rowID == row && selectedEntry == displayed }
        TrainerSheetScaffold(title: labels.title, icon: TrainerSemanticIcon.Tool.profiles, width: 620, minimumWidth: 360) {
            TrainerLoadingIndicator()
                .opacity(working ? 1 : 0)
                .animation(TrainerMotion.animation(.transientFeedback), value: working)
            Button {
                guard lifetime.accepts(presentationID), can(.listProfiles) else { return }
                writeIssue = nil
                actions.refresh()
            } label: {
                Label(localization.localized("host.refresh"), trainerIcon: .refresh)
            }
            .disabled(!can(.listProfiles))
            .help(issues[.listProfiles] ?? "")
        } content: {
            HStack(spacing: theme.compactControlSpacing) {
                TrainerTextField(title: labels.name, text: $selection.draftName, accessibilityLabel: labels.name, helpText: labels.explanation)
                    .frame(maxWidth: .infinity)
                TrainerPrimaryActionButton(title: labels.save,
                    enabled: canSave && !selection.trimmedName.isEmpty,
                    widthRole: .sheet) {
                    guard lifetime.accepts(presentationID), canSave else { return }
                    save(draft)
                }
                .id(draft)
                .help(issues[.saveProfile] ?? labels.explanation)
            }
            Divider()
            let newerExplanation = localization.localized("host.profile.newerExplanation")
            let loadHelp = selectedEntry?.isNewer == true ? newerExplanation : issues[.loadProfile] ?? ""
            VStack(alignment: .leading, spacing: theme.sheetSpacing) {
                if entries.isEmpty {
                    TrainerEmptyState(text: labels.empty).transition(.opacity)
                } else {
                    Picker(labels.picker, selection: $selection.selectedID) {
                        ForEach(entries, id: \.pickerID) { entry in Text(profileTitle(entry)).tag(entry.pickerID) }
                    }
                    .trainerPicker(.form, state: canAct ? .interactive : .unavailable)
                    HStack(spacing: theme.compactControlSpacing) {
                        TrainerPrimaryActionButton(title: labels.load,
                            enabled: canUseSelection && can(.loadProfile) && selectedEntry?.isNewer == false,
                            widthRole: .sheet) {
                            guard acceptsRow(), can(.loadProfile), let displayed, !displayed.isNewer else { return }
                            actions.load(displayed.name)
                        }
                        .help(loadHelp)
                        Button(role: .destructive) {
                            guard acceptsRow(), canDelete, let displayed else { return }
                            if displayed.conditionalRevision != nil { question = Question(entry: displayed) }
                            else { prepareDelete(displayed, presentation: presentationID) }
                        } label: {
                            Label(localization.localized("host.delete"), trainerIcon: .trash)
                        }
                        .disabled(!canUseSelection || !canDelete)
                        .help(issues[deletion] ?? "")
                        Spacer()
                    }
                    .id(row)
                    if let entry = displayed, entry.isNewer, let manage = actions.manageNewer {
                        HStack(spacing: theme.compactControlSpacing) {
                            Button(localization.localized("host.profile.exportOriginal")) {
                                guard acceptsRow(), canManageNewer else { return }
                                exportError = false
                                manage(.export, entry.id, nil, nil) { encoded, success in
                                    guard acceptsRow(), success else { return }
                                    exportOriginal(encoded, entry: entry, acceptsRow: acceptsRow)
                                }
                            }
                            .disabled(!can(.manageNewerProfile))
                            .help(issues[.manageNewerProfile] ?? newerExplanation)
                            Button(localization.localized("host.profile.saveCopy")) {
                                guard acceptsRow(), canManageNewer,
                                      !entry.name.utf8.elementsEqual(selection.trimmedName.utf8),
                                      let request = selection.beginSave(for: draft) else { return }
                                manage(.copy, entry.id, request.name, nil) { _, success in
                                    selection.completeSave(request, succeeded: success)
                                }
                            }
                            .id(draft)
                            .disabled(!can(.manageNewerProfile) || selection.trimmedName.isEmpty
                                      || entry.name.utf8.elementsEqual(selection.trimmedName.utf8))
                            .help(issues[.manageNewerProfile] ?? localization.localized("host.profile.copyHelp"))
                        }
                        .id(row)
                    }
                    if selectedEntry?.isNewer == true {
                        Text(newerExplanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(minHeight: 104, alignment: .topLeading)
            .animation(TrainerMotion.animation(.transientFeedback), value: entries.isEmpty)
            let message = [exportError ? localization.localized("host.profile.exportFailed") : error, warning,
                           protectionIssue.map { localization.localized($0) } ?? ""]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            Text(message).foregroundStyle(theme.warning).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(minHeight: 18, alignment: .leading)
                .contentTransition(.opacity)
                .animation(TrainerMotion.animation(.transientFeedback), value: message)
        } footer: {
            HStack {
                Spacer()
                TrainerPrimaryActionButton(title: localization.localized("host.done"), enabled: !working,
                                           widthRole: .sheet) { dismiss(presentationID) }
            }
        }
        .trainerSheetEscape(enabled: lifetime.accepts(presentationID) && !working) {
            dismiss(presentationID)
        }
        .onChange(of: entries, initial: true) { _, _ in reconcileSelection() }
        .onChange(of: selection.savedNameToSelect) { _, _ in reconcileSelection() }
        // Replace native buttons and retire retained callbacks even if the
        // next inventory reuses a profile ID, or a removed row reappears.
        .onChange(of: selectedEntry) { _, current in
            rowID = UUID()
            if let question, question.draft == nil, question.entry != current { self.question = nil }
            exportError = false
        }
        // A question to replace a profile is about the one that was shown.
        .onChange(of: selection.replacedEntry(in: entries)) { _, current in
            if let question, question.draft != nil, question.entry != current { self.question = nil }
        }
        .onChange(of: canDelete) { if !canDelete, question?.draft == nil { question = nil } }
        .onChange(of: canSave) { if !canSave, question?.draft != nil { question = nil } }
        // SwiftUI can dismiss the dialog before invoking a button. Each
        // button resolves only the specific question that created it.
        .confirmationDialog(localization.localized(question?.draft != nil ? "host.profile.replaceTitle"
                                                   : question?.entry.isNewer == true ? "host.profile.deleteNewer" : "host.profile.deleteTitle"),
                             isPresented: .constant(question != nil),
                             titleVisibility: .visible, presenting: question) { asked in
            Button(localization.localized(asked.draft == nil ? "host.delete" : "host.profile.replace"), role: .destructive) {
                guard lifetime.accepts(presentationID), question?.id == asked.id else { return }
                question = nil
                if let draft = asked.draft {
                    guard canSave else { return }
                    save(draft, replacing: asked.entry)
                } else {
                    guard canDelete, selectedEntry == asked.entry else { return }
                    delete(asked.entry, presentation: presentationID)
                }
            }
            Button(localization.localized("host.cancel"), role: .cancel) {
                if question?.id == asked.id { question = nil }
            }
        } message: { asked in
            Text(asked.entry.name)
        }
        .id(presentationID)
        .onAppear { lifetime.appear() }
        .onDisappear { invalidate() }
    }

    /// A fresh inventory supplies the revision (or conditional absence). The Worker
    /// must match that condition under its writer lock, not just accept our name.
    private func save(_ draft: UUID, replacing approved: TrainerProfileEntry? = nil) {
        guard let request = selection.beginSave(for: draft) else { return }
        writeIssue = nil
        actions.read { current in
            guard selection.pendingSave == request else { return }
            guard selection.draftID == draft, let current else { return selection.completeSave(request, succeeded: false) }
            guard current.revisionProtection else {
                writeIssue = "host.profile.revisionUnavailable"
                return selection.completeSave(request, succeeded: false)
            }
            let existing = current.entries.first { $0.name.utf8.elementsEqual(request.name.utf8) }
            if let existing {
                guard !existing.isNewer else {
                    writeIssue = "host.profile.newerExplanation"
                    return selection.completeSave(request, succeeded: false)
                }
                guard let revision = existing.conditionalRevision else {
                    writeIssue = "host.profile.revisionUnavailable"
                    return selection.completeSave(request, succeeded: false)
                }
                guard existing == approved else {
                    selection.completeSave(request, succeeded: false)
                    question = Question(entry: existing, draft: draft)
                    return
                }
                actions.save(request.name, revision) { selection.completeSave(request, succeeded: $0) }
            } else if approved == nil {
                actions.save(request.name, BackendProfileRevision.absent) { selection.completeSave(request, succeeded: $0) }
            } else {
                writeIssue = "host.profile.revisionChanged"
                selection.completeSave(request, succeeded: false)
            }
        }
    }

    /// An ordinary load reply from a compatible Worker may carry legacy row
    /// metadata. Read the protected row before asking about deletion.
    private func prepareDelete(_ displayed: TrainerProfileEntry, presentation: UUID) {
        writeIssue = nil
        let request = UUID()
        pendingDelete = request
        actions.read { current in
            guard pendingDelete == request, lifetime.accepts(presentation) else { return }
            pendingDelete = nil
            guard let current else { return }
            guard current.revisionProtection else { writeIssue = "host.profile.revisionUnavailable"; return }
            guard selectedEntry?.pickerID == displayed.pickerID,
                  let target = current.entries.first(where: {
                      $0.pickerID == displayed.pickerID && $0.name.utf8.elementsEqual(displayed.name.utf8)
                  }) else { writeIssue = "host.profile.revisionChanged"; return }
            guard target.conditionalRevision != nil else { writeIssue = "host.profile.revisionUnavailable"; return }
            question = Question(entry: target)
        }
    }

    private func delete(_ approved: TrainerProfileEntry, presentation: UUID) {
        guard let revision = approved.conditionalRevision else { return }
        writeIssue = nil
        let request = UUID()
        pendingDelete = request
        actions.read { current in
            guard pendingDelete == request, lifetime.accepts(presentation) else { return }
            pendingDelete = nil
            guard let current else { return }
            guard current.revisionProtection else { writeIssue = "host.profile.revisionUnavailable"; return }
            guard selectedEntry == approved, current.entries.contains(approved) else {
                writeIssue = "host.profile.revisionChanged"
                return
            }
            if approved.isNewer { actions.manageNewer?(.delete, approved.id, nil, revision) { _, _ in } }
            else { actions.delete(approved.name, revision) }
        }
    }

    private func profileTitle(_ entry: TrainerProfileEntry) -> String {
        let title = entry.title(in: localization.language)
        if let version = entry.newerSchemaVersion {
            return title + " · " + localization.localized("host.profile.newerFormat", arguments: [version])
        }
        if let version = entry.newerPayloadVersion {
            return title + " · " + localization.localized("host.profile.newerData", arguments: [version])
        }
        return title
    }

    private func exportOriginal(_ encoded: String?, entry: TrainerProfileEntry, acceptsRow: @escaping () -> Bool) {
        guard let encoded, let bytes = Data(base64Encoded: encoded) else { exportError = true; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = entry.name.replacingOccurrences(of: ":", with: "-") + ".json"
        panel.begin { response in
            guard acceptsRow(), response == .OK, let url = panel.url else { return }
            do { try bytes.write(to: url, options: .atomic) }
            catch { exportError = true }
        }
    }

    private func reconcileSelection() {
        selection.reconcile(entries)
    }

    private func invalidate() {
        lifetime.invalidate()
        question = nil
        exportError = false
        writeIssue = nil
        pendingDelete = nil
        selection.invalidateSave()
    }

    private func dismiss(_ presentationID: UUID) {
        guard lifetime.accepts(presentationID), !working else { return }
        invalidate()
        actions.dismiss()
    }
}
