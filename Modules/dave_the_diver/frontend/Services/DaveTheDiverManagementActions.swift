import SwiftUI
import TrainerCore

@MainActor
extension DaveTheDiverGameModule {
    static func makeManagementCatalog(
        model: DaveTheDiverModel, localization: TrainerLocalizationStore, toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        TrainerManagementCatalog(
            refresh: .init(.refreshStatus, localization: localization,
                           searchUnavailableReason: { model.unavailableReason(.status) },
                           enabled: { model.canRefreshFromHost }, action: model.refreshFromHost),
            disableAll: .init(.disableAll, localization: localization,
                              searchUnavailableReason: { model.disableAllReason },
                              enabled: { model.disableAllReason == nil }, action: model.disableAll),
            shortcuts: .init(.shortcuts, localization: localization) { model.showShortcuts = true },
            diagnostics: .init(.diagnostics, localization: localization,
                               searchAliasKeys: ["host.diagnostics.export"],
                               searchUnavailableReason: { model.unavailableReason(.diagnostics) },
                               enabled: { model.unavailableReason(.diagnostics) == nil }, action: model.openDiagnostics),
            additionalMaintenance: [
                .init(id: "prepare", title: localization.string("daveTheDiver.manage.prepare"), icon: .hammer, searchTitleKey: "daveTheDiver.manage.prepare",
                      searchUnavailableReason: { model.setupReason(.prepare) }, enabled: { model.setupReason(.prepare) == nil }) { model.confirmSetup = .prepare },
                .init(id: "restore", title: localization.string("daveTheDiver.manage.restore"), icon: .undo, searchTitleKey: "daveTheDiver.manage.restore",
                      searchUnavailableReason: { model.setupReason(.restore) }, enabled: { model.setupReason(.restore) == nil }) { model.confirmSetup = .restore }
            ]
        )
    }
}
