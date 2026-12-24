
import AppKit
import Foundation
import Hades2
import SwiftUI
import __CORE_MODULE__

private func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
private func pump(_ time: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(time))
}
private func wait(_ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !predicate(), Date() < deadline { pump(0.02) }
    check(predicate(), "worker/model did not reach expected state")
}

enum ForceEnableRerollsJourney {
    @MainActor static func run(_ args: [String]) throws {
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let temporary = worker.deletingLastPathComponent()
        let session = TrainerBackendSession(
            client: BackendClient(
                process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])
            )
        )
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: temporary.appendingPathComponent("log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temporary.appendingPathComponent("no-real-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }

        wait { model.backendAvailable && !model.busy }
        check(!model.settings.forceEnableRerolls, "force rerolls unexpectedly enabled")
        check(ShortcutAction.forceEnableRerolls.featureKey == .forceEnableRerolls,
              "shortcut identity does not route to the durable feature")

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let host = NSHostingView(
            rootView: Hades2GameModule.makeContent(model: model).environmentObject(localization)
        )
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 1600)
        host.layoutSubtreeIfNeeded()

        check(localization.string(
            TrainerTextToken(key: "hades2.feature.forceEnableRerolls")
        ) == "强制重骰", "Chinese product label drifted")
        localization.language = .en
        check(localization.string(
            TrainerTextToken(key: "hades2.feature.forceEnableRerolls")
        ) == "Force Enable Rerolls", "English product label drifted")

        model.feature(.forceEnableRerolls, value: true)
        wait { !model.busy && model.settings.forceEnableRerolls
            && model.settings.activeFeatures["forceEnableRerolls"] == true }
        check(model.values.rerolls == 10, "feature enablement changed observed reroll currency")

        model.feature(.forceEnableRerolls, value: false)
        wait { !model.busy && !model.settings.forceEnableRerolls
            && model.settings.activeFeatures["forceEnableRerolls"] == false }

        let trace = try String(
            contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"),
            encoding: .utf8
        )
        let rows = trace.split(separator: "\n").map {
            try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }
        let desired = rows.filter { $0["command"] as? String == "set_desired" }
        check(desired.count == 2, "durable toggle did not use exactly two desired-state writes")
        check(!rows.contains { $0["command"] as? String == "reroll_choice" },
              "obsolete Trainer-issued reroll command was emitted")
        check(!trace.contains("choiceReroll") && !trace.contains("menuToken"),
              "obsolete observed reroll transaction leaked into Host traffic")

        session.stop(suppressTerminationError: true)
        print("hades2_force_enable_rerolls_frontend_ok")
    }
}
