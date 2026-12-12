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
            isPresented: $model.shortcutSettingsPresented,
            entries: ReferenceFixtureShortcutStore.orderedActions.map { action in
                TrainerShortcutSettingsEntry(
                    id: action.rawValue,
                    title: localization.string(action.labelKey),
                    icon: action.icon,
                    chordText: model.shortcutText(action),
                    isEditable: action.isEditable
                )
            },
            registrationFailure: model.shortcutRegistrationFailure,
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
        let key = model.backendStatus.error
        return key.isEmpty ? "" : localization.string(key, arguments: model.backendStatus.errorArguments)
    }

    var body: some View {
        TrainerProfileManagerView(
            labels: .init(
                title: text("referenceFixture.manage.profiles"),
                explanation: text("referenceFixture.profile.explanation"),
                name: text("referenceFixture.profile.name"),
                picker: text("referenceFixture.manage.profiles"),
                save: text("referenceFixture.profile.save"),
                load: text("referenceFixture.profile.load"),
                empty: text("referenceFixture.profile.empty")
            ),
            entries: model.profiles,
            busy: model.busy,
            enabled: model.canUseBackend && model.canAcceptRuntimeAction,
            loadEnabled: model.unavailableReason(.loadProfile) == nil,
            warning: model.profileShortcutWarning.map { localization.string($0) } ?? "",
            error: errorText,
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
}

struct ReferenceFixtureDiagnosticsView: View {
    let model: ReferenceFixtureModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String { localization.string(key) }

    private var errorText: String {
        let key = model.backendStatus.error
        return key.isEmpty ? "" : localization.string(key, arguments: model.backendStatus.errorArguments)
    }

    var body: some View {
        TrainerDiagnosticsView(
            labels: .init(
                title: text("referenceFixture.manage.diagnostics"),
                explanation: text("referenceFixture.diagnostics.explanation"),
                refresh: text("referenceFixture.diagnostics.rerun"),
                export: text("referenceFixture.diagnostics.export")
            ),
            checks: model.diagnostics.map { TrainerDiagnosticEntry(check: $0, localization: localization) },
            busy: model.busy,
            canRefresh: model.hostActionsEnabled,
            canExport: model.hostActionsEnabled,
            error: errorText,
            actions: .init(
                refresh: model.runDiagnostics,
                export: { model.exportDiagnostics() },
                dismiss: { model.diagnosticsPresented = false }
            )
        )
    }
}
