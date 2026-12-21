import AppKit
import Combine
import Foundation
import SwiftUI
@testable import DeadCells
@testable import TrainerCore

@main struct OfflineWorkbenchPercentJourney {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let ledger = worker.deletingLastPathComponent().appendingPathComponent("numeric-requests.jsonl")
        NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1
        )))
        defer { session.stop(suppressTerminationError: true) }
        let model = makeFixtureModel(DeadCellsGameModule.self, session: session,
            logSink: TrainerLogSink(url: ledger.deletingLastPathComponent().appendingPathComponent("host.log")),
            backendScriptURL: worker) {
            DeadCellsModel(services: $0, defaults: InMemoryDefaults())
        }
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) {
            DeadCellsGameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        model.settings.numericControlsExpanded = true
        let theme = TrainerTheme.standard
        let width = theme.contentMinWidth - 2 * theme.pagePadding
        let host = NSHostingView(rootView: VStack {
            DeadCellsCommonControlsSection(model: model)
            DeadCellsValuesSection(model: model)
        }.frame(width: width).environmentObject(localization).trainerTheme(theme))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 1280),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func wait(_ message: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(6)
            repeat {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            fatalError(message)
        }
        func nativeFields(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(nativeFields)
        }
        func field(_ id: String) -> NSTextField {
            wait("native editor missing: \(id)") { nativeFields(host).contains { $0.accessibilityIdentifier() == id } }
            return nativeFields(host).first { $0.accessibilityIdentifier() == id }!
        }
        func requests(_ name: String) -> [[String: Any]] {
            guard let text = try? String(contentsOf: ledger, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            }.filter { $0["command"] as? String == name }
        }
        func writes() -> [[String: Any]] { requests("set_desired") }
        func type(_ draft: String, at id: String) -> NSTextView {
            let control = field(id)
            precondition(window.makeFirstResponder(control), "could not focus \(id)")
            let editor = control.currentEditor() as! NSTextView
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            return editor
        }
        func enter(_ draft: String, at id: String) {
            type(draft, at: id).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        func refresh() {
            wait("earlier requests did not settle before the offline status") { !model.busy }
            let before = requests("status").count
            model.refreshFromHost()
            wait("offline status did not complete") { requests("status").count == before + 1 && !model.busy }
        }

        let movement = "movementSpeed", damage = "damageMultiplier", cells = "cellsMultiplier"
        wait("legacy factor snapshot did not arrive") {
            model.hostActionsEnabled && !model.busy && model.localMultiplier(.movementSpeed) == 1.125
                && model.localMultiplier(.damageMultiplier) == 2.675
        }
        precondition(!model.connected)
        wait("legacy readback is not lossless") {
            field(movement).stringValue == "112.5" && field(damage).stringValue == "267.5"
        }
        refresh()
        precondition(field(movement).stringValue == "112.5" && field(damage).stringValue == "267.5")
        precondition(window.makeFirstResponder(field(movement)) && window.makeFirstResponder(nil))
        type("180%", at: damage).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        wait("cancel did not restore the raw legacy display") { field(damage).stringValue == "267.5" }
        enter("125.5%", at: movement)
        enter("125.5%", at: damage)
        enter("150%", at: cells)
        enter("100%", at: cells)
        refresh()
        precondition(writes().isEmpty, "passive, unchanged, canceled, rejected or neutral edit wrote: \(writes())")
        precondition(model.localMultiplier(.movementSpeed) == 1.125 && model.localMultiplier(.damageMultiplier) == 2.675
                     && model.cellsMultiplier == 1)

        _ = type("275%", at: movement)
        let generation = model.editGeneration
        model.loadProfile("Normalized legacy")
        wait("profile did not replace its cells values and retire the old editor") {
            !model.busy && model.editGeneration != generation && field(movement).currentEditor() == nil
                && field(movement).stringValue == "112" && field(damage).stringValue == "267"
        }
        precondition(requests("load_profile").count == 1 && writes().isEmpty,
                     "profile change submitted the old draft")

        for (offset, (id, input, shown, value)) in [
            (movement, "125%", "125", 1.25), (damage, "125%", "125", 1.25), (cells, "200%", "200", 2.0),
        ].enumerated() {
            enter(input, at: id)
            wait("accepted \(id) edit did not settle once") {
                !model.busy && writes().count == offset + 1 && field(id).stringValue == shown
            }
            let params = writes()[offset]["params"] as! [String: Any]
            precondition(params["feature"] as? String == id && params["value"] as? Double == value,
                         "wrong detached wire payload: \(params)")
            enter(input, at: id)  // Same value using different text must not write.
            refresh()
            precondition(writes().count == offset + 1, "no-op edit wrote again")
        }
        // Mount the shipping feedback overlay and existing diagnostics sheet.
        // Withhold each clear receipt independently; a visible 100 target is
        // allowed while pending, but it is not a saved success.
        model.feedbackCenter.clearNotice()
        let multiplierFeedback = SpeedFeedbackFixture(model.feedbackCenter, localization: localization)
        defer { multiplierFeedback.window.close() }
        let multiplierDiagnostics = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 450),
                                              styleMask: [.titled], backing: .buffered, defer: false)
        multiplierDiagnostics.isReleasedWhenClosed = false
        let multiplierDiagnosticHost = NSHostingView(rootView: DeadCellsDiagnosticsView(model: model)
            .environmentObject(localization).trainerTheme(theme))
        multiplierDiagnostics.contentView = multiplierDiagnosticHost
        defer { multiplierDiagnostics.close() }
        func hasDiagnostic(_ message: String) -> Bool {
            multiplierDiagnosticHost.layoutSubtreeIfNeeded()
            return nativeAccessibilityControls(multiplierDiagnosticHost).contains {
                $0.text == message || $0.valueText == message
            }
        }

        let holdMultiplier = ledger.deletingLastPathComponent().appendingPathComponent("hold-multiplier")
        let multiplierCards = [
            (movement, "Movement Speed", "移动速度", "125%", 1.25, "125.5%"),
            (damage, "Damage Multiplier", "伤害倍率", "150%", 1.5, "150.5%"),
            (cells, "Enemy Cell Drops", "敌人掉落细胞倍率", "200%", 2.0, "150%"),
        ]
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = language
            let english = language == .en
            for (id, englishName, chineseName, _, _, invalid) in multiplierCards {
                let name = english ? englishName : chineseName
                let label = english ? name + ", percent" : name + "，百分比"
                let clearHint = english ? "Clear to restore 100%." : "清空后恢复 100%。"
                let pending = english ? "Waiting for " + name + ": 100%" : "等待确认" + name + "：100%"
                let saved = english ? name + " target saved: 100%" : name + "目标已保存：100%"
                wait("bilingual multiplier label, placeholder and native clear hint: " + id) {
                    let control = field(id)
                    return control.accessibilityLabel() == label && control.placeholderString == "100"
                        && control.accessibilityHelp()?.contains(clearHint) == true
                        && control.stringValue != "100"
                }
                model.feedbackCenter.clearNotice()
                let writeStart = writes().count
                try Data().write(to: holdMultiplier)
                let entry = type("", at: id)
                precondition(entry.string.isEmpty)
                entry.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                wait("one clear write is pending, not confirmed: " + id) {
                    let params = writes().last?["params"] as? [String: Any]
                    return writes().count == writeStart + 1 && params?["feature"] as? String == id
                        && params?["value"] as? Double == 1 && model.busy
                        && model.feedbackCenter.notice?.tone == .information
                        && multiplierFeedback.contains(pending) && !multiplierFeedback.contains(saved)
                }
                try FileManager.default.removeItem(at: holdMultiplier)
                wait("one confirmed receipt saves the clear as 100%: " + id) {
                    !model.busy && writes().count == writeStart + 1 && field(id).stringValue == "100"
                        && model.feedbackCenter.notice?.tone == .success && multiplierFeedback.contains(saved)
                }

                model.feedbackCenter.clearNotice()
                let draft = type(invalid, at: id)
                precondition(draft.string == invalid)
                draft.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                let validation: String
                if id == cells {
                    validation = english ? "Enter 100% to 2000% in steps of 100, for example 100% or 200%."
                        : "请输入 100% 至 2000%，步进为 100 个百分点，例如 100% 或 200%。"
                } else {
                    validation = english ? "Enter a whole percentage from 25% to 300%." : "请输入 25% 到 300% 的整数百分比。"
                }
                wait("invalid multiplier stays editable for correction without replacing the saved value: " + id) {
                    let control = field(id)
                    let savedFactor = id == cells ? Double(model.cellsMultiplier)
                        : model.localMultiplier(id == movement ? .movementSpeed : .damageMultiplier)
                    return control.currentEditor() == nil && control.stringValue == invalid
                        && control.accessibilityHelp() == validation && savedFactor == 1
                        && model.feedbackCenter.notice?.tone != .success && writes().count == writeStart + 1
                }
            }
            for (id, _, _, input, value, _) in multiplierCards {
                let before = writes().count
                enter(input, at: id)
                wait("restore asymmetric targets: " + id) {
                    let params = writes().last?["params"] as? [String: Any]
                    return !model.busy && writes().count == before + 1
                        && params?["value"] as? Double == value && params?["feature"] as? String == id
                }
            }
            let before = requests("diagnostics").count, writeCount = writes().count
            model.runDiagnostics()
            let detail = english
                ? "3 saved profile(s) · Targets: Movement 125%, Damage 150%, Enemy Cell Drops 200%"
                : "已发现 3 个已保存配置 · 目标：移动 125%、伤害 150%、敌人掉落细胞 200%"
            wait("the existing diagnostics row reports exact targets without a write") {
                !model.busy && requests("diagnostics").count == before + 1 && writes().count == writeCount
                    && model.management.diagnostics.map { $0.id } == ["game_connection", "profile_store"]
                    && hasDiagnostic(detail)
            }
        }
        let missing = ledger.deletingLastPathComponent().appendingPathComponent("missing-multiplier-diagnostic")
        try Data().write(to: missing)
        let beforeMissing = requests("diagnostics").count, writesBeforeMissing = writes().count
        model.runDiagnostics()
        wait("an incomplete diagnostic report does not keep the previous targets") {
            !model.busy && requests("diagnostics").count == beforeMissing + 1 && writes().count == writesBeforeMissing
                && hasDiagnostic("已发现 3 个已保存配置")
                && !hasDiagnostic("已发现 3 个已保存配置 · 目标：移动 125%、伤害 150%、敌人掉落细胞 200%")
        }
        try FileManager.default.removeItem(at: missing)
        print("deadcells_multiplier_clears_pending_receipts_diagnostics_bilingual_ok")

        func speedField() -> NSTextField? {
            let label = localization.string("host.percent.accessibility", arguments: [localization.string("deadcells.feature.gameSpeed")])
            return nativeFields(host).first { $0.accessibilityLabel() == label }
        }
        func speedSlider() -> NativeAccessibilityControl? {
            namedNativeControl(host, role: "AXSlider", name: localization.string("deadcells.feature.gameSpeed"))
        }
        func speedDescription() -> String? {
            speedSlider()?.object.perform(NSSelectorFromString("accessibilityValueDescription"))?.takeUnretainedValue() as? String
        }
        func speedFrames() -> [NSRect]? {
            guard let field = speedField(), let slider = speedSlider()?.frame else { return nil }
            let title = localization.string("deadcells.feature.freezeTimer")
            guard let neighbor = nativeAccessibilityControls(host).first(where: {
                $0.text == title && !$0.frame.isEmpty
            })?.frame else { return nil }
            return [window.convertToScreen(field.convert(field.bounds, to: nil)), slider, neighbor]
        }
        func speedWrites() -> [Double] {
            writes().compactMap {
                guard let params = $0["params"] as? [String: Any], params["feature"] as? String == "gameSpeed" else { return nil }
                return params["value"] as? Double
            }
        }
        func typeSpeed(_ draft: String) -> NSTextView {
            let control = speedField()!
            precondition(window.makeFirstResponder(control))
            let editor = control.currentEditor() as! NSTextView
            editor.insertText(draft, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            return editor
        }
        func commitSpeed(_ draft: String) {
            typeSpeed(draft).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        for (language, label) in [(TrainerPresentationLanguage.en, "Game Speed, percent"), (.zhCN, "游戏速度，百分比")] {
            localization.language = language
            wait("speed label and old 200% profile in \(language.rawValue)") {
                model.gameSpeed == 2 && speedField()?.accessibilityLabel() == label
                    && speedField()?.stringValue == "200" && speedDescription() == "200%"
                    && speedFrames() != nil
            }
            let resting = speedFrames()!
            let draft = "300%"
            let editor = typeSpeed(draft)
            precondition(editor.string == draft
                    && ceil((draft as NSString).size(withAttributes: [.font: editor.font!]).width) <= editor.visibleRect.width,
                         "maximum Game Speed draft clipped at minimum width in \(language.rawValue)")
            let editing = speedFrames() ?? []
            let content = window.convertToScreen(host.convert(host.bounds, to: nil))
            precondition(host.bounds.width == width && editing.count == resting.count
                    && zip(resting, editing).allSatisfy { idle, live in
                        !idle.isEmpty && !live.isEmpty && idle.minX >= content.minX - 1
                            && idle.maxX <= content.maxX + 1 && abs(idle.minX - live.minX) <= 1
                            && abs(idle.minY - live.minY) <= 1 && abs(idle.width - live.width) <= 1
                            && abs(idle.height - live.height) <= 1
                    }, "Game Speed editing displaced its lane or neighboring row in \(language.rawValue)")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("minimum-width speed draft did not cancel") { speedField()?.stringValue == "200" }
        }
        print("deadcells_speed_minimum_width_neighbor_ok")
        precondition(speedWrites().isEmpty)
        commitSpeed("25%")
        wait("25% value, saved factor and AX announcement") {
            !model.busy && model.settings.acknowledgedGameSpeed == 0.25 && speedWrites() == [0.25]
                && speedField()?.stringValue == "25" && speedDescription() == "25%"
        }
        for rejected in ["0%", "24%", "25.5%", "301%"] { commitSpeed(rejected) }
        typeSpeed("175%").doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        refresh()
        precondition(speedField()?.stringValue == "25" && speedDescription() == "25%" && speedWrites() == [0.25])
        let slider = speedSlider()!.object
        let increment = NSSelectorFromString("accessibilityPerformIncrement")
        typealias Increment = @convention(c) (AnyObject, Selector) -> Bool
        _ = unsafeBitCast(slider.method(for: increment), to: Increment.self)(slider, increment)
        wait("one slider step must add five points") {
            !model.busy && speedDescription() == "30%" && speedWrites() == [0.25, 0.30]
        }
        for (index, value) in [0.40, 0.50].enumerated() {
            model.performShortcut(DeadCellsShortcutAction.increaseGameSpeed.rawValue)
            wait("speed shortcut step \(index) did not add ten points") {
                !model.busy && model.settings.acknowledgedGameSpeed == value && speedDescription() == "\(Int(value * 100))%"
            }
        }
        commitSpeed("")
        wait("clear did not restore normal speed once") {
            !model.busy && speedDescription() == "100%" && speedWrites() == [0.25, 0.30, 0.40, 0.50, 1.0]
        }
        let retiredEditor = typeSpeed("235%")
        model.loadProfile("Normalized legacy")
        wait("profile replacement did not retire the old speed draft") {
            !model.busy && speedDescription() == "200%" && speedField()?.currentEditor() == nil
        }
        retiredEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        refresh()
        let beforeRepeats = [0.25, 0.30, 0.40, 0.50, 1.0]
        precondition(speedWrites() == beforeRepeats)
        // Simulate already-delivered shortcut callbacks, with the first
        // worker receipt still withheld, without registering OS hotkeys.
        let feedbackView = SpeedFeedbackFixture(model.feedbackCenter, localization: localization)
        defer { feedbackView.window.close() }
        var reportedSpeeds: [[String]] = []
        let feedbackTap = model.feedbackCenter.$notice.compactMap { $0 }.sink {
            if $0.text.key == "deadcells.shortcut.speedTarget" { reportedSpeeds.append($0.text.arguments) }
        }
        defer { feedbackTap.cancel() }
        let holdSpeed = worker.deletingLastPathComponent().appendingPathComponent("hold-speed")
        try Data().write(to: holdSpeed)
        for _ in 0..<3 { model.performShortcut(DeadCellsShortcutAction.increaseGameSpeed.rawValue) }
        wait("three delivered repeats must be queued ahead of the first receipt") {
            model.busy && model.settings.acknowledgedGameSpeed == 2
                && speedDescription() == "230%" && speedWrites() == beforeRepeats + [2.1]
                && reportedSpeeds.isEmpty
        }
        try FileManager.default.removeItem(at: holdSpeed)
        wait("all three queued ten-point steps must reach the worker once") {
            !model.busy && model.settings.acknowledgedGameSpeed == 2.3 && speedDescription() == "230%"
                && speedWrites() == beforeRepeats + [2.1, 2.2, 2.3]
                && reportedSpeeds == [["210%"], ["220%"], ["230%"]]
        }
        for (language, text) in [(TrainerPresentationLanguage.en, "Game speed target: 230%"),
                                 (.zhCN, "游戏速度目标：230%")] {
            localization.language = language
            wait("mounted Dead Cells shortcut feedback must use the receipt in \(language.rawValue)") {
                feedbackView.contains(text)
            }
        }
        refresh()
        precondition(speedDescription() == "230%" && speedWrites() == beforeRepeats + [2.1, 2.2, 2.3])
        print("deadcells_speed_queued_repeats_ok")

        let beforeMaximum = speedWrites()
        let desiredBeforeMaximum = writes().count
        commitSpeed("300%")
        wait("300% must reach the worker exactly once, as a 3.0 factor") {
            !model.busy && model.settings.acknowledgedGameSpeed == 3
                && speedField()?.stringValue == "300" && speedDescription() == "300%"
                && speedWrites() == beforeMaximum + [3.0] && writes().count == desiredBeforeMaximum + 1
        }
        let atMaximum = speedWrites()
        let desiredAtMaximum = writes().count
        for (language, label, rejection) in [
            (TrainerPresentationLanguage.en, "Game Speed, percent", "Enter a whole percentage from 25% to 300%."),
            (.zhCN, "游戏速度，百分比", "请输入 25% 到 300% 的整数百分比。"),
        ] {
            localization.language = language
            wait("300% editor must adopt \(language.rawValue)") { speedField()?.accessibilityLabel() == label }
            for draft in ["0%", "24%", "25.5%", "301%"] {
                let editor = typeSpeed(draft)
                precondition(editor.string == draft, "native speed editor did not receive \(draft)")
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                wait("\(draft) must be rejected without a write in \(language.rawValue)") {
                    !model.busy && model.settings.acknowledgedGameSpeed == 3
                        && speedField()?.stringValue == "300" && speedDescription() == "300%"
                        && speedField()?.accessibilityHelp() == rejection
                        && speedWrites() == atMaximum && writes().count == desiredAtMaximum
                }
            }
        }
        refresh()
        precondition(model.settings.acknowledgedGameSpeed == 3 && speedDescription() == "300%"
                     && speedWrites() == atMaximum && writes().count == desiredAtMaximum,
                     "readback or rejection rewrote the confirmed 300%")
        print("deadcells_native_speed_max_bilingual_rejection_ok")
        let diagnosticWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 450),
                                        styleMask: [.titled], backing: .buffered, defer: false)
        diagnosticWindow.isReleasedWhenClosed = false
        let diagnosticHost = NSHostingView(rootView: DeadCellsDiagnosticsView(model: model)
            .environmentObject(localization).trainerTheme(theme))
        diagnosticWindow.contentView = diagnosticHost
        defer { diagnosticWindow.close() }
        model.runDiagnostics()
        for (language, text) in [
            (TrainerPresentationLanguage.en, "Launch Dead Cells or connect to a running game, then continue a run. · Game speed target 300%"),
            (.zhCN, "启动《死亡细胞》或连接运行中的游戏，然后进入一局。 · 游戏速度目标 300%"),
        ] {
            localization.language = language
            wait("existing Dead Cells detail must label the target in \(language.rawValue)") {
                diagnosticHost.layoutSubtreeIfNeeded()
                return !model.busy && model.management.diagnostics.map(\.id) == ["game_connection", "profile_store"]
                    && nativeAccessibilityControls(diagnosticHost).contains { $0.text == text || $0.valueText == text }
            }
        }
        precondition(writes().count == desiredAtMaximum, "opening diagnostics wrote the speed")

        // Independent durable writes still settle after a target change. The
        // old target's operation must not therefore present a current toast.
        model.feedbackCenter.clearNotice()
        try Data().write(to: holdSpeed)
        var staleOutcome: Bool?
        model.performShortcut(DeadCellsShortcutAction.decreaseGameSpeed.rawValue,
                              speedReceipt: { staleOutcome = $0 })
        wait("the old detached speed request must already be on the wire") {
            model.busy && speedWrites() == atMaximum + [2.9] && model.settings.acknowledgedGameSpeed == 3
                && staleOutcome == nil
        }
        session.invalidateTargetObservation()
        try FileManager.default.removeItem(at: holdSpeed)
        wait("stale independent success settles the durable target without a current notice") {
            !model.busy && staleOutcome == true && model.settings.acknowledgedGameSpeed == 2.9
                && reportedSpeeds == [["210%"], ["220%"], ["230%"]]
                && model.feedbackCenter.notice?.tone != .success
        }
        print("deadcells_stale_independent_speed_feedback_suppressed_ok")

        let folder = worker.deletingLastPathComponent()
        for flag in ["refuse-speed-receipt", "unknown-speed-receipt"] {
            model.feedbackCenter.clearNotice()
            let marker = folder.appendingPathComponent(flag)
            try Data().write(to: marker)
            let writesBeforeFailure = speedWrites().count
            var outcome: Bool?
            model.performShortcut(DeadCellsShortcutAction.decreaseGameSpeed.rawValue, speedReceipt: { outcome = $0 })
            wait("Dead Cells \(flag) must finish without a new success notice") {
                !model.busy && outcome == false && reportedSpeeds == [["210%"], ["220%"], ["230%"]]
                    && speedWrites().count == writesBeforeFailure + 1
                    && model.feedbackCenter.notice?.tone != .success
            }
            try FileManager.default.removeItem(at: marker)
        }
        print("deadcells_speed_receipt_feedback_and_diagnostic_bilingual_ok")
        print("deadcells_native_game_speed_percent_ok")
        precondition(requests("restore_desired").isEmpty, "offline reads silently restored state")
        let initialWrites = writes().count
        model.hostTargetLifetimeChanged(observation: .init(isRunning: true, launchGeneration: 33, processIdentifier: 3737))
        func observe(_ phase: String, _ values: [String: Double]) {
            let rows = values.map { ["id": $0.key, "value": $0.value] as [String: Any] }
            model.applyBackendPayload(["live": ["phase": phase, "pid": 3737, "runId": 33, "rows": rows] as [String: Any]])
        }
        observe("ready", ["gameSpeed": 1.3, "movementSpeed": 1.75, "damageMultiplier": 2.5, "cellsMultiplier": 3])
        wait("incoming coefficients did not replace detached presets") {
            field(movement).stringValue == "175" && field(damage).stringValue == "250" && field(cells).stringValue == "300"
        }
        precondition(model.gameSpeedEditorText == "130")
        observe("stale", [:])
        precondition(model.numericObservationDelayed && model.multiplierEditorValue(.movementSpeed) == 1.75)
        _ = type("275%", at: damage)
        let runGeneration = model.editGeneration
        observe("ready", ["movementSpeed": 1.75])
        wait("focused draft survived withdrawal in the same run") {
            field(damage).stringValue.isEmpty && field(damage).currentEditor() == nil
        }
        precondition(model.editGeneration == runGeneration)
        observe("ready", ["damageMultiplier": 1])
        wait("an omitted coefficient displayed neutral or an old reading") {
            field(movement).stringValue.isEmpty && field(damage).stringValue == "100" && field(cells).stringValue.isEmpty
        }
        precondition(model.gameSpeedEditorText.isEmpty)
        precondition(!model.numericObservationDelayed && writes().count == initialWrites && requests("live_set").isEmpty)
        print("deadcells_native_offline_numeric_no_write_ok")
    }
}
