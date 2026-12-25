import AppKit
import SwiftUI

@main struct Main {
    @MainActor static func main() throws {
        func fail(_ message: String) -> Never {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }

        func wait(_ message: @autoclosure () -> String, for predicate: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            while !predicate() && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            if !predicate() { fail(message()) }
        }

        NSApplication.shared.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let session = TrainerBackendSession(client: BackendClient(process:
            BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: [])))
        let shortcutDefaults = InMemoryDefaults()
        let speedKey = "deadcells.shortcut.decreaseGameSpeed"
        let layoutKey = "deadcells.shortcut.layoutVersion"
        let legacySpeed = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.commandModifier, keyLabel: "F3")
        shortcutDefaults.set(legacySpeed.payload, forKey: speedKey)
        let context = TrainerGameContext<DeadCellsGameModule>(
            session: session,
            backendScriptURL: URL(fileURLWithPath: args[2]),
            logSink: TrainerLogSink(url: URL(fileURLWithPath: args[3]).appendingPathComponent("trainer.log")),
            localization: localization,
            makeModel: { DeadCellsModel(services: $0, defaults: shortcutDefaults as InMemoryDefaults) }
        )
        let model = context.model
        wait("the backend did not start") { model.hostActionsEnabled }

        // A partial settings report must never commit a draft in another section.
        let settingsProbe = DeadCellsDesiredSettings()
        settingsProbe.apply(["gameSpeed": 1.75, "infiniteHealth": true])
        settingsProbe.apply(["infiniteHealth": false])
        precondition(!settingsProbe.infiniteHealth && settingsProbe.acknowledgedGameSpeed == 1.75)
        precondition(settingsProbe.acknowledgedSettings?["gameSpeed"] == nil)
        model.equipment.equipmentSearch = "Ice"
        model.runSelection.selectedMutationToAdd = "test"
        model.applyBackendPayload(["diagnostics": ["checks": [[String: Any]]()]])
        precondition(model.equipment.equipmentSearch == "Ice" && model.runSelection.selectedMutationToAdd == "test")
        model.runSelection.clear()
        precondition(model.equipment.equipmentSearch == "Ice" && model.runSelection.selectedMutationToAdd == nil)
        model.equipment.equipmentSearch = ""

        // Direct attachable mode: starting the trainer alone must not show it connected.
        if model.connectionMode != .attachable || model.connected {
            fail("Dead Cells should offer an attachable connection and start disconnected")
        }

        // Health, Cells and Gold give the same reason in the page and in search.
        let liveReason = localization.string(model.liveValueUnavailableReason)
        if liveReason == model.liveValueUnavailableReason.key { fail("the module string table did not resolve") }
        guard let search = context.resolvedWorkbenchSearch(localization: localization) else { fail("search is missing") }
        let results = search.search("", localization)
        let savedLanguage = localization.language
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            let actions = context.managementGroups(localization: localization).flatMap(\.actions)
            let projected = search.search("", localization).filter { $0.sectionID == DeadCellsWorkbenchSection.management.id }
            precondition(projected.map(\.id) == ["refreshStatus", "saveEditor", "saveManagement", "disableAll", "profiles", "shortcuts",
                "log", "diagnostics", "logHistory", "clearLogs", "workshop"].map { "deadcells.search." + $0 }, "management result inventory differs")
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

        let managementBefore = model.busy
        for result in results where result.sectionID == DeadCellsWorkbenchSection.management.id {
            search.query.wrappedValue = result.title
            search.reveal(result, navigate: { precondition($0 == DeadCellsWorkbenchSection.management.id) })
            precondition(search.query.wrappedValue.isEmpty)
        }
        precondition(model.busy == managementBefore && !model.profileSection.isPresented
                     && !model.management.diagnosticsPresented && !model.management.shortcutSettingsPresented)

        verifyCheatCatalog(searchIDs: results.map(\.id))
        guard DeadCellsCheats.refreshShop.icon != DeadCellsCheats.restockShop.icon,
              DeadCellsCheats.infiniteFlasks.icon != DeadCellsCheats.refillFlasks.icon,
              DeadCellsCheats.infiniteAmmo.icon == DeadCellsWorkbench.ammo.icon,
              DeadCellsShortcutAction.restockShop.icon == DeadCellsCheats.restockShop.icon else {
            fail("workbench and shortcut glyphs must preserve the action or shared resource")
        }
        guard let workshop = results.first(where: { $0.id == "deadcells.search.workshop" }),
              workshop.isAvailable == model.hostActionsEnabled, workshop.canNavigate,
              workshop.sectionID == DeadCellsWorkbenchSection.management.id,
              !results.contains(where: { $0.id == "deadcells.search.goldMultiplier" }) else {
            fail("Workshop search or unimplemented destination")
        }
        for id in ["health", "cells", "gold"] {
            guard let result = results.first(where: { $0.id == "deadcells.search.\(id)" }) else { fail("no \(id) result") }
            if result.isAvailable || result.unavailableReason != liveReason { fail("\(id) is not unavailable: \(result)") }
        }
        if !search.search("Gold", localization).contains(where: { $0.id == "deadcells.search.gold" }) {
            fail("Gold is not found by its English name")
        }

        // Match the authoritative title and section in either language, while
        // presenting the current locale and keeping detached destinations navigable.
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            let alternate: TrainerPresentationLanguage = language == .en ? .zhCN : .en
            let title = localization.string(DeadCellsWorkbench.gold.titleKey, language: alternate)
            let detail = localization.string(DeadCellsWorkbench.gold.section.titleKey, language: language)
            guard let gold = search.search(title + " " + detail, localization).first(where: { $0.id == "deadcells.search.gold" }),
                  gold.title == localization.string(DeadCellsWorkbench.gold.titleKey),
                  !gold.isAvailable, gold.canNavigate, gold.unavailableReason == localization.string(model.liveValueUnavailableReason),
                  search.search("", localization).allSatisfy(\.canNavigate) else {
                fail("bilingual detached search failed in \(language)")
            }
        }
        localization.language = .en

        // Workbench rows stay discoverable and unavailable on the page before launch.
        let offlineIDs = Set(DeadCellsCheats.catalog.definitions.filter {
            $0.kind == .toggle || $0.kind == .value
        }.map(\.id))
        for function in DeadCellsWorkbench.all {
            let matches = results.filter { $0.id == "deadcells.search.\(function.id)" }
            guard matches.count == 1, let result = matches.first else { fail("\(function.id) needs one search result") }
            if result.icon != function.icon { fail("search icon mismatch for \(function.id)") }
            if result.isAvailable != offlineIDs.contains(function.id) || !result.canNavigate
                || (!result.isAvailable && result.unavailableReason?.isEmpty != false)
                || result.sectionID != function.section.id {
                fail("\(function.id) search result is wrong: \(result)")
            }
            if function.section == .runActions && DeadCellsCheats.catalog.definition(id: function.id)?.kind == .oneShot {
                let reason = model.runActionUnavailableReason(function.id).map { localization.string($0) }
                guard result.unavailableReason == reason else {
                    fail("\(function.id) disagreed with its Run Action")
                }
            }
        }
        if results.contains(where: { $0.id.hasPrefix("deadcells.search.saveEditor.") }) {
            fail("Search exposed a Save Editor field that is not mounted in the workbench")
        }
        // Search reveals a value under Expand.
        if model.settings.numericControlsExpanded { fail("Values must start collapsed") }
        for id in ["deadcells.search.gold", "deadcells.search.brutality"] {
            let row = results.first { $0.id == id }!
            model.searchQuery = "Values"
            search.reveal(row, navigate: { precondition($0 == DeadCellsWorkbenchSection.values.id) })
            precondition(model.settings.numericControlsExpanded && model.searchQuery.isEmpty)
            model.settings.numericControlsExpanded = false
        }
        let valuesSection = DeadCellsGameModule.workbenchSections(model: model).first { $0.id == DeadCellsWorkbenchSection.values.id }!
        model.searchQuery = "Values"
        search.selectSection(valuesSection, navigate: { precondition($0 == valuesSection.id) })
        precondition(model.settings.numericControlsExpanded && model.searchQuery.isEmpty)
        model.settings.numericControlsExpanded = false
        // Resolve dynamic keys for every shipped destination in both languages.
        let workbench = DeadCellsWorkbench.self
        let withAction = workbench.mutations + workbench.progressionActions
            + workbench.equipment
        var keys = workbench.all.map(\.titleKey) + workbench.all.compactMap(\.detailKey)
        keys += withAction.map { $0.titleKey + ".action" }
        keys += DeadCellsCheats.runActions.map { $0.label.rawKey + ".action" }
        keys += DeadCellsCheats.catalog.definitions.compactMap { $0.help?.rawKey }
        keys += ["deadcells.feature.unlockRune.owned", "deadcells.feature.unlockRune.unavailable"]
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = language
            for key in keys where localization.string(key) == key {
                fail("\(key) has no \(language.rawValue) text")
            }
        }
        localization.language = .en

        // Desired settings stay editable while disconnected, from the page and search.
        for cheat in DeadCellsCheats.catalog.definitions where cheat.kind != .oneShot {
            guard let result = results.first(where: { $0.id == "deadcells.search.\(cheat.id)" }), result.isAvailable else {
                fail("\(cheat.id) is not available in search")
            }
        }
        // This window contains Values only: a same-named switch in Common Controls cannot
        // accidentally make the assertions pass. No game or live observation is required.
        enableNativeAccessibility()
        // Mount expanded Values directly; this check inspects the six shared
        // lock controls rather than depending on a hidden window's disclosure animation.
        model.settings.numericControlsExpanded = true
        let metricWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 1200),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        metricWindow.isReleasedWhenClosed = false
        let metricHost = NSHostingView(rootView: DeadCellsValuesSection(model: model)
            .environmentObject(localization).trainerTheme(.standard))
        metricWindow.contentView = metricHost
        func metricToggle(_ feature: TrainerCheatDefinition) -> NativeAccessibilityControl? {
            metricHost.layoutSubtreeIfNeeded()
            return nativeAccessibilityControls(metricHost).first { $0.role == "AXButton" && $0.identifier == "deadcells.lock." + feature.id }
        }
        func metricOn(_ feature: TrainerCheatDefinition) -> Bool {
            model.featurePresentation(feature).enabled
        }
        func metricEvidence(_ feature: TrainerCheatDefinition) -> String {
            let state = model.featurePresentation(feature)
            let nodes = nativeAccessibilityControls(metricHost).filter { $0.identifier == "deadcells.lock." + feature.id }
            let controls = nodes.map { "\($0.role ?? "unknown") enabled=\($0.enabled) frame=\($0.frame)" }
            return "expanded=\(model.settings.numericControlsExpanded), desired=\(state.enabled), interactive=\(state.isInteractive), nodes=\(controls)"
        }
        for lang in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = lang
            for feature in [DeadCellsCheats.infiniteHealth, DeadCellsCheats.infiniteCells, DeadCellsCheats.infiniteGold,
                            DeadCellsCheats.infiniteFlasks, DeadCellsCheats.noMalaise, DeadCellsCheats.freezeTimer] {
                wait("Values shows the shared effect, not an inert fixed lock: " + feature.id + " · " + metricEvidence(feature)) {
                    metricToggle(feature)?.enabled == true && metricOn(feature) == false
                }
            }
            if nativeAccessibilityControls(metricHost).contains(where: { $0.role == "AXCheckBox" }) {
                fail("Values must not contain a checkbox")
            }
        }
        localization.language = .en
        model.settings.numericControlsExpanded = false
        let keepFull = DeadCellsCheats.infiniteHealth
        wait("Health shortcut is mounted in English") { metricToggle(keepFull)?.enabled == true }
        guard metricToggle(keepFull)?.press() == true else { fail("cannot pre-arm Keep Health Full from Values") }
        guard model.featurePresentation(keepFull).trainerControlState(using: .standard, localization: localization).isOn else {
            fail("Values did not change the shared pending choice")
        }
        wait("acknowledged pre-arm closes the lock in Values") { !model.busy && model.settings.infiniteHealth && metricOn(keepFull) == true }
        model.toggle(keepFull)
        wait("turning the same feature off clears Values") { !model.busy && !model.settings.infiniteHealth && metricOn(keepFull) == false }
        // Queue offline edits in a single turn, before any worker reply can be applied.
        model.setInfiniteHealth(true)
        model.setInfiniteHealth(false)
        model.setInfiniteHealth(true)
        model.setLocalMultiplier(.movementSpeed, 1.25)
        model.setLocalMultiplier(.movementSpeed, 1.5)
        model.setCellsMultiplier(4)
        let queuedHealth = TrainerFeaturePresentation(
            enabled: true, supported: true, connected: false, active: false, dormant: false,
            activationPending: true, canActivate: false, canEditDesired: true, unavailableReason: nil
        )
        guard !model.settings.infiniteHealth, model.featurePresentation(DeadCellsCheats.infiniteHealth) == queuedHealth,
              model.localMultiplier(.movementSpeed) == 1.5, model.cellsMultiplier == 4 else {
            fail("queued edits were lost or prematurely acknowledged")
        }
        wait("Infinite Health was not acknowledged") { model.settings.infiniteHealth && !model.busy }
        // Desired is not observed: the toggle shows the player's choice, never an active cheat.
        wait("the acknowledged queued choice is visible in Values") { metricOn(keepFull) == true }
        let health = model.featurePresentation(DeadCellsCheats.infiniteHealth)
        let desiredOnly = TrainerFeaturePresentation(
            enabled: true, supported: true, connected: false, active: false, dormant: false,
            activationPending: false, canActivate: false, canEditDesired: true, unavailableReason: nil
        )
        if health != desiredOnly { fail("Infinite Health presentation is \(health)") }
        guard model.localMultiplier(.movementSpeed) == 1.5, model.cellsMultiplier == 4 else {
            fail("settlement crossed settings")
        }

        model.toggleLiveFeature("infiniteGold")
        wait("Infinite Gold prelaunch choice was not acknowledged") { model.liveTogglePresentation("infiniteGold") == desiredOnly && !model.busy }
        guard let movementShortcut = model.runShortcutText("freeMovement"),
              movementShortcut != model.runShortcutText("noKnockback") else { fail("Free Movement is missing its own Run Actions shortcut") }
        guard let revealShortcut = model.runShortcutText("revealHidden"),
              revealShortcut != model.runShortcutText("unlimitedJumps") else { fail("Reveal Hidden needs its own shortcut") }
        model.toggleLiveFeature("revealHidden")
        wait("Reveal Hidden did not stage offline") { model.liveTogglePresentation("revealHidden") == desiredOnly && !model.busy }
        model.toggleLiveFeature("freeMovement")
        wait("Free Movement prelaunch choice was not acknowledged") { model.liveTogglePresentation("freeMovement") == desiredOnly && !model.busy }
        guard let doorShortcut = model.runShortcutText("ignoreDoorConditions"),
              let portalShortcut = model.runShortcutText("activateTeleporters"),
              doorShortcut != movementShortcut, portalShortcut != model.runShortcutText("revealMap") else {
            fail("Traversal shortcuts are missing or overlap")
        }
        model.toggleLiveFeature("ignoreDoorConditions")
        wait("Door setting was not staged independently") {
            model.liveTogglePresentation("ignoreDoorConditions") == desiredOnly && !model.busy
        }
        model.toggleLiveFeature("invincibility")
        model.toggleLiveFeature("infiniteFlasks")
        wait("the aliased settings were not acknowledged") {
            !model.busy && model.liveTogglePresentation("invincibility") == desiredOnly
                && model.liveTogglePresentation("infiniteFlasks") == desiredOnly
        }
        model.toggleFreezeTimer()
        wait("Freeze Timer prelaunch choice was not acknowledged") { model.freezeTimerPresentation == desiredOnly && !model.busy }

        model.commitValueEdit(.multiplier(.movementSpeed, try DeadCellsWorkbenchPercent.movement.parse("175%")))
        wait("Movement Speed was not staged independently") {
            !model.busy && model.localMultiplier(.movementSpeed) == 1.75 && model.gameSpeed == 1.0
        }
        model.setLocalMultiplier(.movementSpeed, 3.1)
        if model.localMultiplier(.movementSpeed) != 1.75 { fail("Movement Speed above the visible range was sent") }

        model.commitValueEdit(.multiplier(.damageMultiplier, try DeadCellsWorkbenchPercent.damage.parse("225%")))
        wait("Damage Multiplier was not staged independently") {
            !model.busy && model.localMultiplier(.damageMultiplier) == 2.25
                && model.localMultiplier(.movementSpeed) == 1.75 && model.gameSpeed == 1.0
        }
        model.setLocalMultiplier(.damageMultiplier, 3.1)
        if model.localMultiplier(.damageMultiplier) != 2.25 { fail("Out-of-range Damage Multiplier was sent") }

        model.commitValueEdit(.cellsMultiplier(Int(try DeadCellsWorkbenchPercent.cells.parse("2000%"))))
        wait("Enemy Cell Drops did not stage offline") { !model.busy && model.cellsMultiplier == 20 }
        model.setCellsMultiplier(21)
        if model.cellsMultiplier != 20 { fail("Out-of-range enemy cell drops were sent") }

        func completeSpeed(_ input: String, changed: Bool = true) -> String {
            model.gameSpeedCompletion(.init(text: input, changed: changed), localization: localization)
        }
        precondition(completeSpeed("0%") == "100" && completeSpeed("25.5%") == "100")
        precondition(completeSpeed("100", changed: false) == "100" && !model.busy)
        precondition(completeSpeed("25%") == "25")
        wait("the typed 25% was not acknowledged as 0.25") { !model.busy && model.settings.acknowledgedGameSpeed == 0.25 }
        precondition(completeSpeed("") == "100")
        wait("clearing Game Speed did not restore 100%") { !model.busy && model.settings.acknowledgedGameSpeed == 1 }
        precondition(completeSpeed("２５０％") == "250")
        wait("Game Speed was not acknowledged") { model.settings.acknowledgedGameSpeed == 2.5 && !model.busy }
        if model.setGameSpeed(10.5) { fail("Game Speed outside 0.25...3 was sent") }

        model.setDropChance("blueprintDropChance", 20)
        wait("Blueprint drop chance is staged offline") { !model.busy && model.dropChance("blueprintDropChance") == 20 }
        model.setDropChance("blueprintDropChance", -1)
        wait("Stock blueprint drop is restored") { !model.busy && model.dropChance("blueprintDropChance") == -1 }

        let lootChances = ["equipmentDropChance": 0, "extraFoodDropChance": 57, "extraGemDropChance": 100]
        for (field, percent) in lootChances { model.setDropChance(field, percent) }
        wait("Loot probabilities were not staged independently") {
            !model.busy && lootChances.allSatisfy { model.dropChance($0.key) == $0.value }
        }

        // Unversioned overrides survive both startup and a second load.
        guard model.shortcutText(.decreaseGameSpeed) == legacySpeed.displayText,
              shortcutDefaults.integer(forKey: layoutKey) == 1,
              DeadCellsShortcutStore(defaults: shortcutDefaults).chord(.decreaseGameSpeed) == legacySpeed
        else { fail("lost unversioned speed binding") }
        shortcutDefaults.set(2, forKey: layoutKey)
        model.resetShortcuts()
        model.applyBackendPayload(["shortcuts": ["_layoutVersion": 1]])
        guard model.shortcutEditingUnavailableKey == "host.hotkeys.layoutUnavailable",
              model.profileSection.warning?.key == "host.hotkeys.layoutUnavailable",
              model.setShortcut(.decreaseGameSpeed, chord: legacySpeed) == .rejected(messageKey: "host.hotkeys.layoutUnavailable"),
              shortcutDefaults.integer(forKey: layoutKey) == 2,
              HotkeyChord(payload: shortcutDefaults.object(forKey: speedKey) as Any) == legacySpeed
        else { fail("future local layout was writable or missing its warning") }
        shortcutDefaults.set(1, forKey: layoutKey)
        model.profileSection.clearWarning()

        // The sheet help must describe saved settings, not just the original two controls.
        let helpKey = "deadcells.profile.explanation"
        let profileHelp: [(TrainerPresentationLanguage, String)] = [
            (.en, "A profile saves feature toggles, speed and other multipliers, drop rates, and shortcuts. It does not save run progress."),
            (.zhCN, "配置保存功能开关、速度和其他倍率、掉落概率及快捷键，不保存本局进度。"),
        ]
        for (language, expected) in profileHelp {
            localization.language = language
            if localization.string(helpKey) != expected { fail("Profile help misstates what is saved for \(language)") }
        }
        localization.language = .en

        // A profile keeps the settings and shortcuts; Disable All resets the settings.
        var saved: Bool?
        model.saveProfile("Speedrun") { saved = $0 }
        precondition(model.profileSection.activity.busy == model.busy, "profile loading diverged from the coordinator")
        wait("the profile was not saved") { saved == true && model.profileSection.entries.map(\.name) == ["Speedrun"] }
        let savedSpeedDown = model.shortcutText(.decreaseGameSpeed)
        let changedSpeedDown = HotkeyChord(
            keyCode: 3, modifiers: HotkeyChord.commandModifier | HotkeyChord.shiftModifier, keyLabel: "F"
        )
        if model.setShortcut(.decreaseGameSpeed, chord: changedSpeedDown) != .applied { fail("the shortcut was not set") }
        if model.shortcutText(.decreaseGameSpeed) == savedSpeedDown { fail("the shortcut did not change") }
        model.disableAll()
        wait("Disable All did not reset") {
            !model.settings.infiniteHealth && !model.liveTogglePresentation("freeMovement").enabled
                && model.localMultiplier(.movementSpeed) == 1.0 && model.localMultiplier(.damageMultiplier) == 1.0
                && model.cellsMultiplier == 1
                && lootChances.keys.allSatisfy { model.dropChance($0) == -1 }
                && model.settings.acknowledgedGameSpeed == 1.0 && !model.busy
        }
        wait("Disable All clears the Values shortcut") { metricOn(keepFull) == false }
        model.saveProfile("Stock") { saved = $0 }
        wait("the second profile was not saved") { saved == true && Set(model.profileSection.entries.map(\.name)) == ["Speedrun", "Stock"] }
        model.loadProfile("Speedrun")
        wait("the profile did not restore the settings and shortcut") {
            model.settings.infiniteHealth && model.liveTogglePresentation("infiniteGold") == desiredOnly
                && model.liveTogglePresentation("freeMovement") == desiredOnly
                && model.localMultiplier(.movementSpeed) == 1.75 && model.localMultiplier(.damageMultiplier) == 2.25
                && model.cellsMultiplier == 20
                && lootChances.allSatisfy { model.dropChance($0.key) == $0.value }
                && model.freezeTimerPresentation == desiredOnly && model.settings.acknowledgedGameSpeed == 2.5 && !model.busy
                && model.shortcutText(.decreaseGameSpeed) == savedSpeedDown
        }

        wait("restoring the saved profile restores the Values shortcut") { metricOn(keepFull) == true }
        metricWindow.close()

        // Corrupt only the generated second profile. A refusal must leave the loaded
        // settings and shortcut intact, and the same profile must work after repair.
        let profileRoot = URL(fileURLWithPath: args[3]).appendingPathComponent(
            "home/Library/Application Support/MacGamingTrainer/deadcells/profiles"
        )
        let profileFiles = try FileManager.default.contentsOfDirectory(at: profileRoot, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        let stockFile = try profileFiles.first {
            let record = try JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as! [String: Any]
            return record["name"] as? String == "Stock"
        }!
        let stockBytes = try Data(contentsOf: stockFile)
        let corrupt = Data("{".utf8)
        try corrupt.write(to: stockFile)
        model.loadProfile("Stock")
        wait("malformed profile was not refused") {
            !model.busy && model.backendStatus.error == "deadcells.error.profileReadFailed"
        }
        precondition(!model.connected && model.live == nil &&
                     model.liveTogglePresentation("infiniteGold") == desiredOnly &&
                     model.localMultiplier(.movementSpeed) == 1.75 && model.settings.acknowledgedGameSpeed == 2.5 &&
                     model.shortcutText(.decreaseGameSpeed) == savedSpeedDown)
        let retained = try Data(contentsOf: stockFile)
        precondition(retained == corrupt, "a refusal rewrote the unreadable profile")
        precondition(model.profileSection.activity.error ==
                     TrainerTextToken(key: model.backendStatus.error, arguments: model.backendStatus.errorArguments),
                     "the profile section did not receive the original refusal")
        try stockBytes.write(to: stockFile)
        model.loadProfile("Stock")
        wait("the repaired profile did not replace the desired settings") {
            !model.busy && model.backendStatus.error.isEmpty && !model.connected
                && !model.settings.infiniteHealth && model.settings.acknowledgedGameSpeed == 1.0 && model.cellsMultiplier == 1
                && model.localMultiplier(.movementSpeed) == 1.0
                && model.shortcutText(.decreaseGameSpeed) == changedSpeedDown.displayText
                && !model.liveTogglePresentation("infiniteGold").enabled
                && lootChances.keys.allSatisfy { model.dropChance($0) == -1 }
        }

        precondition(!model.profileSection.activity.busy && model.profileSection.activity.error == nil,
                     "profile activity did not settle after the successful retry")
        let sectionEntries = model.profileSection.entries
        model.applyStaleBackendPayload(["profiles": [["notAProfile": true]]])
        precondition(model.profileSection.entries == sectionEntries, "a malformed list erased the section's profiles")

        let backupPath = profileRoot.appendingPathComponent("preset.json.corrupt-fixture").path
        model.applyBackendPayload(["profileRecoveryPath": backupPath])
        precondition(model.profileSection.warning?.key == "deadcells.profile.corruptCopySaved")
        precondition(model.profileSection.warning?.arguments == [backupPath])
        model.profileSection.clearWarning()
        precondition(model.profileSection.warning == nil)
        model.listProfiles()
        wait("typed profile list was not applied") { !model.busy && model.testDecodedProfiles.contains("list_profiles") }
        var disposableSaved: Bool?
        model.saveProfile("Temporary typed deletion probe") { disposableSaved = $0 }
        wait("the disposable profile was not saved") {
            disposableSaved == true && model.profileSection.entries.contains { $0.name == "Temporary typed deletion probe" }
        }
        model.deleteProfile("Temporary typed deletion probe")
        wait("typed profile delete was not applied") {
            !model.busy && Set(model.profileSection.entries.map(\.name)) == ["Speedrun", "Stock"]
        }

        let newerID = "future-newer"
        let newerURL = profileRoot.appendingPathComponent(newerID + ".json")
        let newerPayload: [String: Any] = [
            "name": "Future",
            "schemaVersion": 9,
            "gameID": "deadcells",
            "updatedAt": "2026-01-01T00:00:00+00:00",
            "features": [String: Any](),
        ]
        try JSONSerialization.data(withJSONObject: newerPayload, options: [.sortedKeys]).write(to: newerURL)
        defer { try? FileManager.default.removeItem(at: newerURL) }
        model.listProfiles()
        wait("newer profile did not appear in list") {
            !model.busy && model.profileSection.entries.contains { $0.id == newerID && $0.newerSchemaVersion == "9" }
        }
        var exportedBytes: String?
        var exportOK: Bool?
        model.manageNewerProfile(.export, newerID, nil) { bytes, ok in
            exportedBytes = bytes
            exportOK = ok
        }
        wait("newer profile export did not finish") { !model.busy && exportOK != nil }
        guard exportOK == true, let exportedBytes,
              let decodedExport = Data(base64Encoded: exportedBytes),
              decodedExport == (try Data(contentsOf: newerURL)) else {
            fail("newer profile export did not return exact file bytes")
        }
        var copyOK: Bool?
        model.manageNewerProfile(.copy, newerID, "Future Copy") { _, ok in copyOK = ok }
        wait("newer profile copy did not finish") {
            !model.busy && copyOK == true && model.profileSection.entries.contains {
                $0.name == "Future Copy" && $0.newerSchemaVersion == "9"
            }
        }
        let copyID = model.profileSection.entries.first { $0.name == "Future Copy" }!.id
        var duplicateCopyOK: Bool?
        model.manageNewerProfile(.copy, newerID, "Future Copy") { _, ok in duplicateCopyOK = ok }
        wait("duplicate newer profile copy did not fail") { !model.busy && duplicateCopyOK == false }
        var deleteCopyOK: Bool?
        model.manageNewerProfile(.delete, copyID, nil) { _, ok in deleteCopyOK = ok }
        wait("newer profile copy delete did not finish") {
            !model.busy && deleteCopyOK == true && !model.profileSection.entries.contains { $0.id == copyID }
        }
        var deleteNewerOK: Bool?
        model.manageNewerProfile(.delete, newerID, nil) { _, ok in deleteNewerOK = ok }
        wait("newer profile delete did not finish") {
            !model.busy && deleteNewerOK == true && Set(model.profileSection.entries.map(\.name)) == ["Speedrun", "Stock"]
        }

        guard Set(model.testDecodedProfiles).isSuperset(of: ["list_profiles", "save_profile", "load_profile", "delete_profile", "manage_newer_profile"]) else {
            fail("offline Profile replies did not reach the typed Host application path: \(model.testDecodedProfiles)")
        }

        // Diagnostics pass the session and profile store and warn that the game is unreachable.
        model.runDiagnostics()
        wait("typed offline diagnostics did not report") { model.testDecodedOfflineDiagnostics && model.management.diagnostics.count == 3 }
        for check in model.management.diagnostics {
            let expected: TrainerDiagnosticStatus = check.id == "game_connection" ? .warning : .passed
            if check.status != expected { fail("\(check.id) is \(check.status)") }
        }
        // Save actions are discoverable from this workbench. Actual Save transactions
        // run in the independent Swift provider fixture.
        let saveManagementTitle = localization.localized("host.saveManagement")
        let saveEntry = search.search(saveManagementTitle, localization).first { $0.id == "deadcells.search.saveManagement" }
        if saveEntry?.isAvailable != true || saveEntry?.sectionID != DeadCellsWorkbenchSection.management.id {
            fail("Save Management is not discoverable from the workbench")
        }
        let actions = context.managementGroups(localization: localization).flatMap(\.actions)
        guard actions.contains(where: { $0.id == "saveManagement" && $0.isEnabled }) else {
            fail("Host Save Management action is missing")
        }
        let saveEditorTitle = localization.string("host.saveEditor.title")
        let saveEditorEntry = search.search(saveEditorTitle, localization).first { $0.id == "deadcells.search.saveEditor" }
        if saveEditorEntry?.isAvailable != true || saveEditorEntry?.sectionID != DeadCellsWorkbenchSection.management.id {
            fail("Game Settings Editor is not discoverable from the workbench")
        }
        guard actions.contains(where: { $0.id == "saveEditor" && $0.isEnabled }) else {
            fail("Game Settings Editor action is missing")
        }

        // Workshop may open offline; Export needs a source archive, not just an open window.
        wait("the backend is not ready for Workshop") { model.hostActionsEnabled }
        enableNativeAccessibility()
        let workshopTitle = localization.string("deadcells.workshop.title")
        guard let workshopAction = actions.first(where: { $0.id == "workshop" }), workshopAction.isEnabled else {
            fail("Workshop Export action is missing")
        }
        workshopAction.perform()
        wait("Workshop Export did not present its source and export buttons") {
            guard let root = NSApp.windows.first(where: { $0.title == workshopTitle })?.contentView else { return false }
            root.layoutSubtreeIfNeeded()
            let sourceTitle = localization.string("deadcells.workshop.chooseSource")
            let exportTitle = localization.string("deadcells.workshop.export")
            return namedNativeControl(root, role: "AXButton", name: sourceTitle)?.enabled == true
                && namedNativeControl(root, role: "AXButton", name: exportTitle)?.enabled == false
        }
        context.toolWindows.closeAll()

        // Constant-height, muted-suffix, and non-overflowing UI checks for
        // DeadCellsProgressionSection (rune row) and DeadCellsEquipmentSection (spawn panel).
        do {
            let uiWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 1200),
                                    styleMask: [.titled], backing: .buffered, defer: false)
            uiWindow.isReleasedWhenClosed = false
            model.hostTargetLifetimeChanged(observation: TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 4242))
            defer {
                model.hostTargetLifetimeChanged(observation: TrainerTargetObservation(isRunning: false, launchGeneration: 0))
                uiWindow.contentView = nil
                uiWindow.close()
            }
            func uiPopup(in view: NSView, _ id: String) -> NSPopUpButton? {
                if let button = view as? NSPopUpButton, button.accessibilityIdentifier() == id { return button }
                return view.subviews.lazy.compactMap { uiPopup(in: $0, id) }.first
            }
            func uiFields(in view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(uiFields(in:))
            }

            let progressionHost = NSHostingView(rootView: DeadCellsProgressionSection(model: model)
                .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
            uiWindow.contentView = progressionHost
            func runeMenu() -> NSPopUpButton? { uiPopup(in: progressionHost, "deadcells.unlockRune.choice") }
            func runeButton() -> NativeAccessibilityControl? {
                progressionHost.layoutSubtreeIfNeeded()
                return nativeAccessibilityControls(progressionHost).first {
                    $0.role == "AXButton" && $0.identifier == "deadcells.unlockRune.action"
                }
            }

            model.applyBackendPayload(["live": [
                "phase": "ready", "pid": 4242, "runId": 91, "rows": [],
            ] as [String: Any]])
            wait("rune menu did not disable when permanentRunes was nil") {
                runeMenu()?.isEnabled == false && (runeMenu()?.cell as? NSPopUpButtonCell)?.menuItem?.title == "—" && runeButton()?.enabled == false
            }
            progressionHost.layoutSubtreeIfNeeded()
            let nilRuneHeight = progressionHost.fittingSize.height

            model.applyBackendPayload(["live": [
                "phase": "ready", "pid": 4242, "runId": 91, "rows": [],
                "permanentRunes": ["profileGeneration": 50, "grants": []] as [String: Any],
            ] as [String: Any]])
            wait("rune menu did not disable for empty grants") {
                runeMenu()?.isEnabled == false && (runeMenu()?.cell as? NSPopUpButtonCell)?.menuItem?.title == "—" && runeButton()?.enabled == false
            }
            progressionHost.layoutSubtreeIfNeeded()
            if abs(progressionHost.fittingSize.height - nilRuneHeight) > 1 {
                fail("DeadCellsProgressionSection changed height between nil and empty grants")
            }

            let mixedRunes: [[String: Any]] = [
                ["id": "vine", "available": true, "owned": false, "active": false,
                 "choice": ["id": "VineRune", "title": "Vine Rune", "category": "rune"]],
                ["id": "teleport", "available": true, "owned": true, "active": false,
                 "choice": ["id": "TeleportRune", "title": "Teleportation Rune", "category": "rune"]],
                ["id": "ram", "available": false, "owned": false, "active": false,
                 "choice": ["id": "RamRune", "title": "Ram Rune", "category": "rune"]],
            ]
            model.applyBackendPayload(["live": [
                "phase": "ready", "pid": 4242, "runId": 91, "rows": [],
                "permanentRunes": ["profileGeneration": 50, "grants": mixedRunes] as [String: Any],
            ] as [String: Any]])
            wait("mixed permanent runes did not populate rune menu") {
                runeMenu()?.isEnabled == true && runeMenu()?.numberOfItems == 3 && runeButton()?.enabled == true
            }
            progressionHost.layoutSubtreeIfNeeded()
            if abs(progressionHost.fittingSize.height - nilRuneHeight) > 1 {
                fail("DeadCellsProgressionSection changed height when grants populated")
            }
            if let items = runeMenu()?.itemArray {
                guard items[0].isEnabled && items[0].title == "Vine Rune" else {
                    fail("eligible rune should stay enabled without suffix: \(items[0].title)")
                }
                let ownedTitle = "Teleportation Rune · " + localization.string("deadcells.feature.unlockRune.owned")
                let ownedColor = items[1].attributedTitle?.attribute(.foregroundColor, at: "Teleportation Rune".utf16.count, effectiveRange: nil) as? NSColor
                guard !items[1].isEnabled && items[1].title == ownedTitle && ownedColor == .tertiaryLabelColor else {
                    fail("owned rune missing disabled state or muted Owned suffix: \(items[1].title)")
                }
                let unavailableTitle = "Ram Rune · " + localization.string("deadcells.feature.unlockRune.unavailable")
                let unavailColor = items[2].attributedTitle?.attribute(.foregroundColor, at: "Ram Rune".utf16.count, effectiveRange: nil) as? NSColor
                guard !items[2].isEnabled && items[2].title == unavailableTitle && unavailColor == .tertiaryLabelColor else {
                    fail("unavailable rune missing disabled state or muted Unavailable suffix: \(items[2].title)")
                }
            }
            localization.language = .zhCN
            wait("rune suffixes did not localize to Chinese") {
                runeMenu()?.itemArray.count == 3
                    && runeMenu()?.itemArray[1].title == "Teleportation Rune · 已拥有"
                    && runeMenu()?.itemArray[2].title == "Ram Rune · 当前局内不可用"
            }
            localization.language = .en

            let equipHost = NSHostingView(rootView: DeadCellsEquipmentSection(model: model)
                .frame(width: 760).environmentObject(localization).trainerTheme(.standard))
            uiWindow.contentView = equipHost
            let itemPickerID = "deadcells.acquireEquipment.item"
            let qualityPickerID = "deadcells.acquireEquipment.quality"
            let populatedEquip: [String: Any] = [
                "phase": "ready", "pid": 4242, "runId": 92, "rows": [],
                "encounter": ["sceneId": 37],
                "spawnChoices": [
                    ["id": "QuickSword", "title": "Balanced Blade", "category": "weapon"],
                    ["id": "WolfTrap", "title": "Wolf Trap", "category": "skill"],
                ],
            ]
            model.applyBackendPayload(["live": populatedEquip])
            wait("760pt equipment section did not populate") {
                equipHost.layoutSubtreeIfNeeded()
                return uiPopup(in: equipHost, itemPickerID)?.isEnabled == true
                    && uiFields(in: equipHost).contains { $0.accessibilityIdentifier() == "deadcells.acquireEquipment.level" }
                    && nativeAccessibilityControls(equipHost).contains { $0.identifier == "deadcells.acquireEquipment.action" }
            }
            let populatedEquipHeight = equipHost.fittingSize.height
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                wait("760pt equipment section did not settle for \(language.rawValue)") {
                    equipHost.layoutSubtreeIfNeeded()
                    return uiPopup(in: equipHost, itemPickerID)?.isEnabled == true
                }
                let bounds = uiWindow.convertToScreen(equipHost.convert(equipHost.bounds, to: nil)).insetBy(dx: -1, dy: -1)
                func screenFrame(_ view: NSView) -> NSRect { uiWindow.convertToScreen(view.convert(view.bounds, to: nil)) }
                let levelView = uiFields(in: equipHost).first { $0.accessibilityIdentifier() == "deadcells.acquireEquipment.level" }!
                let qualityView = uiPopup(in: equipHost, qualityPickerID)!
                let itemView = uiPopup(in: equipHost, itemPickerID)!
                let actionControl = nativeAccessibilityControls(equipHost).first { $0.identifier == "deadcells.acquireEquipment.action" }!
                for (name, frame) in [
                    ("level", screenFrame(levelView)),
                    ("quality", screenFrame(qualityView)),
                    ("item", screenFrame(itemView)),
                    ("action", actionControl.frame),
                ] {
                    if frame.width <= 0 || frame.minX < bounds.minX || frame.maxX > bounds.maxX {
                        fail("760pt DeadCellsEquipmentSection \(name) clipped in \(language.rawValue): \(frame) vs \(bounds)")
                    }
                }
            }
            localization.language = .en

            model.equipment.equipmentSearch = "NoSuchEquipmentXYZ"
            wait("non-matching equipment search did not disable picker") {
                equipHost.layoutSubtreeIfNeeded()
                return uiPopup(in: equipHost, itemPickerID)?.isEnabled == false
                    && (uiPopup(in: equipHost, itemPickerID)?.cell as? NSPopUpButtonCell)?.menuItem?.title == localization.localized("host.resource.noMatches")
            }
            if nativeAccessibilityControls(equipHost).contains(where: { $0.role == "AXStaticText" && $0.text == localization.localized("host.resource.noMatches") }) {
                fail("equipment search rendered a height-shifting TrainerEmptyState block")
            }
            if abs(equipHost.fittingSize.height - populatedEquipHeight) > 1 {
                fail("DeadCellsEquipmentSection height changed on empty search results")
            }

            model.equipment.equipmentSearch = ""
            model.applyBackendPayload(["live": [
                "phase": "ready", "pid": 4242, "runId": 92, "rows": [],
                "encounter": ["sceneId": 37], "spawnChoices": [],
            ] as [String: Any]])
            wait("empty spawnChoices did not disable level, quality, and item controls") {
                equipHost.layoutSubtreeIfNeeded()
                return uiPopup(in: equipHost, itemPickerID)?.isEnabled == false
                    && uiPopup(in: equipHost, qualityPickerID)?.isEnabled == false
                    && uiFields(in: equipHost).first { $0.accessibilityIdentifier() == "deadcells.acquireEquipment.level" }?.isEnabled == false
            }
            if abs(equipHost.fittingSize.height - populatedEquipHeight) > 1 {
                fail("DeadCellsEquipmentSection height changed when spawnChoices became empty")
            }
        }

        print("deadcells_model_flow_ok")
    }
}
