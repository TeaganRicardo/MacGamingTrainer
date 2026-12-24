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
            // Search destinations share availability with their controls and retain
            // their source keys for matching every supported presentation language.
            var searchKeys: [String: [String]] = [:]
            @MainActor func entry(_ id: String, _ title: String, _ section: ReferenceFixtureWorkbenchSection,
                                  _ icon: TrainerSemanticIcon, reason: String? = nil) -> TrainerWorkbenchSearchCatalog.Result {
                let resultID = "referenceFixture.search." + id
                searchKeys[resultID] = [title, section.titleKey]
                return .init(id: resultID, title: localization.string(title), detail: localization.string(section.titleKey),
                    icon: icon, sectionID: section.id, isAvailable: reason == nil, canNavigate: true,
                    unavailableReason: reason, onNavigate: {})
            }
            let goldReason = model.goldUnavailableReason.map { localization.string($0) }
            let valueResults = [
                entry(ReferenceFixtureCheats.gold.id, ReferenceFixtureCheats.gold.label.rawKey, values,
                      ReferenceFixtureCheats.gold.icon, reason: goldReason),
                entry("profiles", "referenceFixture.metric.profiles", values, TrainerSemanticIcon.Tool.profiles),
            ]
            let cheatResults = ReferenceFixtureCheats.catalog.definitions(ofKind: .toggle).map { cheat in
                entry(cheat.id, cheat.label.rawKey, common, cheat.icon,
                      reason: featureUnavailableReason.map { localization.string($0) })
            }
            let managementResults = [
                entry("saveEditor", "referenceFixture.saveEditor.title", management, TrainerSemanticIcon.Tool.saveEditor,
                      reason: model.saveEditorUnavailableKey.map { localization.string($0) }),
                entry("diagnostics", "referenceFixture.manage.diagnostics", management, TrainerSemanticIcon.Tool.diagnostics,
                      reason: diagnosticsUnavailableKey.map { localization.string($0) }),
            ]
            let preset = entry("goldPreset", "referenceFixture.feature.goldPreset", common,
                               ReferenceFixtureCheats.gold.icon, reason: goldReason)
            let percentages = ReferencePercent.allCases.map { field in
                entry(field.definition.id, field.definition.label.rawKey, values, field.definition.icon,
                      reason: model.percentUnavailableReason(field).map { localization.string($0) })
            }
            let results = valueResults + percentages + cheatResults + [preset] + managementResults
            guard !normalized.isEmpty else { return results }
            return TrainerWorkbenchSearch.matches(normalized, entries: results) { result in
                (searchKeys[result.id] ?? []).flatMap { key in
                    TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                }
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
