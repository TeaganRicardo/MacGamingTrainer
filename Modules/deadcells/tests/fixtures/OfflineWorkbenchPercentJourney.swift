import AppKit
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
        NSApplication.shared.finishLaunching()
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
            }
        }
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
        if canActivateHostedSpeedFixture {
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                wait("25% speed did not mount in \(language.rawValue)") {
                    speedField()?.stringValue == "25" && speedDescription() == "25%"
                }
                let mapping = TrainerSliderMapping.wholeGameSpeed
                previewNativeSpeedDrag(in: window, sliderFrame: { speedSlider()?.frame ?? .zero },
                    from: mapping.position(for: 0.25), to: mapping.position(for: 0.5),
                    describe: {
                        "locale=\(language.rawValue) input=\(speedField()?.stringValue ?? "nil") AX=\(speedDescription() ?? "nil") observed=\(model.settings.acknowledgedGameSpeed) wire=\(speedWrites())"
                    },
                    verifyAway: {
                        wait("native 50% speed preview missing in \(language.rawValue)") {
                            speedField()?.stringValue == "50" && speedDescription() == "50%"
                        }
                        precondition(!model.busy && model.settings.acknowledgedGameSpeed == 0.25 && speedWrites() == [0.25],
                                     "Dead Cells wrote before releasing the speed preview")
                    },
                    verifyReturn: {
                        wait("native Dead Cells speed drag did not return to its 25% start") {
                            speedField()?.stringValue == "25" && speedDescription() == "25%"
                        }
                    })
                refresh()
                precondition(model.settings.acknowledgedGameSpeed == 0.25 && speedWrites() == [0.25],
                             "releasing at the starting point wrote Dead Cells speed")
            }
            print("deadcells_native_speed_preview_return_no_write_ok")
        } else {
            print("native_speed_preview_not_run_outside_hosted_fixture")
        }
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
        precondition(speedWrites() == [0.25, 0.30, 0.40, 0.50, 1.0])
        print("deadcells_native_game_speed_percent_ok")
        precondition(requests("restore_desired").isEmpty, "offline reads silently restored state")
        print("deadcells_native_offline_numeric_no_write_ok")
    }
}
