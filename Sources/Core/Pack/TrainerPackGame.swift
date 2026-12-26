import SwiftUI

/// The page of any installed game pack. Everything that differs between packs
/// is data in the model, never a type.
enum TrainerPackGame: TrainerGameWorkbench {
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
                                            "diagnostics": ["host.diagnostics.export"]])
            }
        ) { query, localization in
            typealias Entry = (result: TrainerWorkbenchSearchCatalog.Result, keys: [String])
            @MainActor func entry(_ section: GamePackWorkbench.Section, _ id: String, _ title: String, _ help: String?, _ terms: [String],
                                  _ icon: String, _ reason: TrainerTextToken?) -> Entry {
                return (.init(id: "control." + id, title: localization.string(title), detail: localization.string(section.title),
                              icon: .declared(icon), sectionID: section.id, isAvailable: reason == nil, canNavigate: true,
                              unavailableReason: reason.map { localization.string($0) }, onNavigate: {}),
                        [title, section.title] + (help.map { [$0] } ?? []) + terms)
            }
            @MainActor func entry(_ section: GamePackWorkbench.Section, _ row: GamePackWorkbench.Row) -> Entry {
                entry(section, row.id, row.title, row.help, row.searchTerms, row.icon, model.unavailableReason(row))
            }
            var entries: [Entry] = []
            for section in model.workbench.sections {
                for group in section.groups {
                    switch group {
                    case .metrics(let metrics, _, _):
                        for metric in metrics {
                            entries.append(entry(section, metric.id, metric.title, metric.help, metric.searchTerms, metric.icon, model.unavailableReason(metric)))
                            if let maximum = metric.maximumEdit, let title = maximum.title {
                                entries.append(entry(section, maximum.id, title, maximum.help, maximum.searchTerms, metric.icon, model.maximumIssue(maximum)))
                            }
                        }
                    case .rows(let rows):
                        for row in rows {
                            entries.append(entry(section, row))
                            entries += (row.options ?? []).map { entry(section, $0) }
                            if let multiplier = row.multiplier, let title = multiplier.title {
                                entries.append(entry(section, multiplier.id, title, multiplier.help, multiplier.searchTerms, row.icon, model.multiplierIssue(multiplier)))
                            }
                            if let paired = row.pairedAction {
                                entries.append(entry(section, paired.id, paired.shortcutTitle ?? row.title, paired.help, [paired.button], row.icon, model.pairedIssue(paired)))
                            }
                        }
                    case .acquisition(let row): entries.append(entry(section, row))
                    case .resourceEditor(let editor): entries.append(entry(section, editor.id, editor.title, nil, [], editor.icon, model.resourcePanelIssue(editor)))
                    case .editor(let editor):
                        entries.append(entry(section, editor.id, editor.title, nil, [], editor.icon, nil))
                        // A local choice is a navigation destination even without a live lease.
                        entries += editor.inputs.map { entry(section, $0.id, $0.title, nil, [], editor.icon, nil) }
                        entries += editor.rows.map { entry(section, $0) }
                    case .management: break
                    }
                }
            }
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return entries.map(\.result) }
            return TrainerWorkbenchSearch.matches(query, entries: entries) { entry in
                entry.keys.flatMap { key in
                    TrainerPresentationLanguage.allCases.map { localization.string(key, language: $0) }
                }
            }.map(\.result)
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

    /// `name` tells two builds with the same pack version apart.
    package init(verifying directory: URL, name: String? = nil) throws {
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

extension TrainerGameContext where Module == TrainerPackGame {
    /// Nothing of the pack's game is compiled into the App.
    convenience init(pack: TrainerGamePack, defaults: UserDefaults, allowShortcutPersistence: Bool = true) {
        self.init(
            identity: pack.identity,
            session: TrainerBackendSession(packLocation: pack.location, descriptor: pack.identity.descriptor,
                                           admission: pack.commands,
                                           recoversLostOutcomes: pack.identity.recoversLostOutcomes),
            startsBackendOnDemand: true,
            makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0, defaults: defaults,
                                          allowShortcutPersistence: allowShortcutPersistence) }
        )
    }
}
