import AppKit
import Foundation
import SwiftUI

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
        NSApplication.shared.setActivationPolicy(.regular)
        let arguments = CommandLine.arguments
        precondition(arguments.count == 7 && UUID(uuidString: arguments[6]) != nil,
                     "expected directory, scenario, language, Python, rendered value, and preview ID")
        let work = URL(fileURLWithPath: arguments[1])
        let scenario = arguments[2]
        let folder = work.appendingPathComponent("peers").appendingPathComponent(scenario)
        let language: TrainerPresentationLanguage = arguments[3] == "zh-CN" ? .zhCN : .en
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: arguments[4]), argumentsPrefix: ["-I", "-u"])))
        defer { session.stop() }
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = language
        let worker = folder.appendingPathComponent("worker.py")
        let log = TrainerLogSink(url: folder.appendingPathComponent("host.log"))

        let content: AnyView

        let target: HostedSpeedPreviewTarget
        switch scenario {
        case "hades-preview":
            localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix,
                                                     resolver: HadesGameModule.presentationText)
            let model = makeFixtureModel(HadesGameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                HadesModel(services: $0, defaults: InMemoryDefaults(), runLogDirectoryURL: folder)
            }

            content = AnyView(HadesCommonControlsSection(model: model))
            target = .init(mapping: TrainerTimeWarpRow.defaultMapping, start: 2, away: 1,
                ledger: folder.appendingPathComponent("commands.jsonl"),
                observe: {
                    guard model.settings.pendingGameSpeedIntents.isEmpty else { return -1 }
                    return model.settings.observedFeature(.gameSpeed)?.actualNumber ?? -1
                },
                busy: { model.busy }, refresh: { model.refreshFromHost() }, speedCommand: "set_feature")
        case "hades2-preview":
            localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
                Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let model = makeFixtureModel(Hades2GameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                Hades2TrainerModel(services: $0, runLogDirectoryURL: folder, shortcutDefaults: InMemoryDefaults())
            }

            model.values.numericControlsExpanded = true
            content = AnyView(Hades2CommonControlsSection(model: model))
            target = .init(mapping: TrainerTimeWarpRow.defaultMapping, start: 2, away: 1,
                ledger: folder.appendingPathComponent("percent-commands.jsonl"),
                observe: { model.settings.gameSpeed }, busy: { model.busy }, refresh: { model.refreshFromHost() })
        case "deadcells":
            localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) {
                DeadCellsGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let model = makeFixtureModel(DeadCellsGameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                DeadCellsModel(services: $0, defaults: InMemoryDefaults())
            }

            content = AnyView(DeadCellsCommonControlsSection(model: model))
            target = .init(mapping: .wholeGameSpeed, start: 0.25, away: 0.5,
                ledger: folder.appendingPathComponent("numeric-requests.jsonl"),
                observe: { model.settings.acknowledgedGameSpeed }, busy: { model.busy }, refresh: { model.refreshFromHost() })
        default:
            preconditionFailure("unsupported preview scenario " + scenario)
        }
        let theme = TrainerTheme.standard
        let width = theme.contentMinWidth - 2 * theme.pagePadding
        // Speed sits at the bottom of the full Common Controls section.
        // Keep the real 704-point content width without clipping that row.
        let start = PreviewStartGate()
        let view = ScrollView { content.frame(width: width) }
            .defaultScrollAnchor(.bottom)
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
            let fieldID = "gameSpeed.field"
            let sliderID = "gameSpeed.slider"
            let output = folder.appendingPathComponent("preview-result-\(arguments[6]).json")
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
            while Date() < deadline {
                host.layoutSubtreeIfNeeded()
                if window.isKeyWindow, NSApp.isActive, !target.busy(), target.observe() == target.start,
                   let field = findField(in: host, matches: { $0.identifier?.rawValue == fieldID }),
                   field.isEnabled, field.stringValue == arguments[5],
                   let slider = frame(in: host, identifier: sliderID, window: window), !slider.isEmpty {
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
