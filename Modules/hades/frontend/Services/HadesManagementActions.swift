import SwiftUI
import TrainerCore

@MainActor
enum HadesManagementCatalog {
    static func make(
        model: HadesModel, localization: TrainerLocalizationStore,
        openSaveEditor: (() -> Void)? = nil
    ) -> TrainerManagementCatalog {
        let canUseBackend = { model.canUseBackend }
        let canStartBackendAction = { model.hostActionsEnabled }
        var catalog = TrainerManagementCatalog(
            refresh: .init(.refreshStatus, localization: localization,
                           enabled: canStartBackendAction, action: model.refreshFromHost),
            // Detached Hades can still reset its durable desired settings.
            disableAll: .init(.disableAll, localization: localization,
                              enabled: { model.canDisableAll }, action: { model.disableAll() }),
            profiles: .init(.profiles, localization: localization,
                            enabled: canStartBackendAction) {
                model.profileSection.isPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) { model.management.shortcutSettingsPresented = true },
            diagnostics: .init(.diagnostics, localization: localization,
                               enabled: canStartBackendAction) {
                model.management.diagnosticsPresented = true
                model.runDiagnostics()
            },
            saveEditor: openSaveEditor.map { open in
                .init(.saveEditor, localization: localization,
                      enabled: canUseBackend, action: open)
            }
        )
        catalog.refresh?.actionPause = model.settingPause
        catalog.disableAll?.actionPause = model.settingPause
        catalog.profiles?.actionPause = model.settingPause
        catalog.diagnostics?.actionPause = model.settingPause
        return catalog
    }
}
