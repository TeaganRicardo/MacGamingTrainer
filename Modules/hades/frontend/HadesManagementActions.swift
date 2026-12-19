import SwiftUI
import TrainerCore

@MainActor
enum HadesManagementCatalog {
    static func make(
        model: HadesTrainerModel, localization: TrainerLocalizationStore,
        openSaveEditor: (() -> Void)? = nil
    ) -> TrainerManagementCatalog {
        @MainActor func text(_ key: String) -> String {
            localization.string(key)
        }
        let canUseBackend = { model.canUseBackend }
        let canStartBackendAction = { model.hostActionsEnabled }
        var catalog = TrainerManagementCatalog(
            titles: .init(daily: text("hades.manage.daily"), settings: text("hades.manage.settings"),
                          maintenance: text("hades.manage.maintenance")),
            refresh: .init(.refreshStatus, localization: localization,
                           enabled: canStartBackendAction, action: model.refreshFromHost),
            // Detached Hades can still reset its durable desired settings.
            disableAll: .init(.disableAll, localization: localization,
                              enabled: { model.canDisableAll }, action: { model.disableAll() }),
            profiles: .init(id: "profiles", title: text("hades.manage.profiles"),
                            icon: TrainerSemanticIcon.Tool.profiles, enabled: canStartBackendAction) {
                model.profileSection.isPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) { model.management.shortcutSettingsPresented = true },
            diagnostics: .init(id: "diagnostics", title: text("hades.manage.diagnostics"),
                               icon: TrainerSemanticIcon.Tool.diagnostics, enabled: canStartBackendAction) {
                model.management.diagnosticsPresented = true
                model.runDiagnostics()
            },
            saveEditor: openSaveEditor.map { open in
                .init(id: "saveEditor", title: text("hades.saveEditor.title"), icon: TrainerSemanticIcon.Tool.saveEditor,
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
