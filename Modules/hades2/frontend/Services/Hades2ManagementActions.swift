import SwiftUI
import TrainerCore

@MainActor
enum Hades2ManagementCatalog {
    static func make(
        model: Hades2TrainerModel, localization: TrainerLocalizationStore,
        openSaveEditor: (() -> Void)? = nil
    ) -> TrainerManagementCatalog {
        @MainActor func text(_ key: String) -> String {
            localization.string(key)
        }
        let canUseBackend = { model.canUseLocalManagement }
        let canStartBackendAction = { canUseBackend() && !model.busy }
        let canChangeSignature = { canStartBackendAction() && !model.connected && model.pid == nil }
        var catalog = TrainerManagementCatalog(
            titles: .init(daily: text("hades2.manage.daily"), settings: text("hades2.manage.settings"),
                          maintenance: text("hades2.manage.maintenance")),
            refresh: .init(.refreshStatus, localization: localization,
                           enabled: canStartBackendAction, action: model.refreshFromHost),
            disableAll: .init(.disableAll, localization: localization,
                              enabled: { model.canDisableAll },
                              action: { model.disableAll() }),
            profiles: .init(id: "profiles", title: text("hades2.manage.profiles"),
                            icon: TrainerSemanticIcon.Tool.profiles, enabled: canStartBackendAction) {
                model.profileSection.isPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization,
                             enabled: { !model.exiting }) { model.management.shortcutSettingsPresented = true },
            diagnostics: .init(id: "diagnostics", title: text("hades2.manage.diagnostics"),
                               icon: TrainerSemanticIcon.Tool.diagnostics, enabled: canStartBackendAction) {
                model.management.diagnosticsPresented = true
                model.runDiagnostics()
            },
            saveEditor: openSaveEditor.map { open in
                .init(id: "saveEditor", title: text("hades2.saveEditor.title"), icon: TrainerSemanticIcon.Tool.saveEditor,
                      enabled: canUseBackend, action: open)
            },
            additionalMaintenance: [
                .init(id: "prepareSigning", title: text("hades2.manage.prepareSigning"),
                      icon: .signature, enabled: canChangeSignature, action: model.prepareDebugging),
                .init(id: "restoreSigning", title: text("hades2.manage.restoreSigning"),
                      icon: .undo, enabled: canChangeSignature, action: model.restoreOriginalSignature),
            ]
        )
        catalog.refresh?.actionPause = model.idlePause
        catalog.profiles?.actionPause = model.idlePause
        catalog.diagnostics?.actionPause = model.idlePause
        catalog.disableAll?.actionPause = model.settingPause
        if !model.connected && model.pid == nil {
            for index in catalog.additionalMaintenance.indices {
                catalog.additionalMaintenance[index].actionPause = model.idlePause
            }
        }
        return catalog
    }
}
