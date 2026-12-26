import AppKit
import Foundation
import SwiftUI
import TrainerCore

private func fail(_ text: String) -> Never {
    fputs("FAIL: \(text)\n", stderr)
    exit(1)
}

@MainActor
private func wait(_ message: String, _ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
        if predicate() { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    fail("Timed out: " + message)
}

/// A signed, independently built Dead Cells pack, mounted in Core with no
/// built-in module. This journey never attaches to or starts a real game.
@main
struct DeadCellsPackJourney {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        enableNativeAccessibility()
        let args = CommandLine.arguments
        let home = URL(fileURLWithPath: args[1])
        let defaults = InMemoryDefaults()
        DeadCellsPackAssertions.prepareDefaults(defaults)
        let localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        localization.language = .en
        let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        var logs: [String] = []
        let library = TrainerPackLibrary(application: application, defaults: defaults) { logs.append($0) }
        library.start()
        guard application.contexts.map(\.id) == ["deadcells"],
              let context = application.context(id: "deadcells")?.typed(as: TrainerPackGame.self) else {
            fail("Production pack did not load: \(logs)")
        }
        let host = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard).environmentObject(localization))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        try DeadCellsPackAssertions.run(home: home, context: context, localization: localization, defaults: defaults,
            control: { id in
                let matches = nativeAccessibilityControls(host).filter { $0.identifier == id }
                return matches.count == 1 ? matches[0] : nil
            }, text: { name in
                nativeAccessibilityControls(host).contains { $0.role == "AXStaticText" && $0.text == name }
            })
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true && !context.session.isStarted }
        window.contentView = nil
        window.close()
        print("deadcells_production_pack_journey_ok")
    }
}
