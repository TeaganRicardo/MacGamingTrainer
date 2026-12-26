import Foundation
import Observation
import SwiftUI

@MainActor
@main
struct DaveWorkbenchFixture {
    static func main() throws {
        try DaveNumericFixture.verify(matrixPath: CommandLine.arguments[3])
        NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let home = URL(fileURLWithPath: CommandLine.arguments[1])
        // Only the in-memory observation and the scratch command recorder
        // supply data. The fixture has no game monitor or product worker.
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: CommandLine.arguments[2]), argumentsPrefix: ["-I", "-S", "-u"])))
        defer { session.stop() }
        let game = DaveTheDiverGameModule.descriptor
        let services = TrainerModuleServices(
            descriptor: game, session: session, logSink: TrainerLogSink(url: home.appendingPathComponent("ui.log")),
            targetObservation: .init(isRunning: true, launchGeneration: 1, processIdentifier: 901))
        let model = DaveTheDiverModel(services: services)
        let strings = TrainerLocalizationStore(defaults: InMemoryDefaults())
        let registered = strings.registerModulePresentation(prefix: DaveTheDiverGameModule.presentationKeyPrefix) {
            DaveTheDiverGameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        precondition(registered && game.displayName == "DAVE THE DIVER")
        verifySectionOwnership(model, strings)

        precondition(model.editorText(.gameSpeed) == "100" && model.observedText(.gameSpeed).isEmpty && model.observedText(.gold).isEmpty)
        var refused: Bool?
        let blocked = model.valueReason(.gameSpeed)
        model.performShortcut("increaseGameSpeed", speedReceipt: { refused = $0 })
        precondition(blocked != nil && refused == false && services.feedback.notice?.text == blocked)
        precondition(model.desiredSpeed == 1)
        services.feedback.clearNotice()
        try session.start(descriptor: game, backendScriptURL: home.appendingPathComponent("worker.py"),
                          applyPayload: model.applyBackendPayload, resetGameState: {}, log: { print($0) })
        wait("Fixture did not become ready") { model.canRefreshFromHost && !session.currentStatus.busy }
        offlinePreset(model, strings)
        let numeric: [String: NSNumber] = [
            "oxygenLevel": 43, "oxygenCapacity": 120, "rounds": 2, "magazine": 6, "gold": 9876543,
            "gameSpeed": 0.85, "stamina": 0.625, "battery": 62.5, "swimSpeed": 1.125, "damageMultiplier": 1.5,
            "hitGrace": 1.5, "cargoPrice": 0.75, "lootPrice": 1.25, "breathTime": 2,
        ]
        let initial = model.editGeneration
        model.applyBackendPayload([
            "pid": 901, "liveAvailable": true, "connected": true, "generation": 1, "region": 1,
            "values": numeric, "desiredSpeed": Double(Float(1.1)), "locks": ["gold"],
            "desired": ["ammo", "oxygen", "freezeFish"], "available": ["ammo", "oxygen"], "active": ["ammo", "oxygen"],
        ])
        precondition(model.connected && model.editGeneration != initial && model.locked == [.gold])
        let oxygen = DaveTheDiverCheats.catalog.definition(id: "oxygen")!
        precondition(model.featurePresentation(oxygen).tint(using: .standard) == TrainerTheme.standard.accent)
        precondition(model.observedText(.gold) == "9876543" && model.editorText(.gameSpeed) == "110" && model.observedText(.gameSpeed) == "85")
        precondition(model.observedText(.stamina) == "62.5" && model.observedText(.battery) == "62.5")
        precondition(model.observedText(.damageMultiplier) == "150" && model.observedText(.swimSpeed) == "112.5")
        precondition(model.observedText(.hitGrace) == "1.5" && model.observedText(.cargoPrice) == "75")
        precondition(model.gameSpeedReadback == .configured(reportedCoefficient: "85%"))
        precondition(model.values[.gameSpeed] == 0.85 && model.values[.gold] == 9876543)
        precondition(model.values[.swimSpeed] == 1.125 && model.values[.damageMultiplier] == 1.5)
        precondition(model.values[.bei] == nil && model.values[.oxygenLevel] == 43 && model.values[.oxygenCapacity] == 120)
        let stale = TrainerTextField.Completion(text: "175", changed: true)
        let restored = model.finishEdit(.swimSpeed, generation: initial, input: stale, localization: strings)
        precondition(restored == "112.5" && stale.validationMessage == nil)
        verifyToolShortcuts()
        let command = DaveTheDiverShortcutStore.orderedActions
        let quick = ["oxygen", "damage", "ammo", "infiniteDrones", "infiniteTraps",
                     "weightless", "perfectCatch", "autoHarpoon", "infiniteItems"]
        let fishing = ["stealth", "freezeFish"]
        // Later controls follow the original ones, so existing shortcut chords stay put.
        let service = ["infiniteWasabi", "infiniteStamina", "patientCustomers"]
        let original = quick + fishing + service
        precondition(DaveTheDiverCheats.restaurantToggles.map(\.id) == service + ["perfectServiceResult", "keepMenuPortions"])
        precondition(DaveTheDiverCheats.commonToggles.map(\.id) == quick)
        precondition(DaveTheDiverCheats.fishingToggles.map(\.id) == fishing)
        precondition(Set(command.prefix(original.count).map(\.rawValue)) == Set(original))
        let management = TrainerManagementGroupSource(changes: services.objectWillChange) {
            DaveTheDiverGameModule.makeManagementCatalog(model: model, localization: strings, toolWindows: .none)?
                .resolvingHostDefaults(localization: strings, diagnostics: services.diagnostics).groups ?? []
        }
        let search = DaveTheDiverGameModule.resolvedWorkbenchSearch(model: model, management: management)!
        for language in TrainerPresentationLanguage.allCases {
            strings.language = language
            let diagnostic = strings.string("host.diagnostics.title")
            precondition(diagnostic == (language == .en ? "Run Diagnostics" : "运行自检"))
            let results = search.search(strings.string("host.diagnostics.export"), strings)
            precondition(results.count == 1 && results[0].title == diagnostic)
            results[0].onNavigate()
            precondition(!model.showDiagnostics && !model.numericControlsExpanded)
            let battery = language == .en ? "Unlimited Battery" : "无限电量"
            let tools = search.search(battery, strings)
            precondition(tools.contains { $0.id == "daveTheDiver.search.infiniteItems" &&
                $0.title == (language == .en ? "Unlimited Tools" : "无限工具") })
            let portions = search.search(language == .en ? "fixed menu" : "定量菜单", strings)
            precondition(portions.contains { $0.id == "daveTheDiver.search.keepMenuPortions" &&
                $0.sectionID == DaveTheDiverGameModule.restaurant.id })
            let fields = search.search("", strings)
            let speedIndex = fields.firstIndex { $0.id == "daveTheDiver.search.gameSpeed" }!
            let prefix = "daveTheDiver.search."
            precondition(fields.filter { $0.sectionID == DaveTheDiverGameModule.common.id }.map(\.id)
                == (quick + ["gameSpeed"]).map { prefix + $0 })
            precondition(fields.filter { $0.sectionID == DaveTheDiverGameModule.fishing.id }.map(\.id)
                == fishing.map { prefix + $0 })
            precondition(fields[speedIndex + 1].id == prefix + fishing[0])
            verifySections(model, strings, quick: quick, fishing: fishing)
            layout(model, strings)
        }
        func commit(_ key: DaveValue, _ text: String, invalid: Bool = false, changed: Bool = true) {
            let input = TrainerTextField.Completion(text: text, changed: changed)
            let before = model.editorText(key)
            let result = model.finishEdit(key, generation: model.editGeneration, input: input, localization: strings)
            let expected = key == .gameSpeed ? model.editorText(key) : before
            precondition(result == expected && (input.validationMessage != nil) == invalid, "\(key) \(text) \(result)")
        }
        commit(.damageMultiplier, "150%")
        commit(.swimSpeed, "2×", invalid: true)
        commit(.stamina, "150%", invalid: true)
        commit(.gold, "598.5", invalid: true)
        commit(.gold, "598.0", invalid: true)
        commit(.gold, "598.00000000000000001", invalid: true)
        commit(.gold, "1e2", invalid: true)
        commit(.gold, "10000000", invalid: true)
        commit(.gold, "inf", invalid: true)
        commit(.gold, "150%", invalid: true)
        let previousCountLanguage = strings.language
        for (language, expected) in [(TrainerPresentationLanguage.en, "Enter a whole number from 0 to 9999999."),
                                     (.zhCN, "请输入 0 至 9999999 之间的整数。")] {
            strings.language = language
            let input = TrainerTextField.Completion(text: "５９８.５", changed: true)
            let current = model.editorText(.gold)
            precondition(model.finishEdit(.gold, generation: model.editGeneration, input: input, localization: strings) == current
                && input.validationMessage == expected, "Gold count rejection did not explain its bounds in \(language)")
        }
        strings.language = previousCountLanguage
        commit(.gold, "777", changed: false)
        mountedValues(model, strings) { window, field in
            for (name, text) in [("damageMultiplier", "175%"), ("stamina", "50"), ("battery", "50%")] {
                type(text, in: field(name), window: window).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
        }
        commit(.gold, " ５９８ ")
        commit(.gameSpeed, "112.5%")
        wait("Speed acknowledgement") { model.desiredSpeed == 1.125 && !session.currentStatus.busy }
        precondition(model.heldSpeedShortcut(.increaseGameSpeed) != nil
            && model.heldSpeedShortcut(.decreaseGameSpeed) != nil && model.heldSpeedShortcut(.ammo) == nil)
        var speedReceipt: Bool?
        model.performShortcut("increaseGameSpeed", speedReceipt: { speedReceipt = $0 })
        precondition(speedReceipt == nil, "a queued speed target is not a Worker receipt")
        model.performShortcut("increaseGameSpeed")
        precondition(model.editorText(.gameSpeed) == "132.5")
        model.performShortcut("decreaseGameSpeed")
        precondition(model.editorText(.gameSpeed) == "122.5" && !model.active.contains("gameSpeed"))
        wait("Speed shortcut") { model.editorText(.gameSpeed) == "122.5" && !session.currentStatus.busy }
        precondition(speedReceipt == true)
        precondition(model.services.feedback.notice?.text == TrainerTextToken(key: "host.hotkeys.speedTarget",
            arguments: ["122.5%"]))
        commit(.gameSpeed, "")
        wait("Clear speed") { model.desiredSpeed == 1 && !session.currentStatus.busy }
        model.toggleLock(.gold)
        model.performShortcut("ammo")
        wait("Queued updates") { !session.currentStatus.busy }
        model.openDiagnostics()
        wait("Check results") { !model.diagnosticsBusy && model.sources.count == 2 }
        precondition(model.showDiagnostics && model.diagnosticsError == nil)
        precondition(model.sources.map(\.status) == [.passed, .unknown])
        model.applyBackendPayload(["liveAvailable": false, "connected": false])
        precondition(model.values.isEmpty && model.locked.isEmpty && model.observedText(.battery).isEmpty)
        precondition(model.featurePresentation(oxygen).tint(using: .standard) == TrainerTheme.standard.warning)
        precondition(model.editorText(.gameSpeed) == "100" && !model.switches["ammo"]!.active)
        precondition(model.gameSpeedReadback == .configured(reportedCoefficient: nil))
        precondition(model.values[.gameSpeed] == nil && model.values[.battery] == nil)
        precondition(model.values[.oxygenLevel] == nil && model.values[.oxygenCapacity] == nil)
        itemJourney(model, session, strings)
        try sceneJourney(home, model, session, strings)
        print("dave_workbench_ok")
    }

    static func verifyToolShortcuts() {
        let defaults = InMemoryDefaults()
        let prefix = DaveTheDiverGameModule.descriptor.id + ".shortcut."
        let old = prefix + "infiniteBattery"
        let custom = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")
        let preferred = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
        let original = DaveTheDiverShortcutStore.make(defaults: defaults)
        precondition(original.chord(.autoHarpoon).keyLabel == "0")
        precondition(original.chord(.infiniteItems).keyLabel == "W")
        defaults.set(custom.payload, forKey: old)
        var migrated = DaveTheDiverShortcutStore.make(defaults: defaults)
        precondition(migrated.chord(.infiniteItems) == custom && defaults.object(forKey: old) == nil)
        precondition(DaveTheDiverShortcutStore.make(defaults: defaults).chord(.infiniteItems) == custom)
        precondition(migrated.set(.infiniteItems, chord: preferred) == .applied)
        defaults.set(custom.payload, forKey: old)
        migrated = DaveTheDiverShortcutStore.make(defaults: defaults)
        precondition(migrated.chord(.infiniteItems) == preferred && migrated.reset())
        precondition(DaveTheDiverShortcutStore.make(defaults: defaults).chord(.infiniteItems) == original.chord(.infiniteItems))
        defaults.set(2, forKey: prefix + "layoutVersion")
        defaults.set(custom.payload, forKey: old)
        precondition(!DaveTheDiverShortcutStore.make(defaults: defaults).canEdit)
        precondition(defaults.object(forKey: old) != nil && defaults.object(forKey: prefix + "infiniteItems") == nil)
    }

    static func inputs(_ view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField { return [field] }
        return view.subviews.flatMap { inputs($0) }
    }

    /// The section stores have independent observation lifetimes. Actual
    /// page visibility dismisses only presentations, without sending setup.
    static func verifySectionOwnership(_ model: DaveTheDiverModel, _ strings: TrainerLocalizationStore) {
        @MainActor final class Invalidation { var occurred = false }
        func track<Value>(_ read: () -> Value) -> Invalidation {
            let probe = Invalidation()
            _ = withObservationTracking(read) {
                MainActor.assumeIsolated { probe.occurred = true }
            }
            return probe
        }

        let numeric = track { model.metrics.readings }
        let feature = track { model.features.settingsAvailable }
        let management = track { model.management.sources }
        model.applyBackendPayload(["settingsAvailable": false])
        precondition(feature.occurred && !numeric.occurred && !management.occurred,
                     "settings observation invalidated unrelated numeric/management owners")
        precondition(model.hostCurrentIssues.map(\.id) == ["daveTheDiver.settingsUnavailable"])
        model.applyBackendPayload(["settingsAvailable": true])
        precondition(model.hostCurrentIssues.isEmpty)

        let issues = track { model.hostCurrentIssues }
        model.applyBackendPayload([
            "liveAvailable": false, "connected": false, "liveRestartRequired": true, "preparation": "repair",
        ])
        precondition(issues.occurred && Set(model.hostCurrentIssues.map(\.id)) ==
            ["daveTheDiver.restartRequired", "daveTheDiver.preparation"])
        model.applyBackendPayload([
            "liveAvailable": false, "connected": false, "liveRestartRequired": false, "preparation": "newer",
        ])
        precondition(model.hostCurrentIssues.map(\.text.key) == ["daveTheDiver.status.newerBackupRecord"])
        model.applyBackendPayload(["liveAvailable": false, "connected": false, "preparation": "missing"])
        precondition(model.hostCurrentIssues.isEmpty, "resolved blocker retained a current issue")

        model.metrics.applyObservation(["values": ["gold": NSNumber(value: 17)]], ready: true)
        precondition(numeric.occurred && !management.occurred)
        precondition(model.values[.gold] == 17)
        model.metrics.retireObservation()
        precondition(model.values.isEmpty)

        let pageVisibility = TrainerGamePageVisibility()
        let view = NSHostingView(rootView: DaveTheDiverView(model: model)
            .frame(width: 704).trainerTheme(.standard).environmentObject(strings)
            .environment(\.trainerGamePageVisibility, pageVisibility))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        // Retire each page-owned presentation using the actual SwiftUI observer.
        for action in ["diagnostics", "shortcuts", "confirm"] {
            pageVisibility.setVisible(true)
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            switch action {
            case "diagnostics": model.management.showDiagnostics = true
            case "shortcuts": model.management.showShortcuts = true
            default: model.management.confirmSetup = .prepare
            }
            precondition(model.showDiagnostics || model.showShortcuts || model.confirmSetup != nil)
            pageVisibility.setVisible(false)
            wait("hidden Dave page retained " + action) {
                view.layoutSubtreeIfNeeded()
                return !model.showDiagnostics && !model.showShortcuts && model.confirmSetup == nil
            }
        }
        print("dave_section_ownership_and_hidden_page_ok")
    }

    static func mountedValues(_ model: DaveTheDiverModel, _ strings: TrainerLocalizationStore,
                              _ body: (NSWindow, (String) -> NSTextField) throws -> Void) rethrows {
        model.numericControlsExpanded = true
        let view = NSHostingView(rootView: DaveTheDiverValuesSection(model: model)
            .frame(width: 704).trainerTheme(.standard).environmentObject(strings))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer {
            window.contentView = nil
            window.close()
            model.numericControlsExpanded = false
        }
        try body(window) { name in
            view.layoutSubtreeIfNeeded()
            return inputs(view).first { $0.accessibilityIdentifier() == "daveTheDiver.metric." + name }!
        }
    }

    // Items stay editable on the boat. The section shows the count that the game
    // kept, and a farm action runs only where the loaded save has a farm.
    static func itemJourney(_ model: DaveTheDiverModel, _ session: TrainerBackendSession, _ strings: TrainerLocalizationStore) {
        model.applyBackendPayload([
            "pid": 901, "connected": true, "liveAvailable": true, "region": 3, "generation": 4,
            "desired": [], "desiredRates": ["moneyMultiplier": 2, "itemMultiplier": Double(Float(1.1))],
            "actions": ["crops", "storage"], "available": ["itemMultiplier"], "values": ["gold": 5],
        ])
        wait("Owned items did not arrive") { model.itemCounts["inventory"] != nil && !session.currentStatus.busy }
        model.itemSearch = "1015001"
        let view = NSHostingView(rootView: VStack {
            DaveTheDiverItemsSection(model: model)
            DaveTheDiverFarmSection(model: model)
        }.frame(width: 704).trainerTheme(.standard).environmentObject(strings))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.contentView = nil; window.close(); model.itemSearch = "" }
        func field(_ text: String) -> NSTextField? {
            view.layoutSubtreeIfNeeded()
            return inputs(view).first { $0.stringValue == text }
        }
        func enter(_ text: String, replacing current: String) {
            wait("No field shows \(current)") { field(current) != nil }
            type(text, in: field(current)!, window: window).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        // A storage observation can disappear without changing the live
        // generation (the other store remains observed). Don't preserve an
        // in-progress item draft or dispatch it when that value is withdrawn.
        wait("Item amount appeared") { field("4") != nil }
        let amount = field("4")!
        let generation = model.editGeneration
        let retiredEditor = type("1234", in: amount, window: window)
        model.applyBackendPayload(["items": ["inventory": ["1015001": 7], "ingredients": ["1023001": 12]]])
        wait("same-owner item observation replaced active draft") {
            amount.currentEditor() != nil && retiredEditor.string == "1234" && model.itemCounts["inventory"]?["1015001"] == 7
        }
        model.applyBackendPayload(["items": ["ingredients": ["1023001": 12]]])
        wait("item observation loss retained native draft") {
            amount.currentEditor() == nil && amount.stringValue.isEmpty
        }
        precondition(model.editGeneration == generation)
        retiredEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        model.applyBackendPayload(["items": ["inventory": ["1015001": 4], "ingredients": ["1023001": 12]]])
        wait("returning item reading did not replace retired draft") {
            field("4") != nil && field("4")?.currentEditor() == nil
        }
        print("dave_item_observation_draft_retired_ok")
        let item = try! DaveItem.shipped.get().items.first { $0.id == "inventory/1015001" }!
        let previousItemLanguage = strings.language
        for (language, expected) in [(TrainerPresentationLanguage.en, "Enter a whole number from 0 to 9999."),
                                     (.zhCN, "请输入 0 至 9999 之间的整数。")] {
            strings.language = language
            for text in ["５.５", "１００００", "inf", "1e2"] {
                let input = TrainerTextField.Completion(text: text, changed: true)
                precondition(model.finishItem(item, generation: model.editGeneration, input: input, localization: strings) == "4"
                    && input.validationMessage == expected, "invalid inventory count was not explained: \(text) in \(language)")
            }
            enter("５.５", replacing: "4")
            wait("Mounted inventory count rejection in \(language)") {
                field("4")?.currentEditor() == nil && field("4")?.toolTip == expected && !session.currentStatus.busy
            }
        }
        strings.language = previousItemLanguage
        enter("５０００", replacing: "4")
        wait("Kept count did not replace the draft") { field("99") != nil && !session.currentStatus.busy }
        enter("250%", replacing: "110")
        wait("Gain rate") { model.rate(.itemMultiplier) == 2.5 && !session.currentStatus.busy }
        func button(_ id: String) -> NativeAccessibilityControl? {
            nativeAccessibilityControls(view).first { $0.role == "AXButton" && $0.identifier == "daveTheDiver.\(id).action" }
        }
        wait("Farm actions") { button("ripenCrops")?.enabled == true && button("breedFish")?.enabled == false }
        precondition(button("ripenCrops")?.press() == true)
        wait("Farm action") { !session.currentStatus.busy }
        model.applyBackendPayload(["liveAvailable": false, "connected": false])
        wait("Offline items") { model.itemCounts.isEmpty && button("ripenCrops")?.enabled == false }
    }

    static func type(_ text: String, in field: NSTextField, window: NSWindow) -> NSTextView {
        precondition(window.makeFirstResponder(field))
        let editor = field.currentEditor() as! NSTextView
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        return editor
    }

    static func sceneJourney(_ home: URL, _ model: DaveTheDiverModel, _ session: TrainerBackendSession,
                             _ strings: TrainerLocalizationStore) throws {
        let file = home.appendingPathComponent("scene")
        let hold = home.appendingPathComponent("hold")
        func pollCount() -> Int {
            (try? String(contentsOf: home.appendingPathComponent("observations"), encoding: .utf8)
                .split(separator: "\n").count) ?? 0
        }
        func statusCount() -> Int {
            (try? String(contentsOf: home.appendingPathComponent("status_reads"), encoding: .utf8)
                .split(separator: "\n").count) ?? 0
        }
        func edits() -> Int {
            (try? String(contentsOf: home.appendingPathComponent("edits"), encoding: .utf8)
                .split(separator: "\n").count) ?? 0
        }
        func show(_ scene: [String: Any], refresh: Bool = true) throws {
            try JSONSerialization.data(withJSONObject: scene).write(to: file, options: .atomic)
            if refresh { model.refreshFromHost() }
        }
        let oxygen = DaveTheDiverCheats.catalog.definition(id: "oxygen")!
        let theme = TrainerTheme.standard
        let base: [String: Any] = [
            "pid": 901, "connected": true, "liveAvailable": true,
            "desired": ["oxygen", "infiniteStamina", "freezeFish"], "desiredSpeed": 1.5,
        ]
        var dive = base
        dive["generation"] = 7
        dive["region"] = 1
        dive["available"] = ["oxygen", "freezeFish"]
        dive["active"] = ["oxygen", "freezeFish"]
        dive["values"] = ["swimSpeed": 1.1, "gold": 98, "oxygenLevel": 64, "oxygenCapacity": 100]
        dive["locks"] = ["gold"]
        dive["baseRounds"] = 6
        model.applyBackendPayload(dive)
        let generation = model.editGeneration
        // Connected and idle: no background observe_scene or status polls fire.
        let idleStatusBefore = statusCount()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        precondition(pollCount() == 0 && statusCount() == idleStatusBefore, "connected idle model must not poll")
        try Data().write(to: hold)
        try mountedValues(model, strings) { window, field in
            wait("Swim speed did not mount") { field("swimSpeed").stringValue == "110" }
            let editor = type("225%", in: field("swimSpeed"), window: window)
            let before = statusCount()
            model.hostDidBecomeActive()
            wait("Missing activation refresh") { statusCount() > before }
            precondition(session.currentStatus.busy && model.hostActionsEnabled && model.featureReason("oxygen") == nil)
            precondition(model.hostActionPause?.preservesStatusColor == true)
            dive["values"] = ["swimSpeed": 1.2, "gold": 99, "oxygenLevel": 63, "oxygenCapacity": 100]
            try show(dive, refresh: false)
            try FileManager.default.removeItem(at: hold)
            wait("Activation refresh was lost") { model.values[.gold] == 99 }
            precondition(model.editGeneration == generation && editor.string == "225%")
            precondition(model.locked == [.gold] && model.active.contains("freezeFish"))
            // An unavailable frame invalidates drafts even with a reused
            // generation. Ignore stray old capabilities and readings.
            var loading = dive
            loading["region"] = 0
            try show(loading)
            wait("Loading kept the old editor") {
                model.editGeneration != generation && model.values.isEmpty && field("swimSpeed").stringValue.isEmpty
            }
            precondition(model.locked.isEmpty && model.baseRounds == 0 && model.active.isEmpty)
            precondition(model.featurePresentation(oxygen).tint(using: theme) == theme.warning)
            precondition(model.desiredSpeed == 1.5 && model.switches["freezeFish"]?.enabled == true)
        }
        var boat = base
        boat["region"] = 3
        boat["generation"] = 8
        boat["values"] = ["gold": 0]
        try show(boat)
        wait("Boat balance did not replace loading") { model.observedText(.gold) == "0" }
        let old = TrainerTextField.Completion(text: "500", changed: true)
        let balance = model.finishEdit(.gold, generation: generation, input: old, localization: strings)
        precondition(balance == "0" && model.observedText(.oxygenLevel).isEmpty)
        dive["generation"] = 9
        dive["locks"] = []
        dive["active"] = []
        try show(dive)
        wait("Missing dive readiness") { model.available.contains("oxygen") }
        precondition(model.featurePresentation(oxygen).tint(using: theme) == theme.warning)
        dive["active"] = ["oxygen", "freezeFish"]
        try show(dive)
        wait("Oxygen was not confirmed") { model.featurePresentation(oxygen).tint(using: theme) == theme.accent }
        try sameSceneReadback(dive, model, strings, show: { try show($0) }, edits: edits)
        var service = base
        service["generation"] = 10
        service["region"] = 2
        service["values"] = ["stamina": 0.5, "wasabi": 3]
        service["maxWasabi"] = 10
        service["active"] = ["infiniteStamina"]
        service["available"] = ["infiniteStamina"]
        try show(service)
        wait("Restaurant did not replace dive controls") { model.active == ["infiniteStamina"] }
        precondition(model.observedText(.stamina) == "50" && model.maxWasabi == 10 && model.values[.gold] == nil)
        precondition(model.switches["oxygen"]!.enabled && !model.switches["oxygen"]!.active)
        dive["generation"] = 11
        try show(dive)
        wait("Missing second dive") { model.active.contains("freezeFish") }
        precondition(model.maxWasabi == 0 && model.values[.stamina] == nil && model.locked.isEmpty)
        precondition(model.sources.count == 2 && model.desiredSpeed == 1.5)
        try featureShortcutReceipts(home, dive, model, session)
        model.applyBackendPayload(dive)
        model.disconnectFromHost()
        wait("Disconnect did not settle") { !model.connected && !session.currentStatus.busy }
        let settled = statusCount()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        precondition(pollCount() == 0 && statusCount() == settled && model.values.isEmpty && !model.connected)
        model.applyBackendPayload(dive)
        model.beginTerminationFromHost()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        precondition(pollCount() == 0 && statusCount() == settled)
        print("dave_scene_journey_ok")
    }

    static func featureShortcutReceipts(_ home: URL, _ dive: [String: Any], _ model: DaveTheDiverModel,
                                        _ session: TrainerBackendSession) throws {
        let response = home.appendingPathComponent("feature-reply")
        let hold = home.appendingPathComponent("hold-feature-reply")
        let held = home.appendingPathComponent("feature-held")
        defer {
            for file in [response, hold, held] { try? FileManager.default.removeItem(at: file) }
        }
        var baseline = dive
        baseline["active"] = []
        var sounds: [TrainerHotkeyFeedback] = []
        func trigger(desired: [String], receipt: [String: Any]) throws {
            wait("previous feature settled") { !session.currentStatus.busy }
            baseline["desired"] = desired
            model.applyBackendPayload(baseline)
            sounds.removeAll()
            try JSONSerialization.data(withJSONObject: receipt).write(to: response)
            model.performShortcut("oxygen", playFeatureFeedback: { sounds.append($0) })
            precondition(sounds.isEmpty, "A queued shortcut is not a reply")
        }
        func settle() {
            wait("feature receipt and sound") { !session.currentStatus.busy && sounds.count == 1 }
            precondition(sounds.count == 1)
        }
        // Cached connected/eligible oxygen is inactive. An offline setting
        // response to release must nevertheless be deferred, not completed.
        try trigger(desired: ["oxygen"], receipt: [:])
        settle()
        if case .deferred = sounds[0] {} else { preconditionFailure("Desired-only receipt was not deferred") }

        var receipt = baseline
        receipt.removeValue(forKey: "desired")
        receipt["active"] = ["oxygen"]
        try trigger(desired: [], receipt: receipt)
        settle()
        if case .completed = sounds[0] {} else { preconditionFailure("Confirmed activation was not completed") }

        receipt["active"] = []
        try trigger(desired: ["oxygen"], receipt: receipt)
        settle()
        if case .completed = sounds[0] {} else { preconditionFailure("Explicit empty active list did not confirm release") }

        try trigger(desired: [], receipt: receipt)
        settle()
        if case .unconfirmed = sounds[0] {} else { preconditionFailure("Eligibility was treated as confirmed activation") }

        receipt.removeValue(forKey: "available")
        receipt.removeValue(forKey: "active")
        try trigger(desired: [], receipt: receipt)
        settle()
        if case .unconfirmed = sounds[0] {} else { preconditionFailure("Missing readback was treated as confirmed") }

        receipt["available"] = []
        receipt["active"] = []
        try trigger(desired: [], receipt: receipt)
        settle()
        if case .deferred = sounds[0] {} else { preconditionFailure("Scene-ineligible receipt was not deferred") }

        // Keep the process PID and the model's owner unchanged, but retire the
        // Core admission epoch before the held response arrives. It must be silent.
        receipt["available"] = ["oxygen"]
        receipt["active"] = ["oxygen"]
        try Data().write(to: hold)
        try trigger(desired: [], receipt: receipt)
        wait("feature receipt held") { FileManager.default.fileExists(atPath: held.path) }
        precondition(sounds.isEmpty)
        session.invalidateTargetObservation()
        try FileManager.default.removeItem(at: hold)
        wait("retired feature settled") { !session.currentStatus.busy }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        precondition(sounds.isEmpty, "Retired same-PID receipt played a sound")
    }

    // Later reports from the same scene update readouts without a write. The
    // desired speed stays separate from the reported time coefficient, and a
    // field the report withdraws drops its focused draft.
    static func sameSceneReadback(_ dive: [String: Any], _ model: DaveTheDiverModel, _ strings: TrainerLocalizationStore,
                                  show: ([String: Any]) throws -> Void, edits: () -> Int) throws {
        let generation = model.editGeneration
        let writes = edits()
        precondition(model.observedText(.gameSpeed).isEmpty && model.editorText(.gameSpeed) == "150")
        precondition(model.values[.gameSpeed] == nil)
        precondition(model.values[.lootPrice] == nil && model.values[.damageMultiplier] == nil)
        precondition(model.values[.rounds] == nil && model.values[.magazine] == nil)
        var report = dive
        report["values"] = ["swimSpeed": 1.2, "gameSpeed": 0.85, "gold": 99, "oxygenLevel": 63, "oxygenCapacity": 100]
        try show(report)
        wait("Reported time coefficient did not arrive") { model.observedText(.gameSpeed) == "85" }
        precondition(model.values[.gameSpeed] == 0.85 && model.gameSpeedReadback == .configured(reportedCoefficient: "85%"))
        try mountedValues(model, strings) { window, field in
            wait("Swim speed did not mount in the same scene") { field("swimSpeed").stringValue == "120" }
            _ = type("175%", in: field("swimSpeed"), window: window)
            report["values"] = ["gameSpeed": 0.9, "gold": 99, "oxygenLevel": 63, "oxygenCapacity": 100]
            try show(report)
            wait("Same-scene report did not update the coefficient or withdraw swim speed") {
                model.observedText(.gameSpeed) == "90" && model.values[.swimSpeed] == nil
                    && field("swimSpeed").stringValue.isEmpty && field("swimSpeed").currentEditor() == nil
            }
            precondition(model.values[.gameSpeed] == 0.9 && model.gameSpeedReadback == .configured(reportedCoefficient: "90%"))
            precondition(model.values[.swimSpeed] == nil && model.values[.gold] == 99)
            report["values"] = ["swimSpeed": 1.3, "gold": 99, "oxygenLevel": 63, "oxygenCapacity": 100]
            try show(report)
            wait("Returning swim speed kept the withdrawn draft or the omitted coefficient") {
                field("swimSpeed").stringValue == "130" && model.observedText(.gameSpeed).isEmpty
            }
        }
        precondition(model.gameSpeedReadback == .configured(reportedCoefficient: nil))
        precondition(model.values[.gameSpeed] == nil && model.values[.swimSpeed] == 1.3)
        precondition(model.editorText(.gameSpeed) == "150" && model.desiredSpeed == 1.5)
        precondition(model.editGeneration == generation && model.values[.gold] == 99 && edits() == writes)
        // A report from another process cannot replace this scene or its settings.
        var stranger = dive
        stranger["pid"] = 902
        stranger["generation"] = 12
        stranger["desiredSpeed"] = 0.5
        stranger["values"] = ["swimSpeed": 2, "gameSpeed": 0.5, "gold": 1]
        let held = model.values
        model.applyBackendPayload(stranger)
        precondition(model.values == held && model.editGeneration == generation && model.desiredSpeed == 1.5)
        precondition(model.connected && model.observedText(.swimSpeed) == "130" && edits() == writes)
    }

    static func wait(_ message: String, until done: () -> Bool) {
        let limit = Date().addingTimeInterval(4)
        while !done(), Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        precondition(done(), message)
    }

    static func offlinePreset(_ model: DaveTheDiverModel, _ strings: TrainerLocalizationStore) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 704, height: 650),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        model.numericControlsExpanded = true
        let section = NSHostingView(rootView: DaveTheDiverValuesSection(model: model)
            .trainerTheme(.standard).environmentObject(strings))
        window.contentView = section
        defer {
            window.contentView = nil
            window.close()
            model.numericControlsExpanded = false
        }
        func featureLock(_ id: String) -> NativeAccessibilityControl? {
            section.layoutSubtreeIfNeeded()
            return nativeAccessibilityControls(section).first { $0.role == "AXButton" && $0.identifier == "daveTheDiver.lock." + id }
        }
        let features = ["oxygen", "ammo", "infiniteDrones", "infiniteTraps",
                        "infiniteWasabi", "infiniteStamina", "infiniteItems"]
        let amounts: [DaveValue] = [.carryCapacity, .gold, .bei, .chefFlame, .followers, .research, .trust,
                                   .likes, .tips, .otherSales, .serving, .charm, .damageMultiplier, .swimSpeed,
                                   .depthBonus, .hitGrace, .breathTime, .lootPrice, .cargoPrice]
        for lang in TrainerPresentationLanguage.allCases {
            strings.language = lang
            wait("Missing numeric locks in \(lang)") {
                section.layoutSubtreeIfNeeded()
                let nodes = nativeAccessibilityControls(section)
                let identifiers = nodes.filter { $0.role == "AXButton" }.compactMap(\.identifier)
                let expected = features.map { "daveTheDiver.lock." + $0 } + amounts.map {
                    "trainer.lock." + $0.definition.label.resolve(using: strings)
                }
                return expected.allSatisfy { id in identifiers.filter { $0 == id }.count == 1 }
                    && !nodes.contains { $0.role == "AXCheckBox" }
            }
            for id in features {
                let lock = featureLock(id)
                precondition(lock?.enabled == true && model.switches[id]?.desired != true)
            }
        }
        precondition(!model.connected && model.valueReason(.oxygenLevel) != nil)
        verifyPaint(in: section, identifier: "daveTheDiver.lock.oxygen", expected: .neutral)
        precondition(featureLock("oxygen")?.press() == true)
        let feature = DaveTheDiverCheats.catalog.definition(id: "oxygen")!
        wait("Offline selection acknowledged") { model.switches["oxygen"]?.desired == true }
        precondition(model.featurePresentation(feature).tint(using: .standard) == TrainerTheme.standard.warning)
        verifyPaint(in: section, identifier: "daveTheDiver.lock.oxygen", expected: .orange)
    }

    enum LockPaint { case neutral, orange, purple }

    // Sample only the production padlock's frame, not the metric's colorful icon.
    static func verifyPaint(in host: NSView, identifier: String, expected: LockPaint) {
        wait("Incorrect rendered lock color: \(identifier), expected \(expected)") {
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

    static func verifySections(_ model: DaveTheDiverModel, _ strings: TrainerLocalizationStore,
                               quick: [String], fishing: [String]) {
        func labels<V: View>(_ view: V, expected: [String]) {
            let section = NSHostingView(rootView: view.frame(width: 704)
                .trainerTheme(.standard).environmentObject(strings))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: section.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = section
            defer { window.contentView = nil; window.close() }
            let identifiers = Set(expected.map { "trainer.toggle." + $0 })
            wait("Missing or misplaced Dave switches: \(expected)") {
                section.layoutSubtreeIfNeeded()
                let switches = nativeAccessibilityControls(section)
                    .filter { ["AXCheckBox", "AXSwitch"].contains($0.role ?? "") }
                return switches.count == identifiers.count && Set(switches.compactMap(\.identifier)) == identifiers
            }
        }
        labels(DaveTheDiverCommonSection(model: model), expected: quick)
        labels(DaveTheDiverToggleSection(model: model, section: DaveTheDiverGameModule.fishing,
                                        toggles: DaveTheDiverCheats.fishingToggles), expected: fishing)
        labels(DaveTheDiverFarmSection(model: model), expected: ["fishFarmIgnoreDensity"])
        labels(DaveTheDiverItemsSection(model: model), expected: ["moneyMultiplier", "itemMultiplier", "noMaterialConsume"])
    }

    static func layout(_ model: DaveTheDiverModel, _ strings: TrainerLocalizationStore) {
        let theme = TrainerTheme.standard
        let width = theme.contentMinWidth - 2 * theme.pagePadding
        let content = DaveTheDiverValuesSection(model: model)
            .frame(width: width).trainerTheme(theme).environmentObject(strings)
        let host = NSHostingView(rootView: content)
        let collapsed = host.fittingSize
        model.numericControlsExpanded = true
        let expanded = NSHostingView(rootView: content)
        let size = expanded.fittingSize
        precondition(abs(size.width - width) < 1 && size.height > collapsed.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = expanded
        defer {
            window.contentView = nil
            window.close()
        }
        expanded.layoutSubtreeIfNeeded()
        verifyPaint(in: expanded, identifier: "daveTheDiver.lock.oxygen", expected: .purple)
        verifyPaint(in: expanded, identifier: "trainer.lock." + DaveValue.gold.definition.label.resolve(using: strings), expected: .purple)
        let fields = inputs(expanded)
        let centers = fields.map { $0.convert($0.bounds, to: expanded).midY }.sorted()
        precondition(centers.count == 29)
        var index = 0
        for count in [6, 4, 4, 4, 4, 4, 3] {
            precondition(centers[index + count - 1] - centers[index] <= 1,
                         "Misaligned inputs in \(strings.language) at field \(index)")
            index += count
        }
        let identifiers = Set(fields.compactMap { $0.identifier?.rawValue }.filter { $0.hasPrefix("daveTheDiver.metric.") })
        let percentKeys = ["battery", "stamina", "damageMultiplier", "swimSpeed", "breathTime", "lootPrice", "cargoPrice"]
        precondition(identifiers == Set(percentKeys.map { "daveTheDiver.metric." + $0 }))
        print("Dave grid", strings.language.rawValue, collapsed, size)
        model.numericControlsExpanded = false
    }
}
