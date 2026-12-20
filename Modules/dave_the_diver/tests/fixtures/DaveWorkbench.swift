import Foundation
import SwiftUI

@MainActor
@main
struct DaveWorkbenchFixture {
    static func percentFields() throws {
        let expected: [DaveValue: ClosedRange<Double>] = [
            .gameSpeed: 0.1...5, .damageMultiplier: 0.1...100, .swimSpeed: 0.1...5,
            .breathTime: 0.1...10, .cargoPrice: 0.1...10, .lootPrice: 0.1...10,
            .battery: 0...100, .stamina: 0...1,
        ]
        precondition(Set(DaveValue.allCases.filter { DaveWorkbenchPercent.field($0) != nil }) == Set(expected.keys))
        for (key, range) in expected {
            let field = DaveWorkbenchPercent.field(key)!
            precondition(DaveWorkbenchPercent.encodedBounds(key, active: []) == range)
            for encoded in [range.lowerBound, range.upperBound, key == .battery ? 61.25 : 0.6125] {
                let roundTrip = try field.parse(field.editable(encoded))
                precondition(roundTrip == encoded)
            }
            if key == .stamina || key == .battery {
                let zero = try field.parse("0%")
                let half = try field.parse("50%")
                precondition(zero == 0 && half == (key == .battery ? 50 : 0.5))
                precondition((try? field.parse("150%")) == nil)
                let armed = DaveWorkbenchPercent.field(key, active: ["infiniteBattery", "infiniteStamina"])!
                precondition((try? armed.parse("0%")) == nil)
                let min = try armed.parse(key == .battery ? "0.01%" : "1%")
                precondition(min == 0.01)
            } else {
                let factor = try field.parse("150%")
                precondition(factor == 1.5 && field.editable(factor) == "150")
                precondition((try? field.parse("0%")) == nil)
            }
            precondition((try? field.parse("1.5×")) == nil)
            precondition((try? field.parse("10001%")) == nil)
            if key != .gameSpeed { precondition((try? field.parse("")) == nil) }
        }
        let speed = DaveWorkbenchPercent.gameSpeed
        let reset = try speed.parse("")
        precondition(reset == 1 && speed.offset(1.125, by: 10) == 1.225)
        precondition(speed.offset(0.11, by: -10) == 0.1 && speed.offset(4.99, by: 10) == 5)
        precondition((try? speed.parse("9.99%")) == nil && (try? speed.parse("500.01%")) == nil)
        for raw: Float in [0.1, 1.1, 1.125, 1.6000001, 0.12345679, 2.675] {
            let reading = DaveWorkbenchPercent.reading(NSNumber(value: Double(raw)))!
            let encoded = try speed.parse(speed.editable(reading))
            precondition(Float(encoded) == raw)
        }
    }

    static func main() throws {
        try percentFields()
        _ = NSApplication.shared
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
        precondition(model.observedText(.gameSpeed) == "100" && model.observedText(.gold).isEmpty)
        try session.start(descriptor: game, backendScriptURL: home.appendingPathComponent("worker.py"),
                          applyPayload: model.applyBackendPayload, resetGameState: {}, log: { print($0) })
        wait("Fixture did not become ready") { model.canRefreshFromHost && !session.currentStatus.busy }
        offlinePreset(model, strings)
        let numeric: [String: NSNumber] = [
            "oxygenLevel": 43, "oxygenCapacity": 120, "rounds": 2, "magazine": 6, "gold": 9876543,
            "stamina": 0.625, "battery": 62.5, "swimSpeed": 1.125, "damageMultiplier": 1.5,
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
        precondition(model.observedText(.gold) == "9876543" && model.observedText(.gameSpeed) == "110")
        precondition(model.observedText(.stamina) == "62.5" && model.observedText(.battery) == "62.5")
        precondition(model.observedText(.damageMultiplier) == "150" && model.observedText(.swimSpeed) == "112.5")
        precondition(model.observedText(.hitGrace) == "1.5" && model.observedText(.cargoPrice) == "75")
        let stale = TrainerTextField.Completion(text: "175", changed: true)
        let restored = model.finishEdit(.swimSpeed, generation: initial, input: stale, localization: strings)
        precondition(restored == "112.5" && stale.validationMessage == nil)
        let command = DaveTheDiverShortcutStore.orderedActions
        let visible = (DaveTheDiverCheats.commonToggles + DaveTheDiverCheats.restaurantToggles).map(\.id)
        precondition(command.prefix(visible.count).map(\.rawValue) == visible)
        let search = DaveTheDiverGameModule.workbenchSearch(model: model)!
        for language in TrainerPresentationLanguage.allCases {
            strings.language = language
            let diagnostic = strings.string("daveTheDiver.diagnostics.title")
            precondition(diagnostic == (language == .en ? "Run Diagnostics" : "运行自检"))
            let results = search.search(strings.string("daveTheDiver.diagnostics.export"), strings)
            precondition(results.count == 1 && results[0].title == diagnostic)
            results[0].onNavigate()
            precondition(!model.showDiagnostics && !model.numericControlsExpanded)
            let fields = search.search("", strings)
            let speedIndex = fields.firstIndex { $0.id == "daveTheDiver.search.gameSpeed" }!
            precondition(fields[speedIndex - 1].id == "daveTheDiver.search.infiniteItems")
            layout(model, strings)
        }
        func commit(_ key: DaveValue, _ text: String, invalid: Bool = false, changed: Bool = true) {
            let input = TrainerTextField.Completion(text: text, changed: changed)
            let before = model.observedText(key)
            let result = model.finishEdit(key, generation: model.editGeneration, input: input, localization: strings)
            let expected = key == .gameSpeed ? model.observedText(key) : before
            precondition(result == expected && (input.validationMessage != nil) == invalid, "\(key) \(text) \(result)")
        }
        commit(.damageMultiplier, "150%")
        commit(.swimSpeed, "2×", invalid: true)
        commit(.stamina, "150%", invalid: true)
        commit(.gold, "598.5", invalid: true)
        commit(.gold, "150%", invalid: true)
        commit(.gold, "777", changed: false)
        commit(.damageMultiplier, "175%")
        commit(.stamina, "50")
        commit(.battery, "50%")
        commit(.gold, "598")
        commit(.gameSpeed, "112.5%")
        wait("Speed acknowledgement") { model.desiredSpeed == 1.125 && !session.currentStatus.busy }
        model.performShortcut("increaseGameSpeed")
        model.performShortcut("increaseGameSpeed")
        precondition(model.observedText(.gameSpeed) == "132.5")
        model.performShortcut("decreaseGameSpeed")
        precondition(model.observedText(.gameSpeed) == "122.5" && !model.active.contains("gameSpeed"))
        wait("Speed shortcut") { model.observedText(.gameSpeed) == "122.5" && !session.currentStatus.busy }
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
        precondition(model.observedText(.gameSpeed) == "100" && !model.switches["ammo"]!.active)
        print("dave_workbench_ok")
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
        func checkbox(_ id: String) -> NativeAccessibilityControl? {
            section.layoutSubtreeIfNeeded()
            let title = strings.string("daveTheDiver.feature." + id)
            return namedNativeControl(section, role: "AXCheckBox", name: title)
        }
        for lang in TrainerPresentationLanguage.allCases {
            strings.language = lang
            for id in ["oxygen", "ammo", "infiniteBattery", "infiniteDrones", "infiniteTraps",
                       "infiniteWasabi", "infiniteStamina", "infiniteItems"] {
                wait("Missing preset \(id) in \(lang)") { checkbox(id)?.enabled == true }
            }
        }
        precondition(!model.connected && model.valueReason(.oxygenLevel) != nil)
        precondition(checkbox("oxygen")?.press() == true)
        let feature = DaveTheDiverCheats.catalog.definition(id: "oxygen")!
        wait("Offline selection acknowledged") { model.switches["oxygen"]?.desired == true }
        precondition(model.featurePresentation(feature).tint(using: .standard) == TrainerTheme.standard.warning)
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
        func inputs(_ view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField { return [field] }
            return view.subviews.flatMap { inputs($0) }
        }
        let fields = inputs(expanded)
        let centers = fields.map { $0.convert($0.bounds, to: expanded).midY }.sorted()
        precondition(centers.count == 29)
        var index = 0
        for count in [6, 4, 4, 4, 4, 4, 3] {
            precondition(centers[index + count - 1] - centers[index] <= 1,
                         "Misaligned inputs in \(strings.language) at field \(index)")
            index += count
        }
        let identifiers = Set(fields.map { $0.accessibilityIdentifier() }.filter { !$0.isEmpty })
        let percentKeys = ["battery", "stamina", "damageMultiplier", "swimSpeed", "breathTime", "lootPrice", "cargoPrice"]
        precondition(identifiers == Set(percentKeys.map { "daveTheDiver.metric." + $0 }))
        print("Dave grid", strings.language.rawValue, collapsed, size)
        model.numericControlsExpanded = false
    }
}
