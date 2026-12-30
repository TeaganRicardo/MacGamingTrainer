import Foundation
import AppKit
import SwiftUI
@testable import TrainerCore

/// How one kind of game page presents its model. The host owns the shell,
/// sidebar sections, header search, issues entry, Save Management, and App
/// command menu so global chrome and wiring stay uniform.
protocol TrainerGameWorkbench {
    associatedtype Model: TrainerHostModel
    associatedtype ContentView: View

    @MainActor static func makeContent(model: Model) -> ContentView
    @MainActor static func workbenchSections(model: Model) -> [TrainerWorkbenchSectionItem]
    @MainActor static func workbenchSearch(model: Model) -> TrainerWorkbenchSearchCatalog?
    @MainActor static func makeManagementCatalog(
        model: Model,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog?

    /// Optional game-owned workbench for a generic verified backup row.
    @MainActor static var managedBackupEditor: (@MainActor (Model, TrainerSaveSnapshot) -> TrainerToolWindowContent)? { get }
}

extension TrainerGameWorkbench {
    @MainActor static func workbenchSections(model: Model) -> [TrainerWorkbenchSectionItem] { [] }
    @MainActor static func workbenchSearch(model: Model) -> TrainerWorkbenchSearchCatalog? { nil }
    @MainActor static func makeManagementCatalog(
        model: Model,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? { nil }
    @MainActor static var managedBackupEditor: (@MainActor (Model, TrainerSaveSnapshot) -> TrainerToolWindowContent)? { nil }
}

/// Synthetic workbenches let Host tests provide deterministic models and
/// connections. Installed Packs obtain these inputs from their manifests.
protocol FixtureWorkbench: TrainerGameWorkbench {
    static var descriptor: GameModuleDescriptor { get }
    static var presentation: TrainerGamePresentation { get }
    static var quitResetSettingsPaths: [String] { get }
    static var recoversLostOutcomes: Bool { get }
    static var presentationKeyPrefix: String { get }
    static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String
    @MainActor static func makeModel(services: TrainerModuleServices) -> Model
}

extension FixtureWorkbench {
    static var quitResetSettingsPaths: [String] { [] }
    static var recoversLostOutcomes: Bool { false }
    static var presentationKeyPrefix: String { "" }
}

@MainActor
final class FixtureGameContext<Module: TrainerGameWorkbench>: TrainerGameContext {
    var model: Module.Model { hostModel as! Module.Model }

    init(identity: TrainerGameIdentity, session: TrainerBackendSession, backendScriptURL: URL? = nil,
         logSink: TrainerLogSink? = nil, targetMonitor: TrainerTargetProcessMonitor? = nil,
         localization: TrainerLocalizationStore? = nil, startsBackendOnDemand: Bool = false, version: String = "",
         makeModel: (TrainerModuleServices) -> Module.Model) {
        super.init(identity: identity, session: session, backendScriptURL: backendScriptURL, logSink: logSink,
                   targetMonitor: targetMonitor, localization: localization, startsBackendOnDemand: startsBackendOnDemand, version: version,
                   makeModel: makeModel) { model in
            TrainerContextPresentation(content: { AnyView(Module.makeContent(model: model)) },
                sections: { Module.workbenchSections(model: model) },
                search: { Module.workbenchSearch(model: model) },
                management: { Module.makeManagementCatalog(model: model, localization: $0, toolWindows: $1) },
                backupEditor: Module.managedBackupEditor.map { open in { open(model, $0) } })
        }
    }
}

extension FixtureGameContext where Module: FixtureWorkbench {
    convenience init(
        session: TrainerBackendSession,
        backendScriptURL: URL? = nil,
        logSink: TrainerLogSink? = nil,
        targetMonitor: TrainerTargetProcessMonitor? = nil,
        localization: TrainerLocalizationStore? = nil,
        startsBackendOnDemand: Bool = false,
        version: String = "",
        makeModel: ((TrainerModuleServices) -> Module.Model)? = nil
    ) {
        let identity = TrainerGameIdentity(
            descriptor: Module.descriptor,
            presentation: { Module.presentation },
            quitResetSettingsPaths: Module.quitResetSettingsPaths,
            recoversLostOutcomes: Module.recoversLostOutcomes,
            presentationKeyPrefix: Module.presentationKeyPrefix,
            presentationText: Module.presentationText
        )
        self.init(identity: identity, session: session, backendScriptURL: backendScriptURL,
                  logSink: logSink, targetMonitor: targetMonitor, localization: localization,
                  startsBackendOnDemand: startsBackendOnDemand, version: version, makeModel: makeModel ?? Module.makeModel)
    }
}

extension TrainerBackendSession {
    /// UI-only fixtures intentionally have no Worker entrypoint.
    static func unavailableFixture() -> TrainerBackendSession {
        TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: "/nonexistent-mgt-fixture-worker"))))
    }
}
