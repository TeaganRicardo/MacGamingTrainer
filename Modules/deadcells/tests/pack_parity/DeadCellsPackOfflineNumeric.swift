import AppKit
import Combine
import SwiftUI
import TrainerCore

/// Exercise the actual native editors against the independently built signed
/// Worker.
@MainActor
enum DeadCellsPackOfflineNumeric {
    static func run(model: TrainerPackModel, context: TrainerGameContext<TrainerPackGame>,
                    localization: TrainerLocalizationStore) {
        let baseline = model.state
        precondition(baseline != nil && !model.connected)
        model.expandedSections.insert("values")
        let theme = TrainerTheme.standard, width = TrainerTheme.standard.contentMinWidth - 2 * TrainerTheme.standard.pagePadding
        let host = NSHostingView(rootView: TrainerPackView(model: model)
            .frame(width: width).environmentObject(localization).trainerTheme(theme))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: width, height: 1280),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
        defer { window.contentView = nil; window.close(); localization.language = .en }
        var starts = 0
        let observer = context.session.observeStatus { previous, next in
            if !previous.busy && next.busy { starts += 1 }
        }
        defer { context.session.removeStatusObserver(observer) }
        var notices: [TrainerFeedbackNotice] = []
        let feedback = model.services.feedback.$notice.compactMap { $0 }.sink { notices.append($0) }
        defer { feedback.cancel() }

        func wait(_ message: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            repeat {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            preconditionFailure(message)
        }
        func native(_ root: NSView, _ id: String) -> NSView? {
            if root.identifier?.rawValue == id || (root as? NSTextField)?.accessibilityIdentifier() == id { return root }
            return root.subviews.lazy.compactMap { native($0, id) }.first
        }
        func field(_ id: String) -> NSTextField {
            wait("native field \(id) was not mounted") { native(host, id) is NSTextField }
            return native(host, id) as! NSTextField
        }
        func type(_ draft: String, at id: String) -> NSTextView {
            let control = field(id)
            precondition(window.makeFirstResponder(control))
            let editor = control.currentEditor() as! NSTextView
            editor.selectAll(nil)
            editor.insertText(draft, replacementRange: editor.selectedRange())
            return editor
        }
        func enter(_ draft: String, at id: String) { type(draft, at: id).doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        func read(_ id: String) -> Double? { model.state?.controls[id]?.value?.number }

        let multipliers: [(String, String, Double, String)] = [
            ("movementSpeed", "125%", 1.25, "125.5%"),
            ("damageMultiplier", "150%", 1.5, "150.5%"),
            ("cellsMultiplier", "200%", 2, "150%"),
        ]
        func metricID(_ id: String) -> String { "trainer.metric." + id }
        func setMetric(_ id: String, _ text: String, _ value: Double) {
            let before = starts
            enter(text, at: metricID(id))
            wait("one actual Worker receipt for \(id)") {
                !context.session.currentStatus.busy && read(id) == value && starts == before + 1
            }
            precondition(field(metricID(id)).stringValue == String(Int(value * 100)))
        }
        for (id, input, factor, _) in multipliers { if read(id) != factor { setMetric(id, input, factor) } }
        for (id, _, factor, _) in multipliers {
            let lock = id + "Lock"
            for enabled in [false, true] {
                let before = starts
                wait("toggle \(lock)") {
                    nativeAccessibilityControls(host).first { $0.identifier == "trainer.lock." + lock }?.press() == true
                }
                wait("offline \(lock) preserves its target without claiming activation") {
                    !context.session.currentStatus.busy && starts == before + 1 && read(id) == factor
                        && model.state?.controls[lock]?.value == .bool(enabled)
                        && model.state?.controls[lock]?.active == false
                }
            }
        }
        let noWrite = starts
        for (id, input, factor, invalid) in multipliers {
            precondition(window.makeFirstResponder(field(metricID(id))) && window.makeFirstResponder(nil))
            type("275%", at: metricID(id)).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("cancel retained acknowledged \(id)") { field(metricID(id)).stringValue == String(Int(factor * 100)) }
            enter(invalid, at: metricID(id)); enter(input, at: metricID(id))
            precondition(read(id) == factor && !context.session.currentStatus.busy && starts == noWrite)
        }
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            for (id, input, factor, invalid) in multipliers {
                let before = starts, mark = notices.count
                setMetric(id, "", 1)
                let expectedTitle = localization.string("deadcells.field." + id)
                let pending = localization.string("deadcells.multiplierReceipt.waiting", arguments: [expectedTitle, "100%"])
                let saved = localization.string("deadcells.multiplierReceipt.saved", arguments: [expectedTitle, "100%"])
                let events = Array(notices.dropFirst(mark))
                guard let waiting = events.firstIndex(where: { $0.tone == .information && localization.string($0.text) == pending }),
                      let confirmed = events.firstIndex(where: { $0.tone == .success && localization.string($0.text) == saved }),
                      waiting < confirmed else { preconditionFailure("Lost per-multiplier pending/saved feedback: " + id) }
                enter(invalid, at: metricID(id))
                let error = localization.string("deadcells.error." + id + "Range")
                wait("bilingual invalid multiplier remains editable without changing confirmed value") {
                    field(metricID(id)).currentEditor() == nil && field(metricID(id)).stringValue == invalid
                        && field(metricID(id)).toolTip == error && read(id) == 1 && starts == before + 1
                }
                setMetric(id, input, factor)
            }
            let before = starts
            model.runDiagnostics()
            wait("actual Worker diagnostics read") { !context.session.currentStatus.busy && starts == before + 1 && model.management.checks.count == 3 }
            let diagnostic = NSHostingView(rootView: TrainerPackDiagnostics(model: model, help: model.workbench.management!.diagnostics!.help)
                .environmentObject(localization).trainerTheme(theme))
            let diag = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 700, height: 450),
                                styleMask: [.titled], backing: .buffered, defer: false)
            diag.isReleasedWhenClosed = false; diag.contentView = diagnostic; diag.orderBack(nil)
            let expected = language == .en
                ? "1 saved profile(s) · Targets: Movement 125%, Damage 150%, Enemy Cell Drops 200%"
                : "已发现 1 个已保存配置 · 目标：移动 125%、伤害 150%、敌人掉落细胞 200%"
            wait("actual bilingual diagnostic targets") {
                diagnostic.layoutSubtreeIfNeeded()
                return nativeAccessibilityControls(diagnostic).contains { $0.text == expected }
            }
            diag.contentView = nil; diag.close()
        }

        let speedID = "trainer.speed.gameSpeed.field", sliderID = "trainer.speed.gameSpeed.slider"
        localization.language = .en
        func setSpeed(_ text: String, _ value: Double) {
            let before = starts
            enter(text, at: speedID)
            wait("one real speed receipt") {
                !context.session.currentStatus.busy && starts == before + 1 && read("gameSpeed") == value
                    && field(speedID).stringValue == String(Int(value * 100))
            }
        }
        if read("gameSpeed") != 2 { setSpeed("200%", 2) }
        func frames() -> [NSRect]? {
            guard let slider = native(host, sliderID),
                  let neighbor = nativeAccessibilityControls(host).first(where: {
                      $0.text == localization.string("deadcells.feature.freezeTimer") && !$0.frame.isEmpty
                  })?.frame else { return nil }
            return [window.convertToScreen(field(speedID).convert(field(speedID).bounds, to: nil)),
                    window.convertToScreen(slider.convert(slider.bounds, to: nil)), neighbor]
        }
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            wait("speed and neighboring control are mounted") { frames() != nil && field(speedID).stringValue == "200" }
            let resting = frames()!, before = starts
            let editor = type("300%", at: speedID)
            precondition(editor.string == "300%" &&
                ceil(("300%" as NSString).size(withAttributes: [.font: editor.font!]).width) <= editor.visibleRect.width)
            let editing = frames()!, bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
            precondition(host.bounds.width == width && zip(resting, editing).allSatisfy { idle, live in
                !idle.isEmpty && !live.isEmpty && idle.minX >= bounds.minX - 1 && idle.maxX <= bounds.maxX + 1
                    && abs(idle.minX - live.minX) <= 1 && abs(idle.minY - live.minY) <= 1
                    && abs(idle.width - live.width) <= 1 && abs(idle.height - live.height) <= 1
            })
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            wait("speed cancel restores 200% without dispatch") { field(speedID).stringValue == "200" && starts == before }
        }
        setSpeed("25%", 0.25)
        setSpeed("30%", 0.30)
        for speed in [0.4, 0.5] {
            let before = starts; model.performShortcut("increaseGameSpeed")
            wait("one acknowledged ten-point shortcut") { !context.session.currentStatus.busy && read("gameSpeed") == speed && starts == before + 1 }
        }
        setSpeed("", 1)
        setSpeed("200%", 2)
        let mark = notices.count
        var sounds: [TrainerHotkeyFeedback] = []
        var steps: [Bool] = []
        var acknowledgedTargets: [Double?] = []
        // These are three separate taps, not continuation of one held key.
        // Each real offline receipt saves its own successive target.
        for _ in 0..<3 {
            model.performShortcut("increaseGameSpeed", play: { sounds.append($0) }, receipt: {
                steps.append($0)
                acknowledgedTargets.append(read("gameSpeed"))
            })
        }
        wait("three queued offline ten-point shortcuts settle to exact 230%") {
            !context.session.currentStatus.busy && read("gameSpeed") == 2.3 && field(speedID).stringValue == "230"
                && sounds.count == 3 && steps.count == 3
        }
        precondition(acknowledgedTargets == [2.1, 2.2, 2.3])
        precondition(sounds == [.deferred, .deferred, .deferred] && steps == [false, false, false])
        precondition(notices.dropFirst(mark).allSatisfy { $0.text.key != "host.hotkeys.speedTarget" && $0.tone != .success })
        precondition(!model.connected && model.state?.controls["gameSpeed"]?.readback?.kind == .setting)
        setSpeed("300%", 3)
        for language in TrainerPresentationLanguage.allCases {
            localization.language = language
            let before = starts
            for input in ["0%", "24%", "300.5%", "301%"] {
                enter(input, at: speedID)
                wait("invalid speed must retain the confirmed maximum and localized refusal") {
                    !context.session.currentStatus.busy && starts == before && read("gameSpeed") == 3
                        && field(speedID).stringValue == "300"
                        && field(speedID).toolTip == localization.string("deadcells.error.gameSpeedRange")
                }
            }
        }
        localization.language = .en
        for (id, _, _, _) in multipliers {
            let original = baseline!.controls[id]!.value!.number!
            if original != read(id) { setMetric(id, String(Int(original * 100)) + "%", original) }
        }
        let originalSpeed = baseline!.controls["gameSpeed"]!.value!.number!
        if originalSpeed != read("gameSpeed") { setSpeed(String(Int(originalSpeed * 100)) + "%", originalSpeed) }
        precondition(model.state == baseline)
    }
}
