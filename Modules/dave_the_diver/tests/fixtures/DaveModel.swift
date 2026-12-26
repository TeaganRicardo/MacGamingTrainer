import Foundation
import SwiftUI

@MainActor func waitFor(_ text: String, _ predicate: () -> Bool) {
    let limit = Date().addingTimeInterval(15)
    while !predicate() && Date() < limit {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    precondition(predicate(), text)
}

@MainActor
func verifyCheatCatalog(searchIDs: [String]) {
    let catalog = DaveTheDiverCheats.catalog
    precondition(catalog.validationErrors().isEmpty, "Invalid Swift catalog")
    let expected: [[String]] = [
        ["oxygen", "toggle", "set_feature", "", "oxygen"],
        ["damage", "toggle", "set_feature", "", "damage"],
        ["ammo", "toggle", "set_feature", "", "ammo"],
        ["infiniteDrones", "toggle", "set_feature", "", "infiniteDrones"],
        ["infiniteTraps", "toggle", "set_feature", "", "infiniteTraps"],
        ["weightless", "toggle", "set_feature", "", "weightless"],
        ["stealth", "toggle", "set_feature", "", "stealth"],
        ["perfectCatch", "toggle", "set_feature", "", "perfectCatch"],
        ["autoHarpoon", "toggle", "set_feature", "", "autoHarpoon"],
        ["freezeFish", "toggle", "set_feature", "", "freezeFish"],
        ["infiniteItems", "toggle", "set_feature", "", "infiniteItems"],
        ["infiniteWasabi", "toggle", "set_feature", "", "infiniteWasabi"],
        ["infiniteStamina", "toggle", "set_feature", "", "infiniteStamina"],
        ["patientCustomers", "toggle", "set_feature", "", "patientCustomers"],
        ["perfectServiceResult", "toggle", "set_feature", "", "perfectServiceResult"],
        ["fishFarmIgnoreDensity", "toggle", "set_feature", "", "fishFarmIgnoreDensity"],
        ["moneyMultiplier", "toggle", "set_feature", "", "moneyMultiplier"],
        ["itemMultiplier", "toggle", "set_feature", "", "itemMultiplier"],
        ["noMaterialConsume", "toggle", "set_feature", "", "noMaterialConsume"],
        ["keepMenuPortions", "toggle", "set_feature", "", "keepMenuPortions"],
        ["waterCrops", "one_shot", "water_crops", "", ""],
        ["ripenCrops", "one_shot", "ripen_crops", "", ""],
        ["breedFish", "one_shot", "breed_fish", "", ""],
        ["oxygenLevel", "value", "set_value", "value", ""],
        ["oxygenCapacity", "value", "set_value", "value", ""],
        ["rounds", "value", "set_value", "value", ""],
        ["magazine", "value", "set_value", "value", ""],
        ["swimSpeed", "value", "set_value", "value", ""],
        ["drones", "value", "set_value", "value", ""],
        ["traps", "value", "set_value", "value", ""],
        ["depthBonus", "value", "set_value", "value", ""],
        ["hitGrace", "value", "set_value", "value", ""],
        ["breathTime", "value", "set_value", "value", ""],
        ["gameSpeed", "value", "set_game_speed", "value", ""],
        ["carryCapacity", "value", "set_value", "value", ""],
        ["gold", "value", "set_value", "value", ""],
        ["bei", "value", "set_value", "value", ""],
        ["chefFlame", "value", "set_value", "value", ""],
        ["followers", "value", "set_value", "value", ""],
        ["wasabi", "value", "set_value", "value", ""],
        ["stamina", "value", "set_value", "value", ""],
        ["lootPrice", "value", "set_value", "value", ""],
        ["cargoPrice", "value", "set_value", "value", ""],
        ["research", "value", "set_value", "value", ""],
        ["trust", "value", "set_value", "value", ""],
        ["serving", "value", "set_value", "value", ""],
        ["likes", "value", "set_value", "value", ""],
        ["charm", "value", "set_value", "value", ""],
        ["tips", "value", "set_value", "value", ""],
        ["otherSales", "value", "set_value", "value", ""],
        ["battery", "value", "set_value", "value", ""],
        ["damageMultiplier", "value", "set_value", "value", ""],
        ["itemCount", "value", "set_value", "value", ""],
        ["moneyMultiplierRate", "value", "set_multiplier", "value", ""],
        ["itemMultiplierRate", "value", "set_multiplier", "value", ""]
    ]
    let actual: [[String]] = catalog.definitions.map {
        [$0.id, $0.kind.rawValue, $0.action.command, $0.action.valueParam ?? "", $0.shortcutID ?? ""]
    }
    precondition(actual == expected, "Backend and Swift catalog differ: \(actual) vs \(expected)")
    let registered = DaveTheDiverShortcutStore.orderedActions.map(\.rawValue)
    let shortcuts = catalog.definitions.compactMap(\.shortcutID) + ["decreaseGameSpeed", "increaseGameSpeed", "disableAll"]
    precondition(registered.sorted() == shortcuts.sorted(), "Shortcut coverage: \(registered) vs \(shortcuts)")
    precondition(Set(searchIDs).count == searchIDs.count, "Duplicate workbench destination")
    for definition in catalog.definitions {
        precondition(searchIDs.contains("daveTheDiver.search." + definition.id),
                     "Missing workbench destination: \(definition.id)")
    }
}

@main struct Main {
    @MainActor static func main() throws {
        if CommandLine.arguments.count == 4 {
            let step = serveDaveFixture()
            let args = CommandLine.arguments
            let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
                executableURL: URL(fileURLWithPath: args[2]), argumentsPrefix: [])))
            let monitor = TrainerTargetProcessMonitor(snapshot: {
                TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: getpid())
            })
            let context = TrainerGameContext<DaveTheDiverGameModule>(
                session: session, backendScriptURL: URL(fileURLWithPath: args[1]),
                logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3])),
                targetMonitor: monitor, localization: TrainerLocalizationStore(defaults: InMemoryDefaults())
            )
            defer { session.stop() }
            let model = context.model
            waitFor("live discovery") { model.liveAvailable && model.hostActionsEnabled }
            precondition(model.connectionMode == .attachable)
            // The compatible game was started externally. Only Core may request the initial connection.
            waitFor("automatic connection to existing session") { model.connected && model.hostActionsEnabled }
            let oxygen = DaveTheDiverCheats.toggles.first { $0.id == "oxygen" }!
            let ammo = DaveTheDiverCheats.toggles.first { $0.id == "ammo" }!
            precondition(model.values.count == 22 && model.values[.oxygenLevel] == 40 && model.values[.rounds] == 4)
            precondition(model.values[.gold] == 100 && step(20) == 100 && model.locked.isEmpty)
            model.toggleLock(.gold)
            waitFor("lock observed gold") { model.locked.contains(.gold) }
            _ = step(25)
            precondition(step(20) == 100)
            model.toggleLock(.gold)
            waitFor("unlock gold") { model.locked.isEmpty }
            _ = step(25)
            precondition(step(20) == 88)
            precondition(model.values[.traps] == 0 && model.baseRounds == 6)
            let rates: [(DaveValue, Double)] = [
                (.oxygenLevel, 60), (.oxygenCapacity, 110), (.rounds, 6), (.magazine, 12),
                (.swimSpeed, 1.25), (.drones, 4), (.traps, 2), (.depthBonus, 80), (.hitGrace, 3),
                (.damageMultiplier, 2), (.damageMultiplier, 1),
                (.battery, 90), (.carryCapacity, 250.5), (.lootPrice, 2.5), (.cargoPrice, 2),
                (.breathTime, 2.5), (.gameSpeed, 2), (.gameSpeed, 1), (.oxygenLevel, 40), (.rounds, 4)
            ]
            for (field, value) in rates {
                model.setValue(field, value)
                waitFor("metric readback " + field.rawValue) { model.values[field] == value && model.hostActionsEnabled }
            }
            model.setValue(.rounds, 13)
            model.setValue(.drones, 1.5)
            model.setValue(.oxygenLevel, 0)
            model.setValue(.gameSpeed, 6)
            precondition(model.hostActionsEnabled && step(0) == 400410)
            model.performShortcut("increaseGameSpeed")
            waitFor("faster") { model.editorText(.gameSpeed) == "110" && model.hostActionsEnabled }
            model.performShortcut("decreaseGameSpeed")
            waitFor("normal") { model.values[.gameSpeed] == 1 && model.hostActionsEnabled }
            precondition(model.shortcuts.chord(.disableAll) == TrainerHotkeyLayout.disableAllChord)
            precondition(model.shortcuts.chord(.increaseGameSpeed).keyCode == 24 && model.shortcuts.chord(.decreaseGameSpeed).keyCode == 27)
            model.performShortcut("infiniteDrones")
            waitFor("drones") { model.active == ["infiniteDrones"] && model.hostActionsEnabled }
            model.performShortcut("infiniteTraps")
            waitFor("traps") { model.active.count == 2 && model.hostActionsEnabled }
            _ = step(11)
            precondition(step(12) == 402)
            model.disableAll()
            waitFor("release supplies") { model.active.isEmpty && model.hostActionsEnabled }
            _ = step(11)
            precondition(step(12) == 301)
            model.performShortcut("infiniteItems")
            waitFor("battery") { model.active == ["infiniteItems"] && model.hostActionsEnabled }
            _ = step(22)
            precondition(step(24) == 90)
            _ = step(23)
            model.setValue(.battery, 100)
            waitFor("replacement tool") { model.values[.battery] == 25 && model.active == ["infiniteItems"] && model.hostActionsEnabled }
            precondition(step(24) == 25)
            let tools = DaveTheDiverCheats.catalog.definition(id: "infiniteItems")!
            _ = step(37)
            model.refreshFromHost()
            waitFor("switch from battery to last mine") {
                model.values[.battery] == nil && model.values[.itemCount] == 1 && model.hostActionsEnabled
            }
            precondition(model.featurePresentation(tools).tint(using: .standard) == TrainerTheme.standard.accent)
            _ = step(38)
            precondition(step(39) == 1)
            model.setValue(.itemCount, 2)
            waitFor("adjust mine count") { model.values[.itemCount] == 2 && model.hostActionsEnabled }
            model.setValue(.itemCount, 1)
            waitFor("last mine while active") { model.values[.itemCount] == 1 && model.hostActionsEnabled }
            model.disableAll()
            waitFor("release tools") { model.active.isEmpty && model.hostActionsEnabled }
            _ = step(38)
            precondition(step(39) == 0)
            _ = step(23)
            model.refreshFromHost()
            waitFor("battery again") { model.values[.battery] == 25 && model.hostActionsEnabled }
            for key in ["weightless", "stealth", "perfectCatch", "autoHarpoon", "freezeFish"] {
                model.performShortcut(key)
                waitFor("dive action " + key) { model.active.contains(key) && model.hostActionsEnabled }
            }
            let fishing: Int32 = 256 | 512 | (1 << 15) | (1 << 16)
            precondition(step(13) == (fishing | 128) && model.valueReason(.carryCapacity) == nil)
            precondition(model.values[.carryCapacity] == 250.5)
            model.setValue(.carryCapacity, 275)
            waitFor("edit while ignoring weight") { model.values[.carryCapacity] == 275 && model.hostActionsEnabled }
            precondition(model.active.contains("weightless"))
            model.performShortcut("weightless")
            waitFor("release weight") { model.values[.carryCapacity] == 275 && !model.active.contains("weightless") && model.hostActionsEnabled }
            precondition(step(13) == fishing)
            let diveGeneration = model.editGeneration
            _ = step(14)
            model.refreshFromHost()
            waitFor("boat") { model.values[.gold] == 111 && model.hostActionsEnabled }
            precondition(model.editGeneration != diveGeneration && model.active.isEmpty && step(13) == 0)
            precondition(model.switches["freezeFish"]!.desired && model.switches["perfectCatch"]!.desired)
            precondition(model.values[.oxygenLevel] == nil && model.values[.wasabi] == nil)
            let balances: [(DaveValue, Double)] = [
                (.gold, 9999999), (.bei, 321), (.chefFlame, 8), (.followers, 1000), (.research, 30), (.trust, 15)
            ]
            for (field, desired) in balances {
                model.setValue(field, desired)
                waitFor("balance " + field.rawValue) { model.values[field] == desired && model.hostActionsEnabled }
            }
            model.setValue(.gold, -1)
            model.setValue(.bei, 1.1)
            model.setValue(.gold, 10000000)
            precondition(step(20) == 9999999 && model.hostActionsEnabled)
            // Owned items arrive once after the connection and again with each scene.
            let items = try! DaveItem.shipped.get().items
            let ore = items.first { $0.id == "inventory/1015001" }!, fish = items.first { $0.id == "ingredients/1023001" }!
            waitFor("owned items") { model.itemCount(ore) == 4 && model.hostActionsEnabled }
            precondition(model.itemCount(fish) == 12 && model.itemCounts["jungleItems"]?.count == 4094)
            let absent = items.first { $0.store == "seaPeople" }!
            precondition(model.itemCount(absent) == nil && model.itemReason(absent)?.key == "daveTheDiver.status.storage")
            for (count, kept) in [(40, 40), (5000, 99), (0, 0), (7, 7)] {
                model.setItem(ore, count: count)
                waitFor("item count \(count)") { model.itemCount(ore) == kept && model.hostActionsEnabled }
                precondition(step(29) == kept)
            }
            model.setItem(ore, count: 10000)
            model.setItem(ore, count: 7)
            precondition(model.hostActionsEnabled)
            model.setItem(fish, count: 3)
            waitFor("refused item") { step(30) == 1 && model.hostActionsEnabled }
            precondition(model.connected && model.itemCount(fish) == 12)
            _ = step(28)
            model.refreshFromHost()
            waitFor("manual refresh reads items again") { model.itemCount(ore) == 0 && model.hostActionsEnabled }
            // Another save opens before the trainer observes it. A count chosen from
            // the old save's items is refused, and the new save's items appear.
            _ = step(34)
            model.setItem(ore, count: 40)
            waitFor("items of the replacement save") { model.itemCount(ore) == 9 && model.hostActionsEnabled }
            precondition(model.connected && step(29) == 9)
            model.setItem(ore, count: 0)
            waitFor("item edit in the replacement save") { model.itemCount(ore) == 0 && model.hostActionsEnabled }
            precondition(step(29) == 0)
            let ripen = DaveTheDiverCheats.farmActions.first { $0.id == "ripenCrops" }!
            let breed = DaveTheDiverCheats.farmActions.first { $0.id == "breedFish" }!
            precondition(model.actionReason(ripen) == nil && model.actionReason(breed)?.key == "daveTheDiver.status.fishFarm")
            model.run(ripen)
            model.run(breed)
            waitFor("one harvest") { step(27) == 1 && model.hostActionsEnabled }
            // Gains follow their switch across scenes. A rate alone changes nothing.
            model.setRate(.moneyMultiplier, 4)
            waitFor("staged rate") { model.rate(.moneyMultiplier) == 4 && model.hostActionsEnabled }
            precondition(step(26) == 10100 && model.active.isEmpty)
            model.performShortcut("itemMultiplier")
            waitFor("item gain") { model.active == ["itemMultiplier"] && model.hostActionsEnabled }
            precondition(step(26) == 10200)
            model.setRate(.itemMultiplier, 3.5)
            model.performShortcut("moneyMultiplier")
            waitFor("both gains") { model.active == ["itemMultiplier", "moneyMultiplier"] && model.hostActionsEnabled }
            precondition(model.rate(.itemMultiplier) == 3.5 && step(26) == 40350)
            model.toggleLock(.gold)
            waitFor("locked before save switch") { model.locked == [.gold] && model.hostActionsEnabled }
            _ = step(19)
            precondition(step(20) == 200) // Native upkeep already ran, without a Host refresh.
            model.setValue(.gold, 42)
            waitFor("replacement profile rejected") { model.values[.gold] == 200 && model.hostActionsEnabled }
            precondition(step(20) == 200 && model.locked.isEmpty)
            precondition(model.active == ["itemMultiplier", "moneyMultiplier"] && step(26) == 40350)
            model.disableAll()
            waitFor("release gains") { model.active.isEmpty && model.hostActionsEnabled }
            precondition(step(26) == 10100 && model.rate(.itemMultiplier) == 2)
            _ = step(15)
            model.performShortcut("patientCustomers")
            waitFor("enter service without activating MGT") { model.active == ["patientCustomers"] && model.hostActionsEnabled }
            precondition(step(13) == 4096 && model.bounds(.wasabi).upperBound == 12)
            model.performShortcut("noMaterialConsume")
            waitFor("material costs only") { model.active.contains("noMaterialConsume") && model.hostActionsEnabled }
            precondition(step(40) == 1)
            model.performShortcut("keepMenuPortions")
            waitFor("keep listed portions") { model.active.contains("keepMenuPortions") && model.hostActionsEnabled }
            precondition(step(40) == 1)
            model.performShortcut("noMaterialConsume")
            waitFor("keep portions alone") { model.active == ["patientCustomers", "keepMenuPortions"] && model.hostActionsEnabled }
            precondition(step(40) == 1)
            model.setValue(.wasabi, 13)
            precondition(model.hostActionsEnabled && step(17) == 5100)
            let service: [(DaveValue, Double)] = [(.wasabi, 9), (.stamina, 0.75), (.serving, 420), (.likes, 86),
                                                  (.charm, 180), (.tips, 777), (.otherSales, 2500)]
            for (field, desired) in service {
                model.setValue(field, desired)
                waitFor(field.rawValue) { model.values[field] == desired && model.hostActionsEnabled }
            }
            _ = step(21)
            model.setValue(.tips, 500)
            waitFor("replacement report rejected") { model.values[.tips] == 14 && model.hostActionsEnabled }
            for key in ["infiniteWasabi", "infiniteStamina"] {
                model.performShortcut(key)
                waitFor(key) { model.active.contains(key) && model.hostActionsEnabled }
            }
            _ = step(16)
            precondition(step(17) == 9075)
            model.disableAll()
            waitFor("release restaurant effects") { model.active.isEmpty && model.hostActionsEnabled }
            _ = step(16)
            precondition(step(17) == 8050 && step(13) == 0 && step(40) == 0)
            _ = step(18)
            model.refreshFromHost()
            waitFor("return to dive") { model.values[.oxygenLevel] == 40 && model.hostActionsEnabled }
            precondition(model.values[.wasabi] == nil && model.values[.stamina] == nil)
            model.showShortcuts = true
            model.performShortcut("oxygen")
            precondition(model.hostActionsEnabled && step(7) == 0)
            model.showShortcuts = false
            precondition(step(9) == 400410)
            model.refreshFromHost()
            waitFor("entry protection") { model.available == DaveTheDiverCheats.everywhere && model.hostActionsEnabled }
            model.performShortcut("oxygen")
            waitFor("still protected") { model.switches["oxygen"]!.desired && !model.available.contains("oxygen") && model.hostActionsEnabled }
            precondition(step(7) == 0 && step(8) == 33)
            precondition(step(10) == 400410)
            // The protection drops and maintenance arms the switch without a second click.
            precondition(step(7) == 1 && step(8) == 1)
            model.refreshFromHost()
            waitFor("readback") { model.active == ["oxygen"] && model.hostActionsEnabled }
            precondition(step(0) == 400410 && step(7) == 1 && step(8) == 1)
            model.performShortcut("damage")
            waitFor("independent protection") { model.active == ["oxygen", "damage"] && model.hostActionsEnabled }
            precondition(step(8) == 33 && step(7) == 2)
            model.performShortcut("disableAll")
            waitFor("all off") { model.active.isEmpty && model.connected && model.hostActionsEnabled }
            precondition(step(8) == 0 && step(7) == 4)
            model.toggle(oxygen)
            waitFor("lock again") { model.active == ["oxygen"] && model.hostActionsEnabled }
            precondition(step(10) == 400410)
            model.refreshFromHost()
            waitFor("game cleared lock, desired restored") { model.active == ["oxygen"] && model.hostActionsEnabled }
            precondition(step(8) == 1 && step(7) == 6)
            model.toggle(ammo)
            waitFor("ammo enabled") { model.active.contains("ammo") && model.hostActionsEnabled }
            precondition(step(1) == 400410 && step(7) == 6 && step(2) == 400110)
            model.refreshFromHost()
            waitFor("weapon change") { model.values[.rounds] == 1 && model.active == ["oxygen", "ammo"] && model.hostActionsEnabled }
            model.toggle(ammo)
            waitFor("release new weapon") { model.active == ["oxygen"] && model.hostActionsEnabled }
            model.setValue(.gameSpeed, 0.5)
            waitFor("half speed") { model.values[.gameSpeed] == 0.5 && model.hostActionsEnabled }
            precondition(step(0) == 400105)
            model.setValue(.gameSpeed, 1.5)
            waitFor("one speed at a time") { model.active == ["oxygen", "gameSpeed"] && model.values[.gameSpeed] == 1.5 && model.hostActionsEnabled }
            precondition(step(0) == 400115 && step(3) == 400100 && step(6) == 100 && step(4) == 200115)
            model.refreshFromHost()
            waitFor("replacement") { model.values[.oxygenLevel] == 20 && model.active == ["oxygen", "gameSpeed"] }
            model.disableAll()
            waitFor("release new diver") { model.active.isEmpty && model.hostActionsEnabled }
            model.setValue(.gameSpeed, 0.5)
            waitFor("before disconnect") { model.values[.gameSpeed] == 0.5 && model.hostActionsEnabled }
            model.toggleLock(.gold)
            waitFor("lock gold before disconnect") { model.locked == [.gold] && model.hostActionsEnabled }
            model.setValue(.gold, 333)
            waitFor("edit locked gold before disconnect") { model.values[.gold] == 333 && model.hostActionsEnabled }
            context.performConnectionAction()
            waitFor("disconnect") { !model.connected && model.active.isEmpty && model.locked.isEmpty && model.hostActionsEnabled }
            precondition(step(0) == 200110)
            _ = step(25)
            precondition(step(20) == 321)
            model.refreshFromHost()
            waitFor("manual disconnect sticks") { !model.connected && model.hostActionsEnabled }
            context.performConnectionAction()
            waitFor("manual reconnect") { model.connected && model.hostActionsEnabled }
            precondition(model.active == ["gameSpeed"] && model.values[.gameSpeed] == 0.5)
            precondition(model.locked == [.gold] && model.values[.gold] == 333)
            context.performConnectionAction()
            waitFor("disconnect before replacement") { !model.connected && model.hostActionsEnabled }
            _ = step(35) // Native tick observes a confirmed unload while disconnected.
            _ = step(36) // The replacement uses the original hash and object identity.
            context.performConnectionAction()
            waitFor("reconnect to replacement save") { model.connected && model.hostActionsEnabled }
            precondition(model.locked.isEmpty && model.values[.gold] == 200 && step(20) == 200)
            precondition(model.active == ["gameSpeed"] && model.values[.gameSpeed] == 0.5)
            model.disableAll()
            waitFor("release restored speed and lock") { model.active.isEmpty && model.locked.isEmpty && model.hostActionsEnabled }
            // A game that is loading starts nothing before the worker's deadline.
            // Neither a read nor an edit may then end the connection or block writes.
            waitFor("items before loading") { model.itemCount(ore) == 0 && model.hostActionsEnabled }
            let quiet = step(7)
            context.feedback.clearNotice()
            _ = step(31)
            _ = step(33)
            model.refreshFromHost()
            waitFor("read while loading") { !model.backendStatus.busy && model.canRefreshFromHost }
            precondition(model.connected && model.values[.oxygenLevel] == 20)
            // The item read that follows is withdrawn too. Nobody asked for it, so it
            // stays silent and marks the items stale for the next explicit observation.
            let withdrawn = Date().addingTimeInterval(3)
            waitFor("item read while loading") {
                precondition(model.connected && context.feedback.notice == nil)
                return Date() > withdrawn
            }
            precondition(model.itemCount(ore) == 0)
            _ = step(32)
            // Loading is not a new Host observation. The model retains its last
            // accepted count; an idle poll must not discover the changed value.
            RunLoop.current.run(until: Date().addingTimeInterval(1.8))
            precondition(model.itemCount(ore) == 0 && model.connected && context.feedback.notice == nil)
            model.hostDidBecomeActive()
            waitFor("items after activation") { model.itemCount(ore) == 9 && model.hostActionsEnabled }
            _ = step(31)
            model.toggle(oxygen)
            precondition(model.switches["oxygen"]!.enabled)
            waitFor("edit while loading") { !model.switches["oxygen"]!.enabled && model.hostActionsEnabled }
            precondition(model.connected && !model.backendStatus.requiresTargetRestart && model.unavailableReason(.setValue) == nil)
            _ = step(32)
            model.refreshFromHost()
            waitFor("loaded") { !model.backendStatus.busy && model.active.isEmpty && model.hostActionsEnabled }
            precondition(model.connected && !model.switches["oxygen"]!.desired && step(7) == quiet && step(8) == 0)
            model.toggle(oxygen)
            waitFor("edit after loading") { model.active == ["oxygen"] && model.hostActionsEnabled }
            precondition(step(7) == quiet + 1 && step(8) == 1)
            model.disableAll()
            waitFor("release after loading") { model.active.isEmpty && model.hostActionsEnabled }
            // The engine changes scale but returns after the worker deadline.
            precondition(step(5) == 200110)
            model.setValue(.gameSpeed, 0.5)
            waitFor("unknown blocks writes") { model.backendStatus.requiresTargetRestart && !model.connected }
            let restartToken = TrainerTextToken(key: "host.backend.admission.targetRestartRequired")
            precondition(context.feedback.currentIssues.filter { $0.id == "target-restart" }.map(\.text) == [restartToken])
            precondition(model.connectionDetailText == restartToken && model.unavailableReason(.connect) == restartToken)
            let warningText = TrainerLocalizationStore(defaults: InMemoryDefaults())
            warningText.registerModulePresentation(prefix: DaveTheDiverGameModule.presentationKeyPrefix) {
                DaveTheDiverGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            func warningNamesAction() -> Bool {
                [(TrainerPresentationLanguage.en, "Game Speed: "), (.zhCN, "游戏速度：")].allSatisfy { language, name in
                    warningText.language = language
                    return warningText.string(model.backendStatus.errorText).hasPrefix(name)
                }
            }
            precondition(warningNamesAction(), "unknown result does not name its action: \(model.backendStatus.errorText)")
            // Disconnected toggles stage preferences only. The same command against
            // a live target and any attempt to reconnect must remain blocked.
            precondition(model.backendStatus.admissionIssue(for: DaveTheDiverCommand.setFeature, connected: true) != nil)
            precondition(model.unavailableReason(.connect) != nil && model.unavailableReason(.setValue) != nil)
            precondition(model.featureReason("oxygen") == nil && model.canRefreshFromHost)
            let protectedBefore = step(8), switchesBefore = step(7)
            model.toggle(oxygen)
            waitFor("offline intent after unknown") { model.switches["oxygen"]!.desired && !model.backendStatus.busy }
            precondition(!model.connected && model.active.isEmpty && step(8) == protectedBefore && step(7) == switchesBefore)
            precondition(context.backendRestartAllowed)
            context.restartBackend()
            waitFor("backend restart after unknown") { model.backendStatus.backendAvailable && !model.backendStatus.busy }
            waitFor("inventory after unknown") { model.sources.count == 2 }
            waitFor("persisted restart block") {
                model.liveAvailable && model.canRefreshFromHost && model.sources.count == 2
            }
            precondition(model.connectionDetailText == restartToken)
            precondition(context.feedback.currentIssues.filter { $0.id == "target-restart" }.map(\.text) == [restartToken],
                         "Worker restart hid Core's unresolved target blocker")
            precondition(warningNamesAction(), "a restarted worker lost the action's name: \(model.backendStatus.errorText)")
            precondition(!model.connected && !model.hostActionsEnabled && model.unavailableReason(.setValue) != nil)
            precondition(model.switches["oxygen"]!.desired && model.active.isEmpty && model.featureReason("oxygen") == nil)
            precondition(step(8) == protectedBefore && step(7) == switchesBefore)
            precondition(step(0) == 200110)
            return
        }

        let args = CommandLine.arguments
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        // Render the actual header with its icon, status column and production insets.
        let game = DaveTheDiverGameModule.descriptor
        let appearance = DaveTheDiverGameModule.presentation
        precondition(game.displayName == "DAVE THE DIVER" && appearance.sidebarIcon != nil)
        let theme = TrainerTheme.standard
        let previewSwitch = DaveSwitch()
        let request = previewSwitch.enqueue(true)
        precondition(previewSwitch.enabled && !previewSwitch.active)
        previewSwitch.observe(desired: true, available: false, active: false)
        previewSwitch.settle(request)
        for attached in [false, true] {
            let waiting = previewSwitch.presentation(connected: attached, issue: nil)
            precondition(waiting.tint(using: theme) == theme.warning)
        }
        previewSwitch.observe(desired: true, available: true, active: true)
        precondition(previewSwitch.presentation(connected: true, issue: nil).tint(using: theme) == theme.accent)
        previewSwitch.observe(desired: nil, available: false, active: false)
        precondition(previewSwitch.enabled && !previewSwitch.active)
        var stateLog = DaveRuntimeLog()
        let event: [String: Any] = [
            "connected": true, "region": 1, "desired": ["freezeFish", "perfectCatch"],
            "values": ["gold": 505050, "drones": 0], "frozenFish": 4, "removedStops": 3
        ]
        let bytes = try JSONSerialization.data(withJSONObject: event)
        let decoded = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        let line = stateLog.observation(decoded)!
        precondition(line.contains("frozen=4 removedStops=3") && line.contains("drones=empty"))
        precondition(!line.contains("505050") && stateLog.observation(decoded) == nil)
        for (values, condition) in [([String: Int](), "absent"), (["wasabi": 0], "empty"), (["wasabi": 12], "ready")] {
            let service: [String: Any] = ["connected": true, "region": 2, "values": values]
            precondition(stateLog.observation(service)?.contains("wasabi=" + condition) == true)
        }
        let loss: [String: Any] = ["connected": false, "statusIssue": "readback"]
        precondition(stateLog.observation(loss) == "DaveState disconnected cause=readback" && stateLog.observation(loss) == nil)
        precondition(stateLog.observation(["connected": false, "statusIssue": "private"]) == nil)
        @MainActor func headerHeight(_ width: CGFloat) -> CGFloat {
            let token = TrainerTextToken(key: "host.connectGame")
            let card = TrainerSidebarCard(
                descriptor: game, presentation: appearance, connected: false, busy: false, targetRunning: false,
                operationToken: token, statusToken: token, detailToken: token, selected: false
            ) { EmptyView() }
                .frame(width: width)
                .trainerTheme(theme)
                .environmentObject(localization)
            return NSHostingView(rootView: card).fittingSize.height
        }
        let normal = headerHeight(theme.sidebarWidth - 2 * theme.sidebarPadding)
        let wide = headerHeight(theme.sidebarWidth * 2)
        precondition(wide > 0 && normal == wide, "Header wraps at sidebar width (\(normal) vs \(wide))")
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: args[2]), argumentsPrefix: [])))
        var observed = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        let monitor = TrainerTargetProcessMonitor(snapshot: { observed })
        let context = TrainerGameContext<DaveTheDiverGameModule>(
            session: session, backendScriptURL: URL(fileURLWithPath: args[1]),
            logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3])),
            targetMonitor: monitor, localization: localization
        )
        defer { session.stop() }
        let model = context.model
        let manager = context.saveManager
        waitFor("initial inventory") { model.sources.count == 2 && !manager.busy && model.hostActionsEnabled }
        precondition(context.canOpenSaveManagementFromHost && !model.connected && model.connectionMode == .offlineOnly)
        precondition(!context.connectionStatusCard(onLaunch: nil).primaryActionEnabled)
        precondition(model.sources.map(\.detail.arguments) == [["4", "2"], ["2", "1"]])
        // An unmodified install gets the Host Launch action without a setup override.
        model.applyBackendPayload(["connected": false, "liveAvailable": false, "directState": "absent",
                                   "preparation": "stock", "canLaunch": true])
        let launchCard = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
        precondition(model.primaryConnectionAction == nil && model.confirmSetup == nil)
        precondition(launchCard.primaryActionTitleKey == "host.launchGame" && launchCard.primaryActionEnabled)
        model.applyBackendPayload(["connected": false, "liveAvailable": false, "directState": "absent",
                                   "preparation": "missing", "canLaunch": false])
        precondition(model.launchActionFromHost == nil && !model.liveAvailable)
        model.applyBackendPayload(["connected": false, "liveAvailable": false, "directState": "absent",
                                   "preparation": "newer", "canLaunch": true])
        let newerBackupSearch = context.resolvedWorkbenchSearch(localization: localization)!
        for command in [DaveTheDiverCommand.prepare, .restore] {
            guard let reason = model.setupReason(command), reason.key == "host.preparation.error.newerRecord",
                  let destination = newerBackupSearch.search("", localization).first(where: {
                      $0.id == "daveTheDiver.manage." + command.rawValue
                  }) else { preconditionFailure("Missing newer backup management refusal") }
            precondition(!destination.isAvailable && destination.canNavigate
                         && destination.unavailableReason == localization.string(reason),
                         "Management search disagreed with the actual preparation refusal")
        }
        model.applyBackendPayload(["connected": false, "liveAvailable": false, "directState": "absent",
                                   "preparation": "missing", "canLaunch": false])
        let search = context.resolvedWorkbenchSearch(localization: localization)!
        let savedLanguage = localization.language
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            let actions = context.managementGroups(localization: localization).flatMap(\.actions)
            let projected = search.search("", localization).filter { $0.sectionID == DaveTheDiverGameModule.management.id }
            precondition(projected.map(\.id) == ["host.refreshStatus", "host.saveManagement", "host.disableAll", "host.shortcutSettings",
                "daveTheDiver.search.manage.log", "daveTheDiver.diagnostics.title", "daveTheDiver.search.manage.logHistory",
                "daveTheDiver.search.manage.clearLogs", "daveTheDiver.manage.prepare", "daveTheDiver.manage.restore"], "management result inventory differs")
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

        for result in search.search("", localization) where result.sectionID == DaveTheDiverGameModule.management.id {
            search.query.wrappedValue = result.title
            search.reveal(result, navigate: { precondition($0 == DaveTheDiverGameModule.management.id) })
            precondition(search.query.wrappedValue.isEmpty)
        }
        precondition(!model.backendStatus.busy && !model.showDiagnostics && !model.showShortcuts && model.confirmSetup == nil)

        verifyCheatCatalog(searchIDs: search.search("", localization).map(\.id))
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            for (alias, feature) in [("currency", "gold"), ("currency", "bei"), ("threeStars", "perfectCatch"),
                                     ("condiment", "infiniteWasabi"), ("portions", "keepMenuPortions")] {
                let query = localization.string("daveTheDiver.search." + alias, language: alternate)
                precondition(search.search(query, localization).contains { $0.id == "daveTheDiver.search." + feature },
                             "alternate-language alias missing: \(alias) in \(language)")
            }
            let goldKey = DaveValue.gold.definition.label.rawKey
            let title = localization.string(goldKey, language: alternate)
            let detail = localization.string(DaveTheDiverGameModule.values.titleKey)
            let gold = search.search(title + " " + detail, localization).first { $0.id == "daveTheDiver.search.gold" }
            precondition(gold?.title == localization.string(goldKey) && gold?.isAvailable == false && gold?.canNavigate == true
                && gold?.unavailableReason == model.valueReason(.gold).map { localization.string($0) },
                "alternate-language detached Gold destination")
            precondition(search.search("", localization).allSatisfy(\.canNavigate))
        }
        let depth = search.search("", localization).first { $0.id == "daveTheDiver.search.depthBonus" }!
        precondition(!model.numericControlsExpanded && depth.canNavigate)
        search.query.wrappedValue = depth.title
        search.reveal(depth, navigate: { precondition($0 == DaveTheDiverGameModule.values.id) })
        precondition(model.numericControlsExpanded && depth.sectionID == DaveTheDiverGameModule.values.id && search.query.wrappedValue.isEmpty)
        model.numericControlsExpanded = false
        search.query.wrappedValue = "Values"
        let valuesSection = DaveTheDiverGameModule.workbenchSections(model: model).first { $0.id == DaveTheDiverGameModule.values.id }!
        search.selectSection(valuesSection, navigate: { precondition($0 == valuesSection.id) })
        precondition(model.numericControlsExpanded && search.query.wrappedValue.isEmpty)
        for (language, query) in [(TrainerPresentationLanguage.en, "cache"), (.zhCN, "缓存")] {
            localization.language = language
            let result = search.search(query, localization)
            precondition(result.count == 1 && result[0].sectionID == DaveTheDiverGameModule.management.id)
            let count = localization.string(model.sources[0].detail)
            precondition(count.contains("4") && count.contains("2") && !count.contains("{"))
        }

        @MainActor func checkPresence(_ running: Bool) throws {
            waitFor("observed game lifetime") { model.gameRunning == running && model.hostActionsEnabled }
            precondition(model.statusTitle.key == (running ? "host.status.running" : "host.status.notRunning"))
            precondition(!model.connected && !context.connectionStatusCard(onLaunch: nil).primaryActionEnabled)
            var exported: Data?
            model.exportDiagnostics { data, _, done in
                exported = data
                done(.saved)
            }
            waitFor("diagnostics") { exported != nil && model.hostActionsEnabled }
            let report = try JSONSerialization.jsonObject(with: exported!) as! [String: Any]
            precondition(report["gameRunning"] as? Bool == running)
            precondition(report["connected"] as? Bool == false && report["liveControlsAvailable"] as? Bool == false)
            precondition((report["checks"] as? [[String: Any]])?.count == 2)
        }
        try checkPresence(false)
        observed = .init(isRunning: true, launchGeneration: 1, processIdentifier: 901)
        monitor.refresh()
        try checkPresence(true)
        model.applyBackendPayload(["connected": false, "liveAvailable": false, "pid": 901,
                                   "preparation": "stock", "directState": "verified"])
        precondition(model.connectionDetailText.key == "daveTheDiver.status.noSession")
        precondition(!model.connected && model.launchActionFromHost == nil && model.confirmSetup == nil)
        precondition(!context.connectionStatusCard(onLaunch: nil).primaryActionEnabled)
        context.restartBackend()
        waitFor("restart while game is present") { model.sources.count == 2 && model.hostActionsEnabled }
        try checkPresence(true)
        let betweenDives = URL(fileURLWithPath: args[4]).deletingLastPathComponent().appendingPathComponent("GameSave_08_GD.sav")
        try Data([1]).write(to: betweenDives)
        observed = .init(isRunning: false, launchGeneration: 1)
        monitor.refresh()
        waitFor("rescan on game exit") { model.sources.first?.detail.arguments == ["5", "2"] }
        try checkPresence(false)
        observed = .init(isRunning: true, launchGeneration: 2, processIdentifier: 902)
        monitor.refresh()
        try checkPresence(true)
        try FileManager.default.removeItem(at: betweenDives)
        observed = .init(isRunning: false, launchGeneration: 2)
        monitor.refresh()
        waitFor("rescan on second exit") { model.sources.first?.detail.arguments == ["4", "2"] && model.hostActionsEnabled }
        manager.backup(name: "Before dive")
        waitFor("backup") { !manager.busy && manager.snapshots.count == 1 }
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
        waitFor("verified restore") { !manager.busy && manager.snapshots.count == 2 }
        let restored = try Data(contentsOf: changed)
        precondition(restored == original && !FileManager.default.fileExists(atPath: later.path))
        precondition(FileManager.default.fileExists(atPath: removed.path))
        let checkpoint = manager.snapshots.first { $0.origin == "preRestore" }!
        precondition(checkpoint.valid && checkpoint.protected)
        manager.restore(id: checkpoint.id, preserveCurrent: true)
        waitFor("recovery snapshot") { !manager.busy && manager.snapshots.count == 3 }
        let recovered = try Data(contentsOf: changed)
        precondition(recovered == newBytes && FileManager.default.fileExists(atPath: later.path))
        precondition(!FileManager.default.fileExists(atPath: removed.path))
        waitFor("rescan after restore") {
            model.sources.map(\.detail.arguments) == [["5", "2"], ["1", "1"]] && model.hostActionsEnabled
        }
        try FileManager.default.removeItem(at: later)
        context.restartBackend()
        waitFor("restart and rescan") {
            model.sources.map(\.detail.arguments) == [["4", "2"], ["1", "1"]] && model.hostActionsEnabled
        }
        precondition(!model.connected)
    }
}
