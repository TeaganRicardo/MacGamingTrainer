import SwiftUI
import TrainerCore

/// The Host builds these groups and redraws them when its own state changes.
struct DeadCellsManagementSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerManagementGroups) private var managementGroups

    var body: some View {
        let section = DeadCellsWorkbenchSection.management
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            TrainerManagementGroups(groups: managementGroups)
                .trainerPanel()
        }
        .trainerSectionTarget(section.id)
    }
}

struct DeadCellsShortcutSettingsView: View {
    @Bindable var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: $model.shortcutSettingsPresented,
            entries: entries,
            registrationFailure: model.shortcutRegistrationFailure,
            editingUnavailableReason: model.shortcutEditingUnavailableKey.map { localization.localized($0) },
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: model.resetShortcuts,
            onAssign: { actionID, chord in
                guard let action = DeadCellsShortcutAction(rawValue: actionID) else {
                    return .rejected(messageKey: "host.hotkeys.unrecognized")
                }
                return model.setShortcut(action, chord: chord)
            }
        )
    }
    private var entries: [TrainerShortcutSettingsEntry] {
        let common = DeadCellsPlannedFunctions.commonToggles.compactMap { toggle -> TrainerShortcutSettingsEntry? in
            switch toggle {
            case .infiniteHealth: activeEntry(.infiniteHealth)
            case .planned(let function): actionEntry(function)
            }
        }
        return common + [activeEntry(.decreaseGameSpeed), activeEntry(.increaseGameSpeed)]
            + DeadCellsShortcutStore.runShortcutActions.compactMap { actionEntry($0) }
            + [activeEntry(.disableAll)]
    }

    private func activeEntry(_ action: DeadCellsShortcutAction) -> TrainerShortcutSettingsEntry {
        TrainerShortcutSettingsEntry(
            id: action.rawValue, title: localization.string(action.labelKey), icon: action.icon,
            chordText: model.shortcutText(action), isEditable: action.isEditable
        )
    }

    private func actionEntry(_ function: DeadCellsPlannedFunction) -> TrainerShortcutSettingsEntry? {
        if let action = DeadCellsShortcutAction(rawValue: function.id) { return activeEntry(action) }
        return plannedEntry(function)
    }

    private func plannedEntry(_ function: DeadCellsPlannedFunction) -> TrainerShortcutSettingsEntry? {
        guard let chord = DeadCellsShortcutStore.plannedShortcutText(function) else { return nil }
        return TrainerShortcutSettingsEntry(
            id: function.id,
            title: localization.string("deadcells.shortcut.plannedDefaultTitle",
                                       arguments: [localization.string(function.titleKey)]),
            icon: function.icon, chordText: chord, isEditable: false
        )
    }
}

struct DeadCellsProfileManagerView: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerProfileManagerView(
            labels: .init(
                title: text("deadcells.manage.profiles"),
                explanation: text("deadcells.profile.explanation"),
                name: text("deadcells.profile.namePlaceholder"),
                picker: text("deadcells.profile.picker"),
                save: text("deadcells.profile.saveCurrent"),
                load: text("deadcells.profile.load"),
                empty: text("deadcells.profile.empty")
            ),
            entries: model.profiles,
            busy: model.busy,
            enabled: model.hostActionsEnabled && model.canAcceptRuntimeAction,
            loadEnabled: model.unavailableReason(.loadProfile) == nil,
            warning: model.profileShortcutWarning.map { localization.string($0) } ?? "",
            error: deadCellsBackendError(model, localization: localization),
            actions: .init(
                refresh: model.listProfiles,
                save: { name, completion in model.saveProfile(name, completion: completion) },
                load: model.loadProfile,
                delete: model.deleteProfile,
                dismiss: { model.profilesPresented = false }
            )
        )
        .onDisappear { model.clearProfileShortcutWarning() }
    }

    private func text(_ key: String) -> String { localization.string(key) }
}

struct DeadCellsDiagnosticsView: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerDiagnosticsView(
            labels: .init(
                title: text("deadcells.manage.diagnostics"),
                explanation: text("deadcells.diagnostics.explanation"),
                refresh: text("deadcells.diagnostics.rerun"),
                export: text("deadcells.diagnostics.export")
            ),
            checks: model.diagnostics.map { TrainerDiagnosticEntry(check: $0, localization: localization) },
            busy: model.busy,
            canRefresh: model.hostActionsEnabled,
            canExport: model.hostActionsEnabled,
            error: deadCellsBackendError(model, localization: localization),
            actions: .init(
                refresh: model.runDiagnostics,
                export: { model.exportDiagnostics() },
                dismiss: { model.diagnosticsPresented = false }
            )
        )
    }

    private func text(_ key: String) -> String { localization.string(key) }
}

@MainActor
private func deadCellsBackendError(_ model: DeadCellsModel, localization: TrainerLocalizationStore) -> String {
    let key = model.backendStatus.error
    return key.isEmpty ? "" : localization.string(key, arguments: model.backendStatus.errorArguments)
}
