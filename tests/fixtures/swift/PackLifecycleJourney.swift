import AppKit
import Combine
import Foundation
import SwiftUI
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

/// One Core that installs, updates and removes packs while it runs.
@MainActor
private final class Journey {
    nonisolated static let trialSeconds: TimeInterval = 3
    nonisolated static let game = "reference_pack", other = "other_pack"
    let packs: URL
    var log: [String] = []
    var localization = TrainerLocalizationStore(defaultLanguage: .en)
    var application: TrainerApplicationCoordinator!
    var library: TrainerPackLibrary!

    init(packs: URL) {
        self.packs = packs
        open()
    }

    func pack(_ name: String) -> URL { packs.appendingPathComponent(name, isDirectory: true) }

    func wait(_ message: String, seconds: TimeInterval = 12, _ ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if ready() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        fail("timed out: \(message)\n\(library.rows)\n\(String(describing: context()?.backendStatus))\n" + log.joined(separator: "\n"))
    }

    func open() {
        // A restarted App starts without registered texts.
        localization = TrainerLocalizationStore(defaultLanguage: .en)
        localization.language = .en
        application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        library = TrainerPackLibrary(application: application, trialSeconds: Self.trialSeconds) { [weak self] in self?.log.append($0) }
        library.start()
        // Only the selected game starts its Worker without being asked.
        if application.context(id: Self.game) != nil { application.selectedGameID = Self.game }
    }

    func quit() {
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true }
        // As the end of the process would.
        application.contexts.forEach { $0.typed(as: TrainerPackGame.self)?.session.releaseTargetOwnership() }
    }

    /// The version the restarted App opened first.
    func restart() -> String? {
        let before = log.count
        quit()
        open()
        return log[before...].first { $0.contains("opened: \(Self.game) ") }?.split(separator: " ").last.map(String.init)
    }

    /// Wait until nothing in the App has published for a while. The default also
    /// outlasts the look that ends a trial, which would hide a missing notice.
    func settle(_ seconds: TimeInterval = trialSeconds + 0.5) {
        var last = Date()
        let watching = application.objectWillChange.sink { last = Date() }
        wait("a quiet App") { Date().timeIntervalSince(last) > seconds }
        watching.cancel()
    }

    func install(_ names: String...) { library.install(names.map(pack)) }
    func remove() { library.remove(row(Self.game)!) }
    func row(_ id: String) -> TrainerPackLibrary.Row? { library.rows.first { $0.id == id } }
    func status(_ id: String = game) -> TrainerPackLibrary.Status? { row(id)?.status }
    func version(_ id: String = game) -> String? { row(id)?.version }
    func context(_ id: String = game) -> TrainerGameContext<TrainerPackGame>? {
        application.context(id: id)?.typed(as: TrainerPackGame.self)
    }
    func value(_ control: String) -> BackendValue? { context()?.model.state?.controls[control]?.value }
    func notStarted(_ version: String) -> TrainerPackLibrary.Status {
        .refused(TrainerTextToken(key: "host.modules.refused.notStarted", arguments: [version]))
    }

    private func row(control id: String) -> GamePackWorkbench.Row {
        context()!.model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Row] in
            if case .rows(let rows) = group { rows } else { [] }
        }.first { $0.id == id }!
    }
    private func generation(_ control: String) -> UInt64 { context()!.model.controlGeneration(control) }
    func addGold() { context()!.model.perform(row(control: "addGold"), generation: generation("addGold")) }
    func toggleEnabled() { context()!.model.toggle(row(control: "enabled"), generation: generation("enabled")) }
    func setGold(_ amount: Double) {
        let metric = context()!.model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let metrics, _) = group { metrics } else { [] }
        }.first { $0.id == "gold" }!
        context()!.model.set(metric, to: amount, generation: generation("gold"))
    }

    /// Names of Core's own copies.
    var copies: [String] {
        let folder = library.store.directory.appendingPathComponent(".active/" + Self.game)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasSuffix(".json") }.sorted()
    }
    var record: URL { library.store.directory.appendingPathComponent(".active/\(Self.game)/active.json") }
    var settings: URL { BackendDataLayout.directory(gameID: Self.game).appendingPathComponent("settings.json") }
    func writeSettings(_ text: String) throws {
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: settings)
    }
}

/// Give `window` a field that is being edited.
@MainActor
private func edit(in window: NSWindow) {
    let field = NSTextField(string: "draft")
    window.contentView!.addSubview(field)
    guard window.makeFirstResponder(field), (window.firstResponder as? NSTextView)?.isFieldEditor == true else {
        fail("The field is not being edited")
    }
}

/// Every reason to wait, one after another, and only for the game's own page.
@MainActor
private func changes(_ app: Journey, game: String) throws {
    app.install("v1", "other")
    app.wait("two installed games") { app.status() == .installed && app.status(Journey.other) == .installed }
    app.application.selectedGameID = Journey.other
    app.wait("the other game's Worker") { app.context(Journey.other)?.model.state != nil }
    let other = app.context(Journey.other)!, otherLifecycle = other.session.lifecycleID
    app.application.selectedGameID = Journey.game
    app.wait("version 1") { app.value("gifts") == .integer(0) }

    // The other game's tool window keeps its editor until the end.
    edit(in: other.toolWindows.open(id: "note", title: "Note", localization: app.localization, theme: .standard) {
        TrainerToolWindowContent { Text("note") }
    })
    let first = app.context()!
    let window = first.toolWindows.open(id: "draft", title: "Draft", localization: app.localization, theme: .standard) {
        TrainerToolWindowContent { Text("draft") }
    }
    let page = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
    page.isReleasedWhenClosed = false
    page.contentView = NSView()
    page.orderFront(nil)
    edit(in: page)
    app.toggleEnabled()
    app.wait("the connection") { first.model.connected }
    func held(by hold: TrainerGameHold) -> Bool { app.status() == .updating(version: "2.0.0", hold: hold) }
    app.install("v2")
    app.wait("the connected game") { held(by: .connected) }
    app.toggleEnabled()
    app.wait("the open tool window") { held(by: .toolWindow) }
    app.addGold()
    app.wait("version 1 still acts") { app.value("gifts") == .integer(1) }
    guard app.context() === first, app.localization.string("referencePack.addGold") == "Add Gold" else { fail("The held version changed") }
    // Nothing else is published when the player closes a quiet window.
    app.settle()
    window.close()
    app.wait("the edited page") { held(by: .editing) }
    app.setGold(14)
    app.wait("the running request") { held(by: .busy) }
    app.wait("the edited page again") { held(by: .editing) && app.value("gold") == .integer(14) }
    page.makeFirstResponder(nil)

    // Screen, texts and Worker change together, and only for this game.
    app.wait("version 2") { app.version() == "2.0.0" && app.status() == .installed && app.value("gifts") == .integer(0) }
    let second = app.context()!
    guard second !== first, app.localization.string("referencePack.addGold") == "Add More Gold" else { fail("Version 2 kept old texts") }
    app.addGold()
    app.wait("version 2's Worker") { app.value("gifts") == .integer(2) }

    // Neither a damaged item in the folder nor a dropped one replaces the version in use.
    app.install("damaged")
    app.wait("the refused drop") { app.library.notice?.key == "host.modules.refused.damaged" }
    let declaration = app.library.store.directory.appendingPathComponent("reference_pack.mgtpack/workbench.json")
    let good = try Data(contentsOf: declaration)
    try Data("{".utf8).write(to: declaration)
    app.wait("the damaged item") { if case .refused? = app.status() { true } else { false } }
    guard app.context() === second, app.value("gifts") == .integer(2) else { fail("A damaged item changed the running version") }
    try good.write(to: declaration)
    app.wait("the repaired item") { app.status() == .installed }

    // Changed in-game code waits for the game to exit, also across a restart of the App.
    func start() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: game)
        // Or a failed journey would leave the runner waiting for this process.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        app.wait("the game") { app.application.targetIsRunning(Journey.game) }
        return process
    }
    func exit(_ process: Process) {
        process.terminate()
        process.waitUntilExit()
        // An unbundled game posts no exit notification; becoming active looks again.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    }
    var process = try start()
    defer { process.terminate() }
    app.install("resident")
    app.wait("the game holds the update") { app.status() == .updating(version: "4.0.0", hold: .gameRunning) }
    // Removing the pack first is no way around that.
    app.remove()
    app.wait("the held removal") { app.status() == .removing(hold: .gameRunning) && app.version() == "2.0.0" }
    app.install("resident")
    app.wait("the update after the removal") { app.status() == .updating(version: "4.0.0", hold: .gameRunning) }
    guard app.context(Journey.other) === other, other.session.lifecycleID == otherLifecycle else { fail("Another game was touched") }
    other.toolWindows.closeAll()
    guard app.restart() == "2.0.0." else { fail("Another version opened while the game holds the code of 2.0.0") }
    app.wait("the pinned version after a restart") { app.status() == .updating(version: "4.0.0", hold: .gameRunning) }
    exit(process)
    app.wait("the update after the game exits") { app.version() == "4.0.0" && app.status() == .installed && app.value("gold") != nil }

    // A request with an unknown outcome locks the game process, and no new version lifts that.
    process = try start()
    app.settle(0.7)
    app.toggleEnabled()
    app.wait("the connection to the game") { app.context()!.model.connected }
    app.setGold(13)
    app.wait("the unknown outcome") { app.context()!.runningTargetNeedsRestart }
    let locked = app.context()!
    app.install("v2")
    app.wait("the locked game") { app.status() == .updating(version: "2.0.0", hold: .targetRestartRequired) }
    app.settle()
    guard app.context() === locked, locked.runningTargetNeedsRestart else { fail("An update replaced a locked game") }
    exit(process)
    app.wait("the update after the locked game exits") { app.version() == "2.0.0" && app.status() == .installed }
    guard app.value("gold") != .integer(13) else { fail("The unknown request was sent again") }

    // Removing a pack keeps the player's data and the other game.
    try app.writeSettings("{}")
    app.remove()
    app.wait("the removal") { app.application.contexts.map(\.id) == [Journey.other] }
    guard FileManager.default.fileExists(atPath: app.settings.path), app.copies.isEmpty else { fail("The removal took the wrong files") }
    app.install("v1")
    app.wait("the reinstalled pack") { app.version() == "1.0.0" && app.status() == .installed }
}

/// Versions that do not start, records that cannot be written, and newer formats.
@MainActor
private func recovery(_ app: Journey) throws {
    let files = FileManager.default

    // A folder that is replaced right after its manifest was read never lends that manifest its own hash.
    let swapped = files.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString)")
    let item = swapped.appendingPathComponent("item.mgtpack")
    try files.createDirectory(at: swapped, withIntermediateDirectories: true)
    try files.copyItem(at: app.pack("v2"), to: item)
    let known = try TrainerPackStore(directory: swapped).items()[0].result.get()
    let replacement = app.pack("redeclared")
    let candidate = try TrainerPackStore(directory: swapped) { url in
        let data = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: item)
        try FileManager.default.copyItem(at: replacement, to: item)
        return data
    }.items()[0].result.get()
    guard candidate.manifest.packVersion == "2.0.0", candidate.fingerprint == known.fingerprint else {
        fail("Manifest \(candidate.manifest.packVersion) carries another pack's fingerprint")
    }
    if let copy = try? TrainerPackStore(directory: swapped).prepare(candidate) { fail("\(copy.name) was copied from another pack") }
    try files.removeItem(at: swapped)

    // A first version that never starts is not installed, also after a restart, and gives way to one that does.
    app.install("broken")
    app.wait("the broken first version") { app.status() == app.notStarted("3.0.0") }
    guard app.library.store.lastActive(id: Journey.game) == nil else { fail("A version that never started was recorded") }
    _ = app.restart()
    app.wait("the broken first version again") { app.status() == app.notStarted("3.0.0") }
    guard app.library.store.lastActive(id: Journey.game) == nil else { fail("A version that never started was recorded") }
    app.install("v1", "other")
    app.wait("version 1") { app.version() == "1.0.0" && app.status() == .installed && app.status(Journey.other) == .installed }
    app.wait("the recorded version 1") { app.library.store.lastActive(id: Journey.game)?.manifest.packVersion == "1.0.0" }

    // Until the new version is recorded, the recorded one stays.
    try files.setAttributes([.immutable: true], ofItemAtPath: app.record.path)
    app.install("v2")
    app.wait("version 2") { app.version() == "2.0.0" && app.status() == .installed && app.log.contains { $0.contains("not recorded") } }
    guard app.copies.count == 2 else { fail("The recorded version was removed: \(app.copies)") }
    guard app.restart() == "1.0.0." else { fail("The recorded version did not open") }
    app.wait("version 2 again") { app.version() == "2.0.0" && app.status() == .installed }
    try files.setAttributes([.immutable: false], ofItemAtPath: app.record.path)
    app.application.objectWillChange.send()
    app.wait("the recorded version 2") {
        app.library.store.lastActive(id: Journey.game)?.manifest.packVersion == "2.0.0" && app.copies.count == 1
    }

    // The previous version keeps its text prefix during a trial, and a refused return is tried again.
    let other = app.context(Journey.other)!
    app.install("moved")
    app.wait("the trial") { app.status() == .starting && app.version() == "3.1.0" }
    app.install("taking")
    app.wait("the pack that wants the prefix") { app.status(Journey.other) == .updating(version: "2.0.0", hold: nil) }
    guard app.localization.registerModulePresentation(prefix: "referencePack.", resolver: { key, _, _ in key }) else { fail("The prefix was taken") }
    app.wait("the refused return") { app.log.contains { $0.contains("cannot return to 2.0.0") } }
    guard app.version() == "3.1.0", app.status() == app.notStarted("3.1.0"), app.context(Journey.other) === other else {
        fail("The return was given up: \(app.library.rows)")
    }
    app.localization.unregisterModulePresentation(prefix: "referencePack.")
    app.application.objectWillChange.send()
    app.wait("the return to version 2") { app.version() == "2.0.0" && app.status() == app.notStarted("3.1.0") && app.value("gifts") == .integer(0) }
    app.wait("the refused prefix") { app.status(Journey.other) == .refused(TrainerTextToken(key: "host.modules.refused.conflict")) }
    guard app.context(Journey.other) === other, app.localization.string("referencePack.addGold") == "Add More Gold" else {
        fail("Another game took the prefix")
    }

    // An older version that refuses newer settings gives way, and the settings stay as they are.
    let newer = "{\"schemaVersion\":2}"
    try app.writeSettings(newer)
    app.install("v1")
    app.wait("the version that knows the settings") { app.version() == "2.0.0" && app.status() == app.notStarted("1.0.0") }
    guard try String(contentsOf: app.settings, encoding: .utf8) == newer else { fail("Newer settings were changed") }
    try files.removeItem(at: app.settings)

    // The broken item is still in the folder after a restart. The version that worked opens first.
    app.install("broken")
    app.wait("the rollback") { app.version() == "2.0.0" && app.status() == app.notStarted("3.0.0") }
    guard app.restart() == "2.0.0." else { fail("A version that never started replaced the working one") }
    app.wait("the second rollback") { app.version() == "2.0.0" && app.status() == app.notStarted("3.0.0") }

    // A newer App's record is never overwritten, and its copies stay. The game still opens.
    app.quit()
    let future = Data("{\"schemaVersion\":2,\"version\":\"9.0.0-0000000000000000\"}".utf8), copies = app.copies
    try future.write(to: app.record)
    app.open()
    app.install("v1")
    app.wait("a version beside the newer record") { app.version() == "1.0.0" && app.status() == .installed }
    app.settle()
    guard try Data(contentsOf: app.record) == future, Set(app.copies).isSuperset(of: copies) else { fail("A newer record was changed") }
}

@main
struct PackLifecycleJourney {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let app = Journey(packs: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
        switch CommandLine.arguments[1] {
        case "changes": try changes(app, game: CommandLine.arguments[3])
        case "recovery": try recovery(app)
        case let name: fail("unknown journey \(name)")
        }
        app.quit()
        print("pack_\(CommandLine.arguments[1])_journey_ok")
    }
}
