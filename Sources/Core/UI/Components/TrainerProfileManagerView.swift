import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension TrainerBackendSession {
    package func manageNewerProfile(
        _ action: TrainerNewerProfileAction, id: String, name: String?, command: String,
        connected: Bool = true, timeout: TimeInterval, completion: @escaping (String?, Bool) -> Void
    ) {
        let operation: String
        switch action {
        case .export: operation = "host.profile.exportOriginal"
        case .copy: operation = "host.profile.saveCopy"
        case .delete: operation = "host.delete"
        }
        var encoded: String?
        send(command, params: action.parameters(id: id, name: name), connected: connected, operation: operation,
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
    package typealias ManageNewerProfile = (TrainerNewerProfileAction, String, String?, @escaping (String?, Bool) -> Void) -> Void
    let refresh: () -> Void
    let save: (String, @escaping (Bool) -> Void) -> Void
    let load: (String) -> Void
    let delete: (String) -> Void
    let manageNewer: ManageNewerProfile?
    let dismiss: () -> Void

    package init(
        refresh: @escaping () -> Void,
        save: @escaping (String, @escaping (Bool) -> Void) -> Void,
        load: @escaping (String) -> Void,
        delete: @escaping (String) -> Void,
        manageNewer: ManageNewerProfile? = nil,
        dismiss: @escaping () -> Void
    ) {
        self.refresh = refresh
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
    private struct Deletion {
        let id = UUID()
        let entry: TrainerProfileEntry
    }

    @State private var rowID = UUID()
    @State private var newerToDelete: Deletion?
    @State private var exportError = false

    let labels: TrainerProfileManagerLabels
    let entries: [TrainerProfileEntry]
    let busy: Bool
    let enabled: Bool
    let loadEnabled: Bool
    /// Why a command cannot be sent, for a page whose commands do not all need the same.
    let issues: [BackendManagementCommand: String]
    var warning = ""
    var error = ""
    let actions: TrainerProfileManagerActions

    package init(labels: TrainerProfileManagerLabels, entries: [TrainerProfileEntry], busy: Bool, enabled: Bool, loadEnabled: Bool = true,
                 issues: [BackendManagementCommand: String] = [:], warning: String = "", error: String = "", actions: TrainerProfileManagerActions) {
        self.labels = labels
        self.entries = entries
        self.busy = busy
        self.enabled = enabled
        self.loadEnabled = loadEnabled
        self.issues = issues
        self.warning = warning
        self.error = error
        self.actions = actions
    }

    private var canAct: Bool { lifetime.isActive && enabled && !busy && !selection.saving }
    private var selectedEntry: TrainerProfileEntry? { selection.selectedEntry(in: entries) }
    private var canUseSelection: Bool { canAct && selectedEntry != nil }
    private func can(_ command: BackendManagementCommand) -> Bool { canAct && issues[command] == nil }
    private var deletion: BackendManagementCommand { selectedEntry?.isNewer == true ? .manageNewerProfile : .deleteProfile }
    private var canManageNewer: Bool { actions.manageNewer != nil && can(.manageNewerProfile) }
    private var canDelete: Bool { selectedEntry?.isNewer == true ? canManageNewer : can(.deleteProfile) }

    package var body: some View {
        let presentationID = lifetime.id
        let row = rowID
        let draft = selection.draftID
        let displayed = selectedEntry
        let acceptsRow = { lifetime.accepts(presentationID) && rowID == row && selectedEntry == displayed }
        TrainerSheetScaffold(title: labels.title, icon: TrainerSemanticIcon.Tool.profiles, width: 620, minimumWidth: 360) {
            TrainerLoadingIndicator()
                .opacity(busy || selection.saving ? 1 : 0)
                .animation(TrainerMotion.animation(.transientFeedback), value: busy || selection.saving)
            Button {
                guard lifetime.accepts(presentationID), can(.listProfiles) else { return }
                actions.refresh()
            } label: {
                Label(localization.localized("host.refresh"), trainerIcon: .refresh)
            }
            .disabled(!can(.listProfiles))
            .help(issues[.listProfiles] ?? "")
        } content: {
            HStack(spacing: theme.compactControlSpacing) {
                TrainerTextField(title: labels.name, text: $selection.draftName, helpText: labels.explanation)
                    .frame(maxWidth: .infinity)
                TrainerPrimaryActionButton(title: labels.save,
                    enabled: can(.saveProfile) && !selection.trimmedName.isEmpty,
                    widthRole: .sheet) {
                    guard lifetime.accepts(presentationID), can(.saveProfile),
                          let request = selection.beginSave(for: draft) else { return }
                    actions.save(request.name) { succeeded in
                        selection.completeSave(request, succeeded: succeeded)
                    }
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
                            enabled: canUseSelection && loadEnabled && can(.loadProfile) && selectedEntry?.isNewer == false,
                            widthRole: .sheet) {
                            guard acceptsRow(), loadEnabled, can(.loadProfile), let displayed, !displayed.isNewer else { return }
                            actions.load(displayed.name)
                        }
                        .help(loadHelp)
                        Button(role: .destructive) {
                            guard acceptsRow(), canDelete, let displayed else { return }
                            if displayed.isNewer { newerToDelete = Deletion(entry: displayed) }
                            else { actions.delete(displayed.name) }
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
                                manage(.export, entry.id, nil) { encoded, success in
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
                                manage(.copy, entry.id, request.name) { _, success in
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
            let message = [exportError ? localization.localized("host.profile.exportFailed") : error, warning]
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
                Button(localization.localized("host.done")) {
                    dismiss(presentationID)
                }
                .disabled(busy || selection.saving)
                .keyboardShortcut(.defaultAction)
            }
        }
        .trainerSheetDoneGestures(enabled: lifetime.accepts(presentationID) && !busy && !selection.saving) {
            dismiss(presentationID)
        }
        .onChange(of: entries, initial: true) { _, _ in reconcileSelection() }
        .onChange(of: selection.savedNameToSelect) { _, _ in reconcileSelection() }
        // Replace native buttons and retire retained callbacks even if the
        // next inventory reuses a profile ID, or a removed row reappears.
        .onChange(of: selectedEntry) {
            rowID = UUID()
            newerToDelete = nil
            exportError = false
        }
        .onChange(of: canManageNewer) { if !canManageNewer { newerToDelete = nil } }
        // SwiftUI can dismiss the dialog before invoking a button. Each
        // button resolves only the specific question that created it.
        .confirmationDialog(localization.localized("host.profile.deleteNewer"),
                             isPresented: .constant(newerToDelete != nil),
                             titleVisibility: .visible, presenting: newerToDelete) { question in
            Button(localization.localized("host.delete"), role: .destructive) {
                guard lifetime.accepts(presentationID), newerToDelete?.id == question.id else { return }
                newerToDelete = nil
                guard canManageNewer, selectedEntry == question.entry else { return }
                actions.manageNewer?(.delete, question.entry.id, nil) { _, _ in }
            }
            Button(localization.localized("host.cancel"), role: .cancel) {
                if newerToDelete?.id == question.id { newerToDelete = nil }
            }
        } message: { question in
            Text(question.entry.name)
        }
        .id(presentationID)
        .onAppear { lifetime.appear() }
        .onDisappear { invalidate() }
    }

    private func profileTitle(_ entry: TrainerProfileEntry) -> String {
        if let version = entry.newerSchemaVersion {
            return entry.title + " · " + localization.localized("host.profile.newerFormat", arguments: [version])
        }
        if let version = entry.newerPayloadVersion {
            return entry.title + " · " + localization.localized("host.profile.newerData", arguments: [version])
        }
        return entry.title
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
        newerToDelete = nil
        exportError = false
        selection.invalidateSave()
    }

    private func dismiss(_ presentationID: UUID) {
        guard lifetime.accepts(presentationID), !busy, !selection.saving else { return }
        invalidate()
        actions.dismiss()
    }
}
