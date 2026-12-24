
import AppKit
import Foundation
import Hades2
import SwiftUI
import __CORE_MODULE__

private func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
private func pump(_ time: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(time)) }
private func wait(_ message: String = "worker/model did not reach expected state", _ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !predicate(), Date() < deadline { pump(0.02) }
    check(predicate(), message)
}

enum GatheringJourney {
    @MainActor static func run(_ args: [String]) throws {
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let temporary = worker.deletingLastPathComponent()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: temporary.appendingPathComponent("log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temporary.appendingPathComponent("no-real-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }

        wait { model.backendAvailable && !model.busy && model.canGenerateGathering(.flora) }
        check(model.rooms.gatheringProbabilities.isEmpty && model.rooms.gatheringTargets.count == 5, "Native defaults or five observed targets missing")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let host = NSHostingView(rootView: Hades2GameModule.makeContent(model: model).environmentObject(localization))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 2200)
        host.layoutSubtreeIfNeeded()

        check(model.canMatureGarden && model.rooms.gardenScopeToken == "observed-garden", "observed garden must enable its explicit action")
        model.performShortcut(.matureGarden)
        model.performShortcut(.matureGarden)
        wait { !model.busy && !model.canMatureGarden }
        check(model.rooms.gardenScopeToken == nil, "native maturity must clear the obsolete target")
        let requests = try String(contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"), encoding: .utf8)
        check(requests.split(separator: "\n").filter { $0.contains("mature_garden") }.count == 1, "pending garden shortcut must not duplicate the one-shot")
        check(model.noticeText.key == "hades2.receipt.completed"
              && model.noticeText.arguments == ["hades2.garden.title"], "garden action must publish its completed receipt")

        let generation = model.editGeneration
        check(model.completeTextEdit(.gathering(.flora), text: "", changed: false, generation: generation).isEmpty,
              "Native focus/blur changed the display into an implied 100%")
        check(model.completeTextEdit(.gathering(.flora), text: "100", generation: generation) == "100",
              "explicit 100% was not accepted from Native")
        wait { !model.busy && model.rooms.gatheringProbabilities[.flora] == 100 }
        model.setGatheringProbability(.flora, probability: nil)
        wait { !model.busy && model.rooms.gatheringProbabilities[.flora] == nil }
        model.setGatheringProbability(.mining, probability: 0)
        wait { !model.busy && model.rooms.gatheringProbabilities[.mining] == 0 }
        model.setGatheringProbability(.mining, probability: 25.5)
        wait { !model.busy && model.rooms.gatheringProbabilities[.mining] == 25.5 }
        model.setGatheringProbability(.mining, probability: 101)
        pump(0.1)
        check(model.rooms.gatheringProbabilities[.mining] == 25.5, "invalid percentage replaced accepted configuration")
        model.setGatheringProbability(.mining, probability: nil)
        wait { !model.busy && model.rooms.gatheringProbabilities.isEmpty }
        model.generateGathering(.flora)
        wait { !model.busy && model.feedbackNotice?.text.key == "hades2.receipt.completed" }
        check(!model.canGenerateGathering(.flora), "completed generation retained stale target")
        let notice = model.feedbackNotice!.text
        let zh = localization.string(notice)
        localization.language = .en
        check(localization.string(notice) != zh, "generation receipt did not localize live")
        check(localization.string("hades2.gathering.family.flora") == "Flora", "native label did not resolve registry")
        localization.language = .zhCN
        check(localization.string("hades2.gathering.family.flora") == "植物", "native bilingual identity drift")
        for (family, expected) in [(Hades2GatheringFamily.mining, "矿藏"), (.digging, "挖掘点"), (.shades, "迷途暗灵"), (.fishing, "钓鱼点")] {
            check(localization.string(family.titleKey) == expected, "native family label drift")
        }
        check(Hades2GameModule.presentationText(key: "hades2.gathering.collection.mining", arguments: [], language: .en).contains("Crescent Pick"), "native tool identity did not reach panel")
        model.generateGathering(.flora)
        pump(0.1)
        let trace = try String(contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"), encoding: .utf8)
        let rows = trace.split(separator: "\n").map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        check(rows.filter { $0["command"] as? String == "generate_gathering" }.count == 1, "generation replayed")
        check(rows.filter { $0["command"] as? String == "set_gathering_desired" }.count == 5, "invalid edit sent or Native restore did not send")
        check(!rows.contains { $0["command"] as? String == "status" }, "generation automatically polled")
        check(!Hades2StatePatch([:]).gatheringTargets.isPresent, "sparse envelope cleared observation")
        check(Hades2StatePatch(["gatheringTargets": ["flora": ["available": true, "scopeToken": ""]]]).gatheringTargets.value?[.flora] == nil, "invalid scope became actionable")
        check(Hades2StatePatch(["gatheringProbabilities": ["flora": 101]]).gatheringProbabilities.value == nil, "invalid probability decoded")
        let title = localization.string(Hades2GatheringFamily.mining.titleKey)
        verifyPairedOccurrence(Hades2GatheringPanel(model: model), worker: worker, localization: localization,
            fieldLabel: title + " " + localization.string("hades2.gathering.percent"),
            generateLabel: title + " " + localization.string("hades2.gathering.generate"),
            editCommand: "set_gathering_desired", generateCommand: "generate_gathering",
            idle: { !model.busy && model.canAcceptRuntimeAction })
        model.refreshFromHost()
        wait { !model.busy && model.status == "restart_required" }
        check(model.errorText.key == "hades2.receipt.outcomeUnknown" && !model.canGenerateGathering(.flora), "uncertain generation lost restart instruction or stayed actionable")
        model.generateGathering(.mining)
        pump(0.1)
        check(model.canEditDesired && !model.canGenerateGathering(.mining),
              "missing room owner also blocked durable probability editing")
        model.setGatheringProbability(.mining, probability: 70)
        wait { !model.busy && model.rooms.gatheringProbabilities[.mining] == 70 }
        session.stop(suppressTerminationError: true)

        // Start a real Context with an offline model. The worker holds the
        // durable edit replies while the monitor discovers a target without
        // a launch grant. Desired acknowledgments must survive that boundary.
        let preferenceWorker = temporary.appendingPathComponent("offline-preferences.py")
        try FileManager.default.copyItem(at: worker, to: preferenceWorker)
        let preferenceSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"])))
        var target = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        let monitor = TrainerTargetProcessMonitor(snapshot: { target })
        let context = TrainerGameContext<Hades2GameModule>(session: preferenceSession,
            backendScriptURL: preferenceWorker, logSink: TrainerLogSink(url: temporary.appendingPathComponent("offline.log")),
            targetMonitor: monitor) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temporary.appendingPathComponent("offline-run-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        defer { preferenceSession.stop() }
        let offlineModel = context.model
        wait("offline preferences did not load") {
            !offlineModel.connected && !offlineModel.busy && offlineModel.rooms.chaosGateProbability == 35
        }
        let preferenceTrace = preferenceWorker.deletingPathExtension().appendingPathExtension("trace")
        let preferenceRelease = preferenceWorker.deletingPathExtension().appendingPathExtension("release")
        offlineModel.setGatheringProbability(.mining, probability: 55)
        wait("offline probability request did not start") {
            (try? String(contentsOf: preferenceTrace, encoding: .utf8))?.contains("set_gathering_desired") == true
        }
        offlineModel.setChaosGateProbability(nil)
        offlineModel.loadProfile("Fixture locks")
        target = .init(isRunning: true, launchGeneration: 0, processIdentifier: 6161)
        monitor.refresh()
        // This request is admitted against current presence, but dispatches
        // before a verified PID projection. Its sparse reply still carries
        // state from the worker's previous projection.
        offlineModel.setGatheringProbability(.fishing, probability: 70)
        offlineModel.runDiagnostics()
        try Data().write(to: preferenceRelease)
        wait("offline acknowledgments did not complete") { !offlineModel.busy }
        check(offlineModel.rooms.gatheringProbabilities == [.mining: 55, .fishing: 70] && offlineModel.rooms.chaosGateProbability == nil,
              "target discovery discarded an acknowledged offline desired probability")
        check(offlineModel.values.desiredLocks.vitals["health"] == ["current": 60, "max": 100]
                && offlineModel.values.desiredLocks.rerolls == 3 && offlineModel.values.desiredLocks.resources["Money"] == 41
                && offlineModel.values.desiredLocks.biomeTime && offlineModel.values.desiredLocks.stats["grasp"] == 30,
              "target discovery discarded a pending durable profile lock")
        check(!offlineModel.values.healthLocked && !offlineModel.values.rerollsLocked && offlineModel.values.rerolls == nil
                && !offlineModel.values.moneyLocked && offlineModel.values.money == nil && !offlineModel.values.biomeTimeLocked
                && !offlineModel.values.graspLocked && offlineModel.values.graspValue == nil,
              "an independent desired acknowledgement created live lock observations")
        check(offlineModel.materials.resources.isEmpty && offlineModel.values.elements.map(\.id) == ElementCount.ids
                && offlineModel.values.elements.allSatisfy { $0.count == nil && !$0.locked }
                && offlineModel.values.desiredLocks.resources["MetaCurrency"] == 52 && offlineModel.values.desiredLocks.elements["Fire"] == 10,
              "resource or element lock intent became an observation or lost its pending target")
        check(offlineModel.status == "disconnected" && offlineModel.values.health == nil && offlineModel.values.biomeTime == nil
                && offlineModel.values.dodgeValue == nil && offlineModel.rooms.gardenScopeToken == nil,
              "a durable acknowledgment restored runtime data from the prior observation")
        check(offlineModel.management.diagnostics.filter(\.ok).count == 1 && offlineModel.management.diagnostics.first?.name.key == "Worker verified",
              "a diagnostics reply was discarded while its worker had no verified target baseline")
        offlineModel.refreshFromHost()
        wait("a current full detached snapshot was rejected") {
            !offlineModel.busy && offlineModel.warning == "verified detached snapshot"
        }
        check(offlineModel.materials.resources.map(\.id) == ["MetaCurrency"]
                && offlineModel.values.elements.filter { $0.count != nil }.map(\.id) == ["Fire"],
              "unobserved resource or element appeared as zero in the detached snapshot")
        print("hades2_gathering_frontend_ok")
    }
}
