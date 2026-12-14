import AppKit
import Darwin
import Foundation
import QuartzCore
import SwiftUI

@main @MainActor
struct HadesWorkbenchPair {
    static func main() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let args = CommandLine.arguments
        let worker = URL(fileURLWithPath: args[1])
        let python = URL(fileURLWithPath: args[2])
        let pair = Int(args[3])!
        let root = worker.deletingLastPathComponent()
        let held = root.appendingPathComponent("held")
        let release = root.appendingPathComponent("release")
        let input = root.appendingPathComponent("edit.json")
        let session = TrainerBackendSession(client: BackendClient(
            process: BackendProcess(executableURL: python, forceKillDelay: 0.1), maxQueueDepth: 1))
        defer { session.stop() }
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let context = TrainerGameContext<HadesGameModule>(
            session: session, backendScriptURL: worker,
            logSink: TrainerLogSink(url: root.appendingPathComponent("fixture.log")),
            targetMonitor: TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) }),
            localization: localization,
            makeModel: { HadesTrainerModel(services: $0, defaults: InMemoryDefaults(), runLogDirectoryURL: root,
                                          hotkeyFeedback: { _ in }) })
        let model = context.model
        model.numericControlsExpanded = true
        let app = TrainerApplicationCoordinator(contexts: [AnyTrainerGameContext(context)], localization: localization)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 3100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: TrainerGamePages(application: app)
            .environmentObject(localization).trainerTheme(.standard))
        window.contentView = host

        func now() -> Double { ProcessInfo.processInfo.systemUptime * 1_000 }
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }
        func pump(_ seconds: Double) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        func draw() {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
        }
        func wait(_ label: String, until ready: () -> Bool) {
            let deadline = now() + 4_000
            repeat {
                draw()
                if ready() { return }
                pump(0.001)
            } while now() < deadline
            fatalError("Missing workbench observation: \(label)")
        }
        wait("worker started") { model.hostActionsEnabled && model.backendAvailable }
        pump(0.2)
        let sellLabel = localization.string("hades.open")
        func sell(_ nodes: [NativeAccessibilityControl]) -> NativeAccessibilityControl? {
            nodes.first { $0.role == "AXButton" && $0.label == sellLabel && $0.frame.width > 0 }
        }
        func nativeField(_ view: NSView, label: String) -> NSTextField? {
            if let field = view as? NSTextField, field.accessibilityLabel() == label,
               !field.isHiddenOrHasHiddenAncestor, field.bounds.width > 0 { return field }
            for child in view.subviews {
                if let field = nativeField(child, label: label) { return field }
            }
            return nil
        }
        func numeric(_ up: Bool) -> Double { up ? 1.5 : 1.0 }
        func accepted(_ feature: HadesFeature, _ up: Bool, nodes: [NativeAccessibilityControl]) -> Bool {
            let name = localization.string(feature.key)
            if feature == .invincibility {
                let selector = NSSelectorFromString("accessibilityValue")
                guard let control = nodes.first(where: {
                    ($0.role == "AXCheckBox" || $0.role == "AXSwitch") && $0.label == name
                }), control.object.responds(to: selector),
                   let value = control.object.perform(selector)?.takeUnretainedValue() as? NSNumber else {
                    return false
                }
                return value.boolValue == up && model.isActive(feature) == up && model.isEnabled(feature) == up
            }
            guard let field = nativeField(host, label: name),
                  Double(field.stringValue) == numeric(up), model.number(feature) == numeric(up) else { return false }
            return feature != .gameSpeed || model.observedFeature(feature)?.actualNumber == numeric(up)
        }
        func snapshot(_ feature: HadesFeature, _ up: Bool) -> [String: Any] {
            let on = feature == .invincibility && up
            let speed = numeric(feature == .gameSpeed && up)
            let values: [String: Any] = [
                "invincibility": on, "damageMultiplier": numeric(feature == .damageMultiplier && up),
                "gameSpeed": ["desired": speed, "actual": speed, "active": speed != 1] as [String: Any],
            ]
            return [
                "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true,
                "scene": "run", "target": ["heroId": "run:hero:fixture"], "health": 81,
                "resources": ["Gems": 12], "canOpenSellTraits": true, "features": values,
                "activeFeatures": ["invincibility": on, "gameSpeed": speed != 1],
                "world": ["roomId": "room:1", "doors": [], "objects": [], "canFish": true, "canChaos": true] as [String: Any],
            ]
        }

        // Both builds run this identical, external client; no view instrumentation
        // or body markers. The observed milestone is a layout/display pass whose
        // native controls verify the expected state, not a physical screen scan.
        func trial(_ feature: HadesFeature, _ up: Bool, scored: Bool) throws {
            model.applyBackendPayload(snapshot(feature, !up))
            wait("reset \(feature.rawValue) to \(!up)") {
                guard !model.busy && model.hostActionsEnabled else { return false }
                let nodes = nativeAccessibilityControls(host)
                return sell(nodes)?.enabled == true && accepted(feature, !up, nodes: nodes)
            }
            pump(0.18)
            draw()
            let value: Any
            if feature == .invincibility { value = up } else { value = numeric(up) }
            let params: [String: Any] = ["feature": feature.rawValue, "value": value]
            let plan: [String: Any] = ["params": params, "reply": snapshot(feature, up)]
            try JSONSerialization.data(withJSONObject: plan).write(to: input, options: .atomic)
            var probeWall = 0.0, probeCPU = 0.0
            func verify(_ predicate: ([NativeAccessibilityControl]) -> Bool) -> Bool {
                let t = now(), c = cpu()
                let valid = predicate(nativeAccessibilityControls(host))
                probeCPU += cpu() - c
                probeWall += now() - t
                return valid
            }
            var ack: Double?
            let beginCPU = cpu(), begin = now()
            model.setFeature(feature, value: value) { ok in
                precondition(ok, "Model refused the synthetic edit")
                ack = now()
            }
            precondition(!model.canAcceptRuntimeAction, "worker reservation was not synchronous")
            wait("disabled Sell \(feature.rawValue)") {
                guard model.busy && FileManager.default.fileExists(atPath: held.path) else { return false }
                return verify { sell($0)?.enabled == false }
            }
            let pendingProbe = probeWall, reserved = now()
            try Data().write(to: release)
            wait("restored Sell and actual control \(feature.rawValue)") {
                guard ack != nil && !model.busy && model.hostActionsEnabled else { return false }
                return verify { sell($0)?.enabled == true && accepted(feature, up, nodes: $0) }
            }
            let end = now(), thread = cpu() - beginCPU
            if scored {
                let row: [String: Any] = [
                    "feature": feature.rawValue, "up": up ? 1 : 0,
                    "raw": end - begin, "probe": probeWall,
                    "ui": end - begin - probeWall, "cpu": thread - probeCPU,
                    "pending": reserved - begin - pendingProbe, "reply": ack! - reserved,
                    "restore": end - ack! - (probeWall - pendingProbe),
                ]
                let encoded = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
                print("SAMPLE " + String(decoding: encoded, as: UTF8.self))
            }
        }
        let features: [HadesFeature] = [.invincibility, .damageMultiplier, .gameSpeed]
        for scored in [false, true] {
            for offset in 0..<3 {
                let feature = features[(pair + offset) % features.count]
                for up in [pair.isMultiple(of: 2), !pair.isMultiple(of: 2)] {
                    try trial(feature, up, scored: scored)
                }
            }
        }
    }
}
