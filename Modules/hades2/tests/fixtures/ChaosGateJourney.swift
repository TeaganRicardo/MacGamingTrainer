
import AppKit
import Foundation
import Hades2
import SwiftUI
import __CORE_MODULE__

private func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
private func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
private func wait(_ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !predicate(), Date() < deadline { pump() }
    check(predicate(), "worker/model did not reach expected state")
}

@MainActor
func verifyPairedOccurrence<Panel: View>(
    _ panel: Panel, worker: URL, localization: TrainerLocalizationStore,
    fieldLabel: String, generateLabel: String, editCommand: String, generateCommand: String,
    idle: () -> Bool
) {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 1000, height: 440),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: panel.environmentObject(localization)
        .trainerTheme(.standard).trainerDismissTextEditingOnClickAway())
    window.contentView = host
    defer { window.close() }
    window.orderBack(nil)
    window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    enableNativeAccessibility()

    func inputField(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityLabel() == fieldLabel { return field }
        return view.subviews.lazy.compactMap(inputField).first
    }
    func generateButton() -> NativeAccessibilityControl? {
        host.layoutSubtreeIfNeeded()
        return namedNativeControl(host, role: "AXButton", name: generateLabel)
    }
    wait { generateButton()?.enabled == true && inputField(host)?.isEnabled == true }
    let input = inputField(host)!
    var eventNumber = 0
    func click(releaseOutside: Bool = false) {
        guard let control = generateButton(), control.enabled, !control.frame.isEmpty else {
            fatalError("Generate missing from native panel")
        }
        eventNumber += 1
        let start = window.convertPoint(fromScreen: NSPoint(x: control.frame.midX, y: control.frame.midY))
        let now = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            app.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: now,
                windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1)!)
        }
        send(.leftMouseDown, start)
        let end = releaseOutside ? NSPoint(x: 2, y: 2) : start
        if releaseOutside { send(.leftMouseDragged, end) }
        send(.leftMouseUp, end)
        pump()
    }
    func fieldEditor() -> NSTextView {
        if input.currentEditor() == nil {
            check(window.makeFirstResponder(input), "could not focus probability input")
        }
        return input.currentEditor() as! NSTextView
    }
    func enter(_ value: String) {
        let editor = fieldEditor()
        editor.insertText(value, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        check(editor.string == value, "native probability field did not retain input")
        pump()
    }
    let trace = worker.deletingPathExtension().appendingPathExtension("trace")
    func wire() -> [[String: Any]] {
        let logged = (try? String(contentsOf: trace, encoding: .utf8)) ?? ""
        return logged.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }
    let before = wire().count
    enter("101")
    click()
    check(input.accessibilityHelp() == localization.string("hades2.input.invalid"),
          "invalid paired edit did not report validation")
    check(wire().count == before && idle(), "invalid probability still generated")

    enter("27")
    click(releaseOutside: true)
    check(wire().count == before && idle() && input.currentEditor()?.string == "27",
          "pointer release outside the paired action committed or generated")
    let editor = fieldEditor()
    editor.setMarkedText("28", selectedRange: NSRange(location: 2, length: 0),
                         replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    check(editor.hasMarkedText(), "fixture could not mark probability composition")
    click()
    check(wire().count == before && idle() && editor.hasMarkedText(),
          "Generate committed or interrupted marked probability text")
    editor.unmarkText()

    enter("26")
    click()
    wait { idle() && wire().count == before + 2 }
    let commands = Array(wire().dropFirst(before))
    check(commands.compactMap { $0["command"] as? String } == [editCommand, generateCommand],
          "one native click did not edit then generate exactly once")
    check((commands[0]["params"] as? [String: Any])?["probability"] as? Double == 26,
          "Generate used the wrong probability draft")
}

enum ChaosGateJourney {
    @MainActor static func run(_ args: [String]) throws {
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let temp = worker.deletingLastPathComponent()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: temp.appendingPathComponent("log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temp.appendingPathComponent("no-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }

        wait { model.backendAvailable && !model.busy && model.protocolCompatible }
        check(model.rooms.chaosGateProbability == nil, "default is not Native")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let host = NSHostingView(rootView: Hades2GameModule.makeContent(model: model).environmentObject(localization))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 2400); host.layoutSubtreeIfNeeded()

        let generation = model.editGeneration
        check(model.completeTextEdit(.chaosGate, text: "", changed: false, generation: generation).isEmpty,
              "Native did not remain an empty optional value after focus/blur")
        model.setChaosGateProbability(0)
        wait { !model.busy && model.rooms.chaosGateProbability == 0 }
        model.setChaosGateProbability(25.5)
        wait { !model.busy && model.rooms.chaosGateProbability == 25.5 }
        model.setChaosGateProbability(100)
        wait { !model.busy && model.rooms.chaosGateProbability == 100 }
        for invalid in [101.0, -1.0, .nan, .infinity] { model.setChaosGateProbability(invalid) }
        for invalid in ["101", "-1", "nan", "inf", ""] {
            check(model.completeTextEdit(.chaosGate, text: invalid, generation: generation) == "100",
                  "invalid edit did not restore the previous explicit override")
        }
        model.refreshFromHost(); wait { !model.busy }
        check(model.rooms.chaosGateProbability == 100, "sparse status erased accepted setting")
        check(model.rooms.gatheringProbabilities[.mining] == 25, "Chaos setting erased Gathering state")
        check(localization.string("hades2.chaosGate.title") == "混沌之门", "HealthGate Chinese identity drift")
        localization.language = .en
        check(localization.string("hades2.chaosGate.title") == "Chaos Gate", "HealthGate English identity drift")
        let explanation = localization.string("hades2.chaosGate.explanation")
        check(explanation.contains("newly created") && explanation.contains("0%") && explanation.contains("100%"), "conditional/future-room bounds missing")
        model.setChaosGateProbability(nil)
        wait { !model.busy && model.rooms.chaosGateProbability == nil }
        let trace = try String(contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"), encoding: .utf8)
        let requests = trace.split(separator: "\n").map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        let sets = requests.filter { $0["command"] as? String == "set_chaos_gate_desired" }
        check(sets.count == 4 && (sets.last?["params"] as? [String: Any])?["probability"] is NSNull, "invalid edit sent or Native restore omitted explicit null")
        check(requests.filter { $0["command"] as? String == "status" }.count == 1, "setting automatically polled")
        check(!requests.contains { $0["command"] as? String == "generate_gathering" }, "setting fabricated a generation intent")
        check(!Hades2StatePatch([:]).chaosGateProbability.isPresent, "absent field became null")
        check(Hades2StatePatch(["chaosGateProbability": NSNull()]).chaosGateProbability.isPresent, "explicit null became absent")
        for invalid: Any in [true, -1, 101, Double.nan, Double.infinity, "25"] {
            check(Hades2StatePatch(["chaosGateProbability": invalid]).chaosGateProbability.value == nil, "invalid probability decoded")
        }
        verifyPairedOccurrence(Hades2ChaosGatePanel(model: model), worker: worker, localization: localization,
            fieldLabel: localization.string("hades2.chaosGate.probability") + " " + localization.string("hades2.gathering.percent"),
            generateLabel: localization.string("hades2.chaosGate.probability") + " " + localization.string("hades2.chaosGate.generate"),
            editCommand: "set_chaos_gate_desired", generateCommand: "generate_chaos_gate",
            idle: { !model.busy && model.canAcceptRuntimeAction })
        session.stop(suppressTerminationError: true)
        print("hades2_chaos_gate_frontend_ok")
    }
}
