import AppKit
import Foundation
import SwiftUI
import TrainerCore

/// Review-only, native Core mount of the signed planned Pack. This fixture
/// never launches the game, sends a planned action, or supplies fake receipts.
@main struct DemonicMahjongReview {
    @MainActor static func main() throws {
        precondition(CommandLine.arguments.count == 3)
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let game = "demonic_mahjong"
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        enableNativeAccessibility()
        precondition(home.path == BackendDataLayout.home.resolvingSymlinksInPath().path)
        let defaults = InMemoryDefaults()
        let localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        let library = TrainerPackLibrary(application: application, defaults: defaults,
            protectedShortcutNamespaces: TrainerProductMigrations.prepareShortcutStorage(defaults: defaults))
        let host = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard).environmentObject(localization)
            .environment(\.trainerUnifiedTopBar, true))
        // Paint only our native content view in an off-screen fixture window;
        // never photograph the runner's desktop or another application.
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        library.start()
        func wait(_ name: String, timeout: TimeInterval = 10, _ condition: () -> Bool) {
            if let phase = ProcessInfo.processInfo.environment["MGT_FIXTURE_PHASE_FILE"] {
                try? name.write(toFile: phase, atomically: true, encoding: .utf8)
            }
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            fatalError("Native planned review: \(name)")
        }
        wait("one independently installed signed planned Pack", timeout: 45) {
            application.contexts.map(\.id) == [game]
                && library.rows.count == 1 && library.rows.first?.status == .installed
        }
        let context = application.context(id: game)!.typed(as: TrainerPackGame.self)!
        application.selectedGameID = game
        let model = context.model
        wait("actual planned Worker status") {
            application.mountedGameIDs.contains(game) && context.session.currentStatus.backendAvailable
                && model.state != nil && !context.session.currentStatus.busy
        }
        precondition(!model.connected && model.state?.connected == false)
        precondition(model.state?.status?.key == "demonicMahjong.status.planned")
        let rows = model.workbench.rows
        precondition(!rows.isEmpty && rows.allSatisfy { model.unavailableReason($0) != nil },
                     "A planned action is unexpectedly callable")
        let metrics = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let values, _, _) = group { return values }; return []
        }
        precondition(metrics.filter { $0.edit != nil }.allSatisfy { model.metricEditIssue($0) != nil },
                     "A planned metric is unexpectedly editable")
        let maximumEdits = metrics.compactMap(\.maximumEdit)
        precondition(maximumEdits.allSatisfy { model.maximumIssue($0) != nil },
                     "A planned maximum metric is unexpectedly editable")
        func viewports(_ node: NSView) -> [NSScrollView] {
            if let probe = node as? TrainerSectionViewportProbe.Probe, probe.owner != nil,
               let scroll = probe.enclosingScrollView, scroll.window === window { return [scroll] }
            return node.subviews.flatMap(viewports)
        }
        wait("actual native page viewport") { viewports(host).count == 1 }
        let scroll = viewports(host)[0]
        let clip = scroll.contentView
        var records: [[String: Any]] = []
        func settled() {
            var last = clip.bounds.origin
            var stable = Date()
            wait("native scroll settles") {
                if clip.bounds.origin != last { last = clip.bounds.origin; stable = Date() }
                return Date().timeIntervalSince(stable) >= 0.20
            }
        }
        func snap(_ language: String, _ kind: String, _ name: String) throws {
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds),
                  bitmap.pixelsWide >= 1000, bitmap.pixelsHigh >= 700 else {
                fatalError("Could not paint real native Core content")
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            var colors = Set<String>()
            for x in stride(from: 0, to: bitmap.pixelsWide, by: max(1, bitmap.pixelsWide / 16)) {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: max(1, bitmap.pixelsHigh / 16)) {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { continue }
                    colors.insert("\(Int(c.redComponent * 16)),\(Int(c.greenComponent * 16)),\(Int(c.blueComponent * 16))")
                }
            }
            precondition(colors.count >= 3, "Blank native screenshot")
            let file = "\(language)-\(kind)-\(name).png"
            try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
            records.append(["file": file, "language": language, "kind": kind, "name": name,
                "widthPixels": bitmap.pixelsWide, "heightPixels": bitmap.pixelsHigh,
                "scrollY": Double(clip.bounds.origin.y)])
        }
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = language
            let sections = model.workbench.sections
            model.expandedSections.formUnion(sections.filter(\.isExpandable).map(\.id))
            for (index, section) in sections.enumerated() {
                let identifier = "trainer.section." + section.id
                let title = localization.string(section.title)
                // Use the genuine sidebar button and selected native viewport.
                wait("\(language.rawValue) sidebar section \(section.id)") {
                    nativeAccessibilityControls(host).contains { $0.identifier == identifier && $0.text == title && $0.enabled }
                }
                let button = nativeAccessibilityControls(host).first { $0.identifier == identifier && $0.text == title && $0.enabled }!
                precondition(button.press(), "Could not navigate actual section \(section.id)")
                wait("selected section \(section.id)") { context.navigation.selection == section.id && context.navigation.request == nil }
                settled()
                try snap(language.rawValue, "section", String(format: "%02d", index) + "-" + section.id)
            }
            // Sidebar jumps show the headings. Overlapping actual native scroll
            // viewport tiles also show all rows in longer sections.
            let document = scroll.documentView!
            let minY = document.bounds.minY
            let maxY = max(minY, document.bounds.maxY - clip.bounds.height)
            let step = max(1, clip.bounds.height * 0.85)
            var ys = Array(stride(from: minY, to: maxY, by: step))
            ys.append(maxY)
            if !document.isFlipped { ys.reverse() }
            precondition(ys.count <= 50, "Unexpectedly large review viewport")
            for (index, y) in ys.enumerated() {
                let requested = NSRect(origin: NSPoint(x: clip.bounds.origin.x, y: y), size: clip.bounds.size)
                let origin = clip.constrainBoundsRect(requested).origin
                clip.scroll(to: origin)
                scroll.reflectScrolledClipView(clip)
                wait("native scroll tile \(index)") { abs(clip.bounds.origin.y - origin.y) <= 2 }
                settled()
                try snap(language.rawValue, "tile", String(format: "%02d", index))
            }
        }
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("real planned Worker retired", timeout: 30) { approved == true && !context.session.isStarted }
        let proof: [String: Any] = ["module": game, "connected": false, "status": "planned",
            "disabledRows": rows.map(\.id), "disabledEditableMetrics": metrics.filter { $0.edit != nil }.map(\.id),
            "disabledMaximumEdits": maximumEdits.map(\.id),
            "sections": model.workbench.sections.map(\.id), "screenshots": records]
        try JSONSerialization.data(withJSONObject: proof, options: [.sortedKeys, .prettyPrinted]).write(to: output.appendingPathComponent("native-review.json"))
        window.contentView = nil
        window.close()
        print("demonic_mahjong_native_review_ok")
    }
}
