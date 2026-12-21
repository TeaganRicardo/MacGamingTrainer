import SwiftUI
import AppKit
import TrainerCore

struct Hades2ProfileManagerView: View {
    let section: Hades2ProfileSection
    let activity: () -> Hades2ProfileSection.Activity
    let enabled: () -> Bool
    let loadEnabled: () -> Bool
    let actions: TrainerProfileManagerActions
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    var body: some View {
        let activity = activity()
        TrainerProfileManagerView(
            labels: .init(title: text("hades2.manage.profiles"), explanation: text("hades2.profile.explanation"),
                name: text("hades2.profile.namePlaceholder"), picker: text("hades2.profile.picker"),
                save: text("hades2.profile.saveCurrent"), load: text("hades2.profile.load"), empty: text("hades2.profile.empty")),
            entries: section.entries,
            busy: activity.busy,
            enabled: enabled(),
            loadEnabled: loadEnabled(),
            warning: section.warning.map { localization.string($0) } ?? "",
            error: activity.error.map { localization.string($0) } ?? "",
            actions: actions
        )
        .onDisappear { section.clearWarning() }
    }
}

struct Hades2DiagnosticsView: View {
    let model: Hades2TrainerModel
    @Binding var isPresented: Bool
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private var enabled: Bool {
        model.canUseLocalManagement
    }

    var body: some View {
        TrainerDiagnosticsView(
            labels: .init(title: text("hades2.diagnostics.title"), explanation: text("hades2.diagnostics.explanation"),
                refresh: text("hades2.diagnostics.rerun"), export: text("hades2.diagnostics.export")),
            checks: model.management.diagnostics.map {
                TrainerDiagnosticEntry(check: $0, localization: localization,
                                       replacesNativeDetailOnChange: $0.id == "featureSupport.gameSpeed")
            },
            busy: model.busy, canRefresh: enabled, canExport: enabled,
            error: hades2ManagementError(model, localization: localization),
            actions: .init(refresh: model.runDiagnostics, export: { model.exportDiagnostics() },
                dismiss: { isPresented = false })
        )
    }
}

struct Hades2ShortcutSettingsView: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: Bindable(model.management).shortcutSettingsPresented,
            entries: Hades2WorkbenchCatalog.orderedShortcutActions.map { action in
                TrainerShortcutSettingsEntry(
                    id: action.rawValue,
                    title: localization.string(action.presentationKey),
                    icon: action.icon,
                    chordText: model.shortcutText(action),
                    isEditable: action != .disableAll
                )
            },
            registrationFailure: model.management.shortcutRegistrationFailure,
            editingUnavailableReason: model.shortcutEditingUnavailableKey.map { localization.string($0) },
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: model.resetShortcuts,
            onAssign: { actionID, chord in
                guard let action = ShortcutAction(rawValue: actionID) else {
                    return .rejected(messageKey: "host.hotkeys.unrecognized")
                }
                return model.setShortcut(action: action, chord: chord)
            }
        )
    }
}

struct Hades2ManagementSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerSection(title: localization.string("hades2.section.management"), icon: Hades2WorkbenchSection.management.icon) {
            Hades2ManagementUtilities()
        }
        .trainerSectionTarget(Hades2WorkbenchSection.management.id)
    }
}

struct Hades2ManagementUtilities: View {
    @Environment(\.trainerManagementGroups) private var managementGroups

    var body: some View {
        TrainerManagementGroups(groups: managementGroups)
            .trainerPanel()
    }
}

@MainActor
private func hades2ManagementError(_ model: Hades2TrainerModel, localization: TrainerLocalizationStore) -> String {
    let token = model.errorText.key.isEmpty ? model.backendErrorText : model.errorText
    return token.key.isEmpty ? "" : localization.string(token)
}
