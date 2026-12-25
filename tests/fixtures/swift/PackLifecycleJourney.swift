import AppKit
import Foundation
import SwiftUI
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

/// Install, update, refuse, hold, roll back and remove packs in one running Core.
@main
struct PackLifecycleJourney {
    @MainActor static var log: [String] = []

    @MainActor
    static func wait(_ message: String, seconds: TimeInterval = 12, _ ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if ready() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        fail("timed out: \(message)\n" + log.joined(separator: "\n"))
    }

    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let packs = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let game = CommandLine.arguments[2]
        func pack(_ name: String) -> URL { packs.appendingPathComponent(name, isDirectory: true) }
        var localization = TrainerLocalizationStore(defaultLanguage: .en)

        func open() -> (TrainerApplicationCoordinator, TrainerPackLibrary) {
            // A restarted App starts without registered texts.
            localization = TrainerLocalizationStore(defaultLanguage: .en)
            localization.language = .en
            let application = TrainerApplicationCoordinator(contexts: [], localization: localization)
            let library = TrainerPackLibrary(application: application, trialSeconds: 3) { log.append($0) }
            library.start()
            return (application, library)
        }
        var (application, library) = open()
        func context(_ id: String = "reference_pack") -> TrainerGameContext<TrainerPackGame>? {
            application.context(id: id)?.typed(as: TrainerPackGame.self)
        }
        func status(_ id: String = "reference_pack") -> TrainerPackLibrary.Status? { library.rows.first { $0.id == id }?.status }
        func version(_ id: String = "reference_pack") -> String? { library.rows.first { $0.id == id }?.version }
        func gifts() -> BackendValue? { context()?.model.state?.controls["gifts"]?.value }

        // An empty Core takes two games while it runs.
        library.install([pack("v1"), pack("other")])
        wait("two installed games") { status() == .installed && status("other_pack") == .installed }
        application.selectedGameID = "other_pack"
        wait("the other game's Worker") { context("other_pack")?.model.state != nil }
        let other = context("other_pack")!, otherLifecycle = other.session.lifecycleID
        application.selectedGameID = "reference_pack"
        wait("version 1") { gifts() == .integer(0) }

        // An open tool window holds the update; the version in use keeps working.
        let first = context()!
        let window = first.toolWindows.open(id: "draft", title: "Draft", localization: localization, theme: .standard) {
            TrainerToolWindowContent { Text("draft") }
        }
        library.install([pack("v2")])
        wait("the held update") { status() == .updating(version: "2.0.0", hold: .toolWindow) }
        first.model.perform(first.model.workbench.sections[1].groups.flatMap { group -> [GamePackWorkbench.Row] in
            if case .rows(let rows) = group { rows } else { [] }
        }[1])
        wait("version 1 still acts") { gifts() == .integer(1) }
        guard context() === first, localization.string("referencePack.addGold") == "Add Gold" else { fail("The held version changed") }
        window.close()

        // Screen, texts and Worker change together, and only for this game.
        wait("version 2") { version() == "2.0.0" && status() == .installed && gifts() == .integer(0) }
        let second = context()!
        guard second !== first, localization.string("referencePack.addGold") == "Add More Gold" else { fail("Version 2 kept old texts") }
        second.model.perform(second.model.workbench.sections[1].groups.flatMap { group -> [GamePackWorkbench.Row] in
            if case .rows(let rows) = group { rows } else { [] }
        }[1])
        wait("version 2's Worker") { gifts() == .integer(2) }
        guard context("other_pack") === other, other.session.lifecycleID == otherLifecycle else { fail("Another game was touched") }

        // Neither a damaged item in the folder nor a dropped one replaces the version in use.
        library.install([pack("damaged")])
        wait("the refused drop") { library.notice?.key == "host.modules.refused.damaged" }
        let item = library.store.directory.appendingPathComponent("reference_pack.mgtpack")
        let declaration = item.appendingPathComponent("workbench.json"), good = try Data(contentsOf: declaration)
        try Data("{".utf8).write(to: declaration)
        wait("the damaged item") { if case .refused? = status() { true } else { false } }
        guard context() === second, gifts() == .integer(2) else { fail("A damaged item changed the running version") }
        try good.write(to: declaration)
        wait("the repaired item") { status() == .installed }

        // A version whose Worker does not start gives way to the previous one.
        library.install([pack("broken")])
        wait("the rollback", seconds: 25) {
            version() == "2.0.0" && status() == .refused(TrainerTextToken(key: "host.modules.refused.notStarted", arguments: ["3.0.0"]))
                && gifts() == .integer(0)
        }

        // The same broken item is still in the folder after a restart. The version that worked opens first.
        func restart() {
            var approved: Bool?
            application.prepareForTermination { approved = $0 }
            wait("quit") { approved == true }
            (application, library) = open()
        }
        let before = log.count
        restart()
        guard log[before...].first(where: { $0.contains(" reference_pack ") })?.hasSuffix("opened: reference_pack 2.0.0.") == true else {
            fail("A version that never started replaced the working one: \(log[before...])")
        }
        wait("the second rollback", seconds: 25) {
            version() == "2.0.0" && status() == .refused(TrainerTextToken(key: "host.modules.refused.notStarted", arguments: ["3.0.0"]))
        }

        // Changed in-game code waits for the game to exit, also across a restart of the App.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: game)
        // Or a failed journey would leave the runner waiting for this process.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { process.terminate() }
        wait("the game") { application.targetIsRunning("reference_pack") }
        library.install([pack("resident")])
        wait("the game holds the update") { status() == .updating(version: "4.0.0", hold: .gameRunning) }
        // Removing the pack first is no way around that.
        library.remove(library.rows.first { $0.id == "reference_pack" }!)
        wait("the held removal") { status() == .removing(hold: .gameRunning) && version() == "2.0.0" }
        library.install([pack("resident")])
        wait("the update after the removal") { status() == .updating(version: "4.0.0", hold: .gameRunning) }
        restart()
        wait("the pinned version after a restart") { version() == "2.0.0" && status() == .updating(version: "4.0.0", hold: .gameRunning) }
        process.terminate()
        process.waitUntilExit()
        // An unbundled game posts no exit notification; becoming active looks again.
        application.objectWillChange.send()
        wait("the update after the game exits") { version() == "4.0.0" && status() == .installed }

        // Removing a pack keeps the player's data and the other game.
        let data = BackendDataLayout.directory(gameID: "reference_pack").appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: data.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: data)
        library.remove(library.rows.first { $0.id == "reference_pack" }!)
        wait("the removal") { application.contexts.map(\.id) == ["other_pack"] }
        guard FileManager.default.fileExists(atPath: data.path) else { fail("Removing a pack removed its settings") }
        library.install([pack("v1")])
        wait("the reinstalled pack") { version() == "1.0.0" && status() == .installed }

        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("the last quit") { approved == true }
        print("pack_lifecycle_journey_ok")
    }
}
