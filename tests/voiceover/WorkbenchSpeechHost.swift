import AppKit
import Foundation
import SwiftUI

@main
struct WorkbenchSpeechHost {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.regular)
        let arguments = CommandLine.arguments
        let isPreview = arguments.count == 8 && arguments[6] == "preview" && UUID(uuidString: arguments[7]) != nil
        precondition(arguments.count == 6 || isPreview, "expected directory, scenario, language, Python, rendered value, and optional preview ID")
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
        let speedLabelKey: String
        var previewTarget: HostedSpeedPreviewTarget? = nil
        switch scenario {
        case "hades", "hades-preview":
            localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix,
                                                     resolver: HadesGameModule.presentationText)
            let model = makeFixtureModel(HadesGameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                HadesModel(services: $0, defaults: InMemoryDefaults(), runLogDirectoryURL: folder)
            }
            speedLabelKey = "hades.gameSpeed"
            content = AnyView(HadesCommonControlsSection(model: model))
            if isPreview && scenario == "hades-preview" {
                previewTarget = .init(mapping: TrainerTimeWarpRow.defaultMapping, start: 2, away: 1,
                    ledger: folder.appendingPathComponent("commands.jsonl"),
                    observe: {
                        guard model.settings.pendingGameSpeedIntents.isEmpty else { return -1 }
                        return model.settings.observedFeature(.gameSpeed)?.actualNumber ?? -1
                    },
                    busy: { model.busy }, refresh: { model.refreshFromHost() }, speedCommand: "set_feature")
            }
        case "hades2", "hades2-positive", "hades2-preview", "hades2-wide", "hades2-limit":
            localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
                Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let model = makeFixtureModel(Hades2GameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                Hades2TrainerModel(services: $0, runLogDirectoryURL: folder, shortcutDefaults: InMemoryDefaults())
            }
            speedLabelKey = "hades2.gameSpeed.a11y"
            model.values.numericControlsExpanded = true
            content = ["hades2", "hades2-positive", "hades2-preview"].contains(scenario)
                ? AnyView(Hades2CommonControlsSection(model: model)) : AnyView(Hades2ValuesSection(model: model))
            if isPreview {
                previewTarget = .init(mapping: TrainerTimeWarpRow.defaultMapping, start: 2, away: 1,
                    ledger: folder.appendingPathComponent("percent-commands.jsonl"),
                    observe: { model.settings.gameSpeed }, busy: { model.busy }, refresh: { model.refreshFromHost() })
            }
        case "deadcells":
            localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) {
                DeadCellsGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let model = makeFixtureModel(DeadCellsGameModule.self, session: session, logSink: log, backendScriptURL: worker) {
                DeadCellsModel(services: $0, defaults: InMemoryDefaults())
            }
            speedLabelKey = "deadcells.feature.gameSpeed"
            content = AnyView(DeadCellsCommonControlsSection(model: model))
            if isPreview {
                previewTarget = .init(mapping: .wholeGameSpeed, start: 0.25, away: 0.5,
                    ledger: folder.appendingPathComponent("numeric-requests.jsonl"),
                    observe: { model.settings.acknowledgedGameSpeed }, busy: { model.busy }, refresh: { model.refreshFromHost() })
            }
        case "dave":
            localization.registerModulePresentation(prefix: DaveTheDiverGameModule.presentationKeyPrefix) {
                DaveTheDiverGameModule.presentationText(key: $0, arguments: $1, language: $2)
            }
            let game = DaveTheDiverGameModule.descriptor
            let services = TrainerModuleServices(descriptor: game, session: session, logSink: log,
                targetObservation: .init(isRunning: true, launchGeneration: 1, processIdentifier: 901))
            let model = DaveTheDiverModel(services: services)
            try session.start(descriptor: game, backendScriptURL: worker, applyPayload: model.applyBackendPayload,
                              resetGameState: {}, log: { log.append($0) })
            let deadline = Date().addingTimeInterval(5)
            while !model.canRefreshFromHost && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(model.canRefreshFromHost, "Dave synthetic peer did not start")
            model.applyBackendPayload(["pid": 901, "generation": 1, "region": 1, "liveAvailable": true,
                                       "connected": true, "desiredSpeed": 1.125])
            speedLabelKey = "daveTheDiver.metric.gameSpeed"
            content = AnyView(DaveTheDiverCommonSection(model: model))
        default:
            preconditionFailure("unsupported voice scenario " + scenario)
        }
        let theme = TrainerTheme.standard
        let width = theme.contentMinWidth - 2 * theme.pagePadding
        // Speed sits at the bottom of the full Common Controls section.
        // Keep the real 704-point content width without clipping that row.
        let isWideValueCase = scenario == "hades2-wide" || scenario == "hades2-limit"
        let view = ScrollView { content.frame(width: width) }
            .defaultScrollAnchor(isWideValueCase ? .top : .bottom)
            .environmentObject(localization).trainerTheme(theme)
        let viewportHeight = min(704, (NSScreen.main?.visibleFrame.height ?? 784) - 80)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: viewportHeight),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Workbench Speech"
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        let focusFile = folder.appendingPathComponent("keyboard-focus-\(arguments[3]).txt")
        Task { @MainActor in
            let label = localization.string("host.percent.accessibility",
                                            arguments: [localization.string(speedLabelKey)])
            if let previewTarget {
                let output = folder.appendingPathComponent("preview-result-\(arguments[7]).json")
                enableNativeAccessibility()
                let speedName = localization.string(speedLabelKey)
                let deadline = Date().addingTimeInterval(12)
                while Date() < deadline {
                    host.layoutSubtreeIfNeeded()
                    if window.isKeyWindow, NSApp.isActive,
                       let field = findField(in: host, matches: { $0.accessibilityLabel() == label }),
                       field.isEnabled, field.stringValue == arguments[5],
                       let slider = namedNativeControl(host, role: "AXSlider", name: speedName), !slider.frame.isEmpty {
                        _ = window.makeFirstResponder(nil)
                        HostedSpeedPreview(window: window,
                            field: { findField(in: host, matches: { $0.accessibilityLabel() == label }) },
                            slider: {
                                host.layoutSubtreeIfNeeded()
                                return namedNativeControl(host, role: "AXSlider", name: speedName)
                            }, target: previewTarget, output: output).run()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try? "ERROR: XCTest did not activate the fixture and expose the speed control".write(to: output,
                    atomically: true, encoding: .utf8)
                return
            }
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                host.layoutSubtreeIfNeeded()
                let field = findField(in: host) {
                    isWideValueCase ? $0.accessibilityIdentifier() == "damageMultiplier" : $0.accessibilityLabel() == label
                }
                if let field, field.isEnabled, field.stringValue == arguments[5] {
                    _ = field.scrollToVisible(field.bounds)
                    host.layoutSubtreeIfNeeded()
                    if window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView {
                        // A fresh AppKit editor selects its entire value. VoiceOver
                        // then announces the selection, not the control description.
                        // Collapse the selection without changing the field value.
                        editor.setSelectedRange(NSRange(location: 0, length: 0))
                        let focusName = field.accessibilityLabel() ?? label
                        let coordinate = field.convert(field.bounds, to: nil)
                        try? "\(focusName) | \(coordinate)".write(to: focusFile, atomically: true, encoding: .utf8)
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            try? "ERROR: no editable native field obtained keyboard focus".write(to: focusFile, atomically: true, encoding: .utf8)
        }
        NSApplication.shared.run()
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
