"""Two live backend workers keep their identity, requests and shutdown state across selection,
a game page is built on its first selection and then kept, and a game's worker starts the
first time it is needed: on selection, its target running or a staged restore."""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

from core_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from reference_module_project import stage_project, tool
from swiftpm_offline_fixture import build_offline_fixture

if sys.platform != "darwin":
    raise SystemExit("macOS-only shared module context harness")

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "ContractFixtures/reference_module"

HARNESS = r"""
import AppKit
import Foundation
import SwiftUI

func navigationPump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

@main struct Test {
    @MainActor static func main() {
        let navigation = TrainerSectionNavigation()
        navigation.navigate(to: "first")
        let superseded = navigation.request!
        navigation.navigate(to: "second")
        precondition(!navigation.consume(superseded), "obsolete navigation was applied")
        precondition(navigation.consume(navigation.request!) && navigation.selection == "second")
        navigation.navigate(to: "second")
        precondition(navigation.request != nil, "repeated section selection cannot return to its destination")
        navigation.setVisible(false)
        navigation.navigate(to: "hidden")
        precondition(navigation.request == nil && navigation.selection == "second")
        navigation.setVisible(true)
        precondition(navigation.request == nil, "returning page replayed an old navigation request")
        navigation.navigate(to: "cancelled-wait")
        let cancelledWait = navigation.request!
        navigation.navigate(to: "current-wait")
        let currentWait = navigation.request!
        navigation.cancelRequest(cancelledWait)
        precondition(navigation.request == currentWait, "obsolete cancellation retired a newer navigation")
        navigation.cancelRequest(currentWait)
        precondition(navigation.request == nil && navigation.selection == "second")
        var finishedScrolls: [String] = []
        navigation.navigate(to: "third")
        let third = navigation.request!
        precondition(navigation.consume(third, finishScroll: { finishedScrolls.append("third") }))
        navigation.navigate(to: "fourth")
        let fourth = navigation.request!
        precondition(navigation.consume(fourth, finishScroll: { finishedScrolls.append("fourth") }))
        navigation.didFinishScroll(third)
        navigation.setVisible(false)
        navigation.setVisible(false)
        precondition(finishedScrolls == ["fourth"], "hiding a page finished an obsolete jump or finished twice")
        navigation.setVisible(true)
        navigation.navigate(to: "fifth")
        let fifth = navigation.request!
        precondition(navigation.consume(fifth, finishScroll: { finishedScrolls.append("fifth") }))
        navigation.didFinishScroll(fifth)
        navigation.setVisible(false)
        precondition(finishedScrolls == ["fourth"], "a completed jump replaced a later manual scroll position")

        // Out-of-order fixture replies must not adopt retired source/target
        // baselines, replace focused drafts, or replay an old Apply into a new window.
        func verifySaveEditorReplies(_ game: String) {
            let owner = TrainerSaveEditorReplyCoordinator()
            let inventory = owner.capture(.inventory, bindsDocument: false)
            let firstRead = owner.beginNewDocumentRead()
            let secondRead = owner.beginNewDocumentRead()
            precondition(!owner.accepts(inventory) && !owner.accepts(firstRead) && owner.accepts(secondRead),
                         "\(game): rapid source reads accepted an obsolete result")

            owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:1")
            precondition(owner.owns(workspaceID: "workspace:A", baselineGeneration: "baseline:1"))
            let oldQuery = owner.capture(.query)
            let oldDetail = owner.capture(.detail)
            let oldReview = owner.capture(.review)
            let advancedDetail = owner.capture(.advancedDetail)
            let recentQuery = owner.capture(.query)
            var visible = "authoritative"
            var focusedDraft = "unfinished typed correction"
            func receive(_ ticket: TrainerSaveEditorReplyCoordinator.Ticket, _ value: String) {
                if owner.accepts(ticket) { visible = value }
            }
            receive(oldQuery, "stale search")
            receive(recentQuery, "latest search")
            precondition(visible == "latest search" && focusedDraft == "unfinished typed correction",
                         "\(game): overlapping search overwrote latest result or focused draft")
            owner.invalidate(.detail)
            precondition(!owner.accepts(oldDetail) && owner.accepts(advancedDetail) && owner.accepts(oldReview),
                         "\(game): detail cancellation invalidated an unrelated request")
            owner.invalidate(.advancedDetail)
            precondition(!owner.accepts(advancedDetail), "\(game): stale Advanced editor detail was accepted")

            owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:1")
            precondition(!owner.accepts(recentQuery) && !owner.accepts(oldReview),
                         "\(game): target switch adopted an old response")
            let capturedRow = ("workspace:A", "baseline:1")
            let pendingApply = owner.capture()
            let pendingQuery = owner.capture(.query)
            owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:2")
            precondition(!owner.accepts(pendingApply) && !owner.accepts(pendingQuery)
                         && !owner.owns(workspaceID: capturedRow.0, baselineGeneration: capturedRow.1),
                         "\(game): stale row/Apply crossed an installed document baseline")
            let committedQuery = owner.capture(.query)
            owner.invalidate(.query)
            receive(committedQuery, "cancelled query")
            precondition(visible == "latest search", "\(game): cancelled search repainted the editor")

            let readBeforeClose = owner.beginNewDocumentRead()
            owner.retire()
            precondition(!owner.accepts(readBeforeClose) && !owner.owns(
                workspaceID: "workspace:A", baselineGeneration: "baseline:2"),
                         "\(game): closing retained pending read authority")
            owner.bind(workspaceID: "workspace:A", baselineGeneration: "baseline:2")
            receive(pendingApply, "replayed Apply")
            precondition(visible == "latest search" && focusedDraft == "unfinished typed correction",
                         "\(game): close/reopen accepted a reply from the retired tool window")
            focusedDraft = "new document draft"
            precondition(owner.accepts(owner.capture(.query)) && focusedDraft == "new document draft",
                         "\(game): new document cannot issue a fresh request")
        }
        verifySaveEditorReplies("Alpha Game")
        verifySaveEditorReplies("Beta Game")

        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let firstWorker = URL(fileURLWithPath: CommandLine.arguments[2])
        let secondWorker = URL(fileURLWithPath: CommandLine.arguments[3])
        let firstManifest = resources.appendingPathComponent("Modules/first_fixture/module.json")
        let secondManifest = resources.appendingPathComponent("Modules/second_fixture/module.json")
        func makeSession(_ worker: URL) -> TrainerBackendSession {
            TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: worker, argumentsPrefix: [])))
        }
        let firstSession = makeSession(firstWorker)
        let secondSession = makeSession(secondWorker)
        let logFolder = resources
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        let firstContext = TrainerGameContext<FirstFixtureGameModule>(
            session: firstSession,
            backendScriptURL: firstManifest,
            logSink: TrainerLogSink(url: logFolder.appendingPathComponent("first.log")),
            localization: localization,
            startsBackendOnDemand: true,
            makeModel: { FirstFixtureModel(services: $0, defaults: InMemoryDefaults()) }
        )
        let secondContext = TrainerGameContext<SecondFixtureGameModule>(
            session: secondSession,
            backendScriptURL: secondManifest,
            logSink: TrainerLogSink(url: logFolder.appendingPathComponent("second.log")),
            localization: localization,
            startsBackendOnDemand: true,
            makeModel: { SecondFixtureModel(services: $0, defaults: InMemoryDefaults()) }
        )
        let first = firstContext.model
        let second = secondContext.model
        let application = TrainerApplicationCoordinator(contexts: [
            AnyTrainerGameContext(firstContext), AnyTrainerGameContext(secondContext),
        ], localization: localization)
        func wait(line: UInt = #line, _ condition: () -> Bool) {
            let limit = Date(timeIntervalSinceNow: 30)
            while !condition() && Date() < limit { navigationPump(0.01) }
            precondition(condition(), "Live context did not reach expected state at \(line); first=\(first.backendStatus), second=\(second.backendStatus)")
        }

        // Launch builds only the selected page. Another page is built on its
        // first selection and kept after that. Each page owns one workbench
        // ScrollView, so the window's NSScrollView instances identify built
        // pages: a page that is torn down and rebuilt gets a new instance.
        precondition(application.mountedGameIDs == ["first_fixture"], "launch mounted an unselected page")
        // With no game running, launch starts one worker, for the selected game.
        precondition(firstSession.isStarted && !secondSession.isStarted,
                     "launch started no worker for the selected game, or one for another game")
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        precondition(app.activationPolicy() == .prohibited && !app.isActive,
                     "the two-context fixture must not take foreground focus")
        let pagesWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 860),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        pagesWindow.isReleasedWhenClosed = false
        let pagesHost = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard)
            .environmentObject(localization))
        pagesWindow.contentView = pagesHost
        pagesWindow.orderBack(nil)
        func builtScrollViews() -> Set<ObjectIdentifier> {
            pagesHost.layoutSubtreeIfNeeded()
            func collect(_ view: NSView) -> [ObjectIdentifier] {
                (view is NSScrollView ? [ObjectIdentifier(view)] : []) + view.subviews.flatMap(collect)
            }
            return Set(collect(pagesHost))
        }
        func waitForPages(_ message: String, _ condition: () -> Bool) {
            let limit = Date(timeIntervalSinceNow: 30)
            while !condition() && Date() < limit { navigationPump(0.01) }
            precondition(condition(), message)
        }
        waitForPages("the selected page was not built at launch") { !builtScrollViews().isEmpty }
        // Each pause outlasts the .selection fade, which keeps a removed page
        // on screen until it ends.
        navigationPump(1.0)
        let launchScrollViews = builtScrollViews()
        // Host actions belong to the selected game. Its Save management opens
        // once selection has started its worker.
        let secondSaveManagement = secondContext.resolvedManagementCatalog(localization: localization)?.saveManagement
        precondition(secondSaveManagement?.isEnabled == false, "an unselected game offered Save management without a worker")
        application.selectedGameID = "second_fixture"
        precondition(secondSession.isStarted && secondSaveManagement?.isEnabled == true,
                     "selecting a game did not start its worker")
        waitForPages("selecting a game did not build its page, or launch had already built it") {
            builtScrollViews().isStrictSuperset(of: launchScrollViews)
        }
        navigationPump(1.0)
        let openedScrollViews = builtScrollViews()
        application.selectedGameID = "first_fixture"
        navigationPump(1.0)
        precondition(builtScrollViews() == openedScrollViews
                     && application.mountedGameIDs == ["first_fixture", "second_fixture"],
                     "leaving a page tore it down or rebuilt it")
        pagesWindow.contentView = nil
        pagesWindow.close()

        wait { first.backendAvailable && second.backendAvailable && !first.busy && !second.busy }
        firstContext.performConnectionAction()
        secondContext.performConnectionAction()
        wait { first.connected && second.connected && !first.busy && !second.busy }
        first.setEnabled(true)
        wait { first.enabled && !first.busy }
        var pids: [String: Int] = [:]
        func recordPID(_ session: TrainerBackendSession, _ key: String) {
            session.send("status", operation: "test", reply: { reply in pids[key] = reply.result?["workerPID"] as? Int })
        }
        recordPID(firstSession, "first")
        recordPID(secondSession, "second")
        wait { pids.count == 2 }
        precondition(pids["first"] != pids["second"])

        application.selectedGameID = "second_fixture"
        precondition(application.context(id: "first_fixture")?.typed(as: FirstFixtureGameModule.self) === firstContext)
        precondition(first.connected && second.connected && first.enabled)
        var firstDone: Bool? = nil
        var secondDone: Bool? = nil
        firstSession.send("set_enabled", params: ["value": false], operation: "hidden mutation", completion: { firstDone = $0 })
        secondSession.send("set_enabled", params: ["value": true], operation: "visible mutation", completion: { secondDone = $0 })
        application.selectedGameID = "first_fixture"
        wait { firstDone != nil && secondDone != nil && !first.busy && !second.busy }
        precondition(firstDone == true && secondDone == true && !first.enabled && second.enabled,
                     "selection changed request/callback ownership")

        let secondPID = pids["second"]
        firstContext.restartBackend()
        wait { first.backendAvailable && !first.busy }
        recordPID(firstSession, "firstNew")
        recordPID(secondSession, "secondAfterRestart")
        wait { pids.count == 4 }
        precondition(pids["firstNew"] != pids["first"] && pids["secondAfterRestart"] == secondPID)
        precondition(second.connected && second.enabled && !first.enabled,
                     "worker restart polluted another module or replayed old intent")

        first.postponeTermination = true
        secondDone = nil
        secondSession.send("set_enabled", params: ["value": false], operation: "pending quit write",
            completion: { secondDone = $0 })
        precondition(secondSession.currentStatus.busy && secondDone == nil,
                     "quit fixture did not start with a pending write")
        var terminated = false
        application.prepareForTermination { terminated = $0 }
        precondition(!terminated && application.terminationRequested
                     && !firstContext.toolWindows.interactionEnabled
                     && !secondContext.toolWindows.interactionEnabled
                     && first.pendingTermination == nil && secondSession.isStarted,
                     "quit bypassed a shared-session request or failed to freeze interaction")
        wait { secondDone == true && first.pendingTermination != nil }
        precondition(!terminated && firstSession.isStarted && secondSession.isStarted,
                     "a worker stopped before its module finished")

        // The pending write has drained. Both sessions can start a connection
        // request immediately, while the first module still holds quit open.
        precondition(first.hostActionsEnabled && second.hostActionsEnabled)
        firstContext.performConnectionAction()
        secondContext.performConnectionAction()
        precondition(!firstSession.currentStatus.busy && !secondSession.currentStatus.busy,
                     "quit admitted a new Context connection request while terminating")

        first.finishPostponedTermination()
        wait { terminated && !firstSession.isStarted && !secondSession.isStarted }

        // The other triggers. These contexts have no coordinator, so selection
        // never starts their workers.
        let home = FileManager.default.homeDirectoryForCurrentUser
        func makeContext(_ name: String, _ target: @escaping () -> TrainerTargetObservation)
            -> (TrainerGameContext<FirstFixtureGameModule>, TrainerBackendSession) {
            let session = makeSession(firstWorker)
            let context = TrainerGameContext<FirstFixtureGameModule>(
                session: session,
                backendScriptURL: firstManifest,
                logSink: TrainerLogSink(url: logFolder.appendingPathComponent("\(name).log")),
                targetMonitor: TrainerTargetProcessMonitor(snapshot: target),
                startsBackendOnDemand: true,
                makeModel: { FirstFixtureModel(services: $0, defaults: InMemoryDefaults()) }
            )
            return (context, session)
        }
        let stopped = TrainerTargetObservation(isRunning: false, launchGeneration: 0)

        // A game already running at launch starts its worker with its context.
        let (runningContext, runningSession) = makeContext("running") {
            TrainerTargetObservation(isRunning: true, launchGeneration: 0, processIdentifier: 4243)
        }
        precondition(runningSession.isStarted, "a game running at launch did not start its worker")
        withExtendedLifetime(runningContext) { runningSession.stop() }

        // Its game starting starts the worker. The worker started late, but
        // the game did not: the module sees only the launch the monitor
        // reported, reads it with the worker's first request, and connects
        // once, after the worker's first reply.
        var observed = stopped
        let (targetContext, targetSession) = makeContext("target") { observed }
        let targetModel = targetContext.model
        navigationPump(0.2)
        precondition(!targetSession.isStarted, "a game that is neither selected nor running started its worker")
        observed = TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 4242)
        targetContext.targetMonitor.refresh()
        precondition(targetSession.isStarted, "its game starting did not start the worker")
        wait { targetModel.connected && !targetModel.busy }
        precondition(targetModel.targetLifetimes.map(\.launchGeneration) == [0, 1]
                     && targetModel.connectReasons == [.automatic(targetJustLaunched: true)]
                     && targetModel.connectsBeforeReady == 0 && targetModel.stalePayloads == 0
                     && !targetSession.currentStatus.requiresTargetRestart,
                     "a late worker start changed the target lifetime or connected before it was ready")
        targetSession.stop()

        // A real backup to stage below.
        let slot = home.appendingPathComponent("ReferenceFixture/Saves/Slot1.json")
        try! FileManager.default.createDirectory(at: slot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data("{\"value\": \"kept\"}".utf8).write(to: slot)
        let (saveContext, saveSession) = makeContext("save") { stopped }
        let saves = saveContext.saveManager
        precondition(!saveSession.isStarted, "a game that is neither selected nor running started its worker")
        saveContext.startBackendIfNeeded()
        saves.backup(name: "staged")
        saves.refresh()
        wait { !saves.busy && !saves.snapshots.isEmpty }
        precondition(saves.error.isEmpty, "the backup to stage failed: \(saves.error)")
        let snapshotID = saves.snapshots[0].id
        saveSession.stop()
        wait { !saveSession.isStarted }

        // A restore staged in an earlier session starts the worker at launch,
        // which applies it while the game is stopped.
        try! Data("{\"value\": \"changed\"}".utf8).write(to: slot)
        let marker = home.appendingPathComponent(
            "Library/Application Support/MacGamingTrainer/first_fixture/saves/staged-restore.json")
        try! JSONSerialization.data(withJSONObject: [
            "snapshotId": snapshotID, "preserveCurrent": false, "stagedAt": "2026-12-08T00:00:00",
        ]).write(to: marker)
        let (stagedContext, stagedSession) = makeContext("staged") { stopped }
        precondition(stagedSession.isStarted, "a staged restore on disk did not start the worker at launch")
        wait {
            !stagedContext.saveManager.busy && !FileManager.default.fileExists(atPath: marker.path)
                && (try? String(contentsOf: slot, encoding: .utf8)) == "{\"value\": \"kept\"}"
        }
        stagedSession.stop()
        wait { !runningSession.isStarted && !targetSession.isStarted && !stagedSession.isStarted }

        // Quit leaves unused workers dormant unless they have settings to reset.
        let settings = home.appendingPathComponent(
            "Library/Application Support/MacGamingTrainer/second_fixture/preferences.json")
        for hasSavedSettings in [false, true] {
            if hasSavedSettings {
                try! FileManager.default.createDirectory(
                    at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
                try! Data("enabled".utf8).write(to: settings)
            }
            let (quitFirst, quitFirstSession) = makeContext("quit-first") { stopped }
            let quitSecondSession = makeSession(secondWorker)
            let quitSecond = TrainerGameContext<SecondFixtureGameModule>(
                session: quitSecondSession,
                backendScriptURL: secondManifest,
                logSink: TrainerLogSink(url: logFolder.appendingPathComponent("quit-second.log")),
                targetMonitor: TrainerTargetProcessMonitor(snapshot: { stopped }),
                startsBackendOnDemand: true,
                makeModel: { SecondFixtureModel(services: $0, defaults: InMemoryDefaults()) }
            )
            quitSecond.model.resetSettingsOnQuit = hasSavedSettings
            let quitApplication = TrainerApplicationCoordinator(contexts: [
                AnyTrainerGameContext(quitFirst), AnyTrainerGameContext(quitSecond),
            ], localization: TrainerLocalizationStore(defaults: InMemoryDefaults()))
            precondition(quitFirstSession.isStarted && !quitSecondSession.isStarted,
                         "launch did not keep the unselected worker dormant")
            let dormantLifecycle = quitSecondSession.lifecycleID
            wait { !quitFirst.model.busy }
            var quit = false
            quitApplication.prepareForTermination { quit = $0 }
            wait { quit && !quitFirstSession.isStarted && !quitSecondSession.isStarted }
            if hasSavedSettings {
                precondition(try! String(contentsOf: settings, encoding: .utf8) == "disabled",
                             "quit skipped persisted settings for the dormant worker")
            } else {
                precondition(quitSecondSession.lifecycleID == dormantLifecycle && quitSecond.backendStatus.errorCode == nil,
                             "quit started or failed a worker with no settings to reset")
            }
        }
        print("multi_game_context_state_ok")
    }
}
"""


def run_context_journey(*, state_only=True):
    assert state_only
    with tempfile.TemporaryDirectory(prefix="mgt-multi-context-") as directory:
        project = Path(directory)
        shutil.copytree(ROOT / "Sources/Backend", project / "Sources/Backend")
        shutil.copytree(ROOT / "Native", project / "Native")
        shutil.copytree(ROOT / "Sources/Core", project / "Sources/Core")
        shutil.copytree(ROOT / "Resources", project / "Resources")
        shutil.copytree(ROOT / "Tools", project / "Tools")
        shutil.copy2(ROOT / "Info.plist", project / "Info.plist")
        for language in ("en", "zh-CN"):
            localized = project / f"{language}.lproj"
            localized.mkdir()
            shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj/Host.strings", localized / "Host.strings")
        modules = []
        for word, name in (("First", "first_fixture"), ("Second", "second_fixture")):
            localization_prefix = word.lower() + "Fixture."
            module = project / "Modules" / name
            worker_root = module / "worker"
            shutil.copytree(FIXTURE / "worker", worker_root)
            for worker_source in worker_root.rglob("*.swift"):
                worker_source.write_text(worker_source.read_text().replace("referenceFixture.", localization_prefix))
            adapter = worker_root / "ReferenceWorker.swift"
            source = adapter.read_text()
            edits = {
                "    init(dataDirectory: URL) throws {": (
                    "    private let settingsPath: URL\n"
                    "    init(dataDirectory: URL) throws {\n"
                    '        settingsPath = dataDirectory.appendingPathComponent("preferences.json")'
                ),
                "        case .status: break": '        case .status: return observation(["workerPID": Int(getpid())])',
                "        case .disableAll: enabled = false": (
                    "        case .disableAll:\n"
                    "            enabled = false\n"
                    "            if FileManager.default.fileExists(atPath: settingsPath.path) {\n"
                    '                try Data("disabled".utf8).write(to: settingsPath)\n'
                    "            }"
                ),
            }
            for old, new in edits.items():
                assert source.count(old) == 1, old
                source = source.replace(old, new)
            adapter.write_text(source)
            manifest = json.loads((FIXTURE / "module.json").read_text())
            manifest["id"] = name
            manifest["displayName"] = word + " Fixture"
            manifest["commandContract"]["enumName"] = word + "FixtureCommand"
            manifest["frontend"]["swiftModule"] = word + "Fixture"
            manifest["frontend"]["moduleType"] = word + "FixtureGameModule"
            manifest["targetApplication"]["processName"] = word + "InertTarget"
            manifest["targetApplication"]["bundleIdentifier"] = "test." + name
            commands = next(resource for resource in manifest["appResources"] if resource["destination"] == "commands.json")
            command_source = commands["source"]
            (module / command_source).write_text(
                (FIXTURE / command_source).read_text(encoding="utf-8").replace("referenceFixture.", localization_prefix),
                encoding="utf-8",
            )
            manifest["appResources"] = [
                {
                    "source": f"frontend/Localization/{name}.{language}.json",
                    "destination": f"{name}.{language}.json",
                }
                for language in ("zh-CN", "en")
            ]
            manifest["appResources"].append(commands)
            manifest.pop("app", None)
            (module / "module.json").write_text(json.dumps(manifest))
            frontend_dir = module / "frontend"
            (frontend_dir / "Localization").mkdir(parents=True)
            for language in ("zh-CN", "en"):
                raw_table = (FIXTURE / f"frontend/Presentation/Localization/reference_fixture.{language}.json").read_text(encoding="utf-8")
                table = json.loads(raw_table.replace("referenceFixture.", localization_prefix))
                (frontend_dir / "Localization" / f"{name}.{language}.json").write_text(
                    json.dumps(table, ensure_ascii=False), encoding="utf-8"
                )
            frontend = FIXTURE / "frontend"
            for original in sorted(frontend.rglob("*.swift")):
                relative = original.relative_to(frontend)
                source = frontend_dir / relative.with_name(relative.name.replace("ReferenceFixture", word + "Fixture"))
                source.parent.mkdir(parents=True, exist_ok=True)
                fixture_source = (
                    original.read_text()
                    .replace("referenceFixture.", localization_prefix)
                    .replace("reference_fixture", name)
                    .replace("ReferenceFixture", word + "Fixture")
                    .replace(
                        f"struct {word}FixtureGameModule: TrainerGameModule {{",
                        f"struct {word}FixtureGameModule: TrainerGameModule {{\n"
                        f'    static let quitResetSettingsPaths = ["{name}/preferences.json"]\n',
                    )
                    .replace(
                        "        guard !connected, hostActionsEnabled else { return }\n"
                        "        send(.connect, operation: \"host.connectGame\")",
                        "        guard !connected, hostActionsEnabled else { return }\n"
                        "        connectReasons.append(reason)\n"
                        "        if backendStatus.backendProtocolVersion == nil { connectsBeforeReady += 1 }\n"
                        "        send(.connect, operation: \"host.connectGame\")",
                    )
                    .replace(
                        "    func applyStaleBackendPayload(_ payload: [String: Any]) {\n",
                        "    var stalePayloads = 0\n"
                        "    func applyStaleBackendPayload(_ payload: [String: Any]) {\n        stalePayloads += 1\n",
                    )
                    .replace(
                        "    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {",
                        "    var targetLifetimes: [TrainerTargetObservation] = []\n"
                        "    func hostTargetLifetimeChanged(observation: TrainerTargetObservation) {\n"
                        "        targetLifetimes.append(observation)",
                    )
                    .replace(
                        "    func setEnabled(_ value: Bool)",
                        "    var connectReasons: [TrainerHostConnectReason] = []\n    var connectsBeforeReady = 0\n"
                        "    var postponeTermination = false\n    var pendingTermination: (() -> Void)?\n"
                        "    var resetSettingsOnQuit = false\n"
                        "    func finishPostponedTermination() {\n        let done = pendingTermination\n"
                        "        pendingTermination = nil\n        done?()\n    }\n"
                        "    func prepareForTermination(completion: @escaping () -> Void) {\n"
                        "        if postponeTermination { pendingTermination = completion; return }\n"
                        "        guard resetSettingsOnQuit, backendSession.isRunning else { completion(); return }\n"
                        "        send(.disableAll, operation: \"host.disableAll\", completion: { _ in completion() })\n    }\n"
                        "    func setEnabled(_ value: Bool)",
                    )
                )
                source.write_text(fixture_source)
            modules.append(name)
        product = json.loads((ROOT / "app.json").read_text())
        product["modules"] = modules
        (project / "app.json").write_text(json.dumps(product))
        resources = project / "Fixture.app/Contents/Resources"
        assert not stage_project(project, resources, "all").exists()
        workers = []
        for name in modules:
            worker = project / f"{name}-worker"
            tool(project, "build_swift_worker.py", name, "--development", "--output", worker)
            workers.append(FixtureWorker(str(worker)))
        main = project / "Harness.swift"
        main.write_text(HARNESS)
        binary = project / "test"
        build_offline_fixture(
            "multi_game_context_state",
            games=modules,
            checkout=project,
            harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", main],
            output=binary,
        )
        env = {**os.environ, "HOME": str(project / "home"), "CFFIXED_USER_HOME": str(project / "home"), "PYTHONDONTWRITEBYTECODE": "1"}
        Path(env["HOME"]).mkdir()
        launch_fixture(
            [str(binary), str(resources), *workers],
            journey="multi_game.context_state",
            budgets=JOURNEY_BUDGETS,
            cwd=project,
            env=env,
            check=True,
        )
