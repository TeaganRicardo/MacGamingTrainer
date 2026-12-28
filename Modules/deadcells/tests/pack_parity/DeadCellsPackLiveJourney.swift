import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// Keep the actual Core ownership/queue/session boundary in the game-free
/// mount. The fixture's process monitor is explicit; all game observations
/// and native actions run through the actual Dead Cells Swift controller.
@MainActor
enum DeadCellsPackLiveJourney {
    static func run(home: URL, signed: TrainerGameContext<TrainerPackGame>, localization: TrainerLocalizationStore) throws {
        let fixture = home.appendingPathComponent("DeadCellsPackFixtures/live-peer", isDirectory: true)
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.appendingPathComponent("config.json"))) as! [String: Any]
        let target = fixture.appendingPathComponent("target.json")
        func install(_ fields: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: fields).write(to: target, options: .atomic)
        }
        try install(["running": false])
        let monitor = TrainerTargetProcessMonitor(snapshot: {
            let raw = try! JSONSerialization.jsonObject(with: Data(contentsOf: target)) as! [String: Any]
            let running = raw["running"] as! Bool
            let pid = (raw["pid"] as? Int).map(Int32.init) ?? 1234
            return .init(isRunning: running, launchGeneration: 0, processIdentifier: running ? pid : nil)
        })
        let process = BackendProcess(executableURL: URL(fileURLWithPath: config["python"] as! String),
                                     argumentsPrefix: ["-I", "-S", "-u", config["script"] as! String])
        let session = signed.session.mountedFixtureSession(process: process, ownershipDirectory: fixture)
        defer { session.stop(suppressTerminationError: true) }
        let context = TrainerGameContext<TrainerPackGame>(
            identity: signed.identity, session: session,
            logSink: TrainerLogSink(url: fixture.appendingPathComponent("host.log")),
            targetMonitor: monitor,
            makeModel: { TrainerPackModel(workbench: signed.model.workbench, commands: signed.model.commands,
                                          services: $0, defaults: InMemoryDefaults()) }
        )
        precondition(session.isStarted && session.hasTargetOwnership, "Dead Cells fixture pack session did not start")
        let model = context.model
        model.expandedSections.insert("values")
        localization.language = .en
        let host = NSHostingView(rootView: TrainerPackView(model: model).frame(width: 1050)
            .environmentObject(localization).trainerTheme(.standard))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1050, height: 1200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        func field(_ root: NSView, _ id: String) -> NSTextField? {
            if let text = root as? NSTextField, text.accessibilityIdentifier() == id { return text }
            return root.subviews.lazy.compactMap { field($0, id) }.first
        }
        let healthField = localization.string("deadcells.vital.health") + ".current"
        let cellsField = localization.string("deadcells.metric.cells")
        let goldField = localization.string("deadcells.metric.gold")
        let malaiseField = localization.string("deadcells.metric.malaise")
        let ammoField = "trainer.metric.ammo"
        func shows(_ id: String, _ value: String) -> Bool {
            field(host, id)?.stringValue == value
        }
        func blank(_ id: String) -> Bool {
            field(host, id).map { $0.stringValue.isEmpty && $0.placeholderString == "—" } == true
        }
        func wait(_ message: String, _ ready: () -> Bool) {
            let end = Date().addingTimeInterval(12)
            repeat {
                host.layoutSubtreeIfNeeded()
                if ready() { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            } while Date() < end
            preconditionFailure("Dead Cells actual mounted live boundary: " + message)
        }
        func ledger() -> [[String: Any]] {
            ((try? String(contentsOf: fixture.appendingPathComponent("requests.jsonl"), encoding: .utf8)) ?? "")
                .split(separator: "\n").map {
                    try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
                }
        }
        func commands(_ command: String) -> [[String: Any]] { ledger().filter { $0["command"] as? String == command } }
        func operations(_ operation: Int) -> Int {
            ledger().flatMap { $0["calls"] as! [[String: Any]] }.filter { $0["operation"] as? Int == operation }.count
        }
        func number(_ id: String) -> Double? { model.state?.controls[id]?.value?.number }
        func owner(_ id: String) -> Double? { model.state?.controls[id]?.binding?["runId"]?.number }
        let health = model.workbench.toggles.first { $0.id == "infiniteHealth" }!
        let gold = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case let .metrics(metrics, _, _) = group { return metrics }; return []
        }.first { $0.id == "gold" }!

        wait("actual offline report") { model.state != nil && !session.currentStatus.busy }
        precondition(!model.connected && number("gold") == nil)
        let desiredBefore = commands("pack_set_desired").count
        model.toggle(health, generation: model.controlGeneration(health.id))
        wait("durable preference is acknowledged without native mutation") {
            !session.currentStatus.busy && model.state?.settings?["infiniteHealth"] == .bool(true)
                && commands("pack_set_desired").count == desiredBefore + 1
        }
        precondition(operations(142) == 0)

        // The real Worker launch opens Steam and returns without observing or
        // attaching. Exercise the Host's bounded process-discovery path, not
        // the retired synthetic launch reply that already claimed a native PID.
        func card() -> TrainerConnectionStatusCard {
            context.connectionStatusCard(onLaunch: model.launchActionFromHost)
        }
        precondition(card().primaryActionEnabled && card().primaryActionTitleKey == "host.launchGame")
        card().performPrimaryAction()
        wait("the actual independent launch receipt") {
            !session.currentStatus.busy && context.services.launch.isPending
                && !context.services.launch.isSending && commands("pack_launch").count == 1
        }
        precondition(!model.connected && !monitor.isRunning && number("gold") == nil
                     && !card().primaryActionEnabled && commands("pack_connect").isEmpty)
        let launchCalls = commands("pack_launch").last!["calls"] as! [[String: Any]]
        precondition(launchCalls.map { $0["call"] as! String } == ["launch"])
        card().performPrimaryAction()
        model.launchActionFromHost?()
        precondition(commands("pack_launch").count == 1 && !session.currentStatus.busy)

        try install(["running": true, "waiting": true, "run": 12])
        // Deliberately do not refresh the process monitor here: the pending
        // launch's bounded local discovery must observe the bare process.
        wait("launch discovery retires pending Launch and enables explicit Connect") {
            monitor.isRunning && !context.services.launch.isPending && !session.currentStatus.busy
                && card().primaryActionEnabled && card().primaryActionTitleKey == "host.connectGame"
        }
        precondition(!model.connected && commands("pack_connect").isEmpty && operations(142) == 0)
        card().performPrimaryAction()
        wait("actual title/profile wait receipt") {
            !session.currentStatus.busy && model.state?.waiting == true && !model.connected
        }
        precondition(operations(142) == 0 && number("gold") == nil)

        // On the title screen the Worker can learn that this process will not answer again.
        // Then only a restart of the game helps: the page stops asking and keeps saying why.
        func signalIsNotAnswered(_ message: String) {
            let asked = ledger().count
            model.lifecycle!.onEvent!(.runtimeReady)
            model.hostDidBecomeActive()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            precondition(ledger().count == asked && !session.currentStatus.busy, message)
        }
        func issues() -> [String] { model.hostCurrentIssues.map(\.id) }
        try install(["running": true, "waiting": true, "run": 12, "refusal":
            ["code": "restart_required", "presentation": "host.backend.error.sessionRestartRequired"]])
        model.refreshFromHost()
        wait("a definite refusal replaces the waiting status") {
            !session.currentStatus.busy && model.state?.waiting != true && issues() == ["runtime"]
        }
        precondition(!model.connected && session.currentStatus.requiresTargetRestart
                     && session.currentStatus.unresolvedOutcome == nil
                     && model.hostCurrentIssues[0].text.key == "host.backend.error.sessionRestartRequired")
        signalIsNotAnswered("a refused process was asked again")
        let ammo = model.workbench.toggles.first { $0.id == "infiniteAmmo" }!
        for wanted in [true, false] {
            model.toggle(ammo, generation: model.controlGeneration(ammo.id))
            wait("an offline setting is saved beside the refusal") {
                !session.currentStatus.busy && model.state?.settings?["infiniteAmmo"] == .bool(wanted)
            }
            precondition(issues() == ["runtime"], "an offline edit hid why the game must restart")
        }
        model.refreshFromHost()
        wait("a manual refresh") { !session.currentStatus.busy }
        precondition(issues() == ["runtime"] && model.state?.waiting != true)
        try install(["running": false])
        monitor.refresh()
        wait("the refusal ends with its process") { !session.currentStatus.busy && issues().isEmpty }
        // The synthetic process monitor has no launch notification. Distinct
        // PIDs are its evidence of a replacement lifetime; keep this PID
        // throughout the following same-process run changes.
        try install(["running": true, "pid": 2345, "waiting": true, "run": 12])
        monitor.refresh()
        wait("the next verified process releases the prior route refusal") {
            monitor.targetObservation.processIdentifier == 2345 && !session.currentStatus.busy
                && !session.currentStatus.requiresTargetRestart
        }
        model.connectFromHost(reason: .manual)
        wait("the next process waits for a run") { !session.currentStatus.busy && model.state?.waiting == true }

        try install(["running": true, "pid": 2345, "run": 12, "refusePreferences": true])
        model.connectFromHost(reason: .manual)
        wait("definite preference refusal still installs the confirmed owned run") {
            !session.currentStatus.busy && model.connected && model.state?.waiting == true
                && number("gold") == 606 && owner("gold") == 12 && operations(142) == 1
        }
        precondition(model.state?.controls["infiniteHealth"]?.active == false
                     && model.state?.settings?["infiniteHealth"] == .bool(true))
        let reads = commands("pack_status").count
        model.refreshFromHost()
        wait("read-only refresh reaches the actual Direct observation") {
            !session.currentStatus.busy && commands("pack_status").count > reads
        }
        precondition(operations(142) == 1)
        let calls = commands("pack_status").last!["calls"] as! [[String: Any]]
        precondition(calls.map { $0["call"] as! String } == ["observe"])
        wait("real native health/cells/gold/ammo readback") {
            shows(healthField, "100") && shows(cellsField, "42") && shows(goldField, "606")
                && shows(ammoField, "7") && number("malaise") == 12.5
        }
        let sameRun = model.controlGeneration(gold.id)
        try install(["running": true, "pid": 2345, "run": 12, "refusePreferences": true,
                     "readings": ["life": 95, "cells": 46, "money": 0],
                     "omitInfection": true, "ammo": NSNull()])
        model.refreshFromHost()
        wait("same-run actual zero and omitted optional native rows") {
            !session.currentStatus.busy && shows(healthField, "95") && shows(cellsField, "46") && shows(goldField, "0")
                && blank(ammoField) && blank(malaiseField) && number("ammo") == nil && number("malaise") == nil
        }
        precondition(model.controlGeneration(gold.id) == sameRun && operations(142) == 1 && operations(1) == 0)
        try install(["running": true, "pid": 2345, "run": 12, "refusePreferences": true,
                     "readings": ["life": 100, "cells": 42, "money": 606], "ammo": [7, 12]])
        model.refreshFromHost()
        wait("restored current readback, still no native mutation") {
            !session.currentStatus.busy && shows(healthField, "100") && shows(goldField, "606") && shows(ammoField, "7")
        }
        precondition(operations(142) == 1 && operations(1) == 0)
        try install(["running": true, "pid": 2345, "run": 12, "refusePreferences": true])
        model.set(gold, to: 607, generation: model.controlGeneration(gold.id))
        wait("current owned edit still works while preferences await explicit retry") {
            !session.currentStatus.busy && number("gold") == 607 && model.state?.waiting == true && operations(1) == 1
        }

        // Hold a real old-run receipt after the Swift controller has consumed
        // native bytes. A queued edit still carries the earlier owner's
        // generation; it must never mutate the replacement run.
        let old = model.controlGeneration(gold.id)
        try Data().write(to: fixture.appendingPathComponent("hold-read"))
        model.refreshFromHost()
        wait("actual old-run Worker read held") {
            FileManager.default.fileExists(atPath: fixture.appendingPathComponent("held-read").path)
                && session.currentStatus.busy
        }
        model.set(gold, to: 608, generation: old)
        try install(["running": true, "pid": 2345, "run": 13, "refusePreferences": true])
        try Data().write(to: fixture.appendingPathComponent("release-read"))
        wait("replacement run rejects stale native ownership") {
            !session.currentStatus.busy && number("gold") == 607 && owner("gold") == 13
                && model.controlGeneration(gold.id) != old
        }
        guard commands("pack_action").allSatisfy({ row in
            (row["money"] as? Int) != 608
        }) else { preconditionFailure("A stale edit altered the replacement run") }
        let beforeStaleCallback = commands("pack_action").count
        model.set(gold, to: 610, generation: old)
        precondition(commands("pack_action").count == beforeStaleCallback && !session.currentStatus.busy)
        model.set(gold, to: 609, generation: model.controlGeneration(gold.id))
        wait("the replacement owns its own exact edit") {
            !session.currentStatus.busy && number("gold") == 609 && owner("gold") == 13
        }

        try install(["running": true, "pid": 2345, "run": 13])
        model.connectFromHost(reason: .manual)
        wait("explicit retry applies preferences exactly once to the actual current run") {
            !session.currentStatus.busy && model.connected && model.state?.waiting != true
                && model.state?.controls["infiniteHealth"]?.active == true && operations(142) == 2
        }
        // Edit the second occupied slot through the real Core/Worker path. Same-token
        // receipts preserve the picked item but consume only the actual edit drafts.
        let equipment = model.workbench.editors.first { $0.id == "equipmentEditor" }!
        let gearLevel = equipment.rows.first { $0.id == "gearLevel" }!
        let quality = equipment.rows.first { $0.id == "quality" }!
        let slot = equipment.inputs.first { $0.id == "equippedSlot" }!
        let level = equipment.inputs.first { $0.id == "gearLevelInput" }!
        let grade = equipment.inputs.first { $0.id == "gearQualityInput" }!
        func selectSkill() {
            model.choose("skill1", for: slot, in: gearLevel, generation: model.inputGeneration(slot, in: gearLevel))
        }
        func selectedSkill() -> Bool { model.value(of: slot, in: gearLevel) == .string("skill1") }
        selectSkill()
        wait("picker selected the second equipped item") { selectedSkill() && shows("trainer.input.gearLevelInput", "3") }
        model.type("9", for: level, in: gearLevel, generation: model.inputGeneration(level, in: gearLevel))
        model.perform(gearLevel, intent: model.actionIntent(gearLevel), generation: model.controlGeneration(gearLevel.id), keepingInputs: true)
        wait("same-token level edit acknowledged with its item still selected") {
            !session.currentStatus.busy && operations(123) == 1 && selectedSkill()
                && model.resolvedInput(level, in: gearLevel)?.value?.number == 9 && shows("trainer.input.gearLevelInput", "9")
        }
        precondition(model.drafts[level.id] == nil)
        model.choose("2", for: grade, in: quality, generation: model.inputGeneration(grade, in: quality))
        model.perform(quality, intent: model.actionIntent(quality), generation: model.controlGeneration(quality.id), keepingInputs: true)
        wait("same-token quality edit acknowledged with its item still selected") {
            !session.currentStatus.busy && operations(139) == 1 && selectedSkill()
                && model.resolvedInput(grade, in: quality)?.value == .string("2")
                && model.value(of: grade, in: quality) == .string("2")
        }
        precondition(model.drafts[grade.id] == nil)
        try install(["running": true, "pid": 2345, "run": 13,
                     "equipmentReadings": ["skill1": ["level": 7, "affixes": ["Fire", "QualityUp"]]]])
        model.refreshFromHost()
        wait("fresh same-token equipment readings replace the submitted drafts") {
            !session.currentStatus.busy && selectedSkill() && shows("trainer.input.gearLevelInput", "7")
                && model.value(of: grade, in: quality) == .string("1")
        }
        let oldGear = model.controlGeneration(gearLevel.id)
        let oldSlot = model.inputGeneration(slot, in: gearLevel)
        let oldLevel = model.inputGeneration(level, in: gearLevel)
        model.type("10", for: level, in: gearLevel, generation: oldLevel)
        let oldGearIntent = model.actionIntent(gearLevel)
        try install(["running": true, "pid": 2345, "run": 13,
                     "equipmentReadings": ["skill1": ["token": 15, "level": 8]]])
        model.refreshFromHost()
        wait("a replacement item retires its old selection and edit") {
            !session.currentStatus.busy && model.controlGeneration(gearLevel.id) != oldGear
                && model.value(of: slot, in: gearLevel) == .string("weapon1")
                && shows("trainer.input.gearLevelInput", "2")
        }
        model.choose("skill1", for: slot, in: gearLevel, generation: oldSlot)
        model.type("10", for: level, in: gearLevel, generation: oldLevel)
        model.perform(gearLevel, intent: oldGearIntent, generation: oldGear, keepingInputs: true)
        precondition(!selectedSkill() && model.drafts[level.id] == nil && operations(123) == 1)
        selectSkill()
        wait("the replacement requires a fresh pick") { selectedSkill() && shows("trainer.input.gearLevelInput", "8") }
        try install(["running": true, "pid": 2345, "run": 13])

        // A different real worker-reported PID must retire a held report
        // and show only the replacement process's actual readbacks.
        let heldRead = fixture.appendingPathComponent("held-read")
        try FileManager.default.removeItem(at: heldRead)
        try Data().write(to: fixture.appendingPathComponent("hold-read"))
        model.refreshFromHost()
        wait("a process-scoped receipt held before replacement") {
            FileManager.default.fileExists(atPath: heldRead.path) && session.currentStatus.busy
        }
        try install(["running": true, "pid": 4321, "run": 1,
                     "readings": ["life": 60, "maxLife": 100, "cells": 7, "money": 30, "lifeLock": false],
                     "omitInfection": true, "ammo": NSNull()])
        monitor.refresh()
        precondition(!model.connected && number("gold") == nil)
        try Data().write(to: fixture.appendingPathComponent("release-read"))
        wait("earlier process receipt cannot restore its old values") {
            !session.currentStatus.busy && number("gold") != 609
        }
        model.refreshFromHost()
        wait("actual replacement process readback and no fabricated applied lock") {
            !session.currentStatus.busy && model.state?.controls["gold"]?.binding?["pid"]?.number == 4321
                && owner("gold") == 1 && shows(healthField, "60") && shows(cellsField, "7")
                && shows(goldField, "30") && blank(ammoField) && blank(malaiseField)
                && model.state?.controls["infiniteHealth"]?.active == false
        }
        precondition(operations(142) == 2)
        // The fake Direct snapshot seeded the new process only. Subsequent
        // real mutations, including disconnect, must own its state.
        try install(["running": true, "pid": 4321, "run": 1, "omitInfection": true, "ammo": NSNull()])
        model.connectFromHost(reason: .manual)
        wait("explicit attachment after the passive replacement applies the saved preference") {
            !session.currentStatus.busy && model.state?.controls["infiniteHealth"]?.active == true && operations(142) == 3
        }
        let previousGoldOwner = model.controlGeneration(gold.id)
        let speed = model.workbench.speed!
        let previousSpeedOwner = model.controlGeneration(speed.id)
        model.disconnectFromHost()
        wait("actual native disable and detached receipt preserve acknowledged durable intent") {
            !session.currentStatus.busy && !model.connected && number("gold") == nil
                && model.state?.settings?["infiniteHealth"] == .bool(true)
        }
        let reconnects = commands("pack_connect").count
        monitor.refresh()
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        precondition(commands("pack_connect").count == reconnects && !model.connected)

        // A terminal contradictory preference receipt retains the original
        // uncertainty, but a fresh read can establish the same process's run.
        // Never replay the preference mutation or authorize an old callback.
        try install(["running": true, "pid": 5432, "run": 2, "unknownPreferences": true,
                     "readings": ["lifeLock": false]])
        monitor.refresh()
        wait("replacement target admission settles") { !session.currentStatus.busy }
        model.connectFromHost(reason: .manual)
        wait("actual terminal uncertainty and a fresh owned observation") {
            !session.currentStatus.busy && !session.currentStatus.requiresTargetRestart
                && session.currentStatus.unresolvedOutcome != nil && operations(142) == 4
                && model.connected && owner("gold") == 2
        }
        precondition(model.state?.settings?["infiniteHealth"] == .bool(true)
                     && model.state?.controls["infiniteHealth"]?.active == false)
        let observedConnect = commands("pack_connect").count, deniedActions = commands("pack_action").count
        let deniedDesired = commands("pack_set_desired").count
        model.set(gold, to: 999, generation: previousGoldOwner)
        var acceptedSpeed: Bool?
        model.set(speed, to: 1.5, generation: previousSpeedOwner, completion: { acceptedSpeed = $0 })
        precondition(acceptedSpeed == false && !session.currentStatus.busy)
        let unknownReads = commands("pack_status").count
        model.refreshFromHost()
        wait("manual refresh remains read-only after terminal uncertainty") {
            !session.currentStatus.busy && commands("pack_status").count == unknownReads + 1
        }
        precondition(!session.currentStatus.requiresTargetRestart && session.currentStatus.unresolvedOutcome != nil
                     && model.connected && owner("gold") == 2
                     && operations(142) == 4 && commands("pack_connect").count == observedConnect
                     && commands("pack_action").count == deniedActions && commands("pack_set_desired").count == deniedDesired)
        model.set(gold, to: 999, generation: model.controlGeneration(gold.id))
        wait("independent current run edit remains available") {
            !session.currentStatus.busy && number("gold") == 999 && owner("gold") == 2
                && commands("pack_action").count == deniedActions + 1
        }
        precondition(operations(142) == 4 && session.currentStatus.unresolvedOutcome != nil)

        // The same wait can end with an unknown outcome. Core alone says so and fences the process.
        try install(["running": true, "waiting": true, "pid": 6543, "run": 3])
        monitor.refresh()
        wait("another replacement is admitted") { !session.currentStatus.busy && !session.currentStatus.requiresTargetRestart }
        model.connectFromHost(reason: .manual)
        wait("the replacement waits on its title screen") { !session.currentStatus.busy && model.state?.waiting == true }
        try install(["running": true, "waiting": true, "pid": 6543, "run": 3, "refusal":
            ["code": "outcome_unknown", "presentation": "host.backend.error.targetOutcomeUnknown"]])
        // Exercise the actual mutating Connect route, not a pure read
        // whose missing result cannot constitute another unknown write.
        let attemptsBeforeUnknown = commands("pack_connect").count
        let readsBeforeUnknown = commands("pack_status").count
        model.connectFromHost(reason: .manual)
        // The one scheduled passive reconciliation must settle before we
        // prove that subsequent readiness/activation events send nothing.
        wait("the unknown connection outcome retires the wait and reconciles locally") {
            !session.currentStatus.busy && session.currentStatus.requiresTargetRestart && model.state?.waiting != true
                && commands("pack_connect").count == attemptsBeforeUnknown + 1
                && commands("pack_status").count == readsBeforeUnknown + 1
        }
        let reconciledCalls = commands("pack_status").last!["calls"] as! [[String: Any]]
        precondition(reconciledCalls.isEmpty, "A physically unavailable native route was observed again")
        precondition(!model.connected && issues().isEmpty
                     && context.feedback.currentIssues.contains { $0.id == "target-restart" })
        signalIsNotAnswered("a process with an unknown outcome was asked again")
        print("deadcells_pack_native_live_owner_receipts_ok")
    }
}
