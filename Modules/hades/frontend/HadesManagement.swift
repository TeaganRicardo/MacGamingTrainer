import SwiftUI
import TrainerCore

struct HadesManagementUtilities: View {
    @Environment(\.trainerManagementGroups) private var managementGroups

    var body: some View {
        TrainerManagementGroups(groups: managementGroups)
            .trainerPanel()
    }
}

struct HadesProfileManagerView: View {
    let model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    var body: some View {
        TrainerProfileManagerView(
            labels: .init(title: text("hades.manage.profiles"), explanation: text("hades.profile.explanation"),
                name: text("hades.profile.name"), picker: text("hades.manage.profiles"),
                save: text("hades.profile.save"), load: text("hades.profile.load"), empty: text("hades.profile.empty")),
            entries: model.profiles,
            busy: model.busy, enabled: model.canUseBackend && model.canAcceptRuntimeAction,
            warning: model.profileShortcutWarning.map { localization.string($0) } ?? "",
            error: hadesManagementError(model, localization: localization),
            actions: .init(refresh: model.listProfiles,
                save: { name, completion in model.saveProfile(name, completion: completion) }, load: model.loadProfile,
                delete: model.deleteProfile, manageNewer: model.manageNewerProfile,
                dismiss: { model.profilesPresented = false })
        )
        .onDisappear { model.clearProfileShortcutWarning() }
    }
}

struct HadesDiagnosticsView: View {
    let model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private var enabled: Bool { model.hostActionsEnabled }

    var body: some View {
        TrainerDiagnosticsView(
            labels: .init(title: text("hades.manage.diagnostics"), explanation: text("hades.diagnostics.explanation"),
                refresh: text("hades.diagnostics.rerun"), export: text("hades.diagnostics.export")),
            checks: model.diagnostics.map {
                TrainerDiagnosticEntry(check: $0, localization: localization)
            },
            busy: model.busy, canRefresh: enabled, canExport: enabled,
            error: hadesManagementError(model, localization: localization),
            actions: .init(refresh: model.runDiagnostics, export: { model.exportDiagnostics() },
                dismiss: { model.diagnosticsPresented = false })
        )
    }
}

@MainActor
private func hadesManagementError(_ model: HadesTrainerModel, localization: TrainerLocalizationStore) -> String {
    let token = model.observationIssue
        ?? TrainerTextToken(key: model.backendStatus.error, arguments: model.backendStatus.errorArguments)
    return token.key.isEmpty ? "" : localization.string(token)
}

struct HadesShortcutSettingsView: View {
    @Bindable var model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: $model.shortcutSettingsPresented,
            entries: HadesWorkbenchCatalog.orderedShortcutActions.map { action in
                TrainerShortcutSettingsEntry(
                    id: action.rawValue,
                    title: localization.string(action.key),
                    icon: action.icon,
                    chordText: model.shortcutText(action),
                    isEditable: action != .disableAll
                )
            },
            registrationFailure: model.shortcutRegistrationFailure,
            editingUnavailableReason: model.shortcutEditingUnavailableKey.map { localization.localized($0) },
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: model.resetShortcuts,
            onAssign: { actionID, chord in
                guard let action = HadesShortcutAction(rawValue: actionID) else {
                    return .rejected(messageKey: "host.hotkeys.unrecognized")
                }
                return model.setShortcut(action, chord: chord)
            }
        )
    }
}
