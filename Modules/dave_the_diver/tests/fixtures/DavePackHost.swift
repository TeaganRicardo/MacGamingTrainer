import AppKit
import Foundation
import SwiftUI
import TrainerCore

// A receipt projection fixture deliberately withholds a numeric reading while
// retaining the real native fixture's owner. It also supplies a changed-owner
// report without ever asking the Worker to execute against that fake binding.
extension BackendReply {
    func fixtureMetricReport(_ change: (inout [String: [String: Any]]) -> Void) -> BackendReply {
        var result = self.result!
        var workbench = result[WorkbenchState.payloadKey] as! [String: Any]
        var controls = workbench["controls"] as! [String: [String: Any]]
        change(&controls)
        workbench["controls"] = controls
        result[WorkbenchState.payloadKey] = workbench
        var next = BackendReply(requestID: UUID().uuidString, command: command,
                                hostProtocolVersion: hostProtocolVersion, moduleProtocolVersion: moduleProtocolVersion,
                                gameID: gameID, operation: operation, announceSuccess: false, success: true,
                                projectedResult: result, projectedState: nil, deferredBody: nil, failure: nil,
                                targetScope: targetScope, hello: nil, save: nil, managementPayload: nil)
        next.targetAccepted = targetAccepted
        next.admittedObservation = admittedObservation
        return next
    }
}

@MainActor private func waitForPack(_ text: String, _ predicate: () -> Bool) {
    if let path = ProcessInfo.processInfo.environment["MGT_FIXTURE_PHASE_FILE"] {
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    let limit = Date().addingTimeInterval(15)
    while !predicate() {
        precondition(Date() < limit, text)
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
}

private func requestCount(_ log: URL, _ command: String, sink: TrainerLogSink) throws -> Int {
    // Receipt delivery and file-backed diagnostics use different queues.
    // Flush this fixture's real sink before observing dispatched requests.
    sink.flush()
    return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").filter {
        $0.contains(" HOST request " + command + " ·")
    }.count
}

/// Test-side lookup of declarations and receipts through the actual Core model.
/// Native steps remain the independent observation of mutations, never a mocked report.
@MainActor private struct DavePackProbe {
    typealias Row = GamePackWorkbench.Row
    typealias Metric = GamePackWorkbench.Metric
    typealias Item = GamePackWorkbench.ResourceCatalog.Item
    enum Field: String, CaseIterable {
        case oxygenLevel, oxygenCapacity, rounds, magazine, drones, traps, swimSpeed, depthBonus, hitGrace
        case breathTime, gameSpeed, carryCapacity, gold, bei, chefFlame, followers, wasabi, stamina
        case lootPrice, cargoPrice, research, trust, serving, likes, charm, tips, otherSales, battery, damageMultiplier, itemCount
    }
    enum Gain: String { case moneyMultiplier, itemMultiplier }
    let context: TrainerPackContext
    var actual: TrainerPackModel { context.model }
    var ready: Bool { actual.transportActionsEnabled && !context.backendStatus.requiresTargetRestart }
    var connected: Bool { actual.connected }
    var connectionMode: TrainerHostConnectionMode { actual.connectionMode }
    var backendStatus: TrainerBackendStatus { context.backendStatus }
    var canRefreshFromHost: Bool { actual.canRefreshFromHost }
    var editGeneration: UInt64 { actual.controlGeneration("oxygenLevel") }
    var metrics: [Metric] {
        actual.workbench.sections.flatMap(\.groups).flatMap { group in
            if case .metrics(let values, _) = group { return values }
            return []
        }
    }
    var values: [Field: Double] {
        Dictionary(uniqueKeysWithValues: Field.allCases.compactMap { id in
            let number = id == .gameSpeed ? control("gameSpeed")?.readback?.value?.number : control(id.rawValue)?.value?.number
            return number.map { (id, $0) }
        })
    }
    var active: Set<String> {
        var result = Set(actual.workbench.rows.compactMap { control($0.id)?.active == true ? $0.id : nil })
        if let speed = values[.gameSpeed], speed != 1 { result.insert("gameSpeed") }
        return result
    }
    var locked: Set<Field> {
        Set(Field.allCases.filter { control($0.rawValue + "Lock")?.active == true })
    }
    var baseRounds: Double? { control("magazine")?.minimum?.number }
    var editor: GamePackWorkbench.ResourceEditor { actual.workbench.resourceEditors[0] }
    var catalog: [Item] { actual.resourceCatalog(editor)!.items }
    func control(_ id: String) -> WorkbenchState.Control? { actual.state?.controls[id] }
    func row(_ id: String) -> Row { actual.workbench.rows.first { $0.id == id }! }
    func metric(_ field: Field) -> Metric { metrics.first { $0.id == field.rawValue }! }
    func desired(_ id: String) -> Bool { control(id)?.value == .bool(true) }
    func editorText(_ field: Field) -> String { row(field.rawValue).speedField.editable(actual.number(field.rawValue)!) }
    func featurePresentation(_ row: Row) -> TrainerFeaturePresentation { actual.togglePresentation(row) }
    func valueReason(_ field: Field) -> TrainerTextToken? { actual.unavailableReason(metric(field)) }
    func actionReason(_ row: Row) -> TrainerTextToken? { actual.unavailableReason(row) }
    func toggle(_ row: Row) { actual.toggle(row, generation: actual.controlGeneration(row.id)) }
    func performShortcut(_ id: String) { actual.performShortcut(id) }
    func disableAll() { actual.disableAll() }
    func refreshFromHost() { actual.refreshFromHost() }
    func hostDidBecomeActive() { actual.hostDidBecomeActive() }
    func toggleLock(_ field: Field) {
        let card = metric(field), lock = card.lock!
        actual.toggle(lock, title: card.title, generation: actual.controlGeneration(lock.id))
    }
    func setValue(_ field: Field, _ value: Double) {
        let id = field.rawValue, generation = actual.controlGeneration(id)
        if field == .gameSpeed { actual.set(row(id), to: value, generation: generation) }
        else if let card = metrics.first(where: { $0.maximumEdit?.id == id }) {
            actual.set(card.maximumEdit!, to: value, title: card.title, generation: generation)
        } else { actual.set(metric(field), to: value, generation: generation) }
    }
    func rate(_ gain: Gain) -> Double? { actual.number(gain.rawValue + "Rate") }
    func setRate(_ gain: Gain, _ value: Double) {
        let row = row(gain.rawValue), multiplier = row.multiplier!
        actual.setMultiplier(multiplier, to: value, title: row.title, generation: actual.controlGeneration(multiplier.id))
    }
    func itemCount(_ item: Item) -> Int? {
        guard let number = actual.resourceReading(editor, item: item.id)?.value?.number else { return nil }
        return Int(exactly: number)
    }
    func itemReason(_ item: Item) -> TrainerTextToken? { actual.resourceIssue(editor, item: item.id) }
    func setItem(_ item: Item, count: Int) {
        actual.setResource(editor, item: item.id, to: Double(count), generation: actual.resourceGeneration(editor, item: item.id))
    }
    func run(_ row: Row) { actual.perform(row, intent: actual.actionIntent(row), generation: actual.controlGeneration(row.id)) }
}

@main @MainActor
private struct DavePackHost {
    static func main() throws {
        let args = CommandLine.arguments
        let pack = try TrainerGamePack(verifying: URL(fileURLWithPath: args[1]).deletingLastPathComponent())
        let log = URL(fileURLWithPath: args[3])
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        let session = TrainerBackendSession.fixturePack(pack: pack, ownedWorker: URL(fileURLWithPath: args[2]))
        if args.count == 4 || args.last == "numeric" || args.last == "quit" {
            let step = serveDaveFixture()
            let numeric = args.last == "numeric"
            if numeric {
                NSApplication.shared.setActivationPolicy(.prohibited)
                _ = step(14)
            }
            // Existing target presence without a definitive launch event is
            // not a background auto-connect. Exercise the real disconnected
            // page and its ordinary manual connect in the numeric journey.
            let monitor = TrainerTargetProcessMonitor(snapshot: {
                TrainerTargetObservation(isRunning: true, launchGeneration: numeric ? 0 : 1, processIdentifier: getpid())
            })
            let logSink = TrainerLogSink(url: log)
            let context = TrainerPackContext(identity: pack.identity, session: session,
                logSink: logSink, targetMonitor: monitor, localization: localization,
                makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0) })
            defer { session.stop() }
            let model = DavePackProbe(context: context)
            if args.last == "numeric" {
                try verifyNativeWorkbench(model, localization, step: step, log: log)
                print("dave_workbench_ok")
                return
            }
            waitForPack("live discovery") { model.actual.state != nil && model.ready }
            precondition(model.connectionMode == .attachable)
            // The compatible game was started externally. Only Core may request the initial connection.
            waitForPack("automatic connection to existing session") { model.connected && model.ready }
            if args.last == "quit" {
                model.toggleLock(.gold)
                waitForPack("lock before disconnect") { model.locked == [.gold] && model.ready && session.hasNothingPending }
                context.performConnectionAction()
                waitForPack("detach before quit") { !model.connected && model.ready && session.hasNothingPending }
                let detachedReads = step(47)
                _ = step(0)
                precondition(step(47) > detachedReads, "Disconnect stopped tracking the locked save for reconnect")
                context.performConnectionAction()
                waitForPack("restore the lock before quit") {
                    model.connected && model.locked == [.gold] && model.ready && session.hasNothingPending
                }
                context.beginTermination()
                var done = false
                context.prepareForTermination { done = true }
                waitForPack("quit with a locked save") { done }
                let quits = try requestCount(log, "quit", sink: logSink)
                precondition(quits == 1)
                let finalReads = step(47)
                _ = step(0)
                precondition(step(47) == finalReads, "Quit kept reading the save after discarding lock intent")
                return
            }
            let oxygen = model.row("oxygen")
            let ammo = model.row("ammo")
            precondition(model.values.count == 22 && model.values[.oxygenLevel] == 40 && model.values[.rounds] == 4)
            precondition(model.values[.gold] == 100 && step(20) == 100 && model.locked.isEmpty)
            model.toggleLock(.gold)
            waitForPack("lock observed gold") { model.locked.contains(.gold) }
            _ = step(25)
            precondition(step(20) == 100)
            model.toggleLock(.gold)
            waitForPack("unlock gold") { model.locked.isEmpty }
            _ = step(25)
            precondition(step(20) == 88)
            precondition(model.values[.traps] == 0 && model.baseRounds == 6)
            let rates: [(DavePackProbe.Field, Double)] = [
                (.oxygenLevel, 60), (.oxygenCapacity, 110), (.rounds, 6), (.magazine, 12),
                (.swimSpeed, 1.25), (.drones, 4), (.traps, 2), (.depthBonus, 80), (.hitGrace, 3),
                (.damageMultiplier, 2), (.damageMultiplier, 1),
                (.battery, 90), (.carryCapacity, 250.5), (.lootPrice, 2.5), (.cargoPrice, 2),
                (.breathTime, 2.5), (.gameSpeed, 2), (.gameSpeed, 1), (.oxygenLevel, 40), (.rounds, 4)
            ]
            for (field, value) in rates {
                model.setValue(field, value)
                waitForPack("metric readback " + field.rawValue) { model.values[field] == value && model.ready }
            }
            model.setValue(.rounds, 13)
            model.setValue(.drones, 1.5)
            model.setValue(.oxygenLevel, 0)
            model.setValue(.gameSpeed, 6)
            precondition(model.ready && step(0) == 400410)
            model.performShortcut("increaseGameSpeed")
            waitForPack("faster") { model.editorText(.gameSpeed) == "110" && model.ready }
            model.performShortcut("decreaseGameSpeed")
            waitForPack("normal") { model.values[.gameSpeed] == 1 && model.ready }
            model.performShortcut("infiniteDrones")
            waitForPack("drones") { model.active == ["infiniteDrones"] && model.ready }
            model.performShortcut("infiniteTraps")
            waitForPack("traps") { model.active.count == 2 && model.ready }
            _ = step(11)
            precondition(step(12) == 402)
            model.disableAll()
            waitForPack("release supplies") { model.active.isEmpty && model.ready }
            _ = step(11)
            precondition(step(12) == 301)
            model.performShortcut("infiniteItems")
            waitForPack("battery") { model.active == ["infiniteItems"] && model.ready }
            _ = step(22)
            precondition(step(24) == 90)
            _ = step(23)
            model.setValue(.battery, 100)
            waitForPack("replacement tool") { model.values[.battery] == 25 && model.active == ["infiniteItems"] && model.ready }
            precondition(step(24) == 25)
            let tools = model.row("infiniteItems")
            _ = step(37)
            model.refreshFromHost()
            waitForPack("switch from battery to last mine") {
                model.values[.battery] == nil && model.values[.itemCount] == 1 && model.ready
            }
            precondition(model.featurePresentation(tools).tint(using: .standard) == TrainerTheme.standard.accent)
            _ = step(38)
            precondition(step(39) == 1)
            model.setValue(.itemCount, 2)
            waitForPack("adjust mine count") { model.values[.itemCount] == 2 && model.ready }
            model.setValue(.itemCount, 1)
            waitForPack("last mine while active") { model.values[.itemCount] == 1 && model.ready }
            model.disableAll()
            waitForPack("release tools") { model.active.isEmpty && model.ready }
            _ = step(38)
            precondition(step(39) == 0)
            _ = step(23)
            model.refreshFromHost()
            waitForPack("battery again") { model.values[.battery] == 25 && model.ready }
            for key in ["weightless", "stealth", "perfectCatch", "autoHarpoon", "freezeFish"] {
                model.performShortcut(key)
                waitForPack("dive action " + key) { model.active.contains(key) && model.ready }
            }
            let fishing: Int32 = 256 | 512 | (1 << 15) | (1 << 16)
            precondition(step(13) == (fishing | 128) && model.valueReason(.carryCapacity) == nil)
            precondition(model.values[.carryCapacity] == 250.5)
            model.setValue(.carryCapacity, 275)
            waitForPack("edit while ignoring weight") { model.values[.carryCapacity] == 275 && model.ready }
            precondition(model.active.contains("weightless"))
            model.performShortcut("weightless")
            waitForPack("release weight") { model.values[.carryCapacity] == 275 && !model.active.contains("weightless") && model.ready }
            precondition(step(13) == fishing)
            let diveGeneration = model.editGeneration
            _ = step(14)
            model.refreshFromHost()
            waitForPack("boat") { model.values[.gold] == 111 && model.ready }
            precondition(model.editGeneration != diveGeneration && model.active.isEmpty && step(13) == 0)
            precondition(model.desired("freezeFish") && model.desired("perfectCatch"))
            precondition(model.values[.oxygenLevel] == nil && model.values[.wasabi] == nil)
            let balances: [(DavePackProbe.Field, Double)] = [
                (.gold, 9999999), (.bei, 321), (.chefFlame, 8), (.followers, 1000), (.research, 30), (.trust, 15)
            ]
            for (field, desired) in balances {
                model.setValue(field, desired)
                waitForPack("balance " + field.rawValue) { model.values[field] == desired && model.ready }
            }
            model.setValue(.gold, -1)
            model.setValue(.bei, 1.1)
            model.setValue(.gold, 10000000)
            precondition(step(20) == 9999999 && model.ready)
            // Owned items arrive once after the connection and again with each scene.
            let items = model.catalog
            let ore = items.first { $0.id == "inventory/1015001" }!, fish = items.first { $0.id == "ingredients/1023001" }!
            waitForPack("owned items") { model.itemCount(ore) == 4 && model.ready }
            precondition(model.itemCount(fish) == 12 && model.itemCount(ore) == 4)
            let absent = items.first { $0.id.hasPrefix("seaPeople/") }!
            precondition(model.itemCount(absent) == nil && model.itemReason(absent)?.key == "daveTheDiver.status.storage")
            for (count, kept) in [(40, 40), (5000, 99), (0, 0), (7, 7)] {
                model.setItem(ore, count: count)
                waitForPack("item count \(count)") { model.itemCount(ore) == kept && model.ready }
                precondition(step(29) == kept)
            }
            model.setItem(ore, count: 10000)
            model.setItem(ore, count: 7)
            precondition(model.ready)
            model.setItem(fish, count: 3)
            waitForPack("refused item") { step(30) == 1 && model.ready }
            precondition(model.connected && model.itemCount(fish) == 12)
            _ = step(28)
            model.refreshFromHost()
            waitForPack("manual refresh reads items again") { model.itemCount(ore) == 0 && model.ready }
            // Another save opens before the trainer observes it. A count chosen from
            // the old save's items is refused, and the new save's items appear.
            _ = step(34)
            model.setItem(ore, count: 40)
            waitForPack("items of the replacement save") { model.itemCount(ore) == 9 && model.ready }
            precondition(model.connected && step(29) == 9)
            model.setItem(ore, count: 0)
            waitForPack("item edit in the replacement save") { model.itemCount(ore) == 0 && model.ready }
            precondition(step(29) == 0)
            let ripen = model.row("ripenCrops")
            let breed = model.row("breedFish")
            precondition(model.actionReason(ripen) == nil && model.actionReason(breed)?.key == "daveTheDiver.status.fishFarm")
            model.run(ripen)
            model.run(breed)
            waitForPack("one harvest") { step(27) == 1 && model.ready }
            // Gains follow their switch across scenes. A rate alone changes nothing.
            model.setRate(.moneyMultiplier, 4)
            waitForPack("staged rate") { model.rate(.moneyMultiplier) == 4 && model.ready }
            precondition(model.control("moneyMultiplierRate")?.readback?.kind == .configured
                && model.control("moneyMultiplierRate")?.readback?.value == nil)
            precondition(step(26) == 10100 && model.active.isEmpty)
            model.performShortcut("itemMultiplier")
            waitForPack("item gain") { model.active == ["itemMultiplier"] && model.ready }
            precondition(step(26) == 10200)
            model.setRate(.itemMultiplier, 3.5)
            model.performShortcut("moneyMultiplier")
            waitForPack("both gains") { model.active == ["itemMultiplier", "moneyMultiplier"] && model.ready }
            precondition(model.rate(.itemMultiplier) == 3.5 && step(26) == 40350)
            precondition(model.control("moneyMultiplierRate")?.readback?.value?.number == 4
                && model.control("itemMultiplierRate")?.readback?.value?.number == 3.5)
            model.toggleLock(.gold)
            waitForPack("locked before save switch") { model.locked == [.gold] && model.ready }
            _ = step(19)
            precondition(step(20) == 200) // Native upkeep already ran, without a Host refresh.
            model.setValue(.gold, 42)
            waitForPack("replacement profile rejected") { model.values[.gold] == 200 && model.ready }
            precondition(step(20) == 200 && model.locked.isEmpty)
            precondition(model.active == ["itemMultiplier", "moneyMultiplier"] && step(26) == 40350)
            model.disableAll()
            waitForPack("release gains") { model.active.isEmpty && model.ready }
            precondition(step(26) == 10100 && model.rate(.itemMultiplier) == 2)
            precondition(model.control("itemMultiplierRate")?.readback?.value == nil)
            _ = step(15)
            model.performShortcut("patientCustomers")
            waitForPack("enter service without activating MGT") { model.active == ["patientCustomers"] && model.ready }
            precondition(step(13) == 4096 && model.control("wasabi")?.ceiling?.number == 12)
            model.performShortcut("noMaterialConsume")
            waitForPack("material costs only") { model.active.contains("noMaterialConsume") && model.ready }
            precondition(step(40) == 1)
            model.performShortcut("keepMenuPortions")
            waitForPack("keep listed portions") { model.active.contains("keepMenuPortions") && model.ready }
            precondition(step(40) == 1)
            model.performShortcut("noMaterialConsume")
            waitForPack("keep portions alone") { model.active == ["patientCustomers", "keepMenuPortions"] && model.ready }
            precondition(step(40) == 1)
            model.setValue(.wasabi, 13)
            precondition(model.ready && step(17) == 5100)
            let service: [(DavePackProbe.Field, Double)] = [(.wasabi, 9), (.stamina, 0.75), (.serving, 420), (.likes, 86),
                                                  (.charm, 180), (.tips, 777), (.otherSales, 2500)]
            for (field, desired) in service {
                model.setValue(field, desired)
                waitForPack(field.rawValue) { model.values[field] == desired && model.ready }
            }
            _ = step(21)
            model.setValue(.tips, 500)
            waitForPack("replacement report rejected") { model.values[.tips] == 14 && model.ready }
            for key in ["infiniteWasabi", "infiniteStamina"] {
                model.performShortcut(key)
                waitForPack(key) { model.active.contains(key) && model.ready }
            }
            _ = step(16)
            precondition(step(17) == 9075)
            model.disableAll()
            waitForPack("release restaurant effects") { model.active.isEmpty && model.ready }
            _ = step(16)
            precondition(step(17) == 8050 && step(13) == 0 && step(40) == 0)
            _ = step(18)
            model.refreshFromHost()
            waitForPack("return to dive") { model.values[.oxygenLevel] == 40 && model.ready }
            precondition(model.values[.wasabi] == nil && model.values[.stamina] == nil)
            model.actual.shortcutSettingsPresented = true
            model.performShortcut("oxygen")
            precondition(model.ready && step(7) == 0)
            model.actual.shortcutSettingsPresented = false
            precondition(step(9) == 400410)
            model.refreshFromHost()
            waitForPack("entry protection") { model.control("oxygen")?.active == false && model.ready }
            var heard: [TrainerHotkeyFeedback] = []
            model.actual.performShortcut("oxygen", play: { heard.append($0) })
            waitForPack("still protected") { model.desired("oxygen") && model.control("oxygen")?.dormant == true && model.ready }
            precondition(heard == [.deferred], "a switch that waits for the end of the protection was announced as \(heard)")
            precondition(step(7) == 0 && step(8) == 33)
            precondition(step(10) == 400410)
            // The protection drops and maintenance arms the switch without a second click.
            precondition(step(7) == 1 && step(8) == 1)
            model.refreshFromHost()
            waitForPack("readback") { model.active == ["oxygen"] && model.ready }
            precondition(step(0) == 400410 && step(7) == 1 && step(8) == 1)
            model.performShortcut("damage")
            waitForPack("independent protection") { model.active == ["oxygen", "damage"] && model.ready }
            precondition(step(8) == 33 && step(7) == 2)
            var allOffSound: TrainerHotkeyFeedback?
            model.actual.performShortcut("disableAll", play: { allOffSound = $0 })
            waitForPack("all off") { model.active.isEmpty && model.connected && model.ready && allOffSound != nil }
            precondition(allOffSound == .disabled, "a confirmed live Disable All did not use the OFF sound")
            precondition(step(8) == 0 && step(7) == 4)
            model.toggle(oxygen)
            waitForPack("lock again") { model.active == ["oxygen"] && model.ready }
            precondition(step(10) == 400410)
            model.refreshFromHost()
            waitForPack("game cleared lock, desired restored") { model.active == ["oxygen"] && model.ready }
            precondition(step(8) == 1 && step(7) == 6)
            model.toggle(ammo)
            waitForPack("ammo enabled") { model.active.contains("ammo") && model.ready }
            precondition(step(1) == 400410 && step(7) == 6 && step(2) == 400110)
            model.refreshFromHost()
            waitForPack("weapon change") { model.values[.rounds] == 1 && model.active == ["oxygen", "ammo"] && model.ready }
            model.toggle(ammo)
            waitForPack("release new weapon") { model.active == ["oxygen"] && model.ready }
            model.setValue(.gameSpeed, 0.5)
            waitForPack("half speed") { model.values[.gameSpeed] == 0.5 && model.ready }
            precondition(step(0) == 400105)
            model.setValue(.gameSpeed, 1.5)
            waitForPack("one speed at a time") { model.active == ["oxygen", "gameSpeed"] && model.values[.gameSpeed] == 1.5 && model.ready }
            precondition(step(0) == 400115 && step(3) == 400100 && step(6) == 100 && step(4) == 200115)
            model.refreshFromHost()
            waitForPack("replacement") { model.values[.oxygenLevel] == 20 && model.active == ["oxygen", "gameSpeed"] }
            model.disableAll()
            waitForPack("release new diver") { model.active.isEmpty && model.ready }
            model.setValue(.gameSpeed, 0.5)
            waitForPack("before disconnect") { model.values[.gameSpeed] == 0.5 && model.ready }
            model.toggleLock(.gold)
            waitForPack("lock gold before disconnect") { model.locked == [.gold] && model.ready }
            model.setValue(.gold, 333)
            waitForPack("edit locked gold before disconnect") { model.values[.gold] == 333 && model.ready }
            context.performConnectionAction()
            waitForPack("disconnect") { !model.connected && model.active.isEmpty && model.locked.isEmpty && model.ready }
            precondition(step(0) == 200110)
            _ = step(25)
            precondition(step(20) == 321)
            model.refreshFromHost()
            waitForPack("manual disconnect sticks") { !model.connected && model.ready }
            context.performConnectionAction()
            waitForPack("manual reconnect") { model.connected && model.ready }
            precondition(model.active == ["gameSpeed"] && model.values[.gameSpeed] == 0.5)
            precondition(model.locked == [.gold] && model.values[.gold] == 333)
            context.performConnectionAction()
            waitForPack("disconnect before replacement") { !model.connected && model.ready }
            _ = step(35) // Native tick observes a confirmed unload while disconnected.
            _ = step(36) // The replacement uses the original hash and object identity.
            context.performConnectionAction()
            waitForPack("reconnect to replacement save") { model.connected && model.ready }
            precondition(model.locked.isEmpty && model.values[.gold] == 200 && step(20) == 200)
            precondition(model.active == ["gameSpeed"] && model.values[.gameSpeed] == 0.5)
            model.disableAll()
            waitForPack("release restored speed and lock") { model.active.isEmpty && model.locked.isEmpty && model.ready }
            // A game that is loading starts nothing before the worker's deadline.
            // An unstarted read keeps the healthy lease, but its stale owner
            // readings can no longer authorize a numeric or item edit.
            waitForPack("items before loading") {
                model.itemCount(ore) == 0 && model.itemReason(ore) == nil && model.ready && context.session.hasNothingPending
            }
            let quiet = step(7)
            let itemRequests = try requestCount(log, "observe_items", sink: logSink)
            context.feedback.clearNotice()
            _ = step(31)
            _ = step(33)
            model.refreshFromHost()
            waitForPack("read while loading") {
                !model.backendStatus.busy && model.canRefreshFromHost && model.values[.oxygenLevel] == nil &&
                    context.session.hasNothingPending
            }
            precondition(model.connected && !model.backendStatus.requiresTargetRestart &&
                         model.valueReason(.oxygenLevel) != nil && model.itemCount(ore) == nil &&
                         model.itemReason(ore) != nil && context.feedback.notice == nil)
            // Without fresh owner evidence there is no follow-up item read.
            let requestsBeforeIdle = try requestCount(log, "status", sink: logSink)
            _ = step(32)
            // Loading is not a new Host observation. No idle poll may discover
            // the changed count or restore old numeric authority.
            RunLoop.current.run(until: Date().addingTimeInterval(1.8))
            precondition(model.itemCount(ore) == nil && model.connected && context.feedback.notice == nil)
            let requestsAfterIdle = try requestCount(log, "status", sink: logSink)
            precondition(requestsAfterIdle == requestsBeforeIdle)
            let itemRequestsAfterIdle = try requestCount(log, "observe_items", sink: logSink)
            precondition(itemRequestsAfterIdle == itemRequests)
            model.hostDidBecomeActive()
            waitForPack("items after activation") {
                model.itemCount(ore) == 9 && model.values[.oxygenLevel] == 20 && model.ready
            }
            _ = step(31)
            model.toggle(oxygen)
            precondition(model.featurePresentation(oxygen).enabled)
            waitForPack("edit while loading") {
                !model.featurePresentation(oxygen).enabled && model.ready && model.valueReason(.gold) != nil
            }
            precondition(model.connected && !model.backendStatus.requiresTargetRestart && model.values[.gold] == nil)
            _ = step(32)
            model.refreshFromHost()
            waitForPack("loaded") {
                !model.backendStatus.busy && model.active.isEmpty && model.ready && model.valueReason(.gold) == nil
            }
            precondition(model.connected && !model.desired("oxygen") && step(7) == quiet && step(8) == 0)
            model.toggle(oxygen)
            waitForPack("edit after loading") { model.active == ["oxygen"] && model.ready }
            precondition(step(7) == quiet + 1 && step(8) == 1)
            model.disableAll()
            waitForPack("release after loading") {
                model.active.isEmpty && model.itemCount(ore) == 9 && model.itemReason(ore) == nil &&
                    model.ready && context.session.hasNothingPending
            }
            let readsBeforeMissing = try requestCount(log, "observe_items", sink: logSink)
            _ = step(42)
            model.refreshFromHost()
            let uncertainMetric = model.metric(.swimSpeed), uncertainLock = uncertainMetric.lock!
            waitForPack("same-owner pending input before unknown write") {
                // The status also schedules the normal one item read. Settle
                // that actual receipt before the deliberately uncertain write.
                model.values[.swimSpeed] == nil && model.actual.metricEditIssue(uncertainMetric) == nil &&
                    model.control(model.editor.id)?.resource?.refreshNeeded == false &&
                    (try? requestCount(log, "observe_items", sink: logSink)) == readsBeforeMissing + 1 &&
                    context.session.hasNothingPending
            }
            model.setValue(.swimSpeed, 1.5)
            model.toggleLock(.swimSpeed)
            precondition(model.actual.pendingMetricTarget(uncertainMetric.id) == 1.5 &&
                         model.actual.lockPresentation(uncertainLock).phase == .waiting)
            let nativeBeforeUnknown = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
            _ = step(43) // A later native read could now resolve the getter, but not the unknown mutation.
            // The engine changes scale but returns after the worker deadline.
            precondition(step(5) == 200110)
            let readsBeforeUnknown = try requestCount(log, "status", sink: logSink)
            let restartToken = TrainerTextToken(key: "host.backend.admission.targetRestartRequired")
            model.setValue(.gameSpeed, 0.5)
            // The new outcome first retires old native readings. Wait for
            // the single passive reconciliation to restore independent intent,
            // not just the earlier disconnected/fenced status transition.
            waitForPack("unknown blocks writes and reconciles independent intent") {
                guard model.backendStatus.requiresTargetRestart && !model.connected && model.canRefreshFromHost &&
                    model.actual.unavailableReason(oxygen) == nil && !model.desired("oxygen") &&
                    context.session.hasNothingPending,
                    context.feedback.currentIssues.contains(where: { $0.id == "target-restart" && $0.text == restartToken }),
                    let reads = try? requestCount(log, "status", sink: logSink) else { return false }
                return reads > readsBeforeUnknown
            }
            let readsAfterUnknown = try requestCount(log, "status", sink: logSink)
            let nativeAfterUnknown = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
            precondition(nativeAfterUnknown == nativeBeforeUnknown && model.actual.pendingMetricTarget(uncertainMetric.id) == nil)
            precondition(readsAfterUnknown == readsBeforeUnknown + 1,
                         "\(readsAfterUnknown - readsBeforeUnknown) passive status requests after the unknown write")
            precondition(context.feedback.currentIssues.filter { $0.id == "target-restart" }.map(\.text) == [restartToken])
            precondition(model.actual.sessionIssue(.connect, afterBarrier: true) != nil && model.backendStatus.requiresTargetRestart)
            let warningText = localization
            func warningNamesAction() -> Bool {
                guard let warning = model.backendStatus.unresolvedOutcome else { return false }
                return [(TrainerPresentationLanguage.en, "Game Speed: "), (.zhCN, "游戏速度：")].allSatisfy { language, name in
                    warningText.language = language
                    return warningText.string(warning).hasPrefix(name)
                }
            }
            precondition(warningNamesAction(), "unknown result does not name its action: \(String(describing: model.backendStatus.unresolvedOutcome))")
            // Disconnected toggles stage preferences only. The same command against
            // a live target and any attempt to reconnect must remain blocked.
            precondition(model.backendStatus.requiresTargetRestart)
            precondition(model.actual.sessionIssue(.connect, afterBarrier: true) != nil && model.valueReason(.gold) != nil)
            precondition(model.actual.unavailableReason(oxygen) == nil && model.canRefreshFromHost)
            let protectedBefore = step(8), switchesBefore = step(7)
            model.toggle(oxygen)
            waitForPack("offline intent after unknown") {
                model.desired("oxygen") && !model.backendStatus.busy && context.session.hasNothingPending
            }
            precondition(!model.connected && model.active.isEmpty && step(8) == protectedBefore && step(7) == switchesBefore)
            precondition(context.backendRestartAllowed)
            let previousWorker = context.session.lifecycleID
            context.restartBackend()
            waitForPack("backend restart after unknown") {
                context.session.lifecycleID != previousWorker &&
                    model.backendStatus.backendAvailable && !model.backendStatus.busy && context.session.hasNothingPending &&
                    !model.connected && model.desired("oxygen") && model.actual.unavailableReason(oxygen) == nil
            }
            model.actual.runDiagnostics()
            waitForPack("inventory after unknown") {
                model.actual.management.checks.count == 2 && context.session.hasNothingPending
            }
            waitForPack("persisted restart block") {
                model.actual.canRefreshFromHost && model.actual.management.checks.count == 2 &&
                    model.backendStatus.requiresTargetRestart && !model.connected &&
                    model.desired("oxygen") && model.actual.unavailableReason(oxygen) == nil && context.session.hasNothingPending
            }
            precondition(model.backendStatus.requiresTargetRestart)
            precondition(context.feedback.currentIssues.filter { $0.id == "target-restart" }.map(\.text) == [restartToken],
                         "Worker restart hid Core's unresolved target blocker")
            precondition(warningNamesAction(), "a restarted worker lost the action's name: \(String(describing: model.backendStatus.unresolvedOutcome))")
            precondition(!model.connected && !model.ready && model.valueReason(.gold) != nil)
            precondition(model.desired("oxygen") && model.active.isEmpty && model.actual.unavailableReason(oxygen) == nil)
            precondition(step(8) == protectedBefore && step(7) == switchesBefore)
            let nativeAfterRestart = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
            precondition(nativeAfterRestart == nativeBeforeUnknown && model.actual.pendingMetricTarget(uncertainMetric.id) == nil)
            precondition(step(0) == 200110)
            return
        }
        let monitor = TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) })
        let context = TrainerPackContext(identity: pack.identity, session: session,
            logSink: TrainerLogSink(url: log), targetMonitor: monitor, localization: localization,
            makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0) })
        defer { session.stop() }
        let model = context.model, manager = context.saveManager
        waitForPack("actual offline pack inventory") { model.state != nil && model.transportActionsEnabled }
        precondition(context.canOpenSaveManagementFromHost && !model.connected && model.connectionMode == .offlineOnly)
        precondition(!context.connectionStatusCard(onLaunch: nil).primaryActionEnabled)
        model.runDiagnostics()
        waitForPack("actual Dave source diagnostics") { model.management.checks.count == 2 && model.transportActionsEnabled }
        precondition(model.management.checks.map(\.detail.arguments) == [["4", "2"], ["2", "1"]])
        var exported: Data?
        model.exportDiagnostics { data, _, done in exported = data; done(.saved) }
        waitForPack("actual diagnostic export") { exported != nil && model.transportActionsEnabled }
        let report = try JSONSerialization.jsonObject(with: exported!) as! [String: Any]
        precondition(report["gameRunning"] as? Bool == false && report["connected"] as? Bool == false)
        precondition((report["checks"] as? [[String: Any]])?.count == 2)
        manager.backup(name: "Before dive")
        waitForPack("backup") { !manager.busy && manager.snapshots.count == 1 }
        let snapshot = manager.snapshots[0]
        precondition(snapshot.valid && snapshot.fileCount == 6 && !snapshot.hot && snapshot.name == "Before dive")
        let changed = URL(fileURLWithPath: args[4])
        let original = try Data(contentsOf: changed)
        let newBytes = Data([7, 5, 3])
        try newBytes.write(to: changed)
        let removed = URL(fileURLWithPath: args[5])
        try FileManager.default.removeItem(at: removed)
        let later = changed.deletingLastPathComponent().appendingPathComponent("GameSave_03_GD.sav")
        try newBytes.write(to: later)
        manager.restore(id: snapshot.id, preserveCurrent: true)
        waitForPack("verified restore") { !manager.busy && manager.snapshots.count == 2 }
        let restored = try Data(contentsOf: changed)
        precondition(restored == original && !FileManager.default.fileExists(atPath: later.path))
        precondition(FileManager.default.fileExists(atPath: removed.path))
        let checkpoint = manager.snapshots.first { $0.origin == "preRestore" }!
        precondition(checkpoint.valid && checkpoint.protected)
        manager.restore(id: checkpoint.id, preserveCurrent: true)
        waitForPack("recovery snapshot") { !manager.busy && manager.snapshots.count == 3 }
        let recovered = try Data(contentsOf: changed)
        precondition(recovered == newBytes && FileManager.default.fileExists(atPath: later.path))
        precondition(!FileManager.default.fileExists(atPath: removed.path))
        model.runDiagnostics()
        waitForPack("actual post-restore source inventory") {
            model.management.checks.map(\.detail.arguments) == [["5", "2"], ["1", "1"]] && model.transportActionsEnabled
        }
        try FileManager.default.removeItem(at: later)
        context.restartBackend()
        waitForPack("restart and rescan") { model.state != nil && model.transportActionsEnabled }
        model.runDiagnostics()
        waitForPack("actual restored source inventory after Worker restart") {
            model.management.checks.map(\.detail.arguments) == [["4", "2"], ["1", "1"]] && model.transportActionsEnabled
        }
        precondition(!model.connected)
    }
    private static func verifyNativeWorkbench(_ probe: DavePackProbe, _ strings: TrainerLocalizationStore,
                                              step: (Int32) -> Int32, log: URL) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        prepareNativeFixture()
        let model = probe.actual
        let logSink = probe.context.services.logSink
        waitForPack("actual native Pack page disconnected with verified target") {
            !probe.connected && probe.connectionMode == .attachable && probe.ready &&
                probe.control("oxygenLevel")?.preEntry?.phase == .awaitingOwner &&
                probe.context.session.hasNothingPending
        }

        // The real Worker first reports the fixed domains as awaiting an
        // owner. Neither the boat nor a loaded-but-closed restaurant is the
        // Main service owner. Keep the separate diver target waiting.
        let serviceCard = probe.metric(.serving), serviceLock = serviceCard.lock!
        let oxygenCard = probe.metric(.oxygenLevel), capacity = oxygenCard.maximumEdit!
        let swimCard = probe.metric(.swimSpeed), swimLock = swimCard.lock!
        let serviceGrant = probe.control(serviceCard.id)?.preEntry
        let diveGrant = probe.control(oxygenCard.id)?.preEntry
        precondition(serviceGrant?.phase == .awaitingOwner && diveGrant?.phase == .awaitingOwner &&
                     serviceGrant?.token != diveGrant?.token && probe.control(capacity.id)?.preEntry == diveGrant &&
                     probe.control(serviceLock.id)?.preEntry == serviceGrant && probe.control(swimLock.id)?.preEntry == diveGrant)
        precondition(probe.control("gold")?.preEntry == nil && probe.control("rounds")?.preEntry == nil &&
                     probe.control("itemCount")?.preEntry == nil && probe.control("tips")?.preEntry == nil)
        let stagedBefore = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        probe.setValue(.serving, 125)
        probe.toggleLock(.serving)
        probe.setValue(.oxygenCapacity, 110)
        probe.setValue(.oxygenLevel, 100) // Would be refused against the original 90 capacity.
        probe.setValue(.swimSpeed, 1.5)
        probe.toggleLock(.swimSpeed)
        precondition(model.pendingMetricTarget(serviceCard.id) == 125 &&
                     model.pendingMetricTarget(capacity.id) == 110 &&
                     model.pendingMetricTarget(oxygenCard.id) == 100 &&
                     model.pendingMetricTarget(swimCard.id) == 1.5,
                     "First-owner metric targets were not staged")
        for lock in [serviceLock, swimLock] {
            let waiting = model.lockPresentation(lock)
            precondition(waiting.phase == .detached && waiting.enabled && !waiting.active &&
                         waiting.tint(using: .standard) == TrainerTheme.standard.warning,
                         "Disconnected pre-arm must be orange, not active")
        }
        let stillDetached = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(!probe.connected && stillDetached == stagedBefore)
        probe.context.performConnectionAction()
        waitForPack("manual connection to the first verified boat save") {
            probe.connected && probe.ready && probe.values[.gold] == 111 &&
                probe.control(serviceCard.id)?.preEntry == serviceGrant &&
                probe.control(oxygenCard.id)?.preEntry == diveGrant && probe.context.session.hasNothingPending
        }
        precondition(model.pendingMetricTarget(serviceCard.id) == 125 && model.pendingMetricTarget(oxygenCard.id) == 100 &&
                     model.lockPresentation(serviceLock).phase == .waiting && model.lockPresentation(swimLock).phase == .waiting)
        let boatBinding = probe.control("gold")?.binding
        _ = step(46)
        model.refreshFromHost()
        waitForPack("closed Main service has no native owner") {
            probe.control("gold")?.binding != boatBinding && probe.control(serviceCard.id)?.preEntry == serviceGrant &&
                probe.values[.serving] == nil && probe.ready && probe.context.session.hasNothingPending
        }
        let closedCounts = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(closedCounts == stagedBefore && model.pendingMetricTarget(serviceCard.id) == 125)
        _ = step(15)
        model.refreshFromHost()
        waitForPack("first real Main owner admits exactly the staged service target and lock") {
            probe.values[.serving] == 125 && probe.locked.contains(.serving) && probe.ready &&
                probe.context.session.hasNothingPending
        }
        precondition(probe.control(serviceCard.id)?.preEntry?.token == serviceGrant?.token &&
                     probe.control(oxygenCard.id)?.preEntry == diveGrant &&
                     model.pendingMetricTarget(oxygenCard.id) == 100)
        let serviceCounts = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(serviceCounts == (stagedBefore.0 + 1, stagedBefore.1 + 1))
        probe.toggleLock(.serving)
        waitForPack("release first Main lock") { !probe.locked.contains(.serving) && probe.ready }
        // The existing fixture's ordinary service will later initialize the
        // value again. Returning to the saved dive begins its own owner.
        let beforeDive = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        _ = step(18)
        model.refreshFromHost()
        waitForPack("first diver owner confirms maximum then current and exact lock") {
            probe.values[.oxygenCapacity] == 110 && probe.values[.oxygenLevel] == 100 &&
                probe.values[.swimSpeed] == 1.5 && probe.locked.contains(.swimSpeed) &&
                probe.ready && probe.context.session.hasNothingPending
        }
        precondition(probe.control(oxygenCard.id)?.preEntry?.token == diveGrant?.token)
        let diveCounts = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(diveCounts == (beforeDive.0 + 3, beforeDive.1 + 1))
        probe.toggleLock(.swimSpeed)
        waitForPack("release first diver lock") { !probe.locked.contains(.swimSpeed) && probe.ready }
        for (field, value) in [(DavePackProbe.Field.oxygenLevel, 40.0), (.oxygenCapacity, 90.0), (.swimSpeed, 1.0)] {
            probe.setValue(field, value)
            waitForPack("restore initial " + field.rawValue) { probe.values[field] == value && probe.ready }
        }

        let theme = TrainerTheme.standard
        // The regular viewport adds pagePadding outside its content width.
        let width = theme.contentRegularWidth
        let narrowWidth = width - 2 * theme.pagePadding
        func content(at width: CGFloat) -> some View {
            TrainerPackGame.makeContent(model: model).frame(width: width)
                .trainerTheme(theme).environmentObject(strings)
                .environment(\.trainerGamePageVisibility, probe.context.pageVisibility)
        }
        let collapsedSize = NSHostingView(rootView: content(at: width)).fittingSize
        model.expandedSections.insert("values")
        let expanded = NSHostingView(rootView: content(at: width))
        let size = expanded.fittingSize
        precondition(abs(size.width - width) < 1 && size.height > collapsedSize.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = expanded
        defer { window.contentView = nil; window.close() }

        func descendants(_ root: NSView) -> [NSView] {
            if root.isHiddenOrHasHiddenAncestor { return [] }
            return [root] + root.subviews.flatMap(descendants)
        }
        func fields() -> [NSTextField] {
            expanded.layoutSubtreeIfNeeded()
            return descendants(expanded).compactMap { $0 as? NSTextField }
        }
        func fieldID(_ field: DavePackProbe.Field) -> String {
            if let card = probe.metrics.first(where: { $0.maximumEdit?.id == field.rawValue }) {
                return strings.string(card.title) + ".maximum"
            }
            let metric = probe.metric(field)
            switch metric.style {
            case .vital: return strings.string(metric.title) + ".current"
            case .count: return strings.string(metric.title)
            default: return "trainer.metric." + metric.id
            }
        }
        func field(_ id: String) -> NSTextField? {
            let matching = fields().filter { $0.accessibilityIdentifier() == id }
            return matching.count == 1 ? matching[0] : nil
        }
        func nativeButton(_ id: String) -> NativeAccessibilityControl? {
            expanded.layoutSubtreeIfNeeded()
            let matching = nativeAccessibilityControls(expanded).filter { $0.identifier == id }
            return matching.count == 1 ? matching[0] : nil
        }
        func press(_ id: String) {
            var button: NativeAccessibilityControl?
            waitForPack("enabled native button " + id) {
                button = nativeButton(id)
                return button?.enabled == true
            }
            precondition(button?.press() == true, "Could not press " + id)
        }
        func draft(_ text: String, in id: String) -> NSTextView {
            waitForPack("native field " + id) { field(id)?.isEnabled == true }
            let target = field(id)!
            precondition(window.makeFirstResponder(target))
            let editor = target.currentEditor() as! NSTextView
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            return editor
        }
        func enter(_ text: String, in id: String) {
            draft(text, in: id).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            waitForPack("settled native field " + id) { probe.ready }
        }

        // Actual declarations yield exactly the original 27 cards, 29 fields,
        // 19 independent locks and seven feature-linked controls; the two tool
        // readings share one native padlock, not a second checkbox.
        let features = ["oxygen", "ammo", "infiniteDrones", "infiniteTraps", "infiniteWasabi", "infiniteStamina", "infiniteItems"]
        let amounts = probe.metrics.compactMap(\.lock).map(\.id)
        precondition(amounts.count == 19 && probe.metrics.count == 27)
        let lockIDs = Set((features + amounts).map { "trainer.lock." + $0 })
        func resize(to width: CGFloat) {
            expanded.rootView = content(at: width)
            window.setContentSize(expanded.fittingSize)
        }
        func verifyMetrics(language: TrainerPresentationLanguage, width: CGFloat, rows: [Int]) {
            strings.language = language
            let metricIDs = Set(DavePackProbe.Field.allCases.filter { $0 != .gameSpeed }.map(fieldID))
            waitForPack("native metric layout in \(language.rawValue) at \(width)") {
                expanded.layoutSubtreeIfNeeded()
                let nodes = nativeAccessibilityControls(expanded)
                let locks = nodes.filter { $0.role == "AXButton" }.compactMap(\.identifier).filter { $0.hasPrefix("trainer.lock.") }
                let toggles = nodes.filter { ["AXCheckBox", "AXSwitch"].contains($0.role ?? "") }.compactMap(\.identifier)
                let declared = Set(model.workbench.rows.filter { $0.kind == .toggle }.map { "trainer.toggle." + $0.id })
                let metrics = fields().filter { input in metricIDs.contains(where: { $0 == input.accessibilityIdentifier() }) }
                guard abs(expanded.bounds.width - width) < 1, locks.count == lockIDs.count, Set(locks) == lockIDs,
                      Set(toggles) == declared, toggles.count == declared.count, metrics.count == 29 else { return false }
                let frames = metrics.map { $0.convert($0.bounds, to: expanded) }.sorted { $0.midY < $1.midY }
                guard frames.allSatisfy({ $0.width > 0 && $0.minX >= -1 && $0.maxX <= width + 1 })
                else { return false }
                var index = 0
                for count in rows {
                    let end = index + count - 1
                    guard frames[end].midY - frames[index].midY <= 1,
                          index == 0 || frames[index].midY - frames[index - 1].midY > 1 else { return false }
                    index = end + 1
                }
                return index == frames.count
            }
        }
        let standardRows = [6, 4, 4, 4, 4, 4, 3]
        for language in TrainerPresentationLanguage.allCases {
            verifyMetrics(language: language, width: width, rows: standardRows)
        }
        resize(to: narrowWidth)
        // Three cards per row here. The longer English duration caption takes
        // a second line, which changes neither that nor a row's alignment.
        let narrowRows = [5] + Array(repeating: 3, count: 8)
        verifyMetrics(language: .zhCN, width: narrowWidth, rows: narrowRows)
        verifyMetrics(language: .en, width: narrowWidth, rows: narrowRows)
        precondition(field(fieldID(.gold))?.stringValue == "100",
                     "Dave's narrowed workbench lost the readable gold value")
        verifyPaint(in: expanded, identifier: "trainer.lock.oxygen", expected: .neutral)
        press("trainer.lock.oxygen")
        waitForPack("actual oxygen protection") { probe.active.contains("oxygen") && probe.ready }
        verifyPaint(in: expanded, identifier: "trainer.lock.oxygen", expected: .purple)
        press("trainer.lock.goldLock")
        waitForPack("actual native gold lock") { probe.locked.contains(.gold) && probe.ready }
        verifyPaint(in: expanded, identifier: "trainer.lock.goldLock", expected: .purple)
        press("trainer.lock.goldLock")
        waitForPack("gold unlocked") { probe.locked.isEmpty && probe.ready }
        resize(to: width)
        verifyMetrics(language: .en, width: width, rows: standardRows)
        let writesBefore = step(41)
        let requestsBeforeInvalid = try requestCount(log, "set_value", sink: logSink)
        for invalid in ["598.5", "598.0", "598.00000000000000001", "1e2", "10000000", "inf", "150%"] {
            enter(invalid, in: fieldID(.gold))
            precondition(step(41) == writesBefore && step(20) == 100)
        }
        enter("150%", in: fieldID(.battery))
        enter("2×", in: fieldID(.swimSpeed))
        precondition(step(41) == writesBefore)
        let requestsAfterInvalid = try requestCount(log, "set_value", sink: logSink)
        precondition(requestsAfterInvalid == requestsBeforeInvalid, "invalid numeric input sent a Worker request")
        enter(" ５９８ ", in: fieldID(.gold))
        waitForPack("actual whole value entered") { probe.values[.gold] == 598 && probe.ready }
        precondition(step(20) == 598)
        enter("175%", in: fieldID(.damageMultiplier))
        waitForPack("actual damage rate entered") { probe.values[.damageMultiplier] == 1.75 && probe.ready }
        enter("50%", in: fieldID(.battery))
        waitForPack("actual battery percentage entered") { probe.values[.battery] == 50 && probe.ready }
        let writes = step(41)
        let requestsBeforeNoop = try requestCount(log, "set_value", sink: logSink)
        precondition(writes == writesBefore + 3)
        enter("50", in: fieldID(.battery))
        enter("175", in: fieldID(.damageMultiplier))
        let requestsAfterNoop = try requestCount(log, "set_value", sink: logSink)
        precondition(step(41) == writes && requestsAfterNoop == requestsBeforeNoop,
                     "equivalent native values dispatched a second mutation")
        press("trainer.lock.infiniteItems")
        waitForPack("active tool control reports a positive floor") {
            probe.active.contains("infiniteItems") && probe.control("battery")?.minimum?.number == 0.01 && probe.ready
        }
        enter("0%", in: fieldID(.battery))
        precondition(step(41) == writes && step(24) == 50)
        press("trainer.lock.infiniteItems")
        waitForPack("tool released") { !probe.active.contains("infiniteItems") && probe.ready }

        // A focused input belongs to one actual tool and one observed field.
        let requestsBeforeDrafts = try requestCount(log, "set_value", sink: logSink)
        _ = draft("88", in: fieldID(.battery))
        _ = step(37)
        model.refreshFromHost()
        waitForPack("tool replacement drops the old draft") {
            probe.values[.battery] == nil && probe.values[.itemCount] == 1 &&
                field(fieldID(.battery))?.currentEditor() == nil && probe.ready
        }
        precondition(window.makeFirstResponder(nil) && step(41) == writes && step(39) == 1)
        precondition(nativeButton("trainer.lock.infiniteItems") != nil)
        _ = draft("250", in: fieldID(.swimSpeed))
        _ = step(42)
        model.refreshFromHost()
        waitForPack("same-scene reading withdrawal drops focus") {
            probe.values[.swimSpeed] == nil && field(fieldID(.swimSpeed))?.currentEditor() == nil && probe.ready
        }
        _ = step(43)
        model.refreshFromHost()
        waitForPack("new observed swim speed") { probe.values[.swimSpeed] == 1.3 && field(fieldID(.swimSpeed))?.stringValue == "130" }
        precondition(window.makeFirstResponder(nil) && step(41) == writes)
        let requestsAfterDrafts = try requestCount(log, "set_value", sink: logSink)
        precondition(requestsAfterDrafts == requestsBeforeDrafts, "retired numeric draft dispatched")

        let kept = draft("250", in: fieldID(.swimSpeed))
        waitForPack("previous observation settles before reactivation") { probe.ready && probe.context.session.hasNothingPending }
        let readsBeforeReturn = try requestCount(log, "status", sink: logSink)
        model.hostDidBecomeActive()
        waitForPack("a reading after returning to the trainer") {
            probe.ready && probe.context.session.hasNothingPending &&
                (try? requestCount(log, "status", sink: logSink)) == readsBeforeReturn + 1
        }
        precondition(kept.string == "250" && field(fieldID(.swimSpeed))?.currentEditor() === kept, "returning to the trainer dropped a typed value")
        // Focusing the field again would end this edit and submit it. Type the observed value back instead.
        kept.insertText("130", replacementRange: NSRange(location: 0, length: kept.string.utf16.count))
        precondition(window.makeFirstResponder(nil) && step(41) == writes)

        // Real resource picker and save ownership, not a test-injected count.
        let prefix = "trainer.resource.ownedItems"
        waitForPack("actual owned item editor") {
            descendants(expanded).contains { ($0 as? NSPopUpButton)?.accessibilityIdentifier() == prefix + ".item" }
        }
        let popup = descendants(expanded).compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityIdentifier() == prefix + ".item" }!
        let ore = popup.openedItems.first { $0.representedObject as? String == "inventory/1015001" }!
        precondition(ore.isEnabled && NSApp.sendAction(ore.action!, to: ore.target, from: ore))
        waitForPack("owned ore count") { field(prefix + ".amount")?.stringValue == "4" && field(prefix + ".amount")?.isEnabled == true }
        let staleItem = popup.openedItems.first { item in
            guard let id = item.representedObject as? String else { return false }
            return id != "inventory/1015001" && item.isEnabled
        }!
        let itemRequestsBefore = try requestCount(log, "set_item_count", sink: logSink)
        // Returning to the trainer reads the same save again. A typed amount stays, whatever the new count is.
        _ = draft("99", in: prefix + ".amount")
        // An activation asks nothing while an earlier answer still settles.
        waitForPack("the first item reading settles") { probe.ready && probe.context.session.hasNothingPending }
        let itemReads = try requestCount(log, "observe_items", sink: logSink)
        _ = step(33)
        model.hostDidBecomeActive()
        waitForPack("the same save's items again") {
            probe.ready && probe.context.session.hasNothingPending && field(prefix + ".amount")?.isEnabled == true &&
                (try? requestCount(log, "observe_items", sink: logSink)) == itemReads + 1
        }
        precondition(probe.itemCount(probe.catalog.first { $0.id == "inventory/1015001" }!) == 9 && field(prefix + ".amount")?.stringValue == "99", "a new reading dropped the typed amount")
        _ = draft("99", in: prefix + ".amount")
        _ = step(34)
        model.refreshFromHost()
        waitForPack("replacement save owns the item") {
            field(prefix + ".amount")?.stringValue == "9" && field(prefix + ".amount")?.currentEditor() == nil && probe.ready
        }
        let replacementPopup = descendants(expanded).compactMap { $0 as? NSPopUpButton }.first {
            $0.accessibilityIdentifier() == prefix + ".item"
        }!
        func currentResourceItem() -> NSMenuItem? {
            replacementPopup.openedItems.first {
                ($0.representedObject as? String) == (staleItem.representedObject as? String) && $0 !== staleItem && $0.isEnabled
            }
        }
        waitForPack("replacement owner's native resource item") { currentResourceItem() != nil }
        let currentItem = currentResourceItem()!
        let selectedAfterReplacement = (replacementPopup.cell as? NSPopUpButtonCell)?.menuItem?.title
        let currentTarget = currentItem.target!
        precondition(currentItem !== staleItem && currentItem.isEnabled
                     && NSApp.sendAction(staleItem.action!, to: currentTarget, from: staleItem),
                     "could not deliver a retained sender to the current native menu target")
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition((replacementPopup.cell as? NSPopUpButtonCell)?.menuItem?.title == selectedAfterReplacement
                     && field(prefix + ".amount")?.stringValue == "9",
                     "a native item from the last resource owner changed the selected resource")
        let released = window.makeFirstResponder(nil), held = step(29), written = step(41) - writes
        precondition(released && held == 9 && written == 0, "an item draft of the last save: focus left \(released), \(held) ore, \(written) value edits")
        let itemRequestsAfter = try requestCount(log, "set_item_count", sink: logSink)
        precondition(itemRequestsAfter == itemRequestsBefore, "retired item draft dispatched")

        // A save that opens while the items are read gets one read of its own, without another command.
        _ = step(28)
        model.refreshFromHost()
        waitForPack("no ore left") { field(prefix + ".amount")?.stringValue == "0" && probe.ready && probe.context.session.hasNothingPending }
        let replaced = log.deletingLastPathComponent().appendingPathComponent("save.replaced")
        setenv("MGT_DAVE_FIXTURE_REPLACED", replaced.path, 1)
        precondition(FileManager.default.createFile(atPath: replaced.path, contents: nil))
        let readsBeforeReplacement = try requestCount(log, "observe_items", sink: logSink)
        model.refreshFromHost()
        waitForPack("the new save's own items") {
            field(prefix + ".amount")?.stringValue == "9" && field(prefix + ".amount")?.isEnabled == true && probe.ready
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let readsAfterReplacement = try requestCount(log, "observe_items", sink: logSink)
        precondition(!FileManager.default.fileExists(atPath: replaced.path) && readsAfterReplacement == readsBeforeReplacement + 2,
                     "\(readsAfterReplacement - readsBeforeReplacement) item reads for a replaced save")

        // The configuration is separate from measured speed while a game
        // script owns the clock, then the native keep plan reapplies it.
        enter("150", in: "trainer.speed.gameSpeed.field")
        waitForPack("actual speed set") { probe.values[.gameSpeed] == 1.5 && probe.ready }
        _ = step(44)
        enter("125", in: "trainer.speed.gameSpeed.field")
        waitForPack("desired speed while clock is blocked") {
            model.number("gameSpeed") == 1.25 && probe.control("gameSpeed")?.readback?.value == nil && probe.ready
        }
        var pendingSound: TrainerHotkeyFeedback?
        var pendingStep: Bool?
        model.performShortcut("increaseGameSpeed", play: { pendingSound = $0 }, receipt: { pendingStep = $0 })
        waitForPack("configured shortcut while clock is blocked") {
            pendingSound != nil && pendingStep != nil && model.number("gameSpeed") == 1.35 && probe.ready
        }
        precondition(pendingSound == .deferred && pendingStep == false && probe.control("gameSpeed")?.readback?.value == nil,
                     "The connected clock is unavailable. The shortcut must defer without repeating.")
        precondition(step(0) % 100 == 15)
        _ = step(45)
        model.refreshFromHost()
        waitForPack("game releases its clock") { probe.values[.gameSpeed] == 1.35 && probe.ready }
        let speedRequests = try requestCount(log, "set_game_speed", sink: logSink)
        enter("135%", in: "trainer.speed.gameSpeed.field")
        let unchanged = try requestCount(log, "set_game_speed", sink: logSink)
        precondition(unchanged == speedRequests)
        enter("", in: "trainer.speed.gameSpeed.field")
        waitForPack("empty speed restores game time") { probe.values[.gameSpeed] == 1 && probe.ready }

        // Current, explicitly completed Float32 speed receipts continue a
        // held step; the configured coefficient is the actual game clock.
        var speedSound: TrainerHotkeyFeedback?
        var speedStep: Bool?
        model.performShortcut("increaseGameSpeed", play: { speedSound = $0 }, receipt: { speedStep = $0 })
        waitForPack("confirmed native speed shortcut") {
            speedStep != nil && speedSound != nil && probe.ready
        }
        precondition(speedStep == true && speedSound == .completed && probe.values[.gameSpeed] == 1.1 &&
                     model.services.feedback.notice?.text.key == "host.hotkeys.speedTarget")

        // Explicit receipts, not old cached availability, own shortcut feedback.
        probe.disableAll()
        waitForPack("disable all native features") { probe.active.isEmpty && probe.ready }
        var sounds: [TrainerHotkeyFeedback] = []
        model.performShortcut("oxygen", play: { sounds.append($0) })
        waitForPack("native shortcut receipt") {
            sounds == [.enabled] && probe.active.contains("oxygen") && probe.ready && probe.context.session.hasNothingPending
        }
        let statusReads = try requestCount(log, "status", sink: logSink)
        RunLoop.current.run(until: Date().addingTimeInterval(1.8))
        let idleReads = try requestCount(log, "status", sink: logSink)
        precondition(idleReads == statusReads, "connected-idle Host polling returned")
        let sceneReads = try requestCount(log, "observe_scene", sink: logSink)
        precondition(sceneReads == 0, "the Workbench sent a legacy scene read")
        probe.disableAll()
        waitForPack("clear before restaurant") { probe.active.isEmpty && probe.ready }
        _ = step(14)
        _ = step(15)
        model.refreshFromHost()
        waitForPack("real restaurant stamina") { probe.values[.stamina] == 1 && probe.ready }
        let beforeService = step(41)
        enter("150%", in: fieldID(.stamina))
        precondition(step(41) == beforeService)
        enter("50", in: fieldID(.stamina))
        waitForPack("actual restaurant percentage") { probe.values[.stamina] == 0.5 && probe.ready }
        precondition(step(17) == 5050 && step(41) == beforeService + 1)
        press("trainer.lock.infiniteStamina")
        waitForPack("active stamina debit guard has no refill floor") {
            probe.active.contains("infiniteStamina") && probe.control("stamina")?.minimum?.number == 0 && probe.ready
        }
        enter("0%", in: fieldID(.stamina))
        waitForPack("explicit empty stamina remains active") { probe.values[.stamina] == 0 && probe.active.contains("infiniteStamina") && probe.ready }
        precondition(step(17) == 5000 && step(41) == beforeService + 2)
        sounds.removeAll()
        model.performShortcut("oxygen", play: { sounds.append($0) })
        waitForPack("scene-ineligible shortcut is a confirmed deferred setting") {
            sounds == [.deferred] && probe.desired("oxygen") && !probe.active.contains("oxygen") && probe.ready
        }

        // Quitting ends the reads. A save that opens during the last one gets no read of its own.
        _ = step(18)
        model.refreshFromHost()
        waitForPack("the dive's items") { probe.itemCount(probe.catalog.first { $0.id == "inventory/1015001" }!) == 9 && probe.ready }
        let context = probe.context

        // Real optional getter loss/return and save replacement exercise
        // the shipped Worker's owner proof. Keep the model-seam receipt only
        // for the existing dynamic-floor and termination checks.
        let stagedMetric = probe.metric(.swimSpeed), stagedLock = stagedMetric.lock!
        let originalSpeed = probe.values[.swimSpeed]!
        func observeForStaging() -> BackendReply {
            var report: BackendReply?
            // A resource observation is complete but does not itself schedule
            // another read. Exercise the precise idle-receipt boundary.
            context.session.send(commandName: "observe_items", connected: true, operation: "host.refreshStatus",
                                 announceSuccess: false, reply: { report = $0 })
            waitForPack("accepted staging baseline") { report?.success == true && context.session.hasNothingPending }
            return report!
        }
        func withhold(_ report: BackendReply) {
            let missing = report.fixtureMetricReport { controls in
                controls[stagedMetric.id]?.removeValue(forKey: "value")
                controls[stagedLock.id]?.removeValue(forKey: "value")
                controls[stagedLock.id]?.removeValue(forKey: "active")
                precondition(controls[stagedMetric.id]?["issue"] == nil && controls[stagedLock.id]?["issue"] == nil)
            }
            precondition(model.applyDecodedBackendReply(missing) && model.metricEditIssue(stagedMetric) == nil)
            probe.setValue(.swimSpeed, 1.5)
            probe.toggleLock(.swimSpeed)
            precondition(model.pendingMetricTarget(stagedMetric.id) == 1.5
                         && model.lockPresentation(stagedLock).phase == .waiting)
        }
        let oldWrites = try requestCount(log, "set_value", sink: logSink), oldLocks = try requestCount(log, "set_lock", sink: logSink)
        let oldGrant = probe.control(stagedMetric.id)?.preEntry
        precondition(oldGrant?.phase == .eligibleOwner)
        _ = step(42)
        model.refreshFromHost()
        waitForPack("real old owner missing getter") {
            probe.values[.swimSpeed] == nil && probe.control(stagedMetric.id)?.preEntry == oldGrant &&
                model.metricEditIssue(stagedMetric) == nil && context.session.hasNothingPending
        }
        probe.setValue(.swimSpeed, 1.5)
        probe.toggleLock(.swimSpeed)
        precondition(model.pendingMetricTarget(stagedMetric.id) == 1.5 &&
                     model.lockPresentation(stagedLock).phase == .waiting)
        _ = step(34) // Actual new save, not a fabricated binding.
        _ = step(43)
        model.refreshFromHost()
        waitForPack("replacement owner never inherits pending metric") {
            probe.values[.swimSpeed] == 1.3 && probe.control(stagedMetric.id)?.preEntry?.token != oldGrant?.token &&
                model.pendingMetricTarget(stagedMetric.id) == nil &&
                !model.lockPresentation(stagedLock).enabled && context.session.hasNothingPending
        }
        let replacementCounts = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(replacementCounts == (oldWrites, oldLocks))

        let invalid = observeForStaging()
        withhold(invalid)
        let newFloor = invalid.fixtureMetricReport { $0[stagedMetric.id]?["minimum"] = 2.0 }
        precondition(model.applyDecodedBackendReply(newFloor))
        waitForPack("new native floor rejects target without arming its lock") {
            model.pendingMetricTarget(stagedMetric.id) == nil && !model.lockPresentation(stagedLock).enabled
        }
        let refusedCounts = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(refusedCounts == (oldWrites, oldLocks))

        let stableGrant = probe.control(stagedMetric.id)?.preEntry
        precondition(stableGrant?.phase == .eligibleOwner)
        _ = step(42)
        model.refreshFromHost()
        waitForPack("actual same-owner optional getter is temporarily absent") {
            probe.values[.swimSpeed] == nil && probe.control(stagedMetric.id)?.preEntry == stableGrant &&
                model.metricEditIssue(stagedMetric) == nil && context.session.hasNothingPending
        }
        probe.setValue(.swimSpeed, 1.5)
        probe.toggleLock(.swimSpeed)
        precondition(model.pendingMetricTarget(stagedMetric.id) == 1.5 &&
                     model.lockPresentation(stagedLock).phase == .waiting)
        let stagedCounts = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(stagedCounts == (oldWrites, oldLocks))
        _ = step(43)
        model.refreshFromHost()
        waitForPack("same-owner staged target then confirmed target lock") {
            probe.values[.swimSpeed] == 1.5 && probe.locked.contains(.swimSpeed) && context.session.hasNothingPending
        }
        let confirmedCounts = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(confirmedCounts == (oldWrites + 1, oldLocks + 1))
        probe.toggleLock(.swimSpeed)
        waitForPack("release staged lock") { !probe.locked.contains(.swimSpeed) && context.session.hasNothingPending }
        probe.setValue(.swimSpeed, originalSpeed)
        waitForPack("restore staged fixture value") { probe.values[.swimSpeed] == originalSpeed && context.session.hasNothingPending }

        // A staged one-shot may not cross termination even if the last in-flight
        // report supplies its same owner and reading. The existing blocked items
        // receipt supplies that last report.
        withhold(observeForStaging())
        let writesBeforeQuit = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(FileManager.default.createFile(atPath: replaced.path, contents: nil))
        let readsBeforeQuit = try requestCount(log, "observe_items", sink: logSink)
        var requests = 0
        let quitting = context.session.observeStatus { previous, current in
            guard !previous.busy, current.busy else { return }
            requests += 1
            // The status is the first request and the items are the second.
            if requests == 2 { DispatchQueue.main.async { context.beginTermination() } }
        }
        model.refreshFromHost()
        waitForPack("the last item read") {
            !FileManager.default.fileExists(atPath: replaced.path) && model.following.ending && !context.session.currentStatus.busy
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        context.session.removeStatusObserver(quitting)
        let readsAfterQuit = try requestCount(log, "observe_items", sink: logSink)
        let writesAfterQuit = (try requestCount(log, "set_value", sink: logSink), try requestCount(log, "set_lock", sink: logSink))
        precondition(readsAfterQuit == readsBeforeQuit + 1, "\(readsAfterQuit - readsBeforeQuit) item reads while quitting")
        precondition(writesAfterQuit == writesBeforeQuit && model.pendingMetricTarget(stagedMetric.id) == nil,
                     "termination released a deferred native mutation")
        var quit = false
        context.prepareForTermination { quit = true }
        waitForPack("quit after the last item read") { quit }
    }

    enum LockPaint { case neutral, orange, purple }

    // Sample only the production padlock's frame, not the metric's colorful icon.
    static func verifyPaint(in host: NSView, identifier: String, expected: LockPaint) {
        waitForPack("Incorrect rendered lock color: \(identifier), expected \(expected)") {
            host.layoutSubtreeIfNeeded()
            guard let window = host.window,
                  let control = nativeAccessibilityControls(host).first(where: { $0.role == "AXButton" && $0.identifier == identifier }) else { return false }
            let rect = host.convert(window.convertFromScreen(control.frame), from: nil).integral
            guard !rect.isEmpty, host.bounds.contains(rect),
                  let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { return false }
            host.cacheDisplay(in: rect, to: bitmap)
            var purple = 0, orange = 0, neutral = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.4 else { continue }
                    let r = pixel.redComponent, g = pixel.greenComponent, b = pixel.blueComponent
                    if b - r > 0.10 && r - g > 0.04 { purple += 1 }
                    if r - g > 0.15 && g - b > 0.14 { orange += 1 }
                    if max(r, max(g, b)) - min(r, min(g, b)) < 0.06 { neutral += 1 }
                }
            }
            switch expected {
            case .neutral: return neutral >= 4 && purple < 4 && orange < 4
            case .orange: return orange >= 4 && purple < 4
            case .purple: return purple >= 4 && orange < 4
            }
        }
    }

}
