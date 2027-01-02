import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// Exercise the mounted native page against the actual Worker on the
/// deterministic game transport. No real game process or save is involved.
@MainActor
enum LiesOfPPackLiveJourney {
    static func run(_ journey: MountedPackParity, signed: TrainerPackContext) throws {
        let fixture = journey.home
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripted-lies-of-p")
        let data = journey.home.appendingPathComponent("Library/Application Support/MacGamingTrainer/lies_of_p")
        let traceURL = data.appendingPathComponent("worker-fixture-trace.txt")
        func trace() -> [String] {
            ((try? String(contentsOf: traceURL, encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init)
        }
        var pid: Int32?
        let monitor = TrainerTargetProcessMonitor(snapshot: {
            .init(isRunning: pid != nil, launchGeneration: 0, processIdentifier: pid)
        })
        let process = BackendProcess(executableURL: fixture.appendingPathComponent("pack/worker/lies_of_p-worker"))
        let session = signed.session.mountedFixtureSession(process: process, ownershipDirectory: data.appendingPathComponent("fixture-ownership"))
        defer { session.stop(suppressTerminationError: true) }
        let context = TrainerPackContext(
            identity: signed.identity, session: session,
            logSink: TrainerLogSink(url: data.appendingPathComponent("fixture-host.log")), targetMonitor: monitor,
            makeModel: { TrainerPackModel(workbench: signed.model.workbench, commands: signed.model.commands, services: $0) })
        journey.require(session.isStarted && session.hasTargetOwnership, "the LoP fixture Worker did not start")
        let model = context.model
        let host = NSHostingView(rootView: TrainerPackView(model: model).frame(width: 1050)
            .environmentObject(journey.localization).trainerTheme(.standard))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1050, height: 1200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }

        func settled(_ message: String, _ condition: () -> Bool) {
            journey.wait("live Lies of P: " + message, layout: host) {
                !session.currentStatus.busy && condition()
            }
        }
        func control(_ id: String) -> WorkbenchState.Control? { model.state?.controls[id] }
        func row(_ id: String) -> GamePackWorkbench.Row {
            guard let row = model.workbench.rows.first(where: { $0.id == id }) else { journey.fail("Missing LoP row " + id) }
            return row
        }
        func count(_ prefix: String) -> Int { trace().filter { $0.hasPrefix(prefix) }.count }
        func metric(_ id: String) -> GamePackWorkbench.Metric {
            for section in model.workbench.sections {
                for group in section.groups {
                    if case .metrics(let metrics, _) = group,
                       let metric = metrics.first(where: { $0.id == id }) { return metric }
                }
            }
            journey.fail("Missing LoP metric " + id)
        }
        let speed = row("gameSpeed")
        let ergo = metric("ergo")

        settled("detached and neutral") { control("gameSpeed")?.value?.number == 1 && !model.connected }
        // A local entry cannot change a balance before a character is known.
        journey.require(model.reading("ergo") == nil && control("ergo") != nil,
                        "a detached balance was presented as an observed value")
        model.set(ergo, to: 123_456_789, generation: model.controlGeneration(ergo.id))
        model.disableAll()
        settled("disable all leaves the unobserved balance alone") {
            model.reading("ergo") == nil && count("ergo:") == 0
        }
        var speedReceipts = [Bool]()
        func increaseSpeed() {
            model.performShortcut("increaseGameSpeed", play: { _ in }, receipt: { speedReceipts.append($0) })
        }
        increaseSpeed()
        settled("offline step persists 110% but does not authorize a held repeat") {
            control("gameSpeed")?.value?.number == 1.1 && speedReceipts == [false]
        }
        model.set(speed, to: 1.75, generation: model.controlGeneration(speed.id))
        settled("detached 175% is only a preference") {
            control("gameSpeed")?.value?.number == 1.75 && model.state?.settings?["speed"]?.number == 1.75 &&
                control("gameSpeed")?.readback?.kind == .setting && control("gameSpeed")?.readback?.value == nil
        }
        journey.require(count("apply:") == 0 && count("ergo:") == 0, "detached edit had a native write")
        model.launchActionFromHost?()
        journey.wait("scripted launch") { trace().contains("launch") }
        pid = 42
        monitor.refresh()
        settled("scripted game found") { model.connectionMode == .attachable || model.connected }
        if !model.connected { model.connectFromHost(reason: .manual) }
        settled("attached menu or ready character") { model.connected }
        if model.reading("humanity") == nil { model.refreshFromHost() }
        settled("new character keeps preference but runs at actual 100%") {
            model.reading("humanity")?.number == 119 && model.state?.settings?["speed"]?.number == 1.75 &&
                control("gameSpeed")?.value?.number == 1 && control("gameSpeed")?.readback?.value?.number == 1
        }
        let originalGeneration = model.controlGeneration(ergo.id)
        let originalPlayer = model.binding(ergo.id)
        journey.require(model.reading(ergo)?.number == 4321 && count("ergo:") == 0 && !originalPlayer.isEmpty,
                        "a detached balance was carried into a character")
        model.expandedSections.insert("values")
        let balance = journey.localization.string(ergo.title)
        journey.type("123456789", in: balance, root: host, showing: "4321")
        settled("nine-digit balance confirmed for this character") {
            model.reading(ergo)?.number == 123_456_789 && count("ergo:") == 1 &&
                journey.field(balance, in: host, showing: "123456789") != nil
        }
        journey.require(trace().contains { $0.hasPrefix("ergo:") && $0.hasSuffix(":123456789") },
                        "the balance editor changed the requested amount")
        let healthField = journey.localization.string("host.control.health") + ".current"
        journey.type("55", in: healthField, root: host, showing: "20")
        settled("current health confirmed for this character") {
            model.reading("health")?.number == 55 && count("metric:") == 1 &&
                journey.field(healthField, in: host, showing: "55") != nil
        }
        let maximumField = journey.localization.string("host.control.health") + ".maximum"
        journey.type("40", in: maximumField, root: host, showing: "100")
        settled("a lower maximum takes the current health with it") {
            model.reading("maxHealth")?.number == 40 && model.reading("health")?.number == 40 && count("metric:") == 2 &&
                journey.field(maximumField, in: host, showing: "40") != nil
        }
        let vigor = journey.localization.string("liesOfP.stat.vigor")
        journey.type("20", in: vigor, root: host, showing: "12")
        settled("an attribute moves the level with it") {
            model.reading("vigor")?.number == 20 && model.reading("level")?.number == 18 && count("metric:") == 3
        }
        // A gear/buff-boosted attribute above 100 stays editable up to its reported ceiling.
        let vitality = journey.localization.string("liesOfP.stat.vitality")
        journey.type("103", in: vitality, root: host, showing: "11")
        settled("gear-boosted attribute above 100 accepted within reported ceiling") {
            model.reading("vitality")?.number == 103 && count("metric:") == 4
        }
        // Level renders the derived next-level Ergo cost as a detail with complete hover help in both languages.
        for language in TrainerPresentationLanguage.allCases {
            journey.changeLanguage(language)
            let expectedDetail = journey.localization.string("liesOfP.metric.level.next", arguments: ["500"])
            journey.wait("Level card exposes next-level Ergo detail in \(language)", layout: host) {
                nativeAccessibilityControls(host).contains {
                    $0.role == "AXStaticText" && $0.text == expectedDetail && $0.help == expectedDetail
                }
            }
        }
        journey.changeLanguage(.en)
        model.expandedSections.remove("values")
        let before = count("apply:")
        model.set(speed, to: 1.75, generation: model.controlGeneration(speed.id))
        settled("explicit 175% from observed 100% is applied") {
            control("gameSpeed")?.value?.number == 1.75 && control("gameSpeed")?.readback?.value?.number == 1.75
        }
        journey.require(count("apply:") == before + 1, "explicit preference was swallowed or retried")

        try Data().write(to: data.appendingPathComponent("next-scene"))
        model.refreshFromHost()
        settled("new scene releases prior speed") {
            model.state?.settings?["speed"]?.number == 1.75 && control("gameSpeed")?.value?.number == 1 &&
                control("gameSpeed")?.readback?.value?.number == 1 && count("scene-speed-reset:") == 1
        }
        journey.require(count("apply:") == before + 1 && model.binding(ergo.id) != originalPlayer &&
                        model.reading(ergo)?.number == 4321, "scene change did not retire the previous owner")
        model.set(ergo, to: 0, generation: originalGeneration)
        increaseSpeed()
        settled("shortcut starts at actual 100%, not stale 175%") {
            control("gameSpeed")?.value?.number == 1.1 &&
                control("gameSpeed")?.readback?.value?.number == Double(Float(1.1)) &&
                model.percentage(speed)?.text == "110" && model.percentage(speed)?.isEditable == true
        }
        journey.require(count("apply:") == before + 2 && count("ergo:") == 1 && speedReceipts == [false, true],
                        "stale balance edit escaped or first speed receipt was not effective")
        increaseSpeed()
        settled("the second shortcut increments from 110% exactly to 120%") {
            control("gameSpeed")?.value?.number == 1.2 &&
                control("gameSpeed")?.readback?.value?.number == Double(Float(1.2)) &&
                model.percentage(speed)?.text == "120" && model.percentage(speed)?.isEditable == true
        }
        journey.require(count("apply:") == before + 3 && speedReceipts == [false, true, true],
                        "second speed step was not confirmed exactly once")

        // The wheel is one ordinary inventory selection. Bind each draft to
        // the capture, even if a second read finds the same stack and count.
        let item = row("setSelectedItemCount"), amount = item.inputs[0]
        let itemButton = "trainer.action." + item.id
        let itemField = "trainer.input." + amount.id
        model.performShortcut("querySelectedItem", play: { _ in })
        settled("read shortcut captures wheel without changing it") {
            count("selected-query:") == 1 && model.value(of: amount, in: item)?.number == 4 &&
                control("querySelectedItem")?.subject?.id == "item18" && model.canEdit(amount, in: item) &&
                journey.control(itemButton, in: host)?.enabled == false
        }
        let capture = model.binding(item.id)
        journey.type("7", in: itemField, root: host)
        settled("inventory edit only stages the new number") {
            journey.control(itemButton, in: host)?.enabled == true && model.value(of: amount, in: item)?.number == 7
        }
        journey.press("trainer.action.querySelectedItem", in: host)
        settled("same-stack recapture drops the old draft") {
            count("selected-query:") == 2 && model.binding(item.id) != capture &&
                model.value(of: amount, in: item)?.number == 4 && journey.control(itemButton, in: host)?.enabled == false
        }
        journey.require(count("selected-set:") == 0, "reading or editing changed the selected stack")
        journey.type("12", in: itemField, root: host)
        journey.press(itemButton, in: host)
        settled("single inventory commit consumes only the fresh capture") {
            control(amount.id)?.value?.number == 12 && model.binding(item.id).isEmpty &&
                journey.control(itemButton, in: host)?.enabled == false
        }
        let itemWrites = trace().filter { $0.hasPrefix("selected-set:") }
        journey.require(itemWrites.count == 1 && itemWrites[0].hasSuffix(":12") && count("wheel-grant:") == 0,
                        "inventory was applied twice, targeted the old count or used a special grant")

        let preview = row("queryHumanity"), confirm = row("increaseHumanity")
        let input = preview.inputs[0]
        let inputID = "trainer.input." + input.id
        let previewID = "trainer.action." + preview.id
        func frozen(_ amount: Int) -> Bool {
            control(input.id)?.inputEnabled == false &&
                model.binding(confirm.id)["amount"]?.number == Double(amount)
        }
        settled("default +1 is an enabled preview without typing") {
            model.value(of: input, in: preview)?.number == 1 &&
                journey.control(previewID, in: host)?.enabled == true
        }
        journey.press(previewID, in: host)
        settled("exact +1 preview") {
            frozen(1) && model.actionIntent(preview).latched &&
                journey.control(previewID, in: host)?.enabled == true
        }
        journey.require(count("humanity-query:") == 1 && count("humanity-increase:") == 0 &&
                        !model.canEdit(input, in: preview), "preview wrote or allowed changing the bound amount")

        journey.press(previewID, in: host)
        settled("edit releases +1 authority and keeps value editable") {
            model.canEdit(input, in: preview) && model.binding(confirm.id).isEmpty &&
                !model.actionIntent(preview).latched
        }
        journey.require(count("humanity-query:") == 1 && count("humanity-increase:") == 0,
                        "Edit Amount incorrectly issued a native command")
        journey.type("2", in: inputID, root: host)
        settled("native editor now selects +2") { model.value(of: input, in: preview)?.number == 2 }
        journey.press(previewID, in: host)
        settled("exact independent +2 preview") { frozen(2) }
        journey.press("trainer.action." + confirm.id, in: host)
        journey.wait("native confirmation question") { model.actionQuestion?.row.id == confirm.id }
        journey.require(count("humanity-increase:") == 0, "confirmation was bypassed")
        journey.answer("liesOfP.feature.acquisition.confirmIncrease", on: window)
        settled("only the +2 plan was confirmed") {
            model.reading("humanity")?.number == 121 && model.binding(confirm.id).isEmpty
        }
        let writes = trace().filter { $0.hasPrefix("humanity-increase:") }
        journey.require(count("humanity-query:") == 2 && writes.count == 1 && writes[0].hasSuffix(":2"),
                        "wrong or repeated native Humanity mutation")
    }
}
