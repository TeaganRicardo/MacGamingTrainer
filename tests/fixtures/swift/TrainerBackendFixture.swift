import Foundation
@testable import TrainerCore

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

extension TrainerGameContext where Module: FixtureWorkbench {
    convenience init(
        session: TrainerBackendSession,
        backendScriptURL: URL? = nil,
        logSink: TrainerLogSink? = nil,
        targetMonitor: TrainerTargetProcessMonitor? = nil,
        localization: TrainerLocalizationStore? = nil,
        startsBackendOnDemand: Bool = false,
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
                  startsBackendOnDemand: startsBackendOnDemand, makeModel: makeModel ?? Module.makeModel)
    }
}
