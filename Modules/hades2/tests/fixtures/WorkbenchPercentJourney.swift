import AppKit
import Combine
import Foundation
import SwiftUI
@testable import Hades2
@testable import TrainerCore

@main struct WorkbenchPercentJourney {
    @MainActor static func main() throws {
        let python = URL(fileURLWithPath: CommandLine.arguments[1])
        let worker = URL(fileURLWithPath: CommandLine.arguments[2])
        let folder = worker.deletingLastPathComponent()
        NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1
        )))
        defer { session.stop(suppressTerminationError: true) }
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: folder.appendingPathComponent("percent-trainer.log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("fake-run-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        model.values.numericControlsExpanded = true
        let theme = TrainerTheme.standard
        let viewport = theme.contentMinWidth - 2 * theme.pagePadding
        let host = NSHostingView(rootView: VStack {
            Hades2ValuesSection(model: model)
            Hades2ResourcesSection(model: model)
        }.frame(width: viewport).environmentObject(localization).trainerTheme(theme))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: viewport, height: 900),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() { fatalError(message) }
        }
        func wait(_ message: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            repeat {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            fatalError(message)
        }
        func fields(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }
        func field(_ id: String) -> NSTextField {
            wait("missing native editor \(id)") { fields(host).contains { $0.accessibilityIdentifier() == id } }
            return fields(host).first { $0.accessibilityIdentifier() == id }!
        }
        func type(_ draft: String, at id: String) -> NSTextView {
            let control = field(id)
            check(window.makeFirstResponder(control), "\(id) could not focus")
            guard let editor = control.currentEditor() as? NSTextView else { fatalError("missing editor for \(id)") }
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            return editor
        }
        func enter(_ draft: String, at id: String) {
            type(draft, at: id).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        func commands(_ name: String) -> [[String: Any]] {
            let file = folder.appendingPathComponent("percent-commands.jsonl")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            }.filter { $0["command"] as? String == name }
        }
        func refreshObservation() {
            wait("earlier requests did not settle before reading status") { !model.busy }
            let before = commands("status").count
            model.refreshFromHost()
            wait("passive status did not complete") { commands("status").count == before + 1 && !model.busy }
        }
        func lastParams(_ command: String) -> [String: Any]? {
            commands(command).last?["params"] as? [String: Any]
        }
        func lastValue(_ command: String, id: String, value: Double) -> Bool {
            guard let params = lastParams(command) else { return false }
            return params[command == "set_stat" ? "stat" : "feature"] as? String == id
                && params["value"] as? Double == value
        }

        wait("legacy factor and precise mana cost did not mount") {
            model.connected && !model.busy
                && field("damageMultiplier").stringValue == "375" && field("manaCost").stringValue == "80.1234"
        }
        let preciseMana = field("manaCost")
        check((preciseMana.stringValue as NSString).size(withAttributes: [.font: preciseMana.font!]).width
              <= preciseMana.bounds.width, "compact mana editor clips 80.1234")
        let beforeInitialObservation = commands("set_stat").count
        check(window.makeFirstResponder(preciseMana) && window.makeFirstResponder(nil),
              "initial passive revisit did not finish")
        refreshObservation()
        check(commands("set_stat").count == beforeInitialObservation && preciseMana.stringValue == "80.1234"
              && model.values.observedStatTargets["manaCost"] == 80.1234, "passive status rewrote precise mana cost")
        check(field("moneyMultiplier").placeholderString == "200"
              && field("resourceMultiplier").placeholderString == "200", "gain presets are not percentage inputs")
        check(field("moveSpeed").stringValue == "100", "native movement observation was presented as an editable target")
        check(model.values.observedStatPercents["moveSpeed"] == 130, "native movement reading was lost")
        check(field("enemyProjectileSpeed").stringValue == "65" && model.values.observedStatTargets["enemyProjectileSpeed"] == 42,
              "a lock target replaced the reported projectile coefficient")

        // The Values section contains independent connection, stat and
        // durable-setting projections. A full draft snapshot must not mistake
        // an update in another projection for a missing focused field.
        let damageField = field("damageMultiplier")
        let beforeDurableDraft = commands("set_desired").count
        let damageDraft = type("376%", at: "damageMultiplier")
        model.applyBackendPayload(["stats": [
            "enemyProjectileSpeed": ["value": 39, "target": 42],
            "manaCost": ["value": 80.1234, "target": 80.1234],
        ]])
        wait("a stat-only observation retired a durable focused draft") {
            field("enemyProjectileSpeed").stringValue == "39"
                && damageField.currentEditor() != nil && damageDraft.string == "376%"
        }
        damageDraft.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        refreshObservation()
        wait("cancelled durable draft did not restore reported value") {
            damageField.currentEditor() == nil && damageField.stringValue == "375"
        }
        check(commands("set_desired").count == beforeDurableDraft,
              "refresh or cancel sent a durable draft")
        print("hades2_cross_projection_draft_preserved_ok")

        // Exercise the shipping element grid separately so its native layout
        // does not affect the rest of this percentage journey.
        do {
            let elementHost = NSHostingView(rootView: Hades2ElementsPanel(model: model)
                .frame(width: viewport).environmentObject(localization).trainerTheme(theme))
            let elementWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: viewport, height: 140),
                styleMask: [.titled], backing: .buffered, defer: false)
            elementWindow.isReleasedWhenClosed = false
            elementWindow.contentView = elementHost
            defer { elementWindow.contentView = nil; elementWindow.close() }
            func elements(_ fire: Int?, _ water: Int) {
                var rows: [[String: Any]] = [["id": "Water", "name": "Water", "count": water]]
                if let fire { rows.append(["id": "Fire", "name": "Fire", "count": fire]) }
                model.applyBackendPayload(["elements": rows])
            }
            let elementGeneration = model.editGeneration
            let beforeElement = commands("set_element").count
            model.applyBackendPayload(["capabilities": ["setStats": true, "setFeature": true, "setElements": true]])
            elements(17, 19)
            wait("element readings did not mount") {
                elementHost.layoutSubtreeIfNeeded()
                return fields(elementHost).contains { $0.stringValue == "17" && $0.isEnabled }
            }
            let fire = fields(elementHost).first { $0.stringValue == "17" }!
            check(elementWindow.makeFirstResponder(fire), "element editor could not focus")
            guard let editor = fire.currentEditor() as? NSTextView else { fatalError("missing element editor") }
            editor.insertText("23", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            elements(18, 20)
            wait("same-owner element update replaced active draft") {
                elementHost.layoutSubtreeIfNeeded()
                return fire.currentEditor() != nil && editor.string == "23"
                    && fields(elementHost).contains { $0.stringValue == "20" }
            }
            elements(nil, 21)
            wait("lost element observation retained active editor") {
                elementHost.layoutSubtreeIfNeeded()
                return fire.currentEditor() == nil && fire.stringValue.isEmpty
                    && fields(elementHost).contains { $0.stringValue == "21" }
            }
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            elements(17, 19)
            wait("returning element retained obsolete draft") {
                elementHost.layoutSubtreeIfNeeded()
                return fire.currentEditor() == nil && fire.stringValue == "17"
            }
            check(model.editGeneration == elementGeneration && commands("set_element").count == beforeElement,
                  "observation-only element changes retired the wrong owner or wrote")
            model.applyBackendPayload(["elements": [] as [[String: Any]]])
        }
        refreshObservation()
        print("hades2_element_observation_draft_retired_ok")

        let beforeIncoming = commands("set_stat").count
        model.applyBackendPayload(["stats": [
            "enemyProjectileSpeed": ["value": 38, "target": 42],
            "moveSpeed": ["value": 100, "target": 100, "observedPercent": 142],
        ]])
        wait("passive report failed to replace the coefficient or preserve the speed target") {
            field("enemyProjectileSpeed").stringValue == "38" && field("moveSpeed").stringValue == "100"
                && model.values.observedStatPercents["moveSpeed"] == 142
        }
        check(window.makeFirstResponder(field("enemyProjectileSpeed")) && window.makeFirstResponder(nil),
              "passive coefficient focus did not end")
        refreshObservation()
        wait("fixture refresh did not restore the initial stats") {
            field("enemyProjectileSpeed").stringValue == "65" && model.values.observedStatPercents["moveSpeed"] == 130
        }
        check(commands("set_stat").count == beforeIncoming, "incoming readback or unchanged blur sent a write")
        // One passive report changes all five independent game percentages.
        // Each readout follows its own report; targets, locks and edits do not move.
        let passivePercents: [(String, Double)] = [
            ("moveSpeed", 141.5), ("sprintSpeed", 122), ("dashSpeed", 137.25),
            ("attackSpeed", 118), ("castRadius", 162.5),
        ]
        // Stats arrive as one snapshot, so a report repeats the rows it leaves alone.
        let unchangedRows: [String: Any] = [
            "enemyProjectileSpeed": ["value": 65, "target": 42] as [String: Any],
            "manaCost": ["value": 80.1234, "target": 80.1234] as [String: Any],
            "grasp": ["value": 50] as [String: Any],
        ]
        func passiveStats(_ rows: [String: Any]) -> [String: Any] {
            unchangedRows.merging(rows) { _, row in row }
        }
        let statWritesBeforePassive = commands("set_stat").count
        let desiredWritesBeforePassive = commands("set_desired").count
        let targetsBeforePassive = model.values.observedStatTargets
        let locksBeforePassive = model.values.desiredLocks
        var measuredRows: [String: Any] = [:]
        for (id, percent) in passivePercents {
            measuredRows[id] = ["value": 100, "observedPercent": percent] as [String: Any]
        }
        model.applyBackendPayload(["stats": passiveStats(measuredRows)])
        wait("passive report did not update every independent percentage") {
            passivePercents.allSatisfy { id, percent in
                let reading: String = Hades2DraftText.compactNumber(percent) + "%"
                return model.values.observedStatPercents[id] == percent && field(id).stringValue == "100"
                    && model.statMeasurement(id) == reading
            } && field("grasp").stringValue == "50"
        }
        let targetsKept = model.values.observedStatTargets == targetsBeforePassive
        let locksKept = model.values.desiredLocks == locksBeforePassive
        check(targetsKept && locksKept && passivePercents.allSatisfy { id, _ in !model.isStatLocked(id) },
              "a passive measurement replaced a target or lock")
        check(commands("set_stat").count == statWritesBeforePassive
              && commands("set_desired").count == desiredWritesBeforePassive,
              "a passive measurement sent a write")
        print("hades2_passive_five_percentages_ok")

        // Explicit nulls withdraw the measurement half of move speed, the whole
        // sprint speed row and the grasp sample; dash speed keeps its reading.
        measuredRows["moveSpeed"] = ["value": 100, "observedPercent": NSNull()] as [String: Any]
        measuredRows["sprintSpeed"] = NSNull()
        measuredRows["grasp"] = ["value": NSNull()] as [String: Any]
        model.applyBackendPayload(["stats": passiveStats(measuredRows)])
        wait("withdrawn measurements did not clear to a dash") {
            let moveTargetOnly = model.statValue("moveSpeed") == 100 && model.statMeasurement("moveSpeed") == nil
            let sprintGone = model.statValue("sprintSpeed") == nil && model.statMeasurement("sprintSpeed") == nil
            let graspGone = model.statValue("grasp") == nil
            let moveKept = field("moveSpeed").stringValue == "100" && model.statMeasurement("moveSpeed") == nil
            let dashKept = model.values.observedStatPercents["dashSpeed"] == 137.25
            return moveTargetOnly && sprintGone && graspGone && moveKept && dashKept
                && field("sprintSpeed").stringValue.isEmpty && field("grasp").stringValue.isEmpty
        }
        refreshObservation()
        wait("fixture refresh did not restore the withdrawn readings") {
            field("grasp").stringValue == "50" && field("sprintSpeed").stringValue == "100"
                && model.values.observedStatPercents["moveSpeed"] == 130
                && model.values.observedStatPercents["sprintSpeed"] == 120
                && model.statValue("grasp") == 50
        }

        // A focused draft whose field is withdrawn is discarded, not kept for
        // the next report and not written.
        let withdrawnGrasp = type("75", at: "grasp")
        model.applyBackendPayload(["stats": passiveStats(["grasp": ["value": NSNull()] as [String: Any]])])
        wait("withdrawing the focused grasp value kept its draft") {
            let graspGone = model.statValue("grasp") == nil
            return graspGone && model.values.graspValue == nil && field("grasp").stringValue.isEmpty
                && field("grasp").currentEditor() == nil
        }
        withdrawnGrasp.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        refreshObservation()
        wait("a discarded grasp draft hid the returning report") {
            field("grasp").stringValue == "50" && field("grasp").currentEditor() == nil
        }
        check(commands("set_stat").count == statWritesBeforePassive
              && commands("set_desired").count == desiredWritesBeforePassive,
              "a withdrawn measurement or its discarded draft sent a write")
        print("hades2_withdrawn_readback_discards_draft_ok")
        for (lang, correction) in [
            (TrainerPresentationLanguage.en, "Enter 150% instead of a multiplication factor."),
            (.zhCN, "请将倍率输入为 150%。"),
        ] {
            localization.language = lang
            let before = commands("set_desired").count
            // Measure actual native fields in the four-column row and the row below
            // while editing. No draft should displace a neighbor or grow the card.
            let row = ["damageMultiplier", "crit", "attackSpeed", "chargeSpeed", "attackRange"]
            func rowFrames() -> [NSRect] {
                host.layoutSubtreeIfNeeded()
                return row.map { id in let f = field(id); return f.convert(f.bounds, to: host) }
            }
            let resting = rowFrames()
            for index in 1..<4 {
                check(resting[index - 1].maxX <= resting[index].minX && resting[index].maxX <= viewport,
                      "minimum-width grid lost a column in \(lang.rawValue)")
            }
            for text in ["9999.99", "10000"] {
                let editor = type(text, at: "damageMultiplier")
                let measured = (text as NSString).size(withAttributes: [.font: editor.font!]).width
                check(editor.string == text && ceil(measured) <= editor.visibleRect.width
                      && resting[0].minX >= 0, "\(text)% clipped during editing in \(lang.rawValue)")
                for (idle, editing) in zip(resting, rowFrames()) {
                    check(abs(idle.minY - editing.minY) <= 1 && abs(idle.height - editing.height) <= 1,
                          "wide draft displaced the four-column grid in \(lang.rawValue)")
                }
                editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                wait("wide draft cancellation did not restore 375%") { field("damageMultiplier").stringValue == "375" }
            }
            check(commands("set_desired").count == before, "previewing long input sent an edit")
            enter("1.5×", at: "damageMultiplier")
            wait("native validator did not expose its correction in \(lang.rawValue)") {
                field("damageMultiplier").toolTip == correction
            }
            check(field("damageMultiplier").stringValue == "375" && commands("set_desired").count == before,
                  "legacy notation changed the committed factor")
        }
        for (id, value) in [("dodge", "12.5"), ("crit", "20"), ("manaRegen", "9"),
                            ("castDuration", "2.25"), ("dashInterval", "0.25"), ("grasp", "50")] {
            check(field(id).stringValue == value, "\(id) was changed to a factor")
        }

        let gate = folder.appendingPathComponent("hold-factor")
        try Data().write(to: gate)
        enter("150%", at: "damageMultiplier")
        wait("150% did not dispatch a factor of 1.5") { model.busy && lastValue("set_desired", id: "damageMultiplier", value: 1.5) }
        check(model.settings.damageMultiplier == 3.75 && field("damageMultiplier").stringValue == "375",
              "unacknowledged target replaced the last acknowledged value")
        try FileManager.default.removeItem(at: gate)
        wait("acknowledged 150% did not render") {
            !model.busy && model.settings.damageMultiplier == 1.5 && field("damageMultiplier").stringValue == "150"
        }
        let refusal = folder.appendingPathComponent("refuse-factor")
        try Data().write(to: refusal)
        enter("225", at: "damageMultiplier")
        wait("refused desired edit changed the percent readback") {
            !model.busy && lastValue("set_desired", id: "damageMultiplier", value: 2.25)
                && field("damageMultiplier").stringValue == "150" && model.settings.damageMultiplier == 1.5
        }
        try FileManager.default.removeItem(at: refusal)

        enter("150", at: "enemyDamage")
        wait("enemy damage did not keep its percentage payload") {
            !model.busy && lastValue("set_stat", id: "enemyDamage", value: 150)
                && field("enemyDamage").stringValue == "150"
        }
        enter("200%", at: "attackSpeed")
        wait("attack speed used a factor rather than percent") {
            !model.busy && lastValue("set_stat", id: "attackSpeed", value: 200)
                && field("attackSpeed").stringValue == "200"
        }
        let native: [(String, Double)] = [
            ("moveSpeed", 130), ("sprintSpeed", 120), ("dashSpeed", 135),
            ("attackSpeed", 125), ("castRadius", 150),
        ]
        for (id, reading) in native {
            enter("１５０％", at: id)
            wait("\(id) confused its editable multiplier with its game reading") {
                !model.busy && lastValue("set_stat", id: id, value: 150)
                    && field(id).stringValue == "150" && model.values.observedStatPercents[id] == 1.5 * reading
            }
            let beforeLock = commands("set_stat").count
            model.lockStat(id, locked: true)
            wait("\(id) did not lock the editable target") {
                !model.busy && commands("set_stat").count == beforeLock + 1
                    && model.isStatLocked(id) && model.values.observedStatTargets[id] == 150
            }
            check(lastParams("set_stat")?["value"] == nil, "locking \(id) sent the game reading")
            model.lockStat(id, locked: false)
            wait("\(id) unlock did not preserve the custom layer") {
                !model.busy && commands("set_stat").count == beforeLock + 2
                    && !model.isStatLocked(id) && field(id).stringValue == "150"
            }
            check(lastParams("set_stat")?["preserveValue"] as? Bool == true, "unlock cleared \(id)")
            model.clearRelativeStat(id)
            wait("\(id) clear did not restore the native reading") {
                !model.busy && commands("set_stat").count == beforeLock + 3
                    && field(id).stringValue == "100" && model.values.observedStatPercents[id] == reading
            }
        }

        let beforeCancelled = commands("set_stat").count
        type("80.12", at: "manaCost").doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        wait("cancel did not restore precise mana cost") { field("manaCost").stringValue == "80.1234" }
        refreshObservation()
        check(commands("set_stat").count == beforeCancelled && model.values.observedStatTargets["manaCost"] == 80.1234,
              "cancel wrote a rounded sample")
        model.lockStat("manaCost", locked: true)
        wait("locking an existing mana target rounded it") {
            !model.busy && commands("set_stat").count == beforeCancelled + 1
                && model.values.observedStatTargets["manaCost"] == 80.1234
        }
        let lock = commands("set_stat").last?["params"] as? [String: Any]
        check(lock?["locked"] as? Bool == true && lock?["value"] == nil, "lock sent formatted draft as state")

        let retiredManaEditor = type("80.12", at: "manaCost")
        model.loadProfile("wide")
        wait("profile transition did not retire the old draft and adopt the new exact values") {
            !model.busy && field("manaCost").currentEditor() == nil && field("manaCost").stringValue == "91.2345"
                && model.values.observedStatTargets["manaCost"] == 91.2345
                && field("damageMultiplier").stringValue == "9999.99"
        }
        retiredManaEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        refreshObservation()
        let wide = field("damageMultiplier")
        check((wide.stringValue as NSString).size(withAttributes: [.font: wide.font!]).width <= wide.bounds.width,
              "high and fractional percentage was clipped by the AppKit field")
        check(commands("set_stat").count == beforeCancelled + 1 && field("manaCost").stringValue == "91.2345",
              "profile adoption wrote the retired draft")

        model.loadProfile("old-factor")
        wait("round-trip profile did not adopt the original exact factor and mana cost") {
            !model.busy && field("damageMultiplier").stringValue == "375" && field("manaCost").stringValue == "80.1234"
                && model.values.observedStatTargets["manaCost"] == 80.1234
        }
        model.saveProfile("round-trip")
        let saved = folder.appendingPathComponent("saved-profile.json")
        wait("saving without editing did not finish") { !model.busy && FileManager.default.fileExists(atPath: saved.path) }
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as! [String: Any]
        check((written["desired"] as? [String: Double])?["damageMultiplier"] == 3.75
              && (written["statLocks"] as? [String: Double])?["manaCost"] == 80.1234,
              "round-trip converted the saved wire values")

        let beforeReconnect = commands("set_stat").count
        model.disconnectFromHost()
        wait("disconnect did not remove the stat observation") {
            !model.connected && !model.busy && field("manaCost").stringValue.isEmpty
        }
        wait("disconnect kept an independent percentage") {
            native.allSatisfy { id, _ in
                let gone = model.statMeasurement(id) == nil
                return gone && field(id).stringValue.isEmpty && model.statMeasurement(id) == nil
            }
        }
        check(model.hostCurrentIssues.contains { $0.id == "pendingLock.stat.manaCost" && $0.text.arguments == ["80.1234%"] },
              "pending diagnostic dropped percent precision or claimed confirmation")
        model.connectFromHost(reason: .manual)
        wait("synthetic reconnect lost the percent observation") {
            model.connected && !model.busy && field("manaCost").stringValue == "80.1234"
        }
        check(window.makeFirstResponder(field("manaCost")) && window.makeFirstResponder(nil),
              "read-only revisit did not finish")
        refreshObservation()
        check(commands("set_stat").count == beforeReconnect && field("manaCost").stringValue == "80.1234"
              && model.values.observedStatTargets["manaCost"] == 80.1234,
              "disconnect, reconnect or unchanged editor rewrote the precise mana cost")
        // Independent endpoint expectations check that every mounted editor
        // sends its own unit and rejects values below and above its range.
        let gainIDs = ["damageMultiplier", "moneyMultiplier", "resourceMultiplier"]
        let statBounds: [(String, Int)] = [
            ("chargeSpeed", 10), ("moveSpeed", 10), ("sprintSpeed", 10), ("dashSpeed", 10),
            ("attackSpeed", 10), ("castRadius", 10), ("attackRange", 10), ("specialRange", 10),
            ("enemyHealth", 10), ("enemyProjectileSpeed", 10), ("manaCost", 0), ("enemyDamage", 0),
        ]
        func checkEndpoint(_ id: String, _ command: String, _ value: Int, encoded: Double) {
            let before = commands(command).count
            enter("\(value)%", at: id)
            wait("\(id) rejected valid \(value)% or emitted the wrong unit") {
                !model.busy && commands(command).count == before + 1
                    && lastValue(command, id: id, value: encoded) && field(id).stringValue == String(value)
            }
        }
        func checkRejectedBounds(_ id: String, _ command: String, lower: Int, upper: Int) {
            let original = field(id).stringValue
            let before = commands(command).count
            for bad in [lower - 1, upper + 1] {
                enter("\(bad)%", at: id)
                check(commands(command).count == before && field(id).stringValue == original,
                      "\(id) accepted \(bad)%")
            }
        }
        for id in gainIDs {
            checkEndpoint(id, "set_desired", 100, encoded: 1)
            checkEndpoint(id, "set_desired", 10000, encoded: 100)
            checkRejectedBounds(id, "set_desired", lower: 100, upper: 10000)
        }
        check(model.values.observedStatPercents["enemyProjectileSpeed"] == nil, "coefficient was presented as a relative reading")
        for (id, minimum) in statBounds {
            checkEndpoint(id, "set_stat", minimum, encoded: Double(minimum))
            checkEndpoint(id, "set_stat", 1000, encoded: 1000)
            checkRejectedBounds(id, "set_stat", lower: minimum, upper: 1000)
        }
        enter("550%", at: "moneyMultiplier")
        wait("money gain percent was applied to another field") {
            !model.busy && lastValue("set_desired", id: "moneyMultiplier", value: 5.5)
                && field("moneyMultiplier").stringValue == "550" && field("resourceMultiplier").stringValue == "10000"
        }
        for (title, id) in [("金币获取倍率", "moneyMultiplierEnabled"), ("材料获取倍率", "resourceMultiplierEnabled")] {
            var toggle: NativeAccessibilityControl?
            wait("missing gain switch \(id)") {
                toggle = nativeAccessibilityControls(host).first {
                    $0.label == title && ["AXCheckBox", "AXSwitch"].contains($0.role ?? "") && $0.enabled
                }
                return toggle != nil
            }
            check(toggle?.press() == true, "gain switch \(id) did not accept a native press")
            wait("gain switch \(id) changed another field") {
                !model.busy && lastParams("set_desired")?["feature"] as? String == id
                    && lastParams("set_desired")?["value"] as? Bool == true
                    && model.settings.moneyMultiplier == 5.5 && model.settings.resourceMultiplier == 100
            }
        }
        check(model.settings.moneyMultiplierEnabled && model.settings.resourceMultiplierEnabled,
              "the paired gain switches did not stay independent")
        model.disableAll()
        wait("reset did not return neutral damage and disabled 200% gain presets") {
            !model.busy && field("damageMultiplier").stringValue == "100"
                && field("moneyMultiplier").stringValue == "200" && field("resourceMultiplier").stringValue == "200"
                && !model.settings.moneyMultiplierEnabled && !model.settings.resourceMultiplierEnabled
        }

        // The real Common Controls row must preserve the distinction between
        // typed speed, a positive slider step, and the profile's pinned draft.
        let speedHost = NSHostingView(rootView: Hades2CommonControlsSection(model: model)
            .frame(width: viewport).environmentObject(localization).trainerTheme(theme))
        let speedWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: viewport, height: 780),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        speedWindow.isReleasedWhenClosed = false
        speedWindow.contentView = speedHost
        defer { speedWindow.close() }
        func speedField() -> NSTextField? {
            speedHost.layoutSubtreeIfNeeded()
            return fields(speedHost).first {
                $0.accessibilityIdentifier() == "gameSpeed.field"
            }
        }
        func speedSlider() -> NSView? {
            func find(_ view: NSView) -> NSView? {
                view.identifier?.rawValue == "gameSpeed.slider" ? view : view.subviews.lazy.compactMap(find).first
            }
            return find(speedHost)
        }
        func speedDescription() -> String? {
            speedField().map { $0.stringValue + "%" }
        }
        func speedFrames() -> [NSRect]? {
            guard let field = speedField(), let slider = speedSlider() else { return nil }
            let title = Hades2CheatCatalog.commonToggleDefinitions.last!.label.resolve(using: localization)
            guard let neighbor = nativeAccessibilityControls(speedHost).first(where: {
                $0.text == title && !$0.frame.isEmpty
            })?.frame else { return nil }
            return [speedWindow.convertToScreen(field.convert(field.bounds, to: nil)),
                    speedWindow.convertToScreen(slider.convert(slider.bounds, to: nil)), neighbor]
        }
        func typeSpeed(_ text: String) -> NSTextView {
            guard let input = speedField(), speedWindow.makeFirstResponder(input),
                  let editor = input.currentEditor() as? NSTextView else { fatalError("Native speed editor did not focus") }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            return editor
        }
        func speedWrites() -> [Double] {
            commands("set_desired").compactMap { request in
                guard let params = request["params"] as? [String: Any],
                      params["feature"] as? String == "gameSpeed" else { return nil }
                return params["value"] as? Double
            }
        }

        model.loadProfile("speed-wide")
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            wait("old 800% speed must display unchanged in \(language.rawValue)") {
                !model.busy && model.settings.gameSpeed == 8
                    && speedField()?.stringValue == "800" && speedDescription() == "800%"
                    && speedFrames() != nil
            }
            let resting = speedFrames()!
            let draft = "1000%"
            let editor = typeSpeed(draft)
            check(editor.string == draft
                    && ceil((draft as NSString).size(withAttributes: [.font: editor.font!]).width) <= editor.visibleRect.width,
                  "four-digit Game Speed draft clipped at minimum width in \(language.rawValue)")
            let editing = speedFrames() ?? []
            let content = speedWindow.convertToScreen(speedHost.convert(speedHost.bounds, to: nil))
            check(speedHost.bounds.width == viewport && editing.count == resting.count
                    && zip(resting, editing).allSatisfy { idle, live in
                        !idle.isEmpty && !live.isEmpty && idle.minX >= content.minX - 1
                            && idle.maxX <= content.maxX + 1 && abs(idle.minX - live.minX) <= 1
                            && abs(idle.minY - live.minY) <= 1 && abs(idle.width - live.width) <= 1
                            && abs(idle.height - live.height) <= 1
                    }, "Game Speed editing displaced its lane or neighboring row in \(language.rawValue)")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("minimum-width speed draft did not cancel") { speedField()?.stringValue == "800" }
        }
        print("hades2_speed_minimum_width_neighbor_ok")
        check(speedWrites().isEmpty, "localizing or reading a speed outside the slider rewrote the profile")
        let speeds: [(String, Double)] = [("25%", 0.25), ("112.5%", 1.125), ("236%", 2.36),
                                         ("0%", 0), ("1000%", 10)]
        var expectedSpeedWrites: [Double] = []
        for (text, factor) in speeds {
            typeSpeed(text).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            expectedSpeedWrites.append(factor)
            wait("native Hades II speed input lost \(text)") {
                !model.busy && model.settings.gameSpeed == factor && speedDescription() == text
                    && speedWrites() == expectedSpeedWrites
            }
            if factor == 0 {
                refreshObservation()
                check(model.settings.gameSpeed == 0 && speedField()?.stringValue == "0"
                        && speedDescription() == "0%" && speedWrites() == expectedSpeedWrites,
                      "passive Hades II status must preserve the paused native readout without another speed write")
                print("hades2_speed_passive_zero_no_write_ok")
            }
        }
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            wait("speed editor did not adopt \(language.rawValue)") { speedField()?.isEnabled == true }
            let hint = localization.string("host.percent.range", arguments: ["0", "1000"])
            typeSpeed("1001%").doCommand(by: #selector(NSResponder.insertNewline(_:)))
            wait("1001% must restore 1000% and show its localized range in \(language.rawValue)") {
                !model.busy && speedField()?.stringValue == "1000"
                    && speedField()?.toolTip == hint && speedDescription() == "1000%"
                    && speedWrites() == expectedSpeedWrites
            }
        }
        typeSpeed("236%").doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        refreshObservation()
        check(speedField()?.stringValue == "1000" && speedDescription() == "1000%"
                && speedWrites() == expectedSpeedWrites, "Escape submitted or lost the confirmed 1000%")
        typeSpeed("").doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expectedSpeedWrites.append(1)
        wait("clearing the speed editor must reset to normal once") {
            !model.busy && model.settings.gameSpeed == 1 && speedField()?.stringValue == "100"
                && speedDescription() == "100%" && speedWrites() == expectedSpeedWrites
        }
        print("hades2_speed_edges_reset_cancel_ok")

        typeSpeed("110%").doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expectedSpeedWrites.append(1.1)
        wait("the native field confirms the next ten-point value") {
            !model.busy && model.settings.gameSpeed == 1.1 && speedDescription() == "110%"
                && speedWrites() == expectedSpeedWrites
        }
        let oldSpeedEditor = typeSpeed("236%")
        model.loadProfile("speed-profile")
        wait("the new profile must retire the old speed edit") {
            !model.busy && model.settings.gameSpeed == 2 && speedDescription() == "200%"
                && speedField()?.currentEditor() == nil
        }
        oldSpeedEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        check(model.settings.gameSpeed == 2 && speedWrites() == expectedSpeedWrites,
              "the retired speed editor wrote into a different profile")
        // Retain the same generation-bound binding used by the mounted row.
        // Deliver a late pointer-up directly, whether or not SwiftUI removed
        // the old gesture recognizer when it replaced the view.
        let mapping = TrainerTimeWarpRow.defaultMapping
        let geometry = TrainerSliderGeometry(width: 200, thumbDiameter: 20)
        func holdPointer(at position: Double) -> () -> Void {
            let binding = Hades2GameSpeedPanel(model: model).gameSpeedSliderValue
            let current = mapping.position(for: binding.wrappedValue)
            let pointer = geometry.x(at: position)
            var drag = TrainerSliderDrag()
            let preview = drag.update(startX: geometry.x(at: current), pointerX: pointer,
                                      currentPosition: current, geometry: geometry)
            check(drag.isActive && preview == position, "the fixture did not hold a real drag preview")
            return {
                guard let release = drag.finish(pointerX: pointer, geometry: geometry) else {
                    fatalError("held drag did not release")
                }
                binding.wrappedValue = mapping.value(at: mapping.settledPosition(release))
            }
        }
        holdPointer(at: 1)()
        expectedSpeedWrites.append(5)
        wait("a valid pointer release must commit once") {
            !model.busy && speedDescription() == "500%" && speedWrites() == expectedSpeedWrites
        }
        let disabledSpeed = folder.appendingPathComponent("disable-speed-support")
        let releaseDisabledDrag = holdPointer(at: 0)
        let supportedGeneration = model.editGeneration
        try Data().write(to: disabledSpeed)
        refreshObservation()
        wait("withdrawing support must disable the native speed editor without changing owner") {
            model.connected && model.canEditDesired && model.settings.featureSupport["gameSpeed"] == false
                && model.editGeneration == supportedGeneration && speedField()?.isEnabled == false
                && speedField()?.toolTip == localization.string("hades2.workbench.unsupported")
                && !model.admitsHeldSpeedShortcut
        }
        let desiredBeforeDisabledRelease = commands("set_desired").count
        model.performShortcut(.increaseGameSpeed)
        releaseDisabledDrag()
        refreshObservation()
        check(model.settings.gameSpeed == 5 && speedDescription() == "500%"
                && commands("set_desired").count == desiredBeforeDisabledRelease
                && speedWrites() == expectedSpeedWrites,
              "the held speed release wrote while the observed target did not support speed")
        try FileManager.default.removeItem(at: disabledSpeed)
        refreshObservation()
        wait("restoring support must re-enable the editor without a write") {
            speedField()?.isEnabled == true && speedDescription() == "500%" && speedWrites() == expectedSpeedWrites
        }
        print("hades2_speed_disabled_stale_drag_no_write_ok")

        let staleRelease = holdPointer(at: 0)
        let originalGeneration = model.editGeneration
        model.disconnectFromHost()
        wait("mock disconnect must retire the original drag generation") {
            !model.connected && !model.busy && model.editGeneration != originalGeneration
        }
        model.connectFromHost(reason: .manual)
        wait("reconnect must restore the previously confirmed 500% without a speed write") {
            model.connected && !model.busy && speedDescription() == "500%" && speedWrites() == expectedSpeedWrites
        }
        staleRelease()
        refreshObservation()
        check(speedDescription() == "500%" && speedWrites() == expectedSpeedWrites,
              "the released drag wrote into a replacement session")
        print("hades2_speed_reconnect_stale_drag_no_write_ok")

        // Deliver the repeated callbacks before the first synthetic receipt.
        // This exercises the real shortcut action/queue, not OS key repeat.
        let feedbackView = SpeedFeedbackFixture(model.feedbackCenter, localization: localization)
        defer { feedbackView.window.close() }
        var reportedSpeeds: [[String]] = []
        let feedbackTap = model.feedbackCenter.$notice.compactMap { $0 }.sink {
            if $0.text.key == "hades2.shortcut.speedApplied" { reportedSpeeds.append($0.text.arguments) }
        }
        defer { feedbackTap.cancel() }
        let holdSpeed = folder.appendingPathComponent("hold-factor")
        try Data().write(to: holdSpeed)
        for _ in 0..<3 { model.performShortcut(.increaseGameSpeed) }
        wait("three delivered repeats must remain staged while the first receipt is held") {
            model.busy && speedDescription() == "530%" && speedWrites() == expectedSpeedWrites + [5.1]
                && reportedSpeeds.isEmpty
        }
        try FileManager.default.removeItem(at: holdSpeed)
        expectedSpeedWrites += [5.1, 5.2, 5.3]
        wait("held speed repeats must deliver all ten-point steps outside the slider range") {
            !model.busy && model.settings.gameSpeed == 5.3
                && speedDescription() == "530%" && speedWrites() == expectedSpeedWrites
                && reportedSpeeds == [["510%"], ["520%"], ["530%"]]
        }
        for (language, text) in [(TrainerPresentationLanguage.en, "Game speed applied: 530%"),
                                 (.zhCN, "游戏速度已应用：530%")] {
            localization.language = language
            wait("mounted Hades II shortcut feedback must use the receipt in \(language.rawValue)") {
                feedbackView.contains(text)
            }
        }
        refreshObservation()
        check(speedDescription() == "530%" && speedWrites() == expectedSpeedWrites,
              "passive readback rewrote or lost the final shortcut value")
        print("hades2_speed_queued_repeats_ok")
        let diagnosticWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 450),
                                        styleMask: [.titled], backing: .buffered, defer: false)
        diagnosticWindow.isReleasedWhenClosed = false
        let diagnosticHost = NSHostingView(rootView: Hades2DiagnosticsView(model: model, isPresented: .constant(true))
            .environmentObject(localization).trainerTheme(theme))
        diagnosticWindow.contentView = diagnosticHost
        defer { diagnosticWindow.close() }
        func diagnosticTexts() -> [String] {
            diagnosticHost.layoutSubtreeIfNeeded()
            return nativeAccessibilityControls(diagnosticHost).flatMap { [$0.text, $0.valueText].compactMap { $0 } }
        }
        let desiredBeforeDiagnostics = speedWrites()
        model.runDiagnostics()
        for (language, text) in [(TrainerPresentationLanguage.en, "Supported · Applied 112.5%"),
                                 (.zhCN, "支持 · 已应用 112.5%")] {
            localization.language = language
            wait("existing Hades II row must label the applied diagnostic in \(language.rawValue)") {
                !model.busy && model.management.diagnostics.map(\.id) == ["featureSupport.gameSpeed"]
                    && diagnosticTexts().contains(text) && !diagnosticTexts().contains(where: { $0.contains("530%") })
            }
        }
        for flag in ["diagnostic-speed-error", "missing-diagnostic-speed"] {
            let marker = folder.appendingPathComponent(flag)
            try Data().write(to: marker)
            model.runDiagnostics()
            wait("diagnostics with (flag) must not show an old applied speed") {
                !model.busy && diagnosticTexts().contains("支持")
                    && !diagnosticTexts().contains(where: { $0.contains("112.5%") })
                    && speedWrites() == desiredBeforeDiagnostics
            }
            try FileManager.default.removeItem(at: marker)
        }
        let speedShortcutRequests = commands("set_desired").compactMap { request -> Double? in
            guard let params = request["params"] as? [String: Any],
                  params["includeSpeedReceipt"] as? Bool == true,
                  params["feature"] as? String == "gameSpeed" else { return nil }
            return params["value"] as? Double
        }
        check(speedShortcutRequests == [5.1, 5.2, 5.3], "only speed shortcuts must opt into exact receipt data")

        for flag in ["refuse-factor", "unknown-speed-receipt"] {
            model.feedbackCenter.clearNotice()
            try Data().write(to: folder.appendingPathComponent(flag))
            let writesBeforeFailure = speedWrites().count
            var outcome: Bool?
            model.performShortcut(.increaseGameSpeed, speedReceipt: { outcome = $0 })
            wait("Hades II \(flag) must finish without a new success notice") {
                let key = model.feedbackNotice?.text.key
                return !model.busy && outcome == false && reportedSpeeds == [["510%"], ["520%"], ["530%"]]
                    && speedWrites().count == writesBeforeFailure + 1
                    && key != "hades2.shortcut.speedApplied" && key != "host.hotkeys.speedTarget"
                    && model.feedbackNotice?.tone != .success
            }
            try FileManager.default.removeItem(at: folder.appendingPathComponent(flag))
        }
        print("hades2_speed_receipt_feedback_and_diagnostic_bilingual_ok")
        print("hades2_native_speed_percent_ok")
        print("hades2_native_workbench_percent_ok")
    }
}
