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
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: Bindable(model.management).shortcutSettingsPresented,
            entries: entries,
            registrationFailure: model.management.shortcutRegistrationFailure,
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
        DeadCellsShortcutStore.displayOrder.map(activeEntry)
    }

    private func activeEntry(_ action: DeadCellsShortcutAction) -> TrainerShortcutSettingsEntry {
        TrainerShortcutSettingsEntry(
            id: action.rawValue, title: localization.string(action.labelKey), icon: action.icon,
            chordText: model.shortcutText(action), isEditable: action.isEditable
        )
    }

}

struct DeadCellsProfileManagerView: View {
    let section: DeadCellsProfileSection
    let enabled: () -> Bool
    let loadEnabled: () -> Bool
    let actions: TrainerProfileManagerActions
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
            entries: section.entries,
            busy: section.activity.busy,
            enabled: enabled(),
            loadEnabled: loadEnabled(),
            warning: section.warning.map { localization.string($0) } ?? "",
            error: section.activity.error.map { localization.string($0) } ?? "",
            actions: actions
        )
        .onDisappear { section.clearWarning() }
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
            checks: model.management.diagnostics.map {
                TrainerDiagnosticEntry(check: displayCheck($0), localization: localization,
                                       replacesNativeDetailOnChange: $0.id == "game_connection" || $0.id == "profile_store")
            },
            busy: model.busy,
            canRefresh: model.hostActionsEnabled,
            canExport: model.hostActionsEnabled,
            error: deadCellsBackendError(model, localization: localization),
            actions: .init(
                refresh: model.runDiagnostics,
                export: { model.exportDiagnostics() },
                dismiss: { model.management.diagnosticsPresented = false }
            )
        )
    }

    private func text(_ key: String) -> String { localization.string(key) }

    private func displayCheck(_ check: TrainerDiagnosticCheck) -> TrainerDiagnosticCheck {
        let args = check.detail.arguments
        guard check.detail.key == "deadcells.diagnostics.connection.speedTarget", args.count == 2 else { return check }
        return .init(id: check.id, name: check.name, ok: check.ok,
                     detail: .init(key: check.detail.key, arguments: [localization.string(args[0]), args[1]]),
                     status: check.status)
    }
}

@MainActor
private func deadCellsBackendError(_ model: DeadCellsModel, localization: TrainerLocalizationStore) -> String {
    let key = model.backendStatus.error
    return key.isEmpty ? "" : localization.string(key, arguments: model.backendStatus.errorArguments)
}
