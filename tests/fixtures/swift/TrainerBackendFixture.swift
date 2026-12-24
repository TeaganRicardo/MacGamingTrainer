import Foundation
@testable import TrainerCore

/// Model-level journeys drive their own synthetic replies. Context lifecycle
/// and target identity are exercised through the actual Context separately.
@MainActor
func makeFixtureModel<Module: TrainerGameModule>(
    _ module: Module.Type,
    session: TrainerBackendSession,
    logSink: TrainerLogSink,
    backendScriptURL: URL? = nil,
    makeModel: (TrainerModuleServices) -> Module.Model
) -> Module.Model {
    let services = TrainerModuleServices(
        descriptor: module.descriptor, session: session, logSink: logSink,
        targetObservation: .init(isRunning: false, launchGeneration: 0)
    )
    let model = makeModel(services)
    services.feedback.setIssueProvider(observing: model) { [weak model] in model?.hostCurrentIssues ?? [] }
    if let backendScriptURL {
        do {
            try session.start(
                descriptor: module.descriptor, backendScriptURL: backendScriptURL,
                applyPayload: { [weak model] in model?.applyBackendPayload($0) },
                resetGameState: { [weak model] in model?.backendDidStop() },
                log: { logSink.append($0) },
                backendLog: { logSink.append($0, source: "BACKEND") }
            )
            model.backendDidStart()
        } catch {
            // The session publishes its startup failure to the fixture model.
        }
    }
    return model
}

// Model-only tests have no Host window or Save Manager. Resolve their actual
// module action catalog, without inventing a Host Save Management action.
@MainActor
func fixtureWorkbenchSearch<Module: TrainerGameModule>(
    _ module: Module.Type, model: Module.Model, services: TrainerModuleServices,
    localization: TrainerLocalizationStore
) -> TrainerWorkbenchSearchCatalog? {
    let groups = TrainerManagementGroupSource(changes: services.objectWillChange) {
        Module.makeManagementCatalog(model: model, localization: localization, toolWindows: .none)?
            .resolvingHostDefaults(localization: localization, diagnostics: services.diagnostics).groups ?? []
    }
    return Module.resolvedWorkbenchSearch(model: model, management: groups)
}

@MainActor
func verifyFixtureManagementSearch<Module: TrainerGameModule>(
    context: TrainerGameContext<Module>, localization: TrainerLocalizationStore,
    sectionID: String, expectedIDs: [String]
) {
    let search = context.resolvedWorkbenchSearch(localization: localization)!
    let savedLanguage = localization.language
    for language in TrainerPresentationLanguage.allCases {
        localization.language = language
        let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
        let actions = context.managementGroups(localization: localization).flatMap(\.actions)
        let projected = search.search("", localization).filter { $0.sectionID == sectionID }
        precondition(projected.map(\.id) == expectedIDs, "management result inventory differs")
        precondition(actions.count == projected.count, "management action omitted or duplicated")
        for (result, action) in zip(projected, actions) {
            precondition(result.title == action.title && result.icon == action.icon && result.isAvailable == action.isEnabled
                          && result.canNavigate && (action.isEnabled || result.unavailableReason?.isEmpty == false) && result.unavailableReason == (action.isEnabled ? nil : action.searchUnavailableReason.map { localization.string($0) }),
                          "management result differs from its actual action: " + action.id)
            guard let key = action.searchTitleKey else { preconditionFailure("Missing management source key: " + action.id) }
            precondition(search.search(localization.string(key, language: alternate), localization).contains { $0.id == result.id },
                         "alternate-language management search omitted " + action.id)
        }
    }
    localization.language = savedLanguage
    let destinations = search.search("", localization).filter { $0.sectionID == sectionID }
    for result in destinations {
        search.query.wrappedValue = result.title
        search.reveal(result, navigate: { precondition($0 == sectionID) })
        precondition(search.query.wrappedValue.isEmpty)
    }
}
