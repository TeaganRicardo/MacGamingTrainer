import Foundation
import SwiftUI
import TrainerCore

struct ReferenceFixtureGameModule: TrainerGameModule {
    static let presentation = TrainerGamePresentation()

    static func makeModel(services: TrainerModuleServices) -> ReferenceFixtureModel {
        ReferenceFixtureModel(services: services)
    }

    static func makeContent(model: ReferenceFixtureModel) -> ReferenceFixtureContent {
        ReferenceFixtureContent(model: model)
    }

    static func workbenchSections(model: ReferenceFixtureModel) -> [TrainerWorkbenchSectionItem] {
        ReferenceFixtureWorkbenchSection.allCases.map(\.item)
    }

    static func workbenchSearch(model: ReferenceFixtureModel) -> TrainerWorkbenchSearchCatalog? {
        let queryBinding = Binding(
            get: { model.searchQuery },
            set: { model.searchQuery = $0 }
        )
        return TrainerWorkbenchSearchCatalog(
            query: queryBinding,
            placeholderKey: "referenceFixture.search.placeholder",
            emptyLabelKey: "referenceFixture.search.empty"
        ) { query, localization in
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let featureUnavailableReason = model.featureUnavailableReason
            let diagnosticsUnavailableKey = model.backendActionUnavailableKey
            let values = ReferenceFixtureWorkbenchSection.values
            let common = ReferenceFixtureWorkbenchSection.common
            let management = ReferenceFixtureWorkbenchSection.management
            // Search destinations share availability with their controls.
            let goldIssue = model.goldUnavailableReason
            @MainActor func goldResult(_ id: String, _ title: String, _ section: ReferenceFixtureWorkbenchSection)
                -> TrainerWorkbenchSearchCatalog.Result {
                .init(id: "referenceFixture.search." + id, title: localization.string(title),
                      detail: localization.string(section.titleKey), icon: ReferenceFixtureCheats.gold.icon,
                      sectionID: section.id, isAvailable: goldIssue == nil,
                      unavailableReason: goldIssue.map { localization.string($0) }, onNavigate: {})
            }
            let valueResults = [
                goldResult(ReferenceFixtureCheats.gold.id, ReferenceFixtureCheats.gold.label.rawKey, values),
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.profiles",
                    title: localization.string("referenceFixture.metric.profiles"),
                    detail: localization.string(values.titleKey),
                    icon: TrainerSemanticIcon.Tool.profiles,
                    sectionID: values.id,
                    onNavigate: {}
                ),
            ]
            let cheatResults = ReferenceFixtureCheats.catalog.definitions(ofKind: .toggle).map { cheat in
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.\(cheat.id)",
                    title: cheat.label.resolve(using: localization),
                    detail: localization.string(common.titleKey),
                    icon: cheat.icon,
                    sectionID: common.id,
                    isAvailable: featureUnavailableReason == nil,
                    unavailableReason: featureUnavailableReason.map { localization.string($0) },
                    onNavigate: {}
                )
            }
            let saveEditorUnavailableKey = model.saveEditorUnavailableKey
            let managementResults = [
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.saveEditor",
                    title: localization.string("referenceFixture.saveEditor.title"),
                    detail: localization.string(management.titleKey),
                    icon: TrainerSemanticIcon.Tool.saveEditor,
                    sectionID: management.id,
                    isAvailable: saveEditorUnavailableKey == nil,
                    unavailableReason: saveEditorUnavailableKey.map { localization.string($0) },
                    onNavigate: {}
                ),
                TrainerWorkbenchSearchCatalog.Result(
                    id: "referenceFixture.search.diagnostics",
                    title: localization.string("referenceFixture.manage.diagnostics"),
                    detail: localization.string(management.titleKey),
                    icon: TrainerSemanticIcon.Tool.diagnostics,
                    sectionID: management.id,
                    isAvailable: diagnosticsUnavailableKey == nil,
                    unavailableReason: diagnosticsUnavailableKey.map { localization.string($0) },
                    // Search reveals the Management entry; the player opens the sheet.
                    onNavigate: {}
                ),
            ]
            let preset = goldResult("goldPreset", "referenceFixture.feature.goldPreset", common)
            let percentages = ReferencePercent.allCases.map { field in
                let reason = model.percentUnavailableReason(field)
                return TrainerWorkbenchSearchCatalog.Result(id: "referenceFixture.search." + field.definition.id,
                    title: field.definition.label.resolve(using: localization), detail: localization.string(values.titleKey),
                    icon: field.definition.icon, sectionID: values.id, isAvailable: reason == nil,
                    unavailableReason: reason.map { localization.string($0) }, onNavigate: {})
            }
            let results = valueResults + percentages + cheatResults + [preset] + managementResults
            guard !normalized.isEmpty else { return results }
            return TrainerWorkbenchSearch.matches(normalized, entries: results) {
                [$0.title, $0.detail]
            }
        }
    }

    static func makeManagementCatalog(
        model: ReferenceFixtureModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        let canUseBackend = { model.canUseBackend }
        let canStartBackendAction = { canUseBackend() && !model.busy }
        return TrainerManagementCatalog(
            refresh: .init(
                .refreshStatus,
                localization: localization,
                enabled: canStartBackendAction,
                action: model.refreshFromHost
            ),
            disableAll: .init(
                .disableAll,
                localization: localization,
                enabled: { model.unavailableReason(.disableAll) == nil },
                action: model.disableAll
            ),
            profiles: .init(
                id: "profiles",
                title: localization.string("referenceFixture.manage.profiles"),
                icon: TrainerSemanticIcon.Tool.profiles,
                enabled: canStartBackendAction
            ) {
                model.profilesPresented = true
                model.listProfiles()
            },
            shortcuts: .init(.shortcuts, localization: localization) {
                model.shortcutSettingsPresented = true
            },
            diagnostics: .init(
                id: "diagnostics",
                title: localization.string("referenceFixture.manage.diagnostics"),
                icon: TrainerSemanticIcon.Tool.diagnostics,
                enabled: { model.hostActionsEnabled },
                action: model.openDiagnostics
            ),
            saveEditor: .init(
                id: "saveEditor",
                title: localization.string("referenceFixture.saveEditor.title"),
                icon: TrainerSemanticIcon.Tool.saveEditor,
                enabled: canUseBackend
            ) {
                toolWindows.open("\(descriptor.id)-save-editor", localization.string("referenceFixture.saveEditor.title")) {
                    model.makeSaveEditorWindow()
                }
            }
        )
    }

    static var managedBackupEditor: (@MainActor (ReferenceFixtureModel, TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        { model, snapshot in model.makeSaveEditorWindow(snapshotID: snapshot.id) }
    }

    // A module owns its own key namespace and resolves its packaged string
    // table through Core's TrainerModuleStringTable without touching Core.
    static let presentationKeyPrefix = "referenceFixture."

    static func presentationText(
        key: String,
        arguments: [String],
        language: TrainerPresentationLanguage
    ) -> String {
        ReferenceFixturePresentation.text(key, arguments: arguments, language: language)
    }
}
