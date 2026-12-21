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
    let section: HadesProfileSection
    let activity: () -> HadesProfileSection.Activity
    let enabled: () -> Bool
    let actions: TrainerProfileManagerActions
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    var body: some View {
        let activity = activity()
        TrainerProfileManagerView(
            labels: .init(title: text("hades.manage.profiles"), explanation: text("hades.profile.explanation"),
                name: text("hades.profile.name"), picker: text("hades.manage.profiles"),
                save: text("hades.profile.save"), load: text("hades.profile.load"), empty: text("hades.profile.empty")),
            entries: section.entries,
            busy: activity.busy, enabled: enabled(),
            warning: section.warning.map { localization.string($0) } ?? "",
            error: activity.error.map { localization.string($0) } ?? "",
            actions: actions
        )
        .onDisappear { section.clearWarning() }
    }
}

struct HadesDiagnosticsView: View {
    let model: HadesModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private var enabled: Bool { model.hostActionsEnabled }

    var body: some View {
        TrainerDiagnosticsView(
            labels: .init(title: text("hades.manage.diagnostics"), explanation: text("hades.diagnostics.explanation"),
                refresh: text("hades.diagnostics.rerun"), export: text("hades.diagnostics.export")),
            checks: model.management.diagnostics.map {
                TrainerDiagnosticEntry(check: displayCheck($0), localization: localization,
                                       replacesNativeDetailOnChange: speedDiagnosticDetailKeys.contains($0.detail.key))
            },
            busy: model.busy, canRefresh: enabled, canExport: enabled,
            error: hadesManagementError(model, localization: localization),
            actions: .init(refresh: model.runDiagnostics, export: { model.exportDiagnostics() },
                dismiss: { model.management.diagnosticsPresented = false })
        )
    }
}

private let speedDiagnosticDetailKeys: Set<String> = [
    "hades.diagnostics.detail.speedDesired", "hades.diagnostics.detail.speedObserved",
]

private func displayCheck(_ check: TrainerDiagnosticCheck) -> TrainerDiagnosticCheck {
    let key = check.detail.key
    guard speedDiagnosticDetailKeys.contains(key) else {
        return check
    }
    let arguments = check.detail.arguments.map { raw in
        Double(raw).map(TrainerPercentField.gameSpeed.display) ?? raw
    }
    return .init(id: check.id, name: check.name, ok: check.ok,
                 detail: .init(key: key + "Percent", arguments: arguments), status: check.status)
}

@MainActor
private func hadesManagementError(_ model: HadesModel, localization: TrainerLocalizationStore) -> String {
    let token = model.observationIssue
        ?? TrainerTextToken(key: model.backendStatus.error, arguments: model.backendStatus.errorArguments)
    return token.key.isEmpty ? "" : localization.string(token)
}

struct HadesShortcutSettingsView: View {
    let model: HadesModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        @Bindable var management = model.management
        TrainerShortcutSettingsView(
            isPresented: $management.shortcutSettingsPresented,
            entries: HadesWorkbenchCatalog.orderedShortcutActions.map { action in
                TrainerShortcutSettingsEntry(
                    id: action.rawValue,
                    title: localization.string(action.key),
                    icon: action.icon,
                    chordText: model.shortcutText(action),
                    isEditable: action != .disableAll
                )
            },
            registrationFailure: model.management.shortcutRegistrationFailure,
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
