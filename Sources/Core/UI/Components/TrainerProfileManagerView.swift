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
    @State private var newerToDelete: TrainerProfileEntry?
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

    package var body: some View {
        let presentationID = lifetime.id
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
                    guard lifetime.accepts(presentationID), can(.saveProfile), let request = selection.beginSave() else { return }
                    actions.save(request.name) { succeeded in
                        selection.completeSave(request, succeeded: succeeded)
                    }
                }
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
                        ForEach(entries) { entry in Text(profileTitle(entry)).tag(entry.id) }
                    }
                    .trainerPicker(.form, state: canAct ? .interactive : .unavailable)
                    HStack(spacing: theme.compactControlSpacing) {
                        TrainerPrimaryActionButton(title: labels.load,
                            enabled: canUseSelection && loadEnabled && can(.loadProfile) && selectedEntry?.isNewer == false,
                            widthRole: .sheet) {
                            guard lifetime.accepts(presentationID), canUseSelection, loadEnabled, can(.loadProfile),
                                  let selectedEntry, !selectedEntry.isNewer else { return }
                            actions.load(selectedEntry.name)
                        }
                        .help(loadHelp)
                        Button(role: .destructive) {
                            guard lifetime.accepts(presentationID), can(deletion), let selectedEntry else { return }
                            if selectedEntry.isNewer { newerToDelete = selectedEntry }
                            else { actions.delete(selectedEntry.name) }
                        } label: {
                            Label(localization.localized("host.delete"), trainerIcon: .trash)
                        }
                        .disabled(!canUseSelection || !can(deletion))
                        .help(issues[deletion] ?? "")
                        Spacer()
                    }
                    if let entry = selectedEntry, entry.isNewer, let manage = actions.manageNewer {
                        HStack(spacing: theme.compactControlSpacing) {
                            Button(localization.localized("host.profile.exportOriginal")) {
                                guard lifetime.accepts(presentationID), can(.manageNewerProfile) else { return }
                                exportError = false
                                manage(.export, entry.id, nil) { encoded, success in
                                    guard lifetime.accepts(presentationID), success else { return }
                                    exportOriginal(encoded, entry: entry)
                                }
                            }
                            .disabled(!can(.manageNewerProfile))
                            .help(issues[.manageNewerProfile] ?? newerExplanation)
                            Button(localization.localized("host.profile.saveCopy")) {
                                guard lifetime.accepts(presentationID), can(.manageNewerProfile),
                                      let request = selection.beginSave() else { return }
                                manage(.copy, entry.id, request.name) { _, success in
                                    selection.completeSave(request, succeeded: success)
                                }
                            }
                            .disabled(!can(.manageNewerProfile) || selection.trimmedName.isEmpty
                                      || entry.name.utf8.elementsEqual(selection.trimmedName.utf8))
                            .help(issues[.manageNewerProfile] ?? localization.localized("host.profile.copyHelp"))
                        }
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
                    guard lifetime.accepts(presentationID) else { return }
                    dismiss()
                }
                .disabled(busy || selection.saving)
                .keyboardShortcut(.defaultAction)
            }
        }
        .trainerSheetDoneGestures(enabled: lifetime.accepts(presentationID) && !busy && !selection.saving) {
            dismiss()
        }
        .onChange(of: entries, initial: true) { _, _ in reconcileSelection() }
        .onChange(of: selection.savedNameToSelect) { _, _ in reconcileSelection() }
        .onAppear { lifetime.appear() }
        .onDisappear { lifetime.invalidate(); selection.invalidateSave() }
        .confirmationDialog(localization.localized("host.profile.deleteNewer"), isPresented: Binding(
            get: { newerToDelete != nil }, set: { if !$0 { newerToDelete = nil } }
        ), titleVisibility: .visible, presenting: newerToDelete) { entry in
            Button(localization.localized("host.delete"), role: .destructive) {
                guard lifetime.accepts(presentationID), can(.manageNewerProfile),
                      entries.contains(where: { $0.id == entry.id && $0.isNewer }) else { return }
                actions.manageNewer?(.delete, entry.id, nil) { _, _ in }
            }
            Button(localization.localized("host.cancel"), role: .cancel) {}
        } message: { entry in
            Text(entry.name)
        }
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

    private func exportOriginal(_ encoded: String?, entry: TrainerProfileEntry) {
        guard let encoded, let bytes = Data(base64Encoded: encoded) else { exportError = true; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = entry.name.replacingOccurrences(of: ":", with: "-") + ".json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try bytes.write(to: url, options: .atomic) }
            catch { exportError = true }
        }
    }

    private func reconcileSelection() {
        selection.reconcile(entries)
    }

    private func dismiss() {
        lifetime.invalidate()
        selection.invalidateSave()
        actions.dismiss()
    }
}
