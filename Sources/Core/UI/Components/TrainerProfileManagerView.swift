import SwiftUI

package struct TrainerProfileManagerLabels {
    let title: String
    let explanation: String
    let name: String
    let picker: String
    let save: String
    let load: String
    let empty: String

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
    let refresh: () -> Void
    let save: (String, @escaping (Bool) -> Void) -> Void
    let load: (String) -> Void
    let delete: (String) -> Void
    let dismiss: () -> Void

    package init(
        refresh: @escaping () -> Void,
        save: @escaping (String, @escaping (Bool) -> Void) -> Void,
        load: @escaping (String) -> Void,
        delete: @escaping (String) -> Void,
        dismiss: @escaping () -> Void
    ) {
        self.refresh = refresh
        self.save = save
        self.load = load
        self.delete = delete
        self.dismiss = dismiss
    }
}

/// Modules provide an inventory and commands; Core owns the complete sheet
/// interaction without interpreting profile contents or application semantics.
package struct TrainerProfileManagerView: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = TrainerProfileSelection()
    @State private var lifetime = TrainerSheetLifetime()

    let labels: TrainerProfileManagerLabels
    let entries: [TrainerProfileEntry]
    let busy: Bool
    let enabled: Bool
    var warning = ""
    var error = ""
    let actions: TrainerProfileManagerActions

    package init(labels: TrainerProfileManagerLabels, entries: [TrainerProfileEntry], busy: Bool, enabled: Bool, warning: String = "", error: String = "", actions: TrainerProfileManagerActions) {
        self.labels = labels
        self.entries = entries
        self.busy = busy
        self.enabled = enabled
        self.warning = warning
        self.error = error
        self.actions = actions
    }

    private var canAct: Bool { lifetime.isActive && enabled && !busy && !selection.saving }
    private var selectedEntry: TrainerProfileEntry? { selection.selectedEntry(in: entries) }
    private var canUseSelection: Bool { canAct && selectedEntry != nil }

    package var body: some View {
        let presentationID = lifetime.id
        TrainerSheetScaffold(title: labels.title, icon: TrainerSemanticIcon.Tool.profiles, width: 620, minimumWidth: 360) {
            TrainerLoadingIndicator()
                .opacity(busy || selection.saving ? 1 : 0)
                .accessibilityHidden(!busy && !selection.saving)
                .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: busy || selection.saving)
            Button {
                guard lifetime.accepts(presentationID), canAct else { return }
                actions.refresh()
            } label: {
                Label(localization.localized("host.refresh"), systemImage: TrainerSemanticIcon.Concept.refresh)
            }.disabled(!canAct)
        } content: {
            Text(labels.explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !warning.isEmpty {
                Text(warning).font(.caption).foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                TrainerTextField(title: labels.name, text: $selection.draftName)
                    .frame(maxWidth: .infinity)
                TrainerPrimaryActionButton(title: labels.save,
                    enabled: canAct && !selection.trimmedName.isEmpty,
                    widthRole: .sheet) {
                    guard lifetime.accepts(presentationID), canAct, let request = selection.beginSave() else { return }
                    actions.save(request.name) { succeeded in
                        selection.completeSave(request, succeeded: succeeded)
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: theme.sheetSpacing) {
                if entries.isEmpty {
                    TrainerEmptyState(text: labels.empty).transition(.opacity)
                } else {
                    Picker(labels.picker, selection: $selection.selectedID) {
                        ForEach(entries) { entry in Text(entry.title).tag(entry.id) }
                    }
                    .trainerPicker(.form, state: canAct ? .interactive : .unavailable)
                    HStack {
                        TrainerPrimaryActionButton(title: labels.load,
                            enabled: canUseSelection,
                            widthRole: .sheet) {
                            guard lifetime.accepts(presentationID), canUseSelection, let selectedEntry else { return }
                            actions.load(selectedEntry.name)
                        }
                        Button(role: .destructive) {
                            guard lifetime.accepts(presentationID), canUseSelection, let selectedEntry else { return }
                            actions.delete(selectedEntry.name)
                        } label: {
                            Label(localization.localized("host.delete"), systemImage: TrainerSemanticIcon.Action.remove)
                        }.disabled(!canUseSelection)
                        Spacer()
                    }
                }
            }
            .frame(minHeight: 104, alignment: .topLeading)
            .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: entries.isEmpty)
            Text(error).foregroundStyle(theme.warning).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(minHeight: 18, alignment: .leading)
                .accessibilityHidden(error.isEmpty)
                .contentTransition(.opacity)
                .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: error)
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
