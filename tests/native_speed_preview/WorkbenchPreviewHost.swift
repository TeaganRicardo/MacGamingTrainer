import AppKit
import Foundation
import SwiftUI
@testable import TrainerCore

/// A per-launch, in-process start gate. XCTest's native click is the only
/// event that grants it; the overlay must disappear before the drag starts.
@MainActor
private final class PreviewStartGate: ObservableObject {
    @Published var requested = false
    private(set) var removed = false

    var ready: Bool { requested && removed }

    func controlDisappeared() {
        if requested { removed = true }
    }
}

private struct PreviewStartControl: View {
    @ObservedObject var gate: PreviewStartGate

    var body: some View {
        if !gate.requested {
            Button("Start Pointer Preview") { gate.requested = true }
                .accessibilityIdentifier("fixture.preview.start")
                .padding(8)
                .onDisappear { gate.controlDisappeared() }
        }
    }
}

@main
struct WorkbenchPreviewHost {
    @MainActor
    static func main() throws {
        let arguments = CommandLine.arguments
        if arguments.count == 4 && arguments[2] == "--game" {
            try PackSpeedPreviewWorker.run(arguments)
            return
        }
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        precondition(arguments.count == 6 && UUID(uuidString: arguments[5]) != nil,
                     "expected directory, scenario, language, rendered value, and preview ID")
        let work = URL(fileURLWithPath: arguments[1])
        let scenario = arguments[2], nonce = arguments[5]
        let folder = work.appendingPathComponent("peers").appendingPathComponent(scenario)
        let directory = folder.appendingPathComponent("pack")
        let ledger = folder.appendingPathComponent("commands-\(nonce).jsonl")
        precondition(BackendDataLayout.home.resolvingSymlinksInPath().path
            == folder.appendingPathComponent("home-\(nonce)").resolvingSymlinksInPath().path)
        precondition(ProcessInfo.processInfo.environment["MGT_PREVIEW_LEDGER"] == ledger.path)

        let pack = try TrainerGamePack(verifying: directory)
        let seed = try SpeedPreviewSeed.load(directory)
        precondition(seed.id == scenario && seed.module == pack.location.moduleID)
        let speedRows = pack.workbench.rows.filter { $0.kind == .speed }
        precondition(speedRows.count == 1)
        let row = speedRows[0]
        let section = pack.workbench.sections.first { section in
            section.groups.contains { group in
                if case .rows(let rows) = group { return rows.contains(where: { $0.id == row.id }) }
                return false
            }
        }!
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = arguments[3] == "zh-CN" ? .zhCN : .en
        let session = TrainerBackendSession(packLocation: pack.location, descriptor: pack.identity.descriptor,
            admission: pack.commands, recoversLostOutcomes: pack.identity.recoversLostOutcomes)
        defer { session.stop() }
        let monitor = TrainerTargetProcessMonitor {
            TrainerTargetObservation(isRunning: true, launchGeneration: 0, processIdentifier: 42, runningProcessIdentifiers: [42])
        }
        let context = TrainerPackContext(identity: pack.identity, session: session,
            targetMonitor: monitor, localization: localization, startsBackendOnDemand: true,
            makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands,
                                          services: $0) })
        context.startBackendIfNeeded()
        let model = context.model
        let target = HostedSpeedPreviewTarget(
            mapping: row.speedPercent == nil ? .wholeGameSpeed : .gameSpeed(within: row.speedField.encodedBounds),
            field: row.speedField, start: seed.start, away: seed.away,
            ledger: ledger, observe: { context.model.connected ? context.model.number(row.id) ?? -1 : -1 },
            busy: { session.currentStatus.busy }, refresh: { context.model.refreshFromHost() },
            speedCommands: Set([row.action.live, row.action.offline].compactMap { $0 }.map(\.command)),
            refreshCommand: pack.workbench.session.refresh.live.command)
        let theme = TrainerTheme.standard
        let width = theme.contentRegularWidth - 2 * theme.pagePadding
        // Mount the actual declaration-driven full page at its normal width.
        // Reveal the bottom of its Common Controls section, which owns speed.
        let start = PreviewStartGate()
        let view = ScrollViewReader { proxy in
            ScrollView { TrainerPackView(model: model).frame(width: width) }
                .onAppear { DispatchQueue.main.async { proxy.scrollTo(section.id, anchor: .bottom) } }
                .onChange(of: model.connected) { _, ready in
                    if ready { proxy.scrollTo(section.id, anchor: .bottom) }
                }
        }
        .environmentObject(localization).trainerTheme(theme)
        .overlay(alignment: .topTrailing) { PreviewStartControl(gate: start) }
        let viewportHeight = min(704, (NSScreen.main?.visibleFrame.height ?? 784) - 80)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Workbench Speed Preview"
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        Task { @MainActor in
            let fieldID = "trainer.speed.\(row.id).field"
            let sliderID = "trainer.speed.\(row.id).slider"
            let output = folder.appendingPathComponent("preview-result-\(nonce).json")
            // XCTest activates the app and clicks the fixture-only native
            // button. Do not post a pointer event before that control is gone.
            // The XCTest runner need not write into the fixture's filesystem.
            let startDeadline = Date().addingTimeInterval(30)
            while !start.ready && Date() < startDeadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard start.ready else {
                let message = "ERROR: XCTest start control did not finish: requested=\(start.requested), "
                    + "removed=\(start.removed), active=\(NSApp.isActive), key=\(window.isKeyWindow)"
                try? message.write(to: output, atomically: true, encoding: .utf8)
                return
            }
            let deadline = Date().addingTimeInterval(12)
            var verifiedLegacyShortcut = false
            while Date() < deadline {
                host.layoutSubtreeIfNeeded()
                if window.isKeyWindow, NSApp.isActive, !target.busy(), target.observe() == target.start,
                   let field = findField(in: host, matches: { $0.identifier?.rawValue == fieldID }),
                   field.isEnabled, field.stringValue == arguments[4],
                   let slider = frame(in: host, identifier: sliderID, window: window), !slider.isEmpty {
                    if scenario == "deadcells" && !verifiedLegacyShortcut {
                        // This fixture emits a real, untagged connected
                        // coefficient receipt. Rehearse both shortcuts before
                        // recording the zero-write drag's separate baseline.
                        for (action, expected) in [("increaseGameSpeed", 0.35), ("decreaseGameSpeed", seed.start)] {
                            var sound: TrainerHotkeyFeedback?
                            let continued = await withCheckedContinuation { (step: CheckedContinuation<Bool, Never>) in
                                model.performShortcut(action, play: { sound = $0 }, receipt: { step.resume(returning: $0) })
                            }
                            guard continued, sound == .completed, model.number(row.id) == expected,
                                  model.services.feedback.notice?.text.key == "host.hotkeys.speedTarget" else {
                                try? "ERROR: untagged coefficient did not confirm a real held step".write(to: output, atomically: true, encoding: .utf8)
                                return
                            }
                            while target.busy() && Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
                        }
                        verifiedLegacyShortcut = true
                        continue
                    }
                    _ = window.makeFirstResponder(nil)
                    HostedSpeedPreview(window: window,
                        field: { findField(in: host, matches: { $0.identifier?.rawValue == fieldID }) },
                        sliderFrame: {
                            host.layoutSubtreeIfNeeded()
                            return frame(in: host, identifier: sliderID, window: window)
                        }, target: target, output: output).run()
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            let field = findField(in: host, matches: { $0.identifier?.rawValue == fieldID })
            let slider = frame(in: host, identifier: sliderID, window: window)
            let message = "ERROR: XCTest did not expose the ready speed control: active=\(NSApp.isActive), "
                + "key=\(window.isKeyWindow), field=\(field?.stringValue ?? "missing"), "
                + "enabled=\(String(describing: field?.isEnabled)), model=\(target.observe()), busy=\(target.busy()), "
                + "sliderFrame=\(String(describing: slider))"
            try? message.write(to: output, atomically: true, encoding: .utf8)
        }
        NSApplication.shared.run()
    }

    @MainActor
    private static func frame(in view: NSView, identifier: String, window: NSWindow) -> NSRect? {
        if view.identifier?.rawValue == identifier {
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        for child in view.subviews {
            if let frame = frame(in: child, identifier: identifier, window: window) { return frame }
        }
        return nil
    }

    @MainActor
    private static func findField(in view: NSView, matches: (NSTextField) -> Bool) -> NSTextField? {
        if let field = view as? NSTextField, matches(field) { return field }
        for subview in view.subviews {
            if let field = findField(in: subview, matches: matches) { return field }
        }
        return nil
    }
}
