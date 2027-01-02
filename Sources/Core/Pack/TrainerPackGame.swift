import SwiftUI

/// The page of any installed game pack. Everything that differs between packs
/// is data in the model, never a type.
@MainActor
enum TrainerPackGame {
    static func makeContent(model: TrainerPackModel) -> TrainerPackView { TrainerPackView(model: model) }

    static func workbenchSections(model: TrainerPackModel) -> [TrainerWorkbenchSectionItem] {
        model.workbench.sections.map { section in
            var item = TrainerWorkbenchSectionItem(id: section.id, titleKey: section.title,
                                                   icon: .declared(section.icon), separatedFromPrevious: section.separated)
            if section.isExpandable { item.onSelect = { model.expandedSections.insert(section.id) } }
            return item
        }
    }

    /// Search only navigates. Its results come from the declaration; each row then
    /// reads the reason its own control shows.
    static func workbenchSearch(model: TrainerPackModel) -> TrainerWorkbenchSearchCatalog? {
        let management = model.workbench.sections.first { $0.groups.contains(.management) }
        return TrainerWorkbenchSearchCatalog(
            query: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }),
            management: management.map {
                .init(sectionID: $0.id, titleKey: $0.title, resultIDPrefix: "management.",
                      aliasKeysByActionID: ["saveManagement": ["host.save.createBackup", "host.restore"],
                                            "diagnostics": ["host.diagnostics.export"] + (model.workbench.management?.diagnostics.map { [$0.help] } ?? [])])
            }
        ) { query, localization in
            // Many controls in a section share keys. Keep these lookups local
            // to this search so replacement module text is visible immediately.
            var aliases: [Data: [String]] = [:]
            let terms: (String) -> [String] = { key in
                let id = Data(key.utf8)
                if let resolved = aliases[id] { return resolved }
                let resolved = TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                aliases[id] = resolved
                return resolved
            }
            @MainActor func breadcrumb(_ keys: [String]) -> String {
                var seen: Set<String> = []
                return keys.map { localization.string($0) }.filter { seen.insert($0).inserted }.joined(separator: " · ")
            }
            let declared: [TrainerWorkbenchSearchCatalog.Result] = TrainerPackSearchEntry.matches(
                query, workbench: model.workbench, index: model.searchIndex, resolving: terms
            ).map { entry in
                @MainActor func reason() -> TrainerTextToken? {
                    switch entry.source {
                    case .metric(let value): model.unavailableReason(value)
                    case .maximum(let value): model.maximumIssue(value)
                    case .row(let value): model.unavailableReason(value)
                    case .multiplier(let value): model.multiplierIssue(value)
                    case .paired(let value): model.pairedIssue(value)
                    case .resource(let value): model.resourcePanelIssue(value)
                    case .navigation: nil
                    }
                }
                return .init(id: "control." + entry.id, title: breadcrumb([entry.title] + entry.qualifiers),
                             detail: breadcrumb(entry.context), icon: .declared(entry.icon), sectionID: entry.section.id,
                             targetID: entry.targetID, fallbackID: entry.fallbackID,
                             relevance: entry.relevance,
                             isAvailable: reason() == nil, canNavigate: true,
                             unavailableReason: reason().map { localization.string($0) }, onNavigate: {})
            }
            let individual = TrainerPackSearchEntry.resources(
                query, workbench: model.workbench, index: model.searchIndex, catalog: model.resourceCatalog, resolving: terms
            ).map { match -> TrainerWorkbenchSearchCatalog.Result in
                @MainActor func reason() -> TrainerTextToken? { model.resourceIssue(match.editor, item: match.item.id) }
                return .init(id: match.id, title: match.item.names[localization.language.rawValue]!,
                             detail: breadcrumb([match.section.title, match.editor.title]), icon: .declared(match.item.icon ?? match.editor.icon),
                             sectionID: match.section.id, targetID: match.editor.id, relevance: 3, isAvailable: reason() == nil, canNavigate: true,
                             unavailableReason: reason().map { localization.string($0) },
                             onNavigate: { model.revealResource(match.editor, item: match.item.id) })
            }
            return declared + individual
        }
    }

    static func makeManagementCatalog(
        model: TrainerPackModel, localization: TrainerLocalizationStore, toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        let offered = model.workbench.management
        /// The menu, the search result and the action refuse for the reason that the session would.
        @MainActor func entry(_ common: TrainerManagementAction.Common, _ issue: @escaping () -> TrainerTextToken?,
                              action: @escaping () -> Void) -> TrainerManagementAction {
            .init(common, localization: localization, searchUnavailableReason: issue, enabled: { issue() == nil }, action: action)
        }
        let maintenance: [TrainerManagementAction] = (offered?.maintenance ?? []).map { entry in
            let generation = model.controlGeneration(entry.id)
            return .init(id: "maintenance." + entry.id, title: localization.string(entry.title), icon: .declared(entry.icon),
                         searchTitleKey: entry.title, generation: generation, searchUnavailableReason: { model.unavailableReason(entry) },
                         enabled: { model.unavailableReason(entry) == nil }) { model.ask(entry, generation: generation) }
        }
        return TrainerManagementCatalog(
            refresh: .init(.refreshStatus, localization: localization,
                           searchUnavailableReason: { model.canRefreshFromHost ? nil : model.refreshIssue },
                           enabled: { model.canRefreshFromHost }, action: model.refreshFromHost),
            disableAll: model.workbench.session.disableAll == nil ? nil
                : entry(.disableAll, { model.disableAllIssue }, action: model.disableAll),
            profiles: offered?.profiles == nil ? nil
                : entry(.profiles, { model.issue(.listProfiles) }, action: model.openProfiles),
            shortcuts: model.shortcuts.entries.isEmpty ? nil : .init(.shortcuts, localization: localization) {
                model.shortcutSettingsPresented = true
            },
            diagnostics: offered?.diagnostics == nil ? nil
                : entry(.diagnostics, { model.issue(.diagnostics) }, action: model.openDiagnostics),
            saveEditor: offered?.saveEditor == nil ? nil : entry(.saveEditor, { model.saveEditorIssue }) {
                toolWindows.open("save-editor", localization.string("host.saveEditor.title")) { model.makeSaveEditor() }
            }, additionalMaintenance: maintenance
        )
    }

    /// Core offers it only for a pack that declares a Save Editor.
    static var managedBackupEditor: (@MainActor (TrainerPackModel, TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        { model, snapshot in model.makeSaveEditor(snapshotID: snapshot.id) }
    }
}

/// A verified pack, with everything Core reads from it before its page opens.
package struct TrainerGamePack {
    let location: GamePackLocation
    let version: String
    let identity: TrainerGameIdentity
    let workbench: GamePackWorkbench
    let commands: TrainerCommandAdmissionTable
    let versionLease: TrainerPackStore.VersionLease?

    /// `name` tells two builds with the same pack version apart.
    package init(verifying directory: URL, name: String? = nil) throws {
        try self.init(verifying: directory, name: name, versionLease: nil)
    }

    init(verifying directory: URL, name: String?, versionLease: TrainerPackStore.VersionLease?) throws {
        self.versionLease = versionLease
        location = try GamePackLocation.loadStandalonePack(at: directory)
        let manifest = location.manifest
        guard let declared = location.workbench else {
            throw GamePackValidationError.invalidField("Pack does not declare a workbench.")
        }
        version = name ?? manifest.packVersion
        identity = try TrainerGameIdentity(pack: location, manifest: manifest)
        workbench = declared
        commands = try location.makeCommandAdmissionTable()
    }
}

/// The one production page context. The typed Pack model is the same object
/// used by the shared Host lifecycle, never a second observable wrapper.
@MainActor
final class TrainerPackContext: TrainerGameContext {
    var model: TrainerPackModel { hostModel as! TrainerPackModel }

    init(identity: TrainerGameIdentity, session: TrainerBackendSession, backendScriptURL: URL? = nil,
         logSink: TrainerLogSink? = nil, targetMonitor: TrainerTargetProcessMonitor? = nil,
         localization: TrainerLocalizationStore? = nil, startsBackendOnDemand: Bool = false,
         packVersionLease: TrainerPackStore.VersionLease? = nil, version: String = "",
         makeModel: (TrainerModuleServices) -> TrainerPackModel) {
        super.init(identity: identity, session: session, backendScriptURL: backendScriptURL, logSink: logSink,
                   targetMonitor: targetMonitor, localization: localization, startsBackendOnDemand: startsBackendOnDemand,
                   packVersionLease: packVersionLease, version: version, makeModel: makeModel) { model in
            TrainerContextPresentation(content: { AnyView(TrainerPackGame.makeContent(model: model)) },
                sections: { TrainerPackGame.workbenchSections(model: model) },
                search: { TrainerPackGame.workbenchSearch(model: model) },
                management: { TrainerPackGame.makeManagementCatalog(model: model, localization: $0, toolWindows: $1) },
                backupEditor: TrainerPackGame.managedBackupEditor.map { open in { open(model, $0) } })
        }
    }

    /// Nothing of the pack's game is compiled into the App.
    convenience init(pack: TrainerGamePack, shortcutDraft: TrainerShortcutDraft = TrainerShortcutDraft()) {
        self.init(identity: pack.identity,
            session: TrainerBackendSession(packLocation: pack.location, descriptor: pack.identity.descriptor,
                                           admission: pack.commands, recoversLostOutcomes: pack.identity.recoversLostOutcomes),
            startsBackendOnDemand: true, packVersionLease: pack.versionLease, version: pack.version,
            makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0,
                                          supportedBuild: pack.location.manifest.supportedBuild, shortcutDraft: shortcutDraft) })
    }
}
