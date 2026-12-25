import SwiftUI
import TrainerCore

@MainActor
extension ReferenceFixtureGameModule {
    static func makeManagementCatalog(
        model: ReferenceFixtureModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        let canUseBackend = { model.canUseBackend }
        let canStartBackendAction = { canUseBackend() && !model.busy }
        let backendReason = { model.backendActionUnavailableKey.map { TrainerTextToken(key: $0) } }
        return TrainerManagementCatalog(
            refresh: .init(
                .refreshStatus,
                localization: localization,
                searchUnavailableReason: backendReason,
                enabled: canStartBackendAction,
                action: model.refreshFromHost
            ),
            disableAll: .init(
                .disableAll,
                localization: localization,
                searchUnavailableReason: { model.unavailableReason(.disableAll) },
                enabled: { model.unavailableReason(.disableAll) == nil },
                action: model.disableAll
            ),
            profiles: .init(
                .profiles, localization: localization,
                searchUnavailableReason: backendReason, enabled: canStartBackendAction
            ) {
                model.profilesPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) {
                model.shortcutSettingsPresented = true
            },
            diagnostics: .init(
                .diagnostics, localization: localization,
                searchUnavailableReason: backendReason, enabled: { model.hostActionsEnabled },
                action: model.openDiagnostics
            ),
            saveEditor: .init(
                .saveEditor, localization: localization,
                searchUnavailableReason: { model.saveEditorUnavailableKey.map { TrainerTextToken(key: $0) } }, enabled: canUseBackend
            ) {
                toolWindows.open("\(descriptor.id)-save-editor", localization.string("host.saveEditor.title")) {
                    model.makeSaveEditorWindow()
                }
            }
        )
    }
}
