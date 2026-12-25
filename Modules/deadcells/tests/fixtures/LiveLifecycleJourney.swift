import AppKit
import Foundation
import SwiftUI

@main struct Main {
    @MainActor static func main() throws {
        func wait(_ predicateDescription: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(8)
            while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            precondition(condition(), predicateDescription)
        }

        let env = ProcessInfo.processInfo.environment
        let mode = env["MGT_DEADCELLS_FIXTURE_MODE"]!
        let home = URL(fileURLWithPath: env["HOME"]!)
        let trace = home.appendingPathComponent("live-requests.log")
        func requests() -> [String] {
            ((try? String(contentsOf: trace, encoding: .ascii)) ?? "").split(separator: "\n").map(String.init)
        }
        /// Every live request except the reads.
        func actions() -> [String] {
            requests().filter { !$0.hasPrefix("live_state") && $0 != "live_observe" }
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        var missingSnapshots = 0
        var launchGeneration: UInt = 0
        let monitor = TrainerTargetProcessMonitor(snapshot: {
            // An unbundled executable publishes no NSWorkspace launch notice. Only
            // a Host presence refresh can read this later process observation.
            let file = home.appendingPathComponent("native.pid")
            let identifier = (try? String(contentsOf: file, encoding: .ascii)).flatMap(Int32.init)
            if identifier == nil { missingSnapshots += 1 }
            return TrainerTargetObservation(isRunning: identifier != nil, launchGeneration: launchGeneration, processIdentifier: identifier)
        })
        let client = BackendClient(
            process: BackendProcess(
                executableURL: URL(fileURLWithPath: CommandLine.arguments[1]),
                argumentsPrefix: ["-I", "-S", "-u"]
            )
        )
        let session = mode == "occupied"
            ? TrainerBackendSession(client: client, acquireTargetOwnership: { .occupied(ownerPID: nil) })
            : TrainerBackendSession(client: client)
        @MainActor final class FixtureLifecycleSource: TrainerLifecycleSource {
            var canObserveLifecycle: Bool? = true
            var onEvent: ((BackendLifecycleSignal) -> Void)?
            var onAvailability: ((Bool?) -> Void)?
            func targetLifetimeChanged(running: Bool, pid: Int32?) {
                onAvailability?(nil)
                onAvailability?(true)
            }
            func start() {}
            func stop() {}
            func emit(_ signal: BackendLifecycleSignal) { onEvent?(signal) }
        }
        let lifecycle = mode.hasPrefix("title-screen") ? FixtureLifecycleSource() : nil
        let context = TrainerGameContext<DeadCellsGameModule>(
            session: session, backendScriptURL: URL(fileURLWithPath: CommandLine.arguments[2]),
            logSink: TrainerLogSink(url: home.appendingPathComponent("host.log")),
            targetMonitor: monitor,
            makeModel: { DeadCellsModel(services: $0, defaults: InMemoryDefaults(), lifecycleSource: lifecycle) }
        )
        let model = context.model
        func waitForLaunchAdmission() {
            // Observing an exit starts Core's staged-save check on the same worker.
            // Wait for the actual card, not just the disappearance of the PID.
            wait("Host finished exit work and enabled Launch") {
                !monitor.isRunning && !context.saveManager.busy && !model.busy
                    && model.unavailableReason(.liveLaunch) == nil
                    && context.connectionStatusCard(onLaunch: model.launchActionFromHost).primaryActionEnabled
            }
        }
        let liveToggles = [("invincibility", "invincible"), ("unlimitedJumps", "unlimitedJumps"), ("noMalaise", "noMalaise")]
        wait("backend should be available") { model.hostActionsEnabled }
        precondition(!monitor.isRunning && !model.connected && model.collectorUnavailable != nil)
        if mode == "occupied" {
            let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
            precondition(!card.primaryActionEnabled && model.unavailableReason(.liveLaunch)?.key == "host.liveSession.occupied")
            card.performPrimaryAction()
            model.launchActionFromHost?()
            precondition(!model.busy && requests().isEmpty)
            context.beginTermination()
            context.prepareForTermination {}
            print("deadcells_live_lifecycle_fixture_ok")
            return
        }
        model.completeCollectorBlueprint()
        for (feature, _) in liveToggles {
            precondition(model.liveToggleUnavailableReason(feature) == nil)
            precondition(!model.liveTogglePresentation(feature).canActivate)
            precondition(model.liveTogglePresentation(feature).canEditDesired)
        }
        if mode == "host-transitions" {
            waitForLaunchAdmission()
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            wait("the generated owner never became ready") { model.liveReady && !model.busy }
            func checkOwner(_ run: Int, _ profile: Int, _ gold: Double, _ choices: [String]) {
                precondition(model.live?.pid == 1234 && model.live?.runId == run)
                precondition(model.livePermanentRunes?.profileGeneration == profile && model.liveValue("money") == gold)
                precondition(model.liveDiscoveryChoices?.map(\.id) == choices)
            }
            func refresh(_ step: String, draft: Double? = nil) throws {
                let oldGold = model.liveValue("money")
                try step.write(to: home.appendingPathComponent("advance"), atomically: true, encoding: .ascii)
                model.hostDidBecomeActive()
                wait("missing held read: \(step)") {
                    model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("held-" + step).path)
                }
                precondition(model.canAcceptRuntimeAction && model.desiredUnavailableReason == nil,
                             "a foreground read blocked unrelated controls")
                if let draft {
                    precondition(model.canKeepLiveDraft)
                    model.commitValueEdit(.value("money", draft))
                    precondition(model.liveValue("money") == oldGold, "draft replaced observation before receipt")
                }
                if step == "slot" { model.equipment.selectedEquipmentSlot = .backpack }
                try Data().write(to: home.appendingPathComponent("release-" + step))
                wait("read did not settle: \(step)") { !model.busy && (step != "slot" || model.liveValue("money") == 73) }
            }
            let owner = model.progressionOwner
            let original = model.selectedLiveEquipment!
            precondition(original.token == 2 && original.slot == "weapon1")
            checkOwner(12, 41, 7, ["IceShield", "Whip"])
            try refresh("discovery")
            checkOwner(12, 41, 7, ["IceShield"])
            try refresh("slot", draft: 73)
            checkOwner(12, 41, 73, ["IceShield"])
            precondition(model.progressionOwner == owner && model.equipment.selectedEquipmentSlot == .backpack)
            precondition(model.selectedLiveEquipment?.token == 3 && !model.liveEquipment.contains(original))
            model.equipment.selectedEquipmentSlot = .primary
            precondition(model.selectedLiveEquipment?.token == 8 && model.selectedLiveEquipment?.itemId == "IceShield")
            model.setLiveGearLevel(9, item: original)
            precondition(!model.busy, "retired slot action was admitted")
            model.equipment.selectedEquipmentSlot = .backpack
            try refresh("profile", draft: 74)
            checkOwner(12, 42, 73, ["Whip"])
            precondition(model.progressionOwner != owner && model.runGeneration == owner.run)
            precondition(model.equipment.selectedEquipmentSlot == .backpack)
            try refresh("run", draft: 75)
            checkOwner(13, 42, 11, ["IceShield", "Whip"])
            precondition(model.runGeneration != owner.run && model.equipment.selectedEquipmentSlot == .primary)
            precondition(model.liveEquipment.map(\.token) == [8] && model.selectedLiveEquipment?.token == 8)
            try refresh("exit", draft: 76)
            precondition(model.live == nil && !model.connected && model.equipment.selectedEquipmentSlot == nil)
            precondition(model.liveEquipment.isEmpty && model.liveDiscoveryChoices == nil)
            try FileManager.default.removeItem(at: home.appendingPathComponent("native.pid"))
            monitor.refresh()
            waitForLaunchAdmission()
            precondition(actions() == ["live_launch", "live_set"])
            context.beginTermination()
            var ended = false
            context.prepareForTermination { ended = true }
            wait("settle transition journey") { ended }
            print("deadcells_live_lifecycle_fixture_ok")
            return
        }
        if mode == "multiplier-feedback" {
            enableNativeAccessibility()
            waitForLaunchAdmission()
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            wait("disposable multiplier peer is ready") { model.liveReady && !model.busy }
            let specs: [(String, Double, String, DeadCellsModel.ValueEdit)] = [
                ("movementSpeed", 1.25, "125%", .multiplier(.movementSpeed, 1.25)),
                ("damageMultiplier", 1.5, "150%", .multiplier(.damageMultiplier, 1.5)),
                ("cellsMultiplier", 2, "200%", .cellsMultiplier(2)),
            ]
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) {
                DeadCellsGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let feedback = SpeedFeedbackFixture(model.feedbackCenter, localization: localization)
            defer { feedback.window.close() }
            let hold = home.appendingPathComponent("hold-multiplier-reply")
            func mutations() -> Int { requests().filter { $0 == "live_set" }.count }
            for (id, factor, percent, edit) in specs {
                model.feedbackCenter.clearNotice()
                let previous = model.liveValue(id), count = mutations()
                try Data().write(to: hold)
                model.commitValueEdit(edit)
                wait("held live multiplier reply does not publish success for " + id) {
                    model.busy && mutations() == count + 1 && model.liveValue(id) == previous
                        && model.feedbackCenter.notice?.tone == .information
                        && model.feedbackCenter.notice?.text.arguments == ["deadcells.field." + id, percent]
                }
                try FileManager.default.removeItem(at: hold)
                wait("confirmed live multiplier provides its applied percentage: " + id) {
                    !model.busy && mutations() == count + 1 && model.liveValue(id) == factor
                        && model.feedbackCenter.notice?.tone == .success
                        && model.feedbackCenter.notice?.text.key == "deadcells.multiplierReceipt.applied"
                        && model.feedbackCenter.notice?.text.arguments == ["deadcells.field." + id, percent]
                }
            }
            for (language, message) in [(TrainerPresentationLanguage.en, "Enemy Cell Drops applied: 200%"),
                                        (.zhCN, "敌人掉落细胞倍率已应用：200%")] {
                localization.language = language
                precondition(localization.string("deadcells.multiplierReceipt.applied",
                              arguments: ["deadcells.field.cellsMultiplier", "200%"]) == message,
                             "the live fixture is missing the packaged multiplier copy")
                wait("mounted live feedback resolves in " + language.rawValue) {
                    feedback.contains(message)
                }
            }

            // All value edits share one command, so the request name says which value it changes.
            var requestNames: [String] = []
            let nameObserver = session.observeStatus { _, current in
                if current.busy { requestNames.append(current.operation.key) }
            }
            let goldHost = NSHostingView(rootView: DeadCellsValuesSection(model: model)
                .frame(width: 704).environmentObject(localization).trainerTheme(.standard))
            let goldWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 704, height: goldHost.fittingSize.height),
                                      styleMask: [.titled], backing: .buffered, defer: false)
            goldWindow.isReleasedWhenClosed = false
            goldWindow.contentView = goldHost
            defer { goldWindow.close() }
            func goldField(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable,
                   field.accessibilityIdentifier() == localization.string("deadcells.metric.gold") { return field }
                return view.subviews.lazy.compactMap { goldField(in: $0) }.first
            }
            wait("mounted editable Gold count") {
                goldHost.layoutSubtreeIfNeeded()
                return goldField(in: goldHost) != nil
            }
            func enterGold(_ draft: String) {
                let input = goldField(in: goldHost)!
                precondition(goldWindow.makeFirstResponder(input))
                let editor = input.currentEditor() as! NSTextView
                editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
            let beforeGold = mutations()
            let previousGoldLanguage = localization.language
            for (language, expected) in [(TrainerPresentationLanguage.en, "Enter a whole number from 0 to 99999999."),
                                         (.zhCN, "请输入 0 至 99999999 之间的整数。")] {
                localization.language = language
                wait("mounted editable Gold count in \(language)") {
                    goldHost.layoutSubtreeIfNeeded()
                    return goldField(in: goldHost) != nil
                }
                for invalid in ["４３２１.０", "4321.5", "1e2", "inf", "100000000"] {
                    enterGold(invalid)
                    wait("invalid Gold count rejected in \(language)") {
                        goldField(in: goldHost)?.currentEditor() == nil && !model.busy
                            && goldField(in: goldHost)?.toolTip == expected
                    }
                    precondition(mutations() == beforeGold, "invalid Gold count reached the worker: \(invalid)")
                }
            }
            localization.language = previousGoldLanguage
            wait("mounted editable Gold count in original language") {
                goldHost.layoutSubtreeIfNeeded()
                return goldField(in: goldHost) != nil
            }
            enterGold(" ４３２１ ")
            wait("live value edit settles") { !model.busy && model.liveValue("money") == 4321 }
            precondition(mutations() == beforeGold + 1, "full-width Gold did not dispatch exactly once")
            session.removeStatusObserver(nameObserver)
            precondition(requestNames.contains("deadcells.field.money"), "a value edit lost its name: \(requestNames)")

            let invalidReceipts: [(String, DeadCellsModel.ValueEdit)] = [
                ("reject-multiplier", .multiplier(.movementSpeed, 2)),
                ("mismatch-multiplier", .multiplier(.damageMultiplier, 2)),
                ("unknown-multiplier", .cellsMultiplier(3)),
            ]
            for (flag, edit) in invalidReceipts {
                let marker = home.appendingPathComponent(flag)
                try Data().write(to: marker)
                model.feedbackCenter.clearNotice()
                let before = mutations()
                model.commitValueEdit(edit)
                wait("live multiplier must settle without success: " + flag) {
                    !model.busy && mutations() == before + 1 && model.feedbackCenter.notice?.tone != .success
                        && model.feedbackCenter.notice?.text.key != "deadcells.multiplierReceipt.waiting"
                }
                try FileManager.default.removeItem(at: marker)
            }
            precondition(model.backendStatus.requiresTargetRestart, "unknown live write did not fence the old owner")
            for (language, name) in [(TrainerPresentationLanguage.en, "Enemy Cell Drops: "), (.zhCN, "敌人掉落细胞倍率：")] {
                localization.language = language
                let warning = localization.string(model.backendStatus.errorText)
                precondition(warning.hasPrefix(name), "unknown result does not name its action: \(warning)")
            }
            let before = requests()
            model.setCellsMultiplier(4)
            precondition(!model.busy && requests() == before, "fenced live edit retried or wrote again")
            session.stop(suppressTerminationError: true)
            print("deadcells_live_multiplier_receipts_bilingual_ok")
            print("deadcells_live_lifecycle_fixture_ok")
            return
        }
        if mode.hasPrefix("restore-") {
            model.setLocalMultiplier(.movementSpeed, 1.75)
            wait("acknowledge desired speed") { !model.busy && model.localMultiplier(.movementSpeed) == 1.75 }
            let original = session.lifecycleID
            context.restartBackend()
            wait("seed replacement with acknowledged settings") {
                session.lifecycleID != original && model.hostActionsEnabled
            }
            model.refreshFromHost()
            wait("inspect stored settings before launch") { !model.busy }
            precondition(!model.connected && model.localMultiplier(.movementSpeed) == 1.75 && requests().isEmpty)

            waitForLaunchAdmission()
            let launchingWorker = session.lifecycleID
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            let accepted = mode == "restore-success"
            // A plain read may connect to the game, so losing its reply locks the game too.
            let lostRead = mode == "restore-read-lost"
            let lostWorker = lostRead || mode == "restore-lost"
            if lostWorker {
                wait("replace worker after losing its reply") {
                    session.lifecycleID != launchingWorker && model.hostActionsEnabled
                }
                precondition(!model.connected && model.backendStatus.requiresTargetRestart)
            } else {
                wait("read back the trusted write or surface its failure") {
                    model.liveReady && !model.busy && requests().contains("live_apply_preferences")
                        && (accepted ? model.localMultiplier(.movementSpeed) == 1.75 : model.backendStatus.requiresTargetRestart)
                }
                for _ in 0..<2 {
                    let count = requests().count
                    model.refreshFromHost()
                    wait("duplicate readiness is a read only") { !model.busy && requests().count > count }
                    precondition(requests().last == (accepted ? "live_state" : "live_observe"))
                    precondition(model.localMultiplier(.movementSpeed) == (accepted ? 1.75 : 1.0))
                    precondition(model.backendStatus.requiresTargetRestart == !accepted)
                }
                if accepted {
                    precondition(model.canPerformRunAction("addScroll") && model.backendStatus.errorCode == nil)
                } else {
                    precondition(model.statusTitle.key == "deadcells.status.readOnly")
                    let reason = model.runActionUnavailableReason("addScroll")
                    precondition(reason?.key == "host.backend.admission.targetRestartRequired")
                    precondition(model.localMultiplierUnavailableReason(.movementSpeed) == reason)
                    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
                    let search = context.resolvedWorkbenchSearch(localization: localization)!
                    let result = search.search("", localization).first { $0.id == "deadcells.search.addScroll" }!
                    precondition(result.canNavigate && !result.isAvailable)
                    precondition(result.unavailableReason == reason.map { localization.string($0) })
                    let before = requests()
                    model.setLocalMultiplier(.movementSpeed, 2)
                    model.performRunShortcut("addScroll")
                    model.disableAll()
                    precondition(!model.busy && requests() == before)
                    context.restartBackend()
                    wait("replace worker after mismatch") {
                        session.lifecycleID != launchingWorker && model.hostActionsEnabled
                    }
                }
            }
            precondition(monitor.targetObservation.processIdentifier == 1234)
            if !accepted {
                let before = requests()
                precondition(model.unavailableReason(.status) == nil)
                model.refreshFromHost()
                wait("read offline settings without clearing process trust") { !model.busy }
                precondition(model.backendStatus.requiresTargetRestart && model.backendStatus.errorCode == "outcome_unknown")
                precondition(context.feedback.currentIssues.filter { $0.id == "target-restart" }.map(\.text.key) == ["host.backend.admission.targetRestartRequired"])
                precondition(model.unavailableReason(.liveApplyPreferences)?.key == "host.backend.admission.targetRestartRequired")
                model.performRunShortcut("addScroll")
                model.launchActionFromHost?()
                precondition(!model.busy && requests() == before)
            }
            precondition(actions()
                == (lostRead ? ["live_launch"] : ["live_launch", "live_apply_preferences"]))
            context.beginTermination()
            var ended = false
            context.prepareForTermination { ended = true }
            wait("settle restoration journey") { ended }
            print("deadcells_live_lifecycle_fixture_ok")
            return
        }
        if mode == "title-screen-discovery-race" {
            let title = home.appendingPathComponent("title-screen")
            let hold = home.appendingPathComponent("hold-ready-reply")
            let held = home.appendingPathComponent("ready-held")
            let release = home.appendingPathComponent("ready-release")
            try Data().write(to: title)
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            wait("owned launch waiting before PID discovery") {
                model.live?.phase == .waiting && model.live?.pid == 1234 && !model.busy && !monitor.isRunning
            }
            try Data().write(to: hold)
            model.send(.setDesiredToggle(field: "invincible", value: true), operation: "host.refreshStatus", announceSuccess: false)
            wait("hold offline write before process discovery") { model.busy && FileManager.default.fileExists(atPath: held.path) }
            try FileManager.default.moveItem(at: home.appendingPathComponent("candidate.pid"),
                                             to: home.appendingPathComponent("native.pid"))
            try FileManager.default.removeItem(at: title)
            monitor.refresh()
            precondition(monitor.targetObservation.processIdentifier == 1234)
            precondition(model.live?.phase == .waiting && model.busy)
            precondition(requests() == ["live_launch"], "must not read during unrelated barrier")
            // There is no runtimeReady emission: the Worker may have sent it
            // while Core's subscription still described a stopped target.
            try FileManager.default.removeItem(at: hold)
            try Data().write(to: release)
            wait("discovery hint authorizes one fresh read and pending preferences") {
                model.liveReady && !model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("applied").path)
            }
            precondition(requests() == ["live_launch", "live_state", "live_apply_preferences"])
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            precondition(requests() == ["live_launch", "live_state", "live_apply_preferences"], "must not resume polling")
            context.beginTermination()
            var ended = false
            context.prepareForTermination { ended = true }
            wait("settle discovery race journey") { ended }
            print("deadcells_live_lifecycle_fixture_ok")
            return
        }
        if mode.hasPrefix("title-screen") {
            let title = home.appendingPathComponent("title-screen")
            try Data().write(to: title)
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            wait("a game on the title screen enters waiting") { requests().last == "live_state" && !model.busy }
            precondition(model.live?.phase == .waiting && !model.liveReady)
            let waitingRequests = requests()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            precondition(requests() == waitingRequests, "waiting on title screen must not poll live_state")
            if mode == "title-screen-ready-races" {
                let hold = home.appendingPathComponent("hold-ready-reply")
                let held = home.appendingPathComponent("ready-held")
                let release = home.appendingPathComponent("ready-release")
                func holdReply(_ request: DeadCellsRequest) throws {
                    try? FileManager.default.removeItem(at: held)
                    try? FileManager.default.removeItem(at: release)
                    try Data().write(to: hold)
                    model.send(request, operation: "host.refreshStatus", announceSuccess: false)
                    wait("hold readiness race reply") { model.busy && FileManager.default.fileExists(atPath: held.path) }
                }
                func releaseReply() throws {
                    try FileManager.default.removeItem(at: hold)
                    try Data().write(to: release)
                }
                // The only ready hint arrives during an unrelated offline write.
                try holdReply(.setDesiredToggle(field: "invincible", value: true))
                try FileManager.default.removeItem(at: title)
                let beforeBusy = requests().count
                lifecycle?.emit(.runtimeReady)
                lifecycle?.emit(.runtimeReady)
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                precondition(requests().count == beforeBusy, "ready hint must not interrupt a barrier")
                try releaseReply()
                wait("deferred ready refresh and preferences apply") { model.liveReady && !model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("applied").path) }
                precondition(requests().dropFirst(beforeBusy).filter { $0 == "live_state" }.count == 1,
                             "duplicate ready hints must coalesce")

                // The ready event precedes the waiting snapshot that armed it.
                try Data().write(to: title)
                let beforeEarly = requests().count
                try holdReply(.liveState)
                try FileManager.default.removeItem(at: title)
                lifecycle?.emit(.runtimeReady)
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                try releaseReply()
                wait("early ready hint survives the waiting reply") { model.liveReady && !model.busy && requests().count >= beforeEarly + 2 }
                precondition(requests().dropFirst(beforeEarly).filter { $0 == "live_state" }.count == 2)

                // A pending hint must not acquire a later lifetime's authority.
                try Data().write(to: title)
                model.refreshFromHost()
                wait("waiting before target replacement") { model.live?.phase == .waiting && !model.busy }
                try holdReply(.setDesiredToggle(field: "invincible", value: false))
                lifecycle?.emit(.runtimeReady)
                launchGeneration += 1
                // Exercise the model's lifetime boundary without Core's
                // separately-authorized automatic reconnect for a new launch.
                model.hostTargetLifetimeChanged(observation: .init(
                    isRunning: true, launchGeneration: launchGeneration, processIdentifier: 1234))
                let beforeReplacement = requests().count
                try releaseReply()
                wait("old target's write settles") { !model.busy }
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                precondition(requests().count == beforeReplacement, "retired target's hint must not refresh")
                try FileManager.default.removeItem(at: title)
                lifecycle?.emit(.runtimeReady)
                wait("fresh target's ready hint works") { model.liveReady && !model.busy }
            } else {
                try FileManager.default.removeItem(at: title)
                lifecycle?.emit(.runtimeReady)
                wait("a run that starts later is noticed via runtimeReady without polling") { model.liveReady && !model.busy }
            }

            // The player leaves that run and starts another one.
            try Data().write(to: title)
            model.refreshFromHost()
            wait("the ended run is waiting again") { model.live?.phase == .waiting && !model.busy }
            try FileManager.default.removeItem(at: title)
            lifecycle?.emit(.runtimeReady)
            wait("the next run is noticed via runtimeReady without polling") { model.liveReady && !model.busy }

            // Nothing but a game restart can help now, so stop asking and say so.
            try Data().write(to: title)
            model.refreshFromHost()
            wait("waiting before the process is refused") { model.live?.phase == .waiting && !model.busy }
            // The worker answers with an unknown outcome when a command from before the App restarted is unresolved.
            let unknown = mode == "title-screen-unknown"
            let refusal = #"{"code": "\#(unknown ? "outcome_unknown" : "restart_required")", "#
                + #""presentation": "\#(unknown ? "host.backend.error.targetOutcomeUnknown" : "host.backend.error.sessionRestartRequired")", "earlierAction": \#(unknown)}"#
            try Data(refusal.utf8).write(to: home.appendingPathComponent("refusal"), options: .atomic)
            lifecycle?.emit(.runtimeReady)
            wait("the refusal replaces the waiting status") {
                !model.busy && !context.feedback.currentIssues.isEmpty && model.live == nil
            }
            precondition(model.backendStatus.requiresTargetRestart == unknown)
            precondition(model.hostCurrentIssues.map(\.id) == (unknown ? [] : ["deadcells.runtime"]),
                         "module repeated Core admission or lost runtime issue: \(model.hostCurrentIssues.map(\.id))")
            let coreRestart = context.feedback.currentIssues.filter { $0.id == "target-restart" }
            precondition(coreRestart.count == (unknown ? 1 : 0))
            precondition(!unknown || coreRestart.first?.text.key == "host.backend.admission.targetRestartRequired")
            precondition(unknown || model.hostCurrentIssues.first?.text.key == "host.backend.error.sessionRestartRequired")
            precondition(model.statusTitle.key == "host.disconnected")
            let refused = requests()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            precondition(requests() == refused, "a refused process was polled again")
            precondition(actions() == (mode == "title-screen-ready-races" ? ["live_launch", "live_apply_preferences"] : ["live_launch"]))
            context.beginTermination()
            var ended = false
            context.prepareForTermination { ended = true }
            wait("settle title screen journey") { ended }
            print("deadcells_live_lifecycle_fixture_ok")
            return
        }
        if mode.hasPrefix("scroll-unknown") {
            model.setLocalMultiplier(.movementSpeed, 1.75)
            wait("acknowledge only movement speed") { !model.busy && model.localMultiplier(.movementSpeed) == 1.75 }
        }
        if mode.hasPrefix("held-") {
            let profile = mode == "held-profile"
            let newer = mode == "held-newer"
            let movement = profile ? 1.25 : 1.0
            let speed = newer ? 1.5 : 1.0
            if profile {
                model.setLocalMultiplier(.movementSpeed, movement)
                wait("stage a distinct profile with Life Lock off") { !model.busy && model.localMultiplier(.movementSpeed) == movement }
                var saved = false
                model.saveProfile("Off") { saved = $0 }
                wait("save profile") { saved && !model.busy }
            }
            model.setInfiniteHealth(true)
            model.setLocalMultiplier(.movementSpeed, 1.75)
            wait("acknowledge settings before reset") { !model.busy && model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75 }

            if profile { model.loadProfile("Off") } else { model.disableAll() }
            wait("worker committed before the Host received its receipt") {
                model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("committed.jsonl").path)
            }
            precondition(model.infiniteHealthEnabled)
            if newer {
                precondition(model.setGameSpeed(speed))
                precondition(model.gameSpeed == speed && model.settings.acknowledgedGameSpeed == 1)
            }
            let pidFile = home.appendingPathComponent("native.pid")
            try "4321".write(to: pidFile, atomically: true, encoding: .ascii)
            monitor.refresh()
            try Data().write(to: home.appendingPathComponent("release-settings"))
            wait("receipt and any later queued edit settled") { !model.busy && !model.settings.infiniteHealth && model.settings.acknowledgedGameSpeed == speed }
            func checkOffline() {
                precondition(model.live == nil && !model.connected && !model.infiniteHealthEnabled)
                precondition(model.localMultiplier(.movementSpeed) == movement && model.gameSpeed == speed)
            }
            checkOffline()
            let original = session.lifecycleID
            context.restartBackend()
            wait("replace worker after observation changed") { session.lifecycleID != original && model.hostActionsEnabled }
            model.refreshFromHost()
            wait("read replacement worker settings") { !model.busy }
            checkOffline()
            precondition(requests().isEmpty)
            try FileManager.default.removeItem(at: pidFile)
            monitor.refresh()
            waitForLaunchAdmission()
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            wait("the admitted launch reached the worker") { requests().first == "live_launch" }
            wait("next eligible run sees only confirmed settings") {
                model.liveReady && !model.busy && !model.infiniteHealthEnabled && model.localMultiplier(.movementSpeed) == movement
                    && model.gameSpeed == speed
            }
            precondition(monitor.targetObservation.processIdentifier == 1234)
            context.beginTermination()
            var done = false
            context.prepareForTermination { done = true }
            wait("terminate held settings fixture") { done }
            print("deadcells_live_lifecycle_fixture_ok")
            return
        }
        if mode == "clean" {
            model.setInfiniteHealth(true)
            model.setLocalMultiplier(.movementSpeed, 1.75)
            wait("worker acknowledged prelaunch preferences") {
                !model.busy && model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75
            }
            var saved = false
            model.saveProfile("Recovery") { saved = $0 }
            wait("save confirmed settings") { saved && !model.busy }
            let originalWorker = session.lifecycleID
            precondition(model.setGameSpeed(2.75))
            wait("automatic replacement after a lost edit") {
                session.lifecycleID != originalWorker && model.hostActionsEnabled
            }
            model.refreshFromHost()
            wait("read restored settings from the replacement") { !model.busy }
            precondition(!model.connected && model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75)
            precondition(!model.featurePresentation(DeadCellsCheats.infiniteHealth).active && model.gameSpeed == 1)

            func restartAndRead() {
                let worker = session.lifecycleID
                context.restartBackend()
                wait("manual replacement") { session.lifecycleID != worker && model.hostActionsEnabled }
                model.refreshFromHost()
                wait("read replacement state") { !model.busy }
            }
            model.disableAll()
            wait("reset supersedes snapshot") { !model.busy && !model.settings.infiniteHealth }
            restartAndRead()
            precondition(!model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1)
            model.loadProfile("Recovery")
            wait("profile supersedes reset") { !model.busy && model.settings.infiniteHealth }
            restartAndRead()
            precondition(model.settings.infiniteHealth && model.localMultiplier(.movementSpeed) == 1.75)
            precondition(requests().isEmpty)
        }
        context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
        wait("the Host should admit the launch-owned process and read one ready state") { model.liveReady }
        precondition(monitor.targetObservation.processIdentifier == 1234)
        precondition(requests().first == "live_launch" && requests().contains("live_state"))
        precondition(model.infiniteHealthEnabled && model.freezeTimerPresentation.active && model.gameSpeed == 0.25)

        try Data().write(to: home.appendingPathComponent("miss-one-status"))
        model.refreshFromHost()
        wait("a missed read reports delayed status") {
            !model.busy && model.hostCurrentIssues.first?.text.key == "deadcells.live.observationDelayed"
        }
        precondition(model.liveReady && model.infiniteHealthEnabled && model.freezeTimerPresentation.active && model.gameSpeed == 0.25)
        model.refreshFromHost()
        wait("a complete read clears the delayed status") { !model.busy && model.hostCurrentIssues.isEmpty }
        precondition(model.liveReady && model.infiniteHealthEnabled && model.freezeTimerPresentation.active && model.gameSpeed == 0.25)

        func checkReadOnlyAfterUnknown() {
            precondition(model.backendStatus.requiresTargetRestart && model.connected)
            precondition(model.statusTitle.key == "deadcells.status.readOnly")
            precondition(model.infiniteHealthEnabled && model.gameSpeed == 0.25)
            precondition(!model.featurePresentation(DeadCellsCheats.infiniteHealth).canEditDesired)
            precondition(model.liveValueUnavailableReason("money")?.key == "host.backend.admission.targetRestartRequired")
            precondition(!model.canPerformRunAction("addScroll"))
            let before = requests()
            model.toggle(DeadCellsCheats.infiniteHealth)
            model.setLiveValue("money", value: 123)
            model.performRunShortcut("addScroll")
            model.disableAll()
            precondition(!model.busy && requests() == before)
            model.refreshFromHost()
            wait("Refresh reads verified status without reopening mutations") {
                !model.busy && model.gameSpeed == 0.5 && requests().last == "live_observe"
            }
            precondition(model.connected && model.backendStatus.requiresTargetRestart)
            precondition(model.infiniteHealthEnabled && context.feedback.currentIssues.map(\.id).contains("target-restart"))
            precondition(!model.canPerformRunAction("addScroll"))
        }

        if mode == "clean" {
            precondition(model.liveCollectorSelection == nil && model.collectorUnavailable != nil)
            try Data().write(to: home.appendingPathComponent("collector-open"))
            model.refreshFromHost()
            wait("Collector status should show the selected discovered row and no purchase") {
                !model.busy && model.liveCollectorSelection?.investedCells == 3
                    && model.liveCollectorSelection?.unlocked == false && model.collectorUnavailable == nil
            }
            model.completeCollectorBlueprint()
            wait("Collector purchase should be reported by the current native receipt") {
                !model.busy && model.liveCollectorSelection?.unlocked == true
                    && model.collectorUnavailable?.key == "deadcells.feature.collectorProgress.unlocked"
            }
            model.completeCollectorBlueprint()
        }
        if mode.hasPrefix("disconnect-") {
            let before = session.lifecycleID
            // The module supplies the label/gate, not a custom closure: Core
            // must record explicit-disconnect suppression before dispatch.
            guard case .action(_, true, _, let perform) = model.primaryConnectionAction else {
                fatalError("missing enabled disconnect action")
            }
            precondition(perform == nil, "Disconnect bypassed Core's lifetime suppression")
            context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
            wait("hold the explicit disconnect receipt") {
                model.busy && FileManager.default.fileExists(atPath: home.appendingPathComponent("held-disable").path)
            }
            launchGeneration += 1
            monitor.refresh()
            precondition(model.live == nil && !model.connected && model.statusTitle.key == "deadcells.status.disconnectPending")
            try Data().write(to: home.appendingPathComponent("release-disable"))
            if mode == "disconnect-eof" || mode == "disconnect-unknown" {
                // The launch report named the process already running, so the lost reply locks it.
                wait("a lost disconnect must lock the running game") {
                    !model.busy && model.hostActionsEnabled && model.backendStatus.requiresTargetRestart
                }
                precondition((session.lifecycleID != before) == (mode == "disconnect-eof"))
                let retired = requests()
                precondition(retired.last == "live_disable", "a lost disconnect was followed by another request")
                model.refreshFromHost()
                wait("a locked game may still be read") { !model.busy }
                model.connectFromHost(reason: .manual)
                model.performRunShortcut("addScroll")
                precondition(!model.busy && requests().dropFirst(retired.count).allSatisfy { $0 == "live_observe" },
                             "a request reached the game after its lost disconnect")
                precondition(model.live == nil && !model.connected && !model.canPerformRunAction("addScroll")
                    && model.connectionDetailText.key == "host.backend.admission.targetRestartRequired"
                    && model.hostCurrentIssues.first?.text.key == "host.backend.admission.targetRestartRequired",
                             "a lost disconnect did not ask for a game restart")
            } else {
                wait("owner recheck after a delayed disconnect") {
                    !model.busy && requests().last == "live_state:readOnly"
                }
                precondition(requests().suffix(2) == ["live_disable", "live_state:readOnly"])
                let checked = requests()
                if mode == "disconnect-late" {
                    precondition(!model.connected && model.statusTitle.key == "host.disconnected")
                    precondition(model.live?.effectsCleared == true && model.live?.value("extraJumps") == 9)
                    model.refreshFromHost()
                    wait("explicit disconnect remains in effect") { !model.busy }
                    precondition(requests() == checked && !model.connected)
                    model.connectFromHost(reason: .manual)
                    wait("only a manual reconnect can resume") { model.liveReady && !model.busy }
                } else if mode == "disconnect-refused" {
                    precondition(model.liveReady && model.live?.value("extraJumps") == 9 && model.live?.hasActiveEffects == true,
                                 "a known refusal left the confirmed active session pending")
                    precondition(model.hostCurrentIssues.first?.text.key == "deadcells.live.actionUnavailable")
                    precondition(context.connectionStatusCard(onLaunch: model.launchActionFromHost).primaryActionEnabled)
                    precondition(requests() == checked)
                    try FileManager.default.removeItem(at: home.appendingPathComponent("native.pid"))
                    monitor.refresh()
                    waitForLaunchAdmission()
                }
            }
        } else if mode != "unknown" {
            let scrollShortcut = DeadCellsShortcutStore.defaultLayout()[.addScroll]!
            precondition(model.runShortcutText("addScroll") == scrollShortcut.displayText)
            precondition(model.canPerformRunAction("addScroll"))
            model.performRunShortcut("addScroll")
            precondition(!model.canPerformRunAction("addScroll"))
            model.performRunShortcut("addScroll")
            model.performRunShortcut("addScroll")
            wait("only one scroll request should reach the game") {
                model.busy && requests().filter { $0 == "live_add_scroll" }.count == 1
            }
            if mode == "scroll-replaced" {
                try "4321".write(to: home.appendingPathComponent("native.pid"), atomically: true, encoding: .ascii)
                monitor.refresh()
                precondition(!model.liveReady && monitor.targetObservation.processIdentifier == 4321)
            } else if ["scroll-reused", "scroll-reused-overlap", "scroll-late-launch"].contains(mode) {
                // A definitive launch can follow discovery of the same PID or replace
                // the process without an intervening "not running" observation.
                let generation = model.runGeneration
                launchGeneration += 1
                monitor.refresh()
                precondition(monitor.targetObservation.processIdentifier == 1234)
                precondition(model.live == nil && !model.connected && model.runGeneration != generation,
                             "a new launch retained the previous run for the same PID")
                precondition(model.equipment.selectedEquipmentSlot == nil && model.liveValue("money") == nil)
            }
            let beforeRecheck = requests()
            let firstRead = beforeRecheck + ["live_state:readOnly"]
            var pressedDuringReceipt = false
            let overlapObserver: UUID? = mode == "scroll-reused-overlap" ? session.observeStatus { previous, current in
                // Core has published idle but not yet applied this stale receipt or run
                // its queued launch reconciliation. The actual enabled card can be
                // clicked here, and its request must remain a read-only recheck.
                guard !pressedDuringReceipt, previous.busy, !current.busy,
                      previous.operation.key == "host.refreshStatus", requests() == firstRead else { return }
                pressedDuringReceipt = true
                let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
                precondition(card.primaryActionEnabled && model.live == nil && !model.connected)
                card.performPrimaryAction()
            } : nil
            defer { if let overlapObserver { session.removeStatusObserver(overlapObserver) } }
            try Data().write(to: home.appendingPathComponent("release-scroll"))
            wait("the scroll request lane should settle") { !model.busy }
            if mode.hasPrefix("scroll-unknown") {
                checkReadOnlyAfterUnknown()
                let oldWorker = session.lifecycleID
                let before = requests()
                context.restartBackend()
                wait("replace worker while the target is blocked") {
                    session.lifecycleID != oldWorker && model.hostActionsEnabled
                }
                precondition(model.backendStatus.requiresTargetRestart && !model.connected)
                model.performRunShortcut("addScroll")
                model.launchActionFromHost?()
                model.refreshFromHost()
                wait("read-only refresh after worker replacement") { !model.busy }
                precondition(model.backendStatus.requiresTargetRestart && requests() == before)
                func tryLaunch() {
                    if mode == "scroll-unknown-card" {
                        context.connectionStatusCard(onLaunch: model.launchActionFromHost).performPrimaryAction()
                    } else {
                        model.launchActionFromHost?()
                    }
                }
                tryLaunch()
                precondition(!model.busy && requests() == before)

                // Losing the monitor observation is not proof of a new process.
                let pidFile = home.appendingPathComponent("native.pid")
                try FileManager.default.removeItem(at: pidFile)
                monitor.refresh()
                precondition(model.backendStatus.requiresTargetRestart && !model.canPerformRunAction("addScroll"))
                waitForLaunchAdmission()
                try "1234".write(to: pidFile, atomically: true, encoding: .ascii)
                tryLaunch() // The launch preflight should rediscover the same process.
                precondition(monitor.targetObservation.processIdentifier == 1234 && model.backendStatus.requiresTargetRestart)
                precondition(!model.busy && requests() == before)

                try FileManager.default.removeItem(at: pidFile)
                try Data().write(to: home.appendingPathComponent("process-exited"))
                monitor.refresh()
                precondition(model.backendStatus.requiresTargetRestart && !model.connected)
                waitForLaunchAdmission()
                tryLaunch()
                wait("new launch receipt alone is not fresh process evidence") {
                    model.live?.phase == .waiting && model.live?.pid == 4321 && !model.busy
                }
                let prior = missingSnapshots
                wait("startup probe still checks presence while locked") { missingSnapshots > prior }
                precondition(!monitor.isRunning && model.backendStatus.requiresTargetRestart && !model.connected)
                model.performRunShortcut("addScroll")
                precondition(!model.busy && requests() == before + ["live_launch"])
                try FileManager.default.moveItem(at: home.appendingPathComponent("candidate.pid"), to: pidFile)
                wait("only the observed fresh owned process can receive acknowledged settings") {
                    model.liveReady && !model.busy && model.localMultiplier(.movementSpeed) == 1.75
                }
                precondition(monitor.targetObservation.processIdentifier == 4321 && model.live?.pid == 4321)
                precondition(!model.backendStatus.requiresTargetRestart && model.canPerformRunAction("addScroll"))
                precondition(!model.infiniteHealthEnabled && model.gameSpeed == 1)
            } else if ["scroll-reused", "scroll-reused-overlap", "scroll-late-launch"].contains(mode) {
                func reconcileOnMainQueue() {
                    var reached = false
                    DispatchQueue.main.async { reached = true }
                    wait("queued Host reconciliation settled") { reached && !model.busy }
                }
                if mode != "scroll-reused-overlap" {
                    wait("the previous scroll must settle before its owner can be checked") {
                        !model.busy && requests() == firstRead
                    }
                }
                if mode == "scroll-late-launch" {
                    precondition(model.liveReady && model.gameSpeed == 0.5)
                } else {
                    if mode == "scroll-reused" {
                        reconcileOnMainQueue()
                        precondition(requests() == firstRead)
                        precondition(model.live == nil && !model.connected && !model.canPerformRunAction("addScroll"))
                        let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
                        precondition(card.primaryActionEnabled)
                        card.performPrimaryAction()
                    } else {
                        wait("manual recheck raced the first read-only receipt") { pressedDuringReceipt }
                    }
                    wait("second read-only recheck settled") {
                        !model.busy && requests().count >= firstRead.count + 1
                    }
                    reconcileOnMainQueue()
                    precondition(requests() == firstRead + ["live_state:readOnly"],
                                 "manual recheck dispatched something other than a read-only observation: \(requests())")
                    precondition(model.live == nil && !model.connected && !model.canPerformRunAction("addScroll")
                                 && model.connectionDetailText.key == "deadcells.status.connectionUnavailable",
                                 "manual recheck must not reconnect to a reused PID")
                    if mode == "scroll-reused-overlap" { print("deadcells_scroll_reused_overlap_read_only_ok") }
                }
            } else if mode == "scroll-replaced" {
                precondition(model.live == nil && !model.connected, "stale live receipt attached to the replacement")
            } else if mode == "clean" {
                precondition(model.liveReady && requests().filter { $0 == "live_add_scroll" }.count == 1)
            }
        }

        if mode == "clean" {
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            let search = context.resolvedWorkbenchSearch(localization: localization)!
            let actions: [(String, DeadCellsCommand)] = [
                ("gearLevel", .liveGearLevel), ("quality", .liveGearQuality),
                ("setModifier", .liveAffix), ("reforge", .liveReforge),
            ]
            func checkGearAvailability(_ action: (String, DeadCellsCommand), reason key: String?) {
                let reason = model.equipmentUnavailableReason(action.1, item: model.selectedLiveEquipment)
                let result = search.search("", localization).first { $0.id == "deadcells.search.\(action.0)" }!
                precondition(reason?.key == key, "wrong gear control availability for \(action.0): \(String(describing: reason))")
                precondition(result.isAvailable == (key == nil) && result.canNavigate)
                precondition(result.unavailableReason == reason.map { localization.string($0) })
            }
            precondition(model.equipment.selectedEquipmentSlot == .primary)
            model.equipment.selectedEquipmentSlot = DeadCellsEquipmentSlot(rawValue: "not-a-slot")
            for action in actions { checkGearAvailability(action, reason: "deadcells.feature.equipment.chooseSlot") }
            model.equipment.selectedEquipmentSlot = .backpack
            for action in actions { checkGearAvailability(action, reason: "deadcells.feature.equipment.emptySlot") }
            let equipped = model.liveEquipment[0]
            let before = requests()
            model.setLiveGearLevel(5, item: equipped)
            model.reforgeLiveEquipment(equipped)
            precondition(!model.busy && requests() == before, "empty backpack retargeted a gear action")

            model.equipment.selectedEquipmentSlot = .amulet
            checkGearAvailability(actions[0], reason: nil)
            checkGearAvailability(actions[1], reason: "deadcells.feature.equipment.amuletQualityUnavailable")
            checkGearAvailability(actions[2], reason: nil)
            checkGearAvailability(actions[3], reason: "deadcells.feature.equipment.amuletReforgeUnavailable")
            model.equipment.selectedEquipmentSlot = .primary
            for action in actions { checkGearAvailability(action, reason: nil) }
            let start = requests().count
            func compatibleChoices() -> [DeadCellsLiveChoice]? {
                model.selectedLiveEquipment.flatMap(model.compatibleLiveAffixes(for:))
            }
            precondition(compatibleChoices()?.map(\.id) == ["FireDamage"])
            precondition(compatibleChoices()?.first?.names?["zh-CN"] == "测试 FireDamage")
            model.performLiveAffix("add", id: "FireDamage", item: equipped)
            wait("first edit should publish fresh choices") {
                !model.busy && compatibleChoices()?.map(\.id) == ["Pierce"]
            }
            let next = model.selectedLiveEquipment!
            precondition(next.affixes.map(\.id) == ["FireDamage"])
            model.performLiveAffix("add", id: "Pierce", item: next)
            wait("second edit should update the same item") {
                !model.busy && model.selectedLiveEquipment?.affixes.map(\.id) == ["FireDamage", "Pierce"]
            }
            precondition(compatibleChoices()?.isEmpty == true)
            precondition(Array(requests().dropFirst(start)) == ["live_affix", "live_affix"])

            try "77".write(to: home.appendingPathComponent("equipment-token"), atomically: true, encoding: .ascii)
            model.refreshFromHost()
            wait("a new item in the same slot should be observed") {
                !model.busy && model.liveEquipment.first?.token == 77
            }
            precondition(compatibleChoices()?.map(\.id) == ["Pierce"])
            let afterSwap = requests()
            model.performLiveAffix("add", id: "Pierce", item: next)
            precondition(!model.busy && requests() == afterSwap, "old modifier callback reached another item")
        }

        if mode == "clean" || mode == "unknown" {
            // Keep the original row's write binding and drive its production drag
            // reducer. The replacement run may be ready by the time pointer-up arrives.
            let dragGeneration = model.editGeneration
            let speedBinding = DeadCellsGameSpeedRow(model: model).sliderValue(generation: dragGeneration)
            let mapping = TrainerSliderMapping.wholeGameSpeed
            let geometry = TrainerSliderGeometry(width: 200, thumbDiameter: 20)
            let pointer = geometry.x(at: 1)
            let current = mapping.position(for: speedBinding.wrappedValue)
            var drag = TrainerSliderDrag()
            let preview = drag.update(startX: geometry.x(at: current), pointerX: pointer,
                                      currentPosition: current, geometry: geometry)
            precondition(drag.isActive && preview == 1, "fixture did not hold a valid drag")
            model.disconnectFromHost()
            if mode == "unknown" {
                wait("an unknown reset must close the target trust gate") {
                    model.backendStatus.requiresTargetRestart && !model.busy
                }
                precondition(model.desiredUnavailableReason?.key == "host.backend.admission.targetRestartRequired")
                let desiredSpeedLog = home.appendingPathComponent("speed-desired-requests.log")
                let desiredBeforeRelease = try? Data(contentsOf: desiredSpeedLog)
                let beforeRelease = requests()
                let disabledSpeed = model.gameSpeed
                let released = drag.finish(pointerX: pointer, geometry: geometry)!
                let nextSpeed = mapping.value(at: mapping.settledPosition(released))
                precondition(nextSpeed != disabledSpeed, "stale write would be an uninformative no-op")
                speedBinding.wrappedValue = nextSpeed
                precondition(model.gameSpeed == disabledSpeed, "stale release changed the read-only speed")
                checkReadOnlyAfterUnknown()
                precondition(requests().dropFirst(beforeRelease.count).allSatisfy { $0 == "live_observe" }
                                 && (try? Data(contentsOf: desiredSpeedLog)) == desiredBeforeRelease,
                             "old speed pointer release issued a mutation against a read-only target")
                print("deadcells_speed_disabled_stale_drag_no_write_ok")
            } else {
                wait("disconnect must settle after a real clear receipt") { !model.liveReady && !model.busy }
                precondition(model.live?.effectsCleared == true)
                let reads = requests()
                launchGeneration += 1
                monitor.refresh()
                precondition(model.live == nil && !model.connected)
                model.refreshFromHost()
                wait("detached refresh should finish without reconnecting") { !model.busy }
                precondition(requests() == reads && !model.liveReady)
                model.connectFromHost(reason: .manual)
                wait("manual reconnect should observe, not reapply, effects") { model.liveReady && !model.busy }
                precondition(model.live?.effectsCleared == true && requests().last == "live_state")

                precondition(model.editGeneration != dragGeneration, "reconnect reused the old edit generation")
                let beforeRelease = requests()
                let desiredSpeedLog = home.appendingPathComponent("speed-desired-requests.log")
                let desiredBeforeRelease = try? Data(contentsOf: desiredSpeedLog)
                let reconnectedSpeed = model.gameSpeed
                let released = drag.finish(pointerX: pointer, geometry: geometry)!
                let nextSpeed = mapping.value(at: mapping.settledPosition(released))
                precondition(nextSpeed != reconnectedSpeed, "stale write would be an uninformative no-op")
                speedBinding.wrappedValue = nextSpeed
                model.refreshFromHost()
                wait("post-release read must finish") { !model.busy && requests().count > beforeRelease.count }
                precondition(requests().dropFirst(beforeRelease.count).allSatisfy { $0.hasPrefix("live_state") }
                                 && (try? Data(contentsOf: desiredSpeedLog)) == desiredBeforeRelease
                                 && model.gameSpeed == reconnectedSpeed,
                             "old speed pointer release wrote into the replacement session")
                print("deadcells_speed_reconnect_stale_drag_no_write_ok")

                // Read the real fixture receipt, then turn on the three live-only controls.
                for (feature, field) in liveToggles {
                    precondition(model.liveTogglePresentation(feature).canActivate)
                    precondition(model.live?.flag(field) == false)
                    model.toggleLiveFeature(feature)
                    precondition(!model.liveTogglePresentation(feature).active, "an unacknowledged toggle looked active")
                    wait("the fixture should acknowledge " + field) {
                        !model.busy && model.live?.flag(field) == true && model.liveTogglePresentation(feature).active
                    }
                }
                precondition(model.live?.hasActiveEffects == true && model.live?.effectsCleared == false)
                model.disableAll()
                wait("Disable All should reset all three live-only toggles and leave the game connected") {
                    !model.busy && model.liveReady && model.live?.effectsCleared == true && liveToggles.allSatisfy { pair in
                        model.live?.flag(pair.1) == false && !model.liveTogglePresentation(pair.0).active
                    }
                }

                model.setInfiniteHealth(true)
                wait("the fixture should acknowledge Life Lock") { !model.busy && model.infiniteHealthEnabled }
                model.setInfiniteHealth(false)
                wait("native jumps alone should not need cleanup") {
                    !model.busy && model.live?.hasActiveEffects == false && model.liveValue("extraJumps") == 2
                }
                model.setLiveValue("extraJumps", value: 5)
                wait("the finite jump override alone should trigger cleanup at termination") {
                    !model.busy && model.liveValue("extraJumps") == 5
                        && model.live?.hasActiveEffects == true && model.live?.effectsCleared == false
                }
            }
        }

        context.beginTermination()
        var terminated = false
        context.prepareForTermination { terminated = true }
        wait("trainer shutdown should finish after the owned worker settles") { terminated }
        let expected: [String]
        switch mode {
        case "scroll-unknown", "scroll-unknown-card":
            expected = ["live_launch", "live_add_scroll", "live_launch", "live_apply_preferences", "live_disable"]
        case "scroll-late-launch":
            expected = ["live_launch", "live_add_scroll", "live_disable"]
        case "unknown", "disconnect-late", "disconnect-unknown", "disconnect-eof", "disconnect-refused":
            expected = ["live_launch", "live_disable"]
        case "clean":
            expected = ["live_launch", "live_complete_collector", "live_add_scroll", "live_affix", "live_affix",
                        "live_disable", "live_set", "live_set", "live_set", "live_disable",
                        "live_set", "live_set", "live_set", "live_disable"]
        default:
            expected = ["live_launch", "live_add_scroll"]
        }
        precondition(actions() == expected, "unexpected game mutations: \(requests())")
        print("deadcells_live_lifecycle_fixture_ok")
    }
}
