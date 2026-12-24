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
        let unavailable = TrainerTextToken(key: "host.workbench.unavailable")
        let backendReason = { canStartBackendAction() ? nil : unavailable }
        var catalog = TrainerManagementCatalog(
            refresh: .init(.refreshStatus, localization: localization,
                           searchUnavailableReason: backendReason, enabled: canStartBackendAction, action: model.refreshFromHost),
            disableAll: .init(.disableAll, localization: localization,
                              searchUnavailableReason: {
                                  model.backendStatus.admissionIssue(for: model.connected ? Hades2Command.disableAll : .resetDesired,
                                      connected: model.connected) ?? (model.canDisableAll ? nil : unavailable)
                              }, enabled: { model.canDisableAll },
                              action: { model.disableAll() }),
            profiles: .init(.profiles, localization: localization,
                            searchUnavailableReason: backendReason, enabled: canStartBackendAction) {
                model.profileSection.isPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization,
                             searchUnavailableReason: { model.exiting ? unavailable : nil }, enabled: { !model.exiting }) { model.management.shortcutSettingsPresented = true },
            diagnostics: .init(.diagnostics, localization: localization,
                            searchUnavailableReason: backendReason, enabled: canStartBackendAction) {
                model.management.diagnosticsPresented = true
                model.runDiagnostics()
            },
            saveEditor: openSaveEditor.map { open in
                .init(.saveEditor, localization: localization,
                      searchUnavailableReason: { canUseBackend() ? nil : unavailable },
                      enabled: canUseBackend, action: open)
            },
            additionalMaintenance: [
                .init(id: "prepareSigning", title: text("hades2.manage.prepareSigning"),
                      icon: .signature, searchTitleKey: "hades2.manage.prepareSigning",
                      searchUnavailableReason: { .init(key: "hades2.manage.signatureExplanation") }, enabled: canChangeSignature, action: model.prepareDebugging),
                .init(id: "restoreSigning", title: text("hades2.manage.restoreSigning"),
                      icon: .undo, searchTitleKey: "hades2.manage.restoreSigning",
                      searchUnavailableReason: { .init(key: "hades2.manage.signatureExplanation") }, enabled: canChangeSignature, action: model.restoreOriginalSignature),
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
