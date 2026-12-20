import AppKit
import Foundation
import SwiftUI

@main
struct WorkbenchSpeechHost {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.regular)
        let arguments = CommandLine.arguments
        precondition(arguments.count == 5, "expected scratch directory, synthetic scenario, language and Python")
        let work = URL(fileURLWithPath: arguments[1])
        let scenario = arguments[2]
        let folder = work.appendingPathComponent("peers").appendingPathComponent(scenario)
        let language: TrainerPresentationLanguage = arguments[3] == "zh-CN" ? .zhCN : .en
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: arguments[4]), argumentsPrefix: ["-I", "-u"])))
        defer { session.stop() }
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = language
        let worker = folder.appendingPathComponent("worker.py")
        let log = TrainerLogSink(url: folder.appendingPathComponent("host.log"))

        let content: AnyView
        switch scenario {
        case "hades":
            localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix,
                                                     resolver: HadesGameModule.presentationText)
            let model = makeFixtureModel(HadesGameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                HadesModel(services: $0, defaults: InMemoryDefaults(), runLogDirectoryURL: folder)
            }
            content = AnyView(HadesCommonControlsSection(model: model))
        case "hades2", "hades2-positive", "hades2-wide", "hades2-limit":
            localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
                Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let model = makeFixtureModel(Hades2GameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                Hades2TrainerModel(services: $0, runLogDirectoryURL: folder, shortcutDefaults: InMemoryDefaults())
            }
            model.values.numericControlsExpanded = true
            content = (scenario == "hades2" || scenario == "hades2-positive") ? AnyView(Hades2CommonControlsSection(model: model))
                                          : AnyView(Hades2ValuesSection(model: model))
        case "deadcells":
            localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) {
                DeadCellsGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let model = makeFixtureModel(DeadCellsGameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                DeadCellsModel(services: $0, defaults: InMemoryDefaults())
            }
            content = AnyView(DeadCellsCommonControlsSection(model: model))
        case "dave":
            localization.registerModulePresentation(prefix: DaveTheDiverGameModule.presentationKeyPrefix) {
                DaveTheDiverGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let game = DaveTheDiverGameModule.descriptor
            let services = TrainerModuleServices(descriptor: game, session: session, logSink: log,
                targetObservation: .init(isRunning: true, launchGeneration: 1, processIdentifier: 901))
            let model = DaveTheDiverModel(services: services)
            try session.start(descriptor: game, backendScriptURL: worker, applyPayload: model.applyBackendPayload,
                              resetGameState: {}, log: { log.append($0) })
            let deadline = Date().addingTimeInterval(5)
            while !model.canRefreshFromHost && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(model.canRefreshFromHost, "Dave synthetic peer did not start")
            model.applyBackendPayload(["pid": 901, "generation": 1, "region": 1, "liveAvailable": true,
                                       "connected": true, "desiredSpeed": 1.125])
            content = AnyView(DaveTheDiverCommonSection(model: model))
        default:
            preconditionFailure("unsupported voice scenario " + scenario)
        }
        let theme = TrainerTheme.standard
        let width = theme.contentMinWidth - 2 * theme.pagePadding
        // Speed sits at the bottom of the full Common Controls section.
        // Keep the real 704-point content width without clipping that row.
        let isWideValueCase = scenario == "hades2-wide" || scenario == "hades2-limit"
        let view = ScrollView { content.frame(width: width) }
            .defaultScrollAnchor(isWideValueCase ? .top : .bottom)
            .environmentObject(localization).trainerTheme(theme)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 704),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Workbench Speech"
        window.contentView = NSHostingView(rootView: view)
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        NSApplication.shared.run()
    }
}
