import Foundation
import SwiftUI
import TrainerCore

/// The Host builds these groups and redraws them when its own state changes.
struct ReferenceFixtureManagementSection: View {
    @Environment(\.trainerManagementGroups) private var managementGroups
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let section = ReferenceFixtureWorkbenchSection.management
        TrainerSection(title: localization.string(section.titleKey), icon: section.item.icon) {
            TrainerManagementGroups(groups: managementGroups)
        }
        .trainerSectionTarget(section.id)
    }
}

struct ReferenceFixtureShortcutSettingsView: View {
    @Bindable var model: ReferenceFixtureModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerShortcutSettingsView(
            isPresented: Bindable(model.management).shortcutSettingsPresented,
            entries: ReferenceFixtureShortcutStore.orderedActions.map { action in
                TrainerShortcutSettingsEntry(
                    id: action.rawValue,
                    title: localization.string(action.labelKey),
                    icon: action.icon,
                    chordText: model.shortcutText(action),
                    isEditable: action.isEditable
                )
            },
            registrationFailure: model.management.shortcutRegistrationFailure,
            editingUnavailableReason: model.shortcutEditingUnavailableKey.map { localization.localized($0) },
            resetTitle: localization.localized("host.hotkeys.resetDefaults"),
            onReset: model.resetShortcuts,
            onAssign: { actionID, chord in
                guard let action = ReferenceFixtureShortcutAction(rawValue: actionID) else {
                    return .rejected(messageKey: "host.hotkeys.unrecognized")
                }
                return model.setShortcut(action, chord: chord)
            }
        )
    }
}

struct ReferenceFixtureProfileManagerView: View {
    let model: ReferenceFixtureModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String { localization.string(key) }

    private var errorText: String {
        let status = model.backendStatus
        return status.error.isEmpty ? "" : localization.string(status.errorText)
    }

    var body: some View {
        TrainerProfileManagerView(
            labels: .init(localization: localization, explanation: text("referenceFixture.profile.explanation")),
            entries: model.management.profiles,
            busy: model.busy,
            enabled: model.canUseBackend && model.canAcceptRuntimeAction,
            loadEnabled: model.unavailableReason(.loadProfile) == nil,
            warning: model.management.profileShortcutWarning.map { localization.string($0) } ?? "",
            error: errorText,
            actions: .init(
                refresh: model.listProfiles,
                save: { name, completion in model.saveProfile(name, completion: completion) },
                load: model.loadProfile,
                delete: model.deleteProfile,
                manageNewer: model.manageNewerProfile,
                dismiss: { model.management.profilesPresented = false }
            )
        )
        .onDisappear { model.clearProfileShortcutWarning() }
    }
}

struct ReferenceFixtureDiagnosticsView: View {
    let model: ReferenceFixtureModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String { localization.string(key) }

    private var errorText: String {
        let status = model.backendStatus
        return status.error.isEmpty ? "" : localization.string(status.errorText)
    }

    var body: some View {
        TrainerDiagnosticsView(
            labels: .init(localization: localization, explanation: text("referenceFixture.diagnostics.explanation")),
            checks: model.management.diagnostics.map { TrainerDiagnosticEntry(check: $0, localization: localization) },
            busy: model.busy,
            canRefresh: model.hostActionsEnabled,
            canExport: model.hostActionsEnabled,
            error: errorText,
            actions: .init(
                refresh: model.runDiagnostics,
                export: { model.exportDiagnostics() },
                dismiss: { model.management.diagnosticsPresented = false }
            )
        )
    }
}
