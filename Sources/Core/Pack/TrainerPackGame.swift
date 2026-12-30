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
            if section.isExpandable { item.onSelect = { _ = model.expandedSections.insert(section.id) } }
            return item
        }
    }

    /// Search only navigates, and gives each result the reason its control shows.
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
            let terms: (String) -> [String] = { key in
                TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
            }
            let declared: [TrainerWorkbenchSearchCatalog.Result] = TrainerPackSearchEntry.matches(
                query, workbench: model.workbench, resolving: terms
            ).map { entry in
                let reason: TrainerTextToken?
                switch entry.source {
                case .metric(let value): reason = model.unavailableReason(value)
                case .maximum(let value): reason = model.maximumIssue(value)
                case .row(let value): reason = model.unavailableReason(value)
                case .multiplier(let value): reason = model.multiplierIssue(value)
                case .paired(let value): reason = model.pairedIssue(value)
                case .resource(let value): reason = model.resourcePanelIssue(value)
                case .navigation: reason = nil
                }
                return .init(id: "control." + entry.id, title: localization.string(entry.title),
                             detail: localization.string(entry.section.title), icon: .declared(entry.icon), sectionID: entry.section.id,
                             isAvailable: reason == nil, canNavigate: true,
                             unavailableReason: reason.map { localization.string($0) }, onNavigate: {})
            }
            let individual = TrainerPackSearchEntry.resources(
                query, workbench: model.workbench, catalog: model.resourceCatalog, resolving: terms
            ).map { match -> TrainerWorkbenchSearchCatalog.Result in
                let reason = model.resourceIssue(match.editor, item: match.item.id)
                return .init(id: match.id, title: match.item.names[localization.language.rawValue]!,
                             detail: localization.string(match.section.title), icon: .declared(match.item.icon ?? match.editor.icon),
                             sectionID: match.section.id, isAvailable: reason == nil, canNavigate: true,
                             unavailableReason: reason.map { localization.string($0) },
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
        let tools: [TrainerManagementAction] = offered?.fileTransform.map { tool in
            let title = tool.key("title")
            return [.init(id: "file-transform", title: localization.string(title), icon: .declared(tool.icon),
                          searchTitleKey: title, searchUnavailableReason: { model.fileTransformIssue(tool) },
                          enabled: { model.fileTransformIssue(tool) == nil }) {
                toolWindows.open("file-transform", localization.string(title)) {
                    let state = model.makeFileTransform(tool)
                    return TrainerToolWindowContent(canClose: { !state.busy }) { TrainerFileTransformWindow(state: state) }
                }
            }]
        } ?? []
        let maintenance: [TrainerManagementAction] = (offered?.maintenance ?? []).map { entry in
            let generation = model.controlGeneration(entry.id)
            return .init(id: "maintenance." + entry.id, title: localization.string(entry.title), icon: .declared(entry.icon),
                         searchTitleKey: entry.title, searchUnavailableReason: { model.unavailableReason(entry) },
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
            }, additionalMaintenance: tools + maintenance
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
        guard let manifest = location.manifest else {
            throw GamePackValidationError.missingFile(GamePackManifest.fileName)
        }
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
    convenience init(pack: TrainerGamePack, defaults: UserDefaults, shortcutStorageAllowed: Bool = true,
                     allowShortcutPersistence: Bool = true) {
        self.init(identity: pack.identity,
            session: TrainerBackendSession(packLocation: pack.location, descriptor: pack.identity.descriptor,
                                           admission: pack.commands, recoversLostOutcomes: pack.identity.recoversLostOutcomes),
            startsBackendOnDemand: true, packVersionLease: pack.versionLease, version: pack.version,
            makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0, defaults: defaults,
                shortcutStorageAllowed: shortcutStorageAllowed, allowShortcutPersistence: allowShortcutPersistence) })
    }
}
