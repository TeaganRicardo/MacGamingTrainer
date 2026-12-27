import AppKit
import Combine
import Foundation
import SwiftUI
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

/// Another process that takes a folder item away while Core copies it, once.
private final class PassingChange: @unchecked Sendable {
    private let lock = NSLock()
    private let game: String, other: URL
    private var done = false
    var happened: Bool { lock.withLock { done } }

    init(_ game: String, _ other: URL) { (self.game, self.other) = (game, other) }

    func read(_ url: URL) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard !done, url.path.contains("/.active/\(game)/.staging-") else { return try Data(contentsOf: url) }
        done = true
        let modules = URL(fileURLWithPath: url.path.components(separatedBy: "/.active/")[0], isDirectory: true)
        try FileManager.default.removeItem(at: modules.appendingPathComponent(game + ".mgtpack"))
        return try Data(contentsOf: other.appendingPathComponent(url.lastPathComponent))
    }
}

/// Pause removal at its final identity read while a second store copy stages an update.
private final class ConcurrentItemChange: @unchecked Sendable {
    let removalReading = DispatchSemaphore(value: 0)
    let releaseRemoval = DispatchSemaphore(value: 0)
    let updateStaged = DispatchSemaphore(value: 0)
    let concurrentOwnerRead = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var armed = false
    private var targetReads = 0

    func arm() { lock.withLock { armed = true } }

    func read(_ url: URL) throws -> Data {
        let folder = url.deletingLastPathComponent().lastPathComponent
        let targetRead = lock.withLock { () -> Int? in
            guard armed else { return nil }
            if folder.hasPrefix(".incoming-") { updateStaged.signal() }
            guard folder == Journey.game + ".mgtpack" else { return nil }
            targetReads += 1
            return targetReads
        }
        if targetRead == 1 {
            removalReading.signal()
            guard releaseRemoval.wait(timeout: .now() + 12) == .success else { fail("The held removal was not released") }
        } else if targetRead != nil {
            concurrentOwnerRead.signal()
        }
        return try Data(contentsOf: url)
    }
}

/// One Core that installs, updates and removes packs while it runs.
@MainActor
private final class Journey {
    nonisolated static let trialSeconds: TimeInterval = 3
    nonisolated static let game = "reference_pack", other = "other_pack"
    let packs: URL
    let defaults = InMemoryDefaults()
    var protectedShortcutNamespaces: Set<String> = []
    var log: [String] = []
    var logged: ((String) -> Void)?
    var readManifest: @Sendable (URL) throws -> Data
    var localization = TrainerLocalizationStore(defaultLanguage: .en)
    var application: TrainerApplicationCoordinator!
    var library: TrainerPackLibrary!

    init(packs: URL, readManifest: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }) {
        self.packs = packs
        self.readManifest = readManifest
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
        localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        localization.language = .en
        application = TrainerApplicationCoordinator(contexts: [], localization: localization)
        library = TrainerPackLibrary(application: application, store: TrainerPackStore(readManifest: readManifest),
                                     defaults: defaults, trialSeconds: Self.trialSeconds,
                                     protectedShortcutNamespaces: protectedShortcutNamespaces) { [weak self] in
            self?.log.append($0)
            self?.logged?($0)
        }
        library.start()
        // Only the selected game starts its Worker without being asked.
        if application.context(id: Self.game) != nil { application.selectedGameID = Self.game }
    }

    func quit(meanwhile: () -> Void = {}) {
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        meanwhile()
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
    func refused(_ reason: String, _ argument: String = "reference_pack.mgtpack") -> TrainerPackLibrary.Status {
        .refused(TrainerTextToken(key: "host.modules.refused." + reason, arguments: [argument]))
    }
    func notStarted(_ version: String) -> TrainerPackLibrary.Status {
        refused("notStarted", version)
    }

    private func row(control id: String) -> GamePackWorkbench.Row {
        context()!.model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Row] in
            if case .rows(let rows) = group { rows } else { [] }
        }.first { $0.id == id }!
    }
    /// The page takes no action during another request, such as the look for a pending restore after a start.
    private func generation(_ control: String) -> UInt64 {
        wait("the idle Worker") { context()!.backendStatus.busy == false }
        return context()!.model.controlGeneration(control)
    }
    func addGold() {
        let model = context()!.model, action = row(control: "addGold")
        model.perform(action, intent: model.actionIntent(action), generation: generation("addGold"))
    }
    func toggleEnabled() { context()!.model.toggle(row(control: "enabled"), generation: generation("enabled")) }
    /// An edit made while a request is under way. The control's generation is the current one.
    func setGoldBehindRequest(_ amount: Double, in game: String) {
        let model = context(game)!.model
        let metric = model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let metrics, _, _) = group { metrics } else { [] }
        }.first { $0.id == "gold" }!
        guard model.unavailableReason(metric) == nil else { fail("The edit is refused: \(model.unavailableReason(metric)!)") }
        model.set(metric, to: amount, generation: model.controlGeneration("gold"))
    }
    func setGold(_ amount: Double) {
        let metric = context()!.model.workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let metrics, _, _) = group { metrics } else { [] }
        }.first { $0.id == "gold" }!
        context()!.model.set(metric, to: amount, generation: generation("gold"))
    }

    /// Names of Core's own copies.
    var copies: [String] {
        let folder = library.store.directory.appendingPathComponent(".active/" + Self.game)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasSuffix(".json") }.sorted()
    }
    var record: URL { library.store.directory.appendingPathComponent(".active/\(Self.game)/active.json") }
    /// Whether anything can be written to the record.
    func lockRecord(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: record.path)
        if !locked { becomeActive() }
    }
    func recorded(_ version: String, onTrial: Bool = false) -> Bool {
        let last = library.store.lastActive(id: Self.game)
        return last?.version.manifest.packVersion == version && last?.onTrial == onTrial
    }
    func becomeActive() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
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

/// Every file below `folder`, by its path there.
private func contents(_ folder: URL) throws -> [String: Data] {
    var found: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
        let file = folder.appendingPathComponent(path)
        let kind = try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
        if kind == .typeRegular { found[path] = try Data(contentsOf: file) }
    }
    return found
}

/// App-originated updates cannot replace an item between removal's identity check and deletion.
private func concurrentInstallAndRemove(_ packs: URL) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pack-items-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let change = ConcurrentItemChange()
    let store = TrainerPackStore(directory: directory, readManifest: change.read)
    try store.install(from: packs.appendingPathComponent("v1"))
    let listed = try store.items().first!
    change.arm()
    let completed = DispatchGroup()
    DispatchQueue.global().async(group: completed) {
        do { try store.remove(listed) } catch { fail("The held removal failed: \(error)") }
    }
    guard change.removalReading.wait(timeout: .now() + 12) == .success else { fail("Removal did not read its listed item") }
    let copy = store
    DispatchQueue.global().async(group: completed) {
        do { try copy.install(from: packs.appendingPathComponent("v2")) } catch { fail("The concurrent update failed: \(error)") }
    }
    guard change.updateStaged.wait(timeout: .now() + 12) == .success else { fail("The update did not stage") }
    let overlapped = change.concurrentOwnerRead.wait(timeout: .now() + 2) == .success
    change.releaseRemoval.signal()
    guard completed.wait(timeout: .now() + 12) == .success else { fail("Player item transactions did not finish") }
    guard !overlapped else { fail("An update read the destination owner during the removal transaction") }
    let installed = try store.items().map { try $0.result.get().manifest.packVersion }
    guard installed == ["2.0.0"] else { fail("Removing the old item did not leave the concurrent update") }
}

/// The first trial schedules a check on the main queue. Give it a turn
/// during the next install, as a target probe can do while opening a page.
@MainActor
private func coldStart(_ packs: URL) throws {
    try concurrentInstallAndRemove(packs)
    let store = TrainerPackStore()
    for name in ["v1", "other"] { try store.install(from: packs.appendingPathComponent(name)) }
    let app = Journey(packs: packs) { url in
        if url.path.contains("/.active/\(Journey.game)/") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return try Data(contentsOf: url)
    }
    func checkBoth(since start: Int) {
        app.wait("two installed games at launch") {
            app.status() == .installed && app.status(Journey.other) == .installed
        }
        let ids = [Journey.game, Journey.other]
        let log = app.log[start...]
        guard app.application.contexts.map(\.id).sorted() == ids.sorted(),
              log.filter({ $0.contains("opened:") }).count == ids.count,
              !log.contains(where: { $0.contains("not opened") || $0.contains("refused") }) else {
            fail("Reentered the same installation: \(log)")
        }
        for id in ids {
            app.application.selectedGameID = id
            app.wait("a working \(id) page") { app.context(id)?.model.state != nil }
            guard store.lastActive(id: id)?.onTrial == false else { fail("Unsettled trial for \(id)") }
        }
    }
    checkBoth(since: 0)
    // Resume a first pack still on trial while opening the other recorded copy.
    let start = app.log.count
    guard let other = store.lastActive(id: Journey.other) else { fail("Missing installed pack") }
    try store.recordTrial(other.version, previous: nil)
    _ = app.restart()
    checkBoth(since: start)
    // A folder that cannot be read is not an empty one: every game and its copies stay, also at launch.
    var seen = app.log.count
    func unlisted() -> Bool { app.log[seen...].contains { $0.contains("folder not listed") } }
    func allow(_ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: store.directory.path)
    }
    let games = app.application.contexts.map { ObjectIdentifier($0) }
    // The names can be read, but not what they stand for.
    try allow(0o600)
    app.install("damaged")
    app.wait("the items that cannot be read") { unlisted() }
    try allow(0o755)
    guard app.application.contexts.map({ ObjectIdentifier($0) }) == games, app.copies.count == 1 else { fail("Unreadable items removed a game") }
    // Nor does a removal that was waiting go on from what the folder held before.
    let item = store.directory.appendingPathComponent("reference_pack.mgtpack")
    let note = app.context()!.toolWindows.open(id: "note", title: "Note", localization: app.localization, theme: .standard) {
        TrainerToolWindowContent { Text("note") }
    }
    try FileManager.default.removeItem(at: item)
    app.wait("the removal that waits") { app.status() == .removing(hold: .toolWindow) }
    seen = app.log.count
    try allow(0o300)
    app.install("damaged")
    app.wait("the folder that cannot be listed") { unlisted() }
    app.library.remove(app.row(Journey.other)!)
    guard app.library.notice?.key == "host.modules.removeFailed",
          FileManager.default.fileExists(atPath: store.directory.appendingPathComponent("other_pack.mgtpack").path) else {
        fail("The player removed an item that could not be looked at")
    }
    note.close()
    app.settle(0.5)
    guard app.application.contexts.map({ ObjectIdentifier($0) }) == games, app.copies.count == 1 else { fail("An unreadable folder removed a game") }
    try FileManager.default.copyItem(at: packs.appendingPathComponent("v1"), to: item)
    seen = app.log.count
    _ = app.restart()
    guard unlisted(), app.copies.count == 1 else { fail("An unreadable folder removed a copy at launch") }
    try allow(0o755)
    app.becomeActive()
    checkBoth(since: seen)
    // A downloaded module is still packed, whether the player drops it or saves it in the folder.
    let zip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ZIP")
    try Data("PK".utf8).write(to: zip)
    app.library.install([zip])
    app.wait("the dropped ZIP") { app.library.notice == TrainerTextToken(key: "host.modules.refused.archive", arguments: [zip.lastPathComponent]) }
    let saved = store.directory.appendingPathComponent("saved.zip")
    try FileManager.default.moveItem(at: zip, to: saved)
    app.wait("the ZIP in the folder") { app.status("saved.zip") == app.refused("archive", "saved.zip") }
    // Something else takes its name in the moment that the player removes it.
    try FileManager.default.removeItem(at: saved)
    try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
    app.library.remove(app.row("saved.zip")!)
    app.wait("the folder that took the ZIP's name") {
        app.library.notice?.key == "host.modules.removeFailed" && app.status("saved.zip") == app.refused("damaged", "saved.zip")
    }
    guard FileManager.default.fileExists(atPath: saved.path) else { fail("The removal took something else") }
    // A later drop has the last word, whichever of the two ends first.
    try FileManager.default.removeItem(at: saved)
    try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
    try Data("PK".utf8).write(to: zip)
    app.library.remove(app.row("saved.zip")!)
    app.library.install([zip])
    app.wait("the later drop") { app.library.notice?.key == "host.modules.refused.archive" }
    app.settle(0.5)
    guard app.library.notice?.key == "host.modules.refused.archive", FileManager.default.fileExists(atPath: saved.path) else {
        fail("An earlier removal replaced the notice of a later drop")
    }
    app.library.remove(app.row("saved.zip")!)
    app.wait("the removed item") { app.row("saved.zip") == nil && !FileManager.default.fileExists(atPath: saved.path) }
    // The player removes version 1 in the moment that version 2 takes its place.
    try FileManager.default.removeItem(at: item)
    try FileManager.default.copyItem(at: packs.appendingPathComponent("v2"), to: item)
    app.remove()
    app.wait("the refused removal") { app.library.notice?.key == "host.modules.removeFailed" }
    app.wait("the version that took its place") { app.version() == "2.0.0" && app.status() == .installed }
    guard FileManager.default.fileExists(atPath: item.path) else { fail("The removal took another version") }
    // Another game's pack has the name of this game's now. Removing this game leaves it alone.
    let kept = app.context()!.toolWindows.open(id: "note", title: "Note", localization: app.localization, theme: .standard) {
        TrainerToolWindowContent { Text("note") }
    }
    try FileManager.default.removeItem(at: item)
    try FileManager.default.moveItem(at: store.directory.appendingPathComponent("other_pack.mgtpack"), to: item)
    app.wait("the game without its pack") {
        app.status() == .removing(hold: .toolWindow) && app.status(Journey.other) == .installed
    }
    app.remove()
    app.settle(0.5)
    guard FileManager.default.fileExists(atPath: item.path) else { fail("Removing one game deleted another one's pack") }
    kept.close()
    app.wait("only the other game") { app.application.contexts.map(\.id) == [Journey.other] && app.status(Journey.other) == .installed }
    app.quit()
}

/// Every reason to wait, one after another, and only for the game's own page.
/// Everything that depends on whether the game runs is here: both halves see its process.
@MainActor
private func changes(_ app: Journey, game: String) throws {
    // One drop with a damaged pack: the good ones are installed, and the player still learns about the other.
    app.install("damaged", "v1", "other")
    app.wait("two installed games") { app.status() == .installed && app.status(Journey.other) == .installed }
    guard app.library.notice?.key == "host.modules.refused.damaged" else { fail("The drop hid its refusal") }
    app.application.selectedGameID = Journey.other
    app.wait("the other game's Worker") { app.context(Journey.other)?.model.state != nil }
    let other = app.context(Journey.other)!, otherLifecycle = other.session.lifecycleID
    app.application.selectedGameID = Journey.game
    app.wait("version 1") { app.value("gifts") == .integer(0) }

    // The other game's tool window keeps its editor until the end.
    let otherWindow = other.toolWindows.open(id: "note", title: "Note", localization: app.localization, theme: .standard) {
        TrainerToolWindowContent { Text("note") }
    }
    edit(in: otherWindow)

    // The ordinary verified pack path also owns development replacements:
    // the version is identical, the executable/fingerprint and actual receipt
    // identify the candidate. A broken offer must return to that same content.
    let original = app.context()!
    func fingerprint() -> String? { app.library.store.lastActive(id: Journey.game)?.version.fingerprint }
    guard let originalFingerprint = fingerprint() else { fail("No working development baseline") }
    let originalSettings = try? Data(contentsOf: app.settings)
    app.toggleEnabled()
    app.wait("the running same-version development owner") { original.model.connected }
    app.install("dev-same")
    app.wait("the same-version update waits for the connected owner") {
        app.status() == .updating(version: "1.0.0", hold: .connected)
    }
    guard app.context() === original, fingerprint() == originalFingerprint else {
        fail("A same-version update bypassed the connected owner")
    }
    app.toggleEnabled()
    app.wait("verified same-version development content") {
        app.version() == "1.0.0" && app.status() == .installed && app.context() !== original &&
            app.recorded("1.0.0") && fingerprint() != originalFingerprint && app.value("gifts") == .integer(0)
    }
    guard let developmentFingerprint = fingerprint() else { fail("No accepted development content") }
    app.addGold()
    app.wait("the actual replacement Worker receipt") { app.value("gifts") == .integer(2) }
    app.install("dev-broken")
    app.wait("broken same-version candidate returned to the accepted content") {
        app.version() == "1.0.0" && app.status() == app.notStarted("1.0.0") &&
            app.recorded("1.0.0") && fingerprint() == developmentFingerprint && app.value("gifts") == .integer(0)
    }
    app.addGold()
    app.wait("the actual rollback Worker receipt") { app.value("gifts") == .integer(2) }
    app.install("v1")
    app.wait("restore the original working fixture before the normal lifecycle checks") {
        app.version() == "1.0.0" && app.status() == .installed && app.recorded("1.0.0") &&
            fingerprint() == originalFingerprint && app.value("gifts") == .integer(0) && app.copies.count == 1
    }
    guard (try? Data(contentsOf: app.settings)) == originalSettings else {
        fail("A same-version development replacement changed the settings format")
    }
    guard app.context(Journey.other) === other, other.session.lifecycleID == otherLifecycle,
          otherWindow.isVisible else { fail("Development replacement disturbed the other game or its tool window") }
    let first = app.context()!

    // An update for a newer App is refused. The version in use and its files stay as they are.
    let installed = app.library.store.directory.appendingPathComponent("reference_pack.mgtpack"), files = try contents(installed)
    app.install("incompatible")
    app.wait("the incompatible update") { app.library.notice?.key == "host.modules.refused.incompatible" }
    guard app.context() === first, app.status() == .installed, app.version() == "1.0.0", try contents(installed) == files else {
        fail("An incompatible pack changed the installed one")
    }

    // The player edits a save. Version 1's Worker holds the draft.
    let save = BackendDataLayout.home.appendingPathComponent("ReferencePack/Saves/Slot1.sav")
    func saved(_ gold: Int) throws -> Bool { try String(contentsOf: save, encoding: .utf8) == "name=Hero\ngold=\(gold)\n" }
    func openSave(in context: TrainerGameContext<TrainerPackGame>) -> (TrainerSaveEditorModel, NSWindow) {
        let editor = context.model.makeSaveEditorModel()
        let window = context.toolWindows.open(id: "save-editor", title: "Save Editor", localization: app.localization, theme: .standard) {
            editor.windowContent()
        }
        app.wait("the save in its editor") { !editor.busy && !editor.queryLoading && editor.rows.map(\.id) == ["gold"] }
        return (editor, window)
    }
    try FileManager.default.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("name=Hero\ngold=100\n".utf8).write(to: save)
    let (editor, editorWindow) = openSave(in: first)
    _ = editor.commitText(editor.rows[0], text: "250", workspace: editor.workspaceID)
    app.wait("the draft") { editor.review.count == 1 && editor.canApply && !editor.queryLoading }
    let workspace = editor.workspaceID, preview = editor.review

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
    guard app.library.notice == nil else { fail("A new drop kept the refusal of the last one") }
    app.toggleEnabled()
    app.wait("the open tool window") { held(by: .toolWindow) }
    app.addGold()
    app.wait("version 1 still acts") { app.value("gifts") == .integer(1) }
    guard app.context() === first, app.localization.string("referencePack.addGold") == "Add Gold" else { fail("The held version changed") }
    // The draft and its preview outlive a look at the other game. Version 1 writes them, and only then the update goes on.
    app.application.selectedGameID = Journey.other
    app.settle(0.5)
    guard held(by: .toolWindow) else { fail("The update did not wait for a game that is not selected") }
    app.application.selectedGameID = Journey.game
    guard app.context() === first, editor.workspaceID == workspace, editor.review == preview, editor.canApply, try saved(100) else {
        fail("The draft changed while the update waited")
    }
    let window = first.toolWindows.open(id: "draft", title: "Draft", localization: app.localization, theme: .standard) {
        TrainerToolWindowContent { Text("draft") }
    }
    editor.apply(baseline: editor.baselineGeneration)
    app.wait("version 1's receipt") { editor.receipt != nil && !editor.busy && !editor.queryLoading }
    let backup = editor.receipt!.previousSnapshotId
    guard backup != nil, app.context() === first, held(by: .toolWindow), try saved(250) else { fail("Version 1 did not write its draft") }
    editorWindow.close()
    app.wait("the closed editor") { !first.backendStatus.busy }
    // Nothing else is published when the player closes a quiet window.
    app.settle()
    window.close()
    app.wait("the edited page") { held(by: .editing) }
    app.setGold(14)
    app.wait("the running request") { held(by: .busy) }
    app.wait("the edited page again") { held(by: .editing) && app.value("gold") == .integer(14) }

    // The Worker is lost during a save write. The game keeps its version until the player has cleared that warning.
    app.wait("the idle Worker before the write") { !first.backendStatus.busy }
    first.saveManager.backup()
    first.session.restart()
    page.makeFirstResponder(nil)
    app.wait("the unconfirmed write") { held(by: .saveUnconfirmed) && first.session.isRunning && !first.backendStatus.busy }
    // Outlast the last look for the end of the edit, so that only the player's click lets the update go on.
    app.settle(1.1)
    guard app.context() === first, held(by: .saveUnconfirmed), first.saveManager.unconfirmedWrites.count == 1 else {
        fail("The update took an unconfirmed write with it")
    }
    first.saveManager.acknowledgeUnconfirmedWrite(id: first.saveManager.unconfirmedWrites[0].id)

    // Screen, texts and Worker change together, and only for this game.
    app.wait("version 2") { app.version() == "2.0.0" && app.status() == .installed && app.value("gifts") == .integer(0) }
    let second = app.context()!
    guard second !== first, app.localization.string("referencePack.addGold") == "Add More Gold" else { fail("Version 2 kept old texts") }
    app.addGold()
    app.wait("version 2's Worker") { app.value("gifts") == .integer(2) }
    let (reopened, reopenedWindow) = openSave(in: second)
    guard reopened.rows[0].value == .int(250), reopened.review.count == 0 else { fail("Version 2 opened another save: \(reopened.rows)") }
    reopenedWindow.close()
    var preset: Bool?
    second.model.saveProfile("Kept") { preset = $0 }
    app.wait("the saved preset") { preset == true && !second.backendStatus.busy }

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
        app.becomeActive()
    }
    guard app.context(Journey.other) === other, other.session.lifecycleID == otherLifecycle else { fail("Another game was touched") }
    other.toolWindows.closeAll()

    // Core records a version before it opens. If that fails, the recorded version
    // stays: a game would otherwise hold code that a restarted App does not open.
    try app.lockRecord(true)
    app.install("resident")
    app.wait("the version that cannot be recorded") { app.status() == app.refused("notSaved") }
    guard app.context() === second, app.version() == "2.0.0", app.recorded("2.0.0") else { fail("An unrecorded version opened") }
    var process = try start()
    defer { process.terminate() }
    guard app.restart() == "2.0.0." else { fail("Another version opened than the one the game met") }
    app.wait("the running game after a restart") { app.status() == .updating(version: "4.0.0", hold: .gameRunning) }
    try app.lockRecord(false)
    app.wait("the game holds the update") { app.status() == .updating(version: "4.0.0", hold: .gameRunning) }
    // Removing the pack first is no way around that.
    app.remove()
    app.wait("the held removal") { app.status() == .removing(hold: .gameRunning) && app.version() == "2.0.0" }
    app.install("resident")
    app.wait("the update after the removal") { app.status() == .updating(version: "4.0.0", hold: .gameRunning) }
    exit(process)

    // The new version starts, but Core cannot record that. A restart still opens
    // that version, because the game may hold its code by now.
    app.logged = { if $0.contains("to 4.0.0") { try? app.lockRecord(true) } }
    app.wait("the update after the game exits") { app.version() == "4.0.0" && app.status() == .installed && app.value("gold") != nil }
    app.logged = nil
    app.wait("the failed record") { app.log.contains { $0.contains("still recorded as on trial") } }
    process = try start()
    guard app.recorded("4.0.0", onTrial: true), app.copies.count == 2, app.restart() == "4.0.0." else {
        fail("The record does not name the version in use")
    }
    app.wait("the resumed trial") { app.version() == "4.0.0" && app.status() == .installed && app.value("gold") != nil }
    try app.lockRecord(false)
    app.wait("the finished trial") { app.recorded("4.0.0") && app.copies.count == 1 }

    // A request with an unknown outcome locks the game process, and no new version lifts that.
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
    app.wait("the idle Worker before the removal") { !app.context()!.backendStatus.busy }
    func kept() throws -> [[String: Data]] {
        try ["profiles", "saves"].map { try contents(app.settings.deletingLastPathComponent().appendingPathComponent($0)) }
    }
    let before = try kept()
    app.remove()
    app.wait("the removal") { app.application.contexts.map(\.id) == [Journey.other] }
    guard FileManager.default.fileExists(atPath: app.settings.path), app.copies.isEmpty else { fail("The removal took the wrong files") }
    guard try kept() == before else { fail("The removal changed presets or backups") }
    app.install("v1")
    app.wait("the reinstalled pack") { app.version() == "1.0.0" && app.status() == .installed && app.recorded("1.0.0") }
    let reinstalled = app.context()!
    reinstalled.model.listProfiles()
    reinstalled.saveManager.refresh()
    app.wait("the kept preset and backup") {
        reinstalled.model.management.profiles.map(\.name) == ["Kept"] && reinstalled.saveManager.snapshots.contains { $0.id == backup }
    }

    // After a restart during a trial, a version that does not start still keeps
    // the game: Core no longer knows whether its code was loaded before.
    app.logged = { if $0.contains("to 3.2.0") { try? app.lockRecord(true) } }
    app.install("broken_resident")
    app.wait("the return that cannot be recorded") { app.log.contains { $0.contains("cannot return to 1.0.0") } }
    app.logged = nil
    process = try start()
    guard app.version() == "3.2.0", app.restart() == "3.2.0." else { fail("A version opened that is not in the record") }
    app.wait("the resumed trial that fails") { app.status() == app.notStarted("3.2.0") }
    try app.lockRecord(false)
    app.settle()
    guard app.version() == "3.2.0", app.recorded("3.2.0", onTrial: true) else { fail("The game's code was replaced while it runs") }
    // Nor does a second version with the same in-game code that does not start either.
    app.install("broken_again")
    app.wait("the second trial that fails") { app.version() == "3.3.0" && app.status() == app.notStarted("3.3.0") }
    app.settle()
    app.becomeActive()
    app.settle(0.7)
    guard app.version() == "3.3.0", app.recorded("3.3.0", onTrial: true),
          app.library.store.lastActive(id: Journey.game)?.previous?.manifest.packVersion == "1.0.0" else {
        fail("A second trial forgot which code the game may hold")
    }
    exit(process)
    app.wait("the previous version") { app.version() == "1.0.0" && app.recorded("1.0.0") && app.copies.count == 1 }

    // Reinstalled, an older version has nothing to give way to. It refuses the settings of version 2, which reads them again later.
    app.install("v2")
    app.wait("version 2 again") { app.version() == "2.0.0" && app.status() == .installed && app.value("gifts") == .integer(0) }
    app.addGold()
    app.wait("version 2's own settings") { app.value("gifts") == .integer(2) }
    let newer = try Data(contentsOf: app.settings)
    app.remove()
    app.wait("the removal of version 2") { app.application.contexts.map(\.id) == [Journey.other] }
    app.install("v1")
    app.wait("the older version that does not start") { app.version() == "1.0.0" && app.status() == app.notStarted("1.0.0") }
    guard try Data(contentsOf: app.settings) == newer else { fail("An older version changed newer settings") }
    app.install("v2")
    app.wait("version 2 with its settings") { app.version() == "2.0.0" && app.recorded("2.0.0") && app.value("gifts") == .integer(2) && app.copies.count == 1 }

    // A newer App's record and copies stay, whatever happens to the item. That App may have left its code in the game.
    let future = Data("{\"schemaVersion\":2,\"version\":\"9.0.0-0000000000000000\"}".utf8), copies = app.copies
    try future.write(to: app.record)
    func untouched() throws -> Bool { try Data(contentsOf: app.record) == future && app.copies == copies }
    app.remove()
    app.wait("the removal beside a newer record") { app.context() == nil }
    guard try untouched() else { fail("Removing the pack took a newer record") }
    app.install("v2")
    app.wait("the refused pack") { app.status("reference_pack.mgtpack") == app.refused("incompatible") }
    _ = app.restart()
    app.wait("the refused pack after a restart") { app.status("reference_pack.mgtpack") == app.refused("incompatible") }
    guard try untouched(), app.context() == nil, app.status(Journey.other) != nil else { fail("A newer record was changed") }
}

/// Versions that do not start, and copies and records that cannot be written.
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

    // The existing released layout has real custom bindings. A trial may
    // display those in memory but cannot rewrite their storage or retire keys.
    let prefix = Journey.game + ".shortcut.", versionKey = prefix + "layoutVersion"
    let original = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")
    let otherBinding = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
    let attempted = HotkeyChord(keyCode: 6, modifiers: 0, keyLabel: "Z")
    app.defaults.set(1, forKey: versionKey)
    app.defaults.set(original.payload, forKey: prefix + "enabled")
    app.defaults.set(otherBinding.payload, forKey: prefix + "addGold")
    app.defaults.set(attempted.payload, forKey: prefix + "retiredBinding")
    let keys = [versionKey, prefix + "enabled", prefix + "addGold", prefix + "retiredBinding"]
    func prefs() -> NSDictionary {
        NSDictionary(dictionary: Dictionary(uniqueKeysWithValues: keys.compactMap { key in
            app.defaults.object(forKey: key).map { (key, $0) }
        }))
    }
    let releasedPreferences = prefs()
    func unchanged(_ milestone: String) {
        guard prefs() == releasedPreferences else { fail("A refused shortcut trial rewrote v1 preferences: " + milestone) }
    }
    func verifyWorkingShortcuts() {
        guard let model = app.context()?.model,
              model.shortcuts.store.canEdit,
              model.shortcuts.store.chord(.init(rawValue: "enabled")) == original,
              model.shortcuts.store.chord(.init(rawValue: "addGold")) == otherBinding else {
            fail("The working pack lost its v1 custom bindings")
        }
    }

    // A first version that never starts is not installed, also after a restart, and gives way to one that does.
    app.install("broken_shortcuts")
    app.wait("readonly trial with layout two") { app.status() == .starting && app.recorded("3.0.0", onTrial: true) }
    guard let trial = app.context()?.model, !trial.shortcuts.store.canEdit,
          trial.shortcuts.store.chord(.init(rawValue: "enabled")) == original,
          trial.setShortcut("enabled", chord: attempted) == .rejected(messageKey: "host.hotkeys.layoutUnavailable") else {
        fail("The unproved pack was allowed to edit shortcut storage")
    }
    unchanged("initial construction")
    app.wait("the broken first version") { app.status() == app.notStarted("3.0.0") }
    unchanged("failed first trial")
    guard app.recorded("3.0.0", onTrial: true) else { fail("A version that never started was recorded as working") }
    // An item that changes only while Core copies it is tried again once it is back.
    let passing = PassingChange(Journey.other, app.pack("taking"))
    app.readManifest = { try passing.read($0) }
    _ = app.restart()
    app.wait("the broken first version again") { app.status() == app.notStarted("3.0.0") }
    unchanged("reopened failed trial")
    guard app.recorded("3.0.0", onTrial: true) else { fail("A version that never started was recorded as working") }
    app.install("v1", "other")
    app.wait("version 1") { app.version() == "1.0.0" && app.recorded("1.0.0") }
    unchanged("accepted v1")
    verifyWorkingShortcuts()
    app.wait("the failed copy") { passing.happened && app.log.contains { $0.contains("other_pack.mgtpack refused") } }
    app.settle(0.7)
    guard app.context(Journey.other) == nil, app.row(Journey.other) == nil else { fail("A pack opened without its item") }
    app.install("other")
    app.wait("the restored item") { app.status(Journey.other) == .installed }
    app.readManifest = { try Data(contentsOf: $0) }

    // Until the new version can be recorded, the version in use stays.
    let first = app.context()!
    try app.lockRecord(true)
    app.install("v2")
    app.wait("the version that cannot be recorded") { app.status() == app.refused("notSaved") }
    guard app.context() === first, app.recorded("1.0.0") else { fail("An unrecorded version opened") }
    guard app.restart() == "1.0.0." else { fail("The recorded version did not open") }
    app.wait("the refused record again") { app.status() == app.refused("notSaved") }
    try app.lockRecord(false)
    app.wait("version 2") { app.version() == "2.0.0" && app.status() == .installed && app.recorded("2.0.0") && app.copies.count == 1 }
    unchanged("accepted v2 with layout one")
    verifyWorkingShortcuts()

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
    app.addGold()
    app.wait("version 2's own settings") { app.value("gifts") == .integer(2) }
    let newer = try String(contentsOf: app.settings, encoding: .utf8)
    guard newer.contains("\"schemaVersion\":2") else { fail("Version 2 wrote other settings: \(newer)") }
    app.install("v1")
    app.wait("the version that knows the settings") { app.version() == "2.0.0" && app.status() == app.notStarted("1.0.0") }
    guard try String(contentsOf: app.settings, encoding: .utf8) == newer else { fail("Newer settings were changed") }
    app.wait("the settings read again") { app.value("gifts") == .integer(2) }

    // The broken item is still in the folder after a restart. The version that worked opens first.
    app.install("broken_shortcuts")
    app.wait("the rollback") { app.version() == "2.0.0" && app.status() == app.notStarted("3.0.0") }
    unchanged("rollback to layout one")
    verifyWorkingShortcuts()
    guard app.restart() == "2.0.0." else { fail("A version that never started replaced the working one") }
    app.wait("the second rollback") { app.version() == "2.0.0" && app.status() == app.notStarted("3.0.0") }
    unchanged("second rollback")
    verifyWorkingShortcuts()

    // Even a real successful greeting is not authority until Core records
    // the acceptance. Hold the actual record immutable through the greeting.
    var keptTrial = false
    app.logged = { line in
        guard !keptTrial, line.contains("Game pack " + Journey.game + " updated from") else { return }
        keptTrial = true
        try! app.lockRecord(true)
    }
    app.install("good_shortcuts")
    app.wait("greeted layout two but not recorded") {
        keptTrial && app.recorded("5.0.0", onTrial: true) &&
        app.context()?.backendStatus.backendProtocolVersion != nil
    }
    unchanged("greeted, record still on trial")
    guard app.context()?.model.shortcuts.store.canEdit == false else { fail("Greeting bypassed durable acceptance") }
    app.logged = nil
    try app.lockRecord(false)
    app.wait("accepted shortcut layout two") { app.status() == .installed && app.recorded("5.0.0") }
    guard app.defaults.integer(forKey: versionKey) == 2,
          app.defaults.object(forKey: prefix + "retiredBinding") == nil else {
        fail("Accepted pack did not persist its layout migration")
    }
    verifyWorkingShortcuts()

    // A trusted product migration can withhold an entire namespace (including
    // reads) independently of the trial gate. Even a successful new greeting
    // and the durable acceptance must not open that protected storage.
    app.protectedShortcutNamespaces = [Journey.game]
    app.defaults.set(1, forKey: versionKey)
    app.defaults.set(attempted.payload, forKey: prefix + "retiredBinding")
    let protectedPreferences = prefs()
    func verifyProtected(_ milestone: String) {
        guard let model = app.context()?.model, !model.shortcuts.store.canEdit,
              model.shortcuts.store.chord(.init(rawValue: "enabled")) != original,
              model.shortcuts.store.chord(.init(rawValue: "addGold")) != otherBinding,
              model.setShortcut("enabled", chord: attempted) == .rejected(messageKey: "host.hotkeys.layoutUnavailable"),
              prefs() == protectedPreferences else {
            fail("A protected shortcut namespace was opened: " + milestone)
        }
    }
    _ = app.restart()
    app.wait("the protected accepted version") { app.status() == .installed && app.recorded("5.0.0") }
    verifyProtected("reopened active record")
    // The newer-format settings were deliberately retained by the preceding
    // rollback proof; v2 can greet without discarding those settings.
    app.install("v2")
    app.wait("the protected trial has been accepted") { app.status() == .installed && app.recorded("2.0.0") }
    verifyProtected("durable acceptance")
}

/// A pack whose Worker starts its game. Nothing here depends on the game of the other journeys.
@MainActor
private func launch(_ app: Journey, game: String) throws {
    app.install("launching")
    app.wait("the installed game") { app.status(Journey.other) == .installed }
    app.application.selectedGameID = Journey.other
    let context = app.context(Journey.other)!, model = context.model
    var card: TrainerConnectionStatusCard { context.connectionStatusCard(onLaunch: model.launchActionFromHost) }
    func starts() -> BackendValue? { model.state?.controls["gifts"]?.value }
    func idle(_ message: String, _ title: String, enabled: Bool = true) {
        app.wait(message) { !context.backendStatus.busy && card.primaryActionTitleKey == title && card.primaryActionEnabled == enabled }
    }
    /// macOS announces only applications, and this game is a bare process. So Core has to look.
    func running() -> Bool { app.application.targetIsRunning(Journey.other) }
    func end() { kill(pid_t(context.services.targetObservation.processIdentifier!), SIGKILL) }
    /// The Worker lists every command it runs, and starts no game while `late` exists.
    let data = BackendDataLayout.directory(gameID: Journey.other), late = data.appendingPathComponent("late")
    func commands() -> [String] {
        ((try? String(contentsOf: data.appendingPathComponent("commands.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    app.wait("the first report") { starts() == .integer(0) }
    idle("the launch button", "host.launchGame")

    // Work on the stopped game's files waits for its end. Core looks for the game itself before it sends anything.
    let work = model.workbench.management!.maintenance[0], quitFirst = "host.workbench.quitFirst"
    guard model.unavailableReason(work) == nil else { fail("The stopped game cannot be worked on") }
    let beforeGame = model.controlGeneration(work.id)
    model.ask(work, generation: beforeGame)
    guard let unseenQuestion = model.management.confirming else { fail("Missing stopped-game question") }
    let unseen = Process()
    unseen.executableURL = URL(fileURLWithPath: game).deletingLastPathComponent().appendingPathComponent("mgt-launched")
    unseen.standardOutput = FileHandle.nullDevice
    unseen.standardError = FileHandle.nullDevice
    try unseen.run()
    guard !context.services.targetObservation.isRunning else { fail("The bare process was announced") }
    model.answerMaintenance(unseenQuestion.id, approved: true)
    guard context.services.targetObservation.isRunning, model.unavailableReason(work)?.key == quitFirst else { fail("The running game was not found") }
    unseen.terminate()
    unseen.waitUntilExit()
    app.wait("the end of the unseen game") { !running() }
    idle("the launch button after the unseen game", "host.launchGame")
    app.wait("the stopped game's work") { model.unavailableReason(work) == nil }

    model.ask(work, generation: beforeGame)
    model.answerMaintenance(unseenQuestion.id, approved: true)
    guard model.management.confirming == nil, model.controlGeneration(work.id) != beforeGame,
          !commands().contains("forget_skills") else { fail("An offline menu outlived a game process") }

    // A second click before the game appears starts nothing.
    model.ask(work, generation: model.controlGeneration(work.id))
    guard let beforeLaunch = model.management.confirming else { fail("The work on the stopped game does not ask") }
    let click = model.launchActionFromHost!
    click()
    click()
    guard context.services.launch.isPending, !card.primaryActionEnabled else { fail("A launch under way can be repeated") }
    guard model.unavailableReason(work)?.key == quitFirst else { fail("The game's files can change during its launch") }
    model.answerMaintenance(beforeLaunch.id, approved: true)
    app.wait("the running game") { running() && !context.services.launch.isPending }
    guard model.management.confirming == nil, model.unavailableReason(work)?.key == quitFirst,
          !commands().contains("forget_skills") else { fail("The running game's files can change: \(commands())") }
    if !model.connected { idle("the connect button", "host.connectGame"); card.performPrimaryAction() }
    app.wait("the connected game") { model.connected && starts() == .integer(1) }
    idle("the disconnect button", "host.disconnectGame")
    // An offline request may already have left Core when the game starts.
    // Bypass the menu: the Worker itself must recheck before changing the file.
    var denied: BackendFailure?
    context.session.send(commandName: "forget_skills", connected: false, operation: "late maintenance",
                         reply: { denied = $0.failure })
    app.wait("the Worker's stopped-game check") { denied != nil && !context.backendStatus.busy }
    guard denied?.code == "game_running", denied?.presentation == "host.backend.error.gameRunning",
          denied?.presentationArguments == [context.services.descriptor.displayName],
          commands().filter({ $0 == "forget_skills" }).count == 1 else {
        fail("A late request was not refused by the Worker: \(String(describing: denied))")
    }
    let reports = commands().filter { $0 == "status" }.count
    model.refresh()
    app.wait("a fresh skill report after refusal") {
        commands().filter { $0 == "status" }.count > reports && !context.backendStatus.busy
    }
    idle("the confirmed skills", "host.disconnectGame")
    guard model.state?.choices("skill").first(where: { $0.id == "strike" })?.enabled == false else {
        fail("A rejected maintenance request erased a learned skill")
    }
    click()
    app.settle(0.5)
    guard starts() == .integer(1) else { fail("A running game was started again") }

    // The player copies an update of another game into the folder themselves. It does not wait for the
    // connected game, and takes neither its connection nor its Worker. No other file changes.
    let modules = app.library.store.directory
    func otherFiles() throws -> [[String: Data]] {
        try [contents(modules.appendingPathComponent("other_pack.mgtpack")), contents(modules.appendingPathComponent(".active/" + Journey.other)),
             ["App": Data(contentsOf: Bundle.main.executableURL!)]]
    }
    func actions() -> [String] { commands().filter { $0 != "status" } }
    app.install("v1")
    app.wait("the pack beside a connected game") { app.status() == .installed && app.version() == "1.0.0" }
    let untouched = try otherFiles(), sent = actions(), lifecycle = context.session.lifecycleID
    try FileManager.default.copyItem(at: app.pack("v2"), to: modules.appendingPathComponent("copied.mgtpack"))
    app.wait("the update beside a connected game") { app.version() == "2.0.0" && app.status() == .installed && app.value("gifts") == .integer(0) }
    guard app.context(Journey.other) === context, context.session.lifecycleID == lifecycle, model.connected, running(),
          actions() == sent, try otherFiles() == untouched else { fail("The update touched the connected game: \(actions())") }
    // It stays: its removal would wait for the game that another journey starts.

    // After an unknown outcome the button says why it cannot work. A new game process works again.
    context.session.requireTargetRestart()
    guard case .unavailable(let title, let reason)? = model.primaryConnectionAction, title.key == "host.disconnectGame",
          reason.key == "host.backend.admission.targetRestartRequired", !card.primaryActionEnabled else {
        fail("The button does not say why: \(String(describing: model.primaryConnectionAction))")
    }
    end()
    app.wait("the ended game") { !running() && !model.connected && starts() == .integer(1) }
    idle("the launch button again", "host.launchGame")
    card.performPrimaryAction()
    app.wait("the second game") { running() && starts() == .integer(2) }

    // This pack manages saves without a Save Editor, so its backups open in none.
    let catalog = context.resolvedManagementCatalog(localization: app.localization)
    guard catalog?.saveManagement != nil, catalog?.saveEditor == nil, context.backupEditor(localization: app.localization) == nil else {
        fail("An editor was offered that the pack does not declare")
    }

    // The outcome can also be lost before the page has a connection or a report. The game's
    // exit still brings the settings back, with one read and nothing sent again.
    app.wait("the idle Worker") { !context.backendStatus.busy }
    context.session.requireTargetRestart()
    model.applyBackendPayload(["workbench": "lost"])
    guard model.state == nil, !model.connected else { fail("An unreadable report was accepted") }
    let before = commands().count
    end()
    app.wait("the settings after the locked game") { !running() && starts() == .integer(2) }
    app.settle(0.7)
    guard Array(commands()[before...]) == ["status"] else { fail("Wrong requests after the exit: \(commands()[before...])") }

    // Steam answers before the game appears. Until then another version would not know
    // about the launch, so none takes over, and the game is started once.
    try Data().write(to: late)
    idle("the launch button after the locked game", "host.launchGame")
    card.performPrimaryAction()
    let gate = context.services.launch
    app.wait("the accepted launch") { gate.isPending && !gate.isSending && starts() == .integer(3) }
    func connects() -> Int { commands().filter { $0 == "connect" }.count }
    let connected = connects()
    app.install("relaunching")
    app.wait("the update behind the launch") { app.status(Journey.other) == .updating(version: "2.0.0", hold: .busy) }
    var refusal: TrainerGameChangeRefusal?
    app.application.removeGame(id: Journey.other) { refusal = $0 }
    model.launchActionFromHost!()
    app.settle(0.7)
    guard refusal == .busy, app.context(Journey.other) === context, gate.isPending, !card.primaryActionEnabled, starts() == .integer(3) else {
        fail("A change got around the launch: \(String(describing: refusal))")
    }
    guard context.canTerminate else { fail("A launch keeps the App from quitting") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: game).deletingLastPathComponent().appendingPathComponent("mgt-launched")
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { process.terminate() }
    app.wait("the late game") { running() }
    app.wait("the update after the game appeared") { app.version(Journey.other) == "2.0.0" && app.status(Journey.other) == .installed }
    let next = app.context(Journey.other)!
    app.wait("the next version's report") { next.model.state != nil && !next.backendStatus.busy }
    guard next !== context, next.connectionStatusCard(onLaunch: next.model.launchActionFromHost).primaryActionTitleKey == "host.connectGame",
          commands().filter({ $0 == "launch_game" }).count == 3 else { fail("The game was started twice: \(commands())") }

    // The same game still runs without a connection. Once the App is in front, and not before, the new version connects to it, once.
    guard connects() == connected else { fail("The new version connected before the App was in front: \(commands())") }
    JourneyApplication.inFront = true
    app.becomeActive()
    app.wait("the new version's own connection") { connects() == connected + 1 && !next.backendStatus.busy }
    app.becomeActive()
    app.settle(0.5)
    JourneyApplication.inFront = false
    guard running(), connects() == connected + 1 else { fail("Wrong connects after the update: \(commands())") }

    // A game that never appears holds the change only until it can be launched again.
    process.terminate()
    process.waitUntilExit()
    app.wait("the last game's end") { !running() }
    app.wait("the last launch") {
        let button = next.connectionStatusCard(onLaunch: next.model.launchActionFromHost)
        if button.primaryActionTitleKey == "host.launchGame", button.primaryActionEnabled { button.performPrimaryAction() }
        return next.services.launch.isPending && !next.services.launch.isSending
    }
    app.install("launching")
    app.wait("the change behind the lost launch") { app.status(Journey.other) == .updating(version: "1.0.0", hold: .busy) }
    app.wait("the change after the lost launch", seconds: 20) { app.version(Journey.other) == "1.0.0" }
}

/// What the launched game's Worker does is up to files in its data folder. It lists every command it runs.
private struct GameFiles {
    let data = BackendDataLayout.directory(gameID: Journey.other)
    var commands: [String] {
        ((try? String(contentsOf: data.appendingPathComponent("commands.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    func set(_ file: String, _ exists: Bool = true) {
        let file = data.appendingPathComponent(file)
        if exists { try! Data().write(to: file) } else { try! FileManager.default.removeItem(at: file) }
    }
    func exists(_ file: String) -> Bool { FileManager.default.fileExists(atPath: data.appendingPathComponent(file).path) }
}

/// A game that takes a while to load. The page follows it without a click and without a clock.
@MainActor
private func loading(_ app: Journey, game: String) throws {
    let context = app.context(Journey.other)!, model = context.model
    var card: TrainerConnectionStatusCard { context.connectionStatusCard(onLaunch: model.launchActionFromHost) }
    var observed: TrainerTargetObservation { context.services.targetObservation }
    let files = GameFiles(), marker = files.data.appendingPathComponent("loading"), data = files.data
    func commands() -> [String] { files.commands }
    func count(_ command: String) -> Int { commands().filter { $0 == command }.count }
    func idle(_ message: String, _ title: String) {
        app.wait(message) { !context.backendStatus.busy && card.primaryActionTitleKey == title && card.primaryActionEnabled }
    }
    func set(_ file: String, _ exists: Bool = true) { files.set(file, exists) }
    func exists(_ file: String) -> Bool { files.exists(file) }
    func signal(_ signal: BackendLifecycleSignal) {
        try! Data(signal.rawValue.utf8).write(to: data.appendingPathComponent("signal"), options: .atomic)
        app.wait("the signal \(signal)") { !exists("signal") }
    }
    /// What Core sends for `ask`, once nothing more follows.
    func requests(_ ask: () -> Void) -> [String] {
        app.wait("the idle Worker") { !context.backendStatus.busy }
        let before = commands().count
        ask()
        app.settle(0.5)
        app.wait("the answer") { !context.backendStatus.busy }
        return Array(commands()[before...])
    }
    try? FileManager.default.removeItem(at: data.appendingPathComponent("late"))
    try Data().write(to: marker)
    idle("the launch button", "host.launchGame")

    // Core finds the bare process by itself and connects once. The game is still loading.
    var connects = count("connect")
    card.performPrimaryAction()
    app.wait("the loading game") { observed.isRunning && count("connect") == connects + 1 && model.waiting && !context.backendStatus.busy }
    guard !model.connected, !context.services.launch.isPending, !card.primaryActionEnabled,
          case .unavailable? = model.primaryConnectionAction else { fail("A loading game offers its button") }
    app.settle(1)
    guard count("connect") == connects + 1 else { fail("A loading game was asked again without a reason") }
    // The Worker says that the game moved on.
    try FileManager.default.removeItem(at: marker)
    app.wait("the loaded game") { model.connected && !model.waiting && !context.backendStatus.busy }
    guard count("connect") == connects + 2 else { fail("Wrong connects: \(count("connect") - connects)") }

    // The open page of a connected game asks for nothing by itself.
    let asked = commands().count
    app.settle(1.5)
    guard commands().count == asked else { fail("An idle page sent \(commands()[asked...])") }

    // Settings that changed at once, as from a profile, still have to be applied to the connected game.
    try Data().write(to: data.appendingPathComponent("unapplied"))
    model.disableAll()
    app.wait("the applied settings") { count("connect") == connects + 3 && !model.waiting && !context.backendStatus.busy }
    guard model.connected else { fail("Applying settings lost the connection") }
    app.settle(0.3)
    guard count("connect") == connects + 3 else { fail("Settings were applied more than once") }

    // The player's own disconnect holds for this process, also against a late launch report.
    idle("the disconnect button", "host.disconnectGame")
    card.performPrimaryAction()
    idle("the connect button", "host.connectGame")
    connects = count("connect")
    model.connectFromHost(reason: .automatic(targetJustLaunched: true))
    app.becomeActive()
    app.settle(0.7)
    guard count("connect") == connects, !model.connected else { fail("Core undid a disconnect") }

    // While the game is connected, a signal says that there is something new to read, or that the last report has ended.
    func value(_ id: String) -> BackendValue? { model.state?.controls[id]?.value }
    let setLevel = model.workbench.rows.first { $0.id == "setLevel" }!
    /// A report the Worker has read and not sent yet.
    func held(_ ask: () -> Void) {
        set("hold")
        ask()
        app.wait("the held report") { exists("held") }
    }
    guard requests({ card.performPrimaryAction() }) == ["connect"], model.connected else { fail("The player's own connection failed") }
    held { signal(.runtimeReady) }
    guard value("gold") == .integer(100) else { fail("A game that is ready lost its readings") }
    set("held", false)
    app.wait("the report after the signal") { !context.backendStatus.busy }
    for scene in [BackendLifecycleSignal.runtimeReset, .mainMenu, .roomTransitionStarted] {
        model.type("7", for: setLevel.inputs[0], in: setLevel, generation: model.controlGeneration("setLevel"))
        guard model.drafts["level"] == "7", value("gold") == .integer(100) else { fail("No readings to end with \(scene)") }
        let generation = model.controlGeneration("setLevel"), before = commands().count
        held { model.refresh() }
        // This edit waits behind the report. It was made for the scene that ends now.
        app.setGoldBehindRequest(50, in: Journey.other)
        guard commands().count == before + 1 else { fail("The edit did not wait") }
        signal(scene)
        app.wait("the end of the scene by \(scene)") { model.state?.controls.isEmpty == true }
        guard model.connected, model.drafts.isEmpty, model.controlGeneration("setLevel") != generation,
              model.connectionStatus == .connected else { fail("\(scene) left something of the last scene, or ended the connection") }
        // Its delayed report arrives. Core shows none of it and asks once.
        set("hold")
        set("held", false)
        app.wait("the question after \(scene)") { !exists("hold") && exists("held") }
        guard model.connected, model.state?.controls.isEmpty == true else { fail("A report from before \(scene) was shown") }
        set("held", false)
        app.wait("the readings after \(scene)") { value("gold") == .integer(100) && !context.backendStatus.busy }
        app.settle(0.3)
        guard Array(commands()[before...]) == ["status", "status"] else { fail("Wrong requests around \(scene): \(commands()[before...])") }
    }

    // While the game loads, the player's disconnect holds whatever the Worker answers and whatever happens to the game.
    /// Each of these connects to a loading game that the player did not disconnect from.
    func expectsNoConnect(_ message: String) {
        for (name, ask) in [("a ready game", { signal(.runtimeReady) }), ("an active App", { app.becomeActive() }),
                            ("a refresh", { model.refreshFromHost() })] as [(String, () -> Void)] {
            let sent = requests(ask)
            guard sent == ["status"], model.waiting else { fail("\(message): Core sent \(sent) for \(name)") }
        }
        guard requests({ model.connectFromHost(reason: .automatic(targetJustLaunched: true)) }) == [] else {
            fail("\(message): a late launch report connected")
        }
    }
    set("loading")
    guard requests({ model.disconnectFromHost() }) == ["disconnect"], model.waiting, !model.connected else { fail("A loading game was connected again") }
    expectsNoConnect("After a disconnect")
    idle("the connect button of a loading game", "host.connectGame")
    guard requests({ card.performPrimaryAction() }) == ["connect"], model.waiting, !card.primaryActionEnabled else {
        fail("The player could not connect to a loading game")
    }
    guard requests({ set("loading", false) }) == ["connect"], model.connected else { fail("The game was not followed after the player connected") }

    // A disconnect that the Worker refused is still what the player wants.
    set("refuse")
    guard requests({ model.disconnectFromHost() }) == ["disconnect"], model.connected else { fail("The disconnect was not refused") }
    set("unapplied")
    expectsNoConnect("After a refused disconnect")
    set("refuse", false)
    guard requests({ card.performPrimaryAction() }) == ["disconnect"], !model.connected, model.waiting else { fail("The player could not disconnect again") }
    guard requests({ card.performPrimaryAction() }) == ["connect"], model.connected, !model.waiting else { fail("The player could not connect again") }

    // Another process of the game takes the last one's place while that is loading. Nothing of it stays.
    set("loading")
    _ = requests { model.disconnectFromHost() }
    guard requests({ card.performPrimaryAction() }) == ["connect"], model.waiting else { fail("The game does not load") }
    func start() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: game).deletingLastPathComponent().appendingPathComponent("mgt-launched")
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }
    let first = observed.processIdentifier!
    connects = count("connect")
    kill(pid_t(first), SIGKILL)
    let second = try start()
    defer { second.terminate() }
    held {
        app.wait("the second process") {
            context.services.refreshTargetPresence()
            return observed.processIdentifier == second.processIdentifier
        }
    }
    guard model.state == nil else { fail("The page still shows the process that ended") }
    set("held", false)
    idle("the connect button of the second process", "host.connectGame")
    guard count("connect") == connects else { fail("Core connected to a process that the Worker does not wait for") }

    // The player can disconnect before macOS names the process. That holds once it does.
    second.terminate()
    second.waitUntilExit()
    app.wait("the end of the second process") { context.services.refreshTargetPresence(); return !observed.isRunning }
    guard requests({ model.disconnectFromHost() }) == ["disconnect"] else { fail("The disconnect was not sent") }
    let third = try start()
    defer { third.terminate() }
    app.wait("the third process") { context.services.refreshTargetPresence(); return observed.processIdentifier == third.processIdentifier }
    guard requests({ model.connectFromHost(reason: .automatic(targetJustLaunched: true)) }) == [] else { fail("Finding the process undid a disconnect") }
    guard requests({ model.connectFromHost(reason: .manual) }) == ["connect"] else { fail("The player could not connect to the found process") }
    // It ends with the process, not with another one that macOS shows beside it.
    guard requests({ model.disconnectFromHost() }) == ["disconnect"], model.isHeld else { fail("The disconnect does not hold") }
    let real = observed
    func observe(_ process: pid_t?, running: Set<pid_t>) {
        context.services.targetObservation = .init(isRunning: process != nil, launchGeneration: real.launchGeneration,
                                                   processIdentifier: process, runningProcessIdentifiers: running)
        model.hostTargetLifetimeChanged(observation: observed)
    }
    let held = real.processIdentifier!, beside = pid_t(getpid())
    observe(beside, running: [held, beside])
    observe(held, running: [held, beside])
    guard requests({ model.connectFromHost(reason: .automatic(targetJustLaunched: true)) }) == [] else { fail("Another process undid a disconnect") }
    // A later process can get the same number. The player did not disconnect from that one.
    observe(nil, running: [])
    observe(held, running: [held])
    guard requests({ model.connectFromHost(reason: .automatic(targetJustLaunched: true)) }) == ["connect"] else {
        fail("The disconnect outlived its process")
    }
    // The player's launch lifts it as well, before macOS has named a process.
    third.terminate()
    third.waitUntilExit()
    app.wait("the end of the third process") { context.services.refreshTargetPresence(); return !observed.isRunning }
    guard requests({ model.disconnectFromHost() }) == ["disconnect"] else { fail("The last disconnect was not sent") }

    // A game that ends while it loads leaves nothing to wait for.
    if !exists("loading") { set("loading") }
    idle("the launch button after the other processes", "host.launchGame")
    connects = count("connect")
    card.performPrimaryAction()
    app.wait("the game that loads again") { count("connect") == connects + 1 && model.waiting && !context.backendStatus.busy }
    kill(pid_t(observed.processIdentifier!), SIGKILL)
    app.wait("the end of the loading game") {
        context.services.refreshTargetPresence()
        return !observed.isRunning && model.state != nil && !model.waiting
    }
    idle("the launch button after the loading game", "host.launchGame")
    guard count("connect") == connects + 1 else { fail("Core connected to a game that has ended") }

    // After an unknown outcome a game that loads is locked like any other, also for the player.
    set("loading", false)
    launchAndConnect(app, context)
    set("unapplied")
    guard requests({ model.disconnectFromHost() }) == ["disconnect"], model.waiting else { fail("The last game does not wait") }
    context.session.requireTargetRestart()
    guard requests({ model.connectFromHost(reason: .manual); signal(.runtimeReady) }).contains("connect") == false,
          !card.primaryActionEnabled else { fail("A locked game was connected") }
    kill(pid_t(observed.processIdentifier!), SIGKILL)
    app.wait("the end of the locked game") { context.services.refreshTargetPresence(); return !observed.isRunning && !context.runningTargetNeedsRestart }
    set("unapplied", false)

    // A disconnect may have happened when its answer is unknown, or lost with the Worker. Only reads follow, until the game restarts.
    // Another Worker is first given the settings of the lost one.
    for answer in ["unsure", "lost"] {
        launchAndConnect(app, context)
        let worker = context.session.lifecycleID
        set(answer)
        let sent = requests { card.performPrimaryAction() }
        guard sent.first == "disconnect", sent.dropFirst().allSatisfy({ $0 == "status" || answer == "lost" && $0 == "restore_settings" }) else { fail("\(answer): Core sent \(sent)") }
        app.wait("the lock after \(answer)") { context.runningTargetNeedsRestart && !context.backendStatus.busy }
        guard (context.session.lifecycleID != worker) == (answer == "lost") else { fail("\(answer): the wrong Worker answers") }
        guard !card.primaryActionEnabled, let reason = model.unavailableReason(setLevel) else { fail("\(answer) left the game usable") }
        guard answer == "lost" || reason.key == "host.backend.admission.targetRestartRequired" else { fail("\(answer) says \(reason)") }
        set(answer, false)
        let asked = requests {
            model.disconnectFromHost()
            model.connectFromHost(reason: .manual)
            card.performPrimaryAction()
            signal(.runtimeReady)
            model.refreshFromHost()
        }
        guard asked.allSatisfy({ $0 == "status" }), !model.connected else { fail("\(answer): Core sent \(asked) to a locked game") }
        kill(pid_t(observed.processIdentifier!), SIGKILL)
        app.wait("the end of the game after \(answer)") {
            context.services.refreshTargetPresence()
            return !observed.isRunning && !context.runningTargetNeedsRestart
        }
    }
    launchAndConnect(app, context)
    kill(pid_t(observed.processIdentifier!), SIGKILL)
    app.wait("the end of the last game") { context.services.refreshTargetPresence(); return !observed.isRunning }
}

/// As the player does it with a game that is ready at once.
@MainActor
private func launchAndConnect(_ app: Journey, _ context: TrainerGameContext<TrainerPackGame>) {
    let model = context.model
    for title in ["host.launchGame", "host.connectGame"] where !model.connected {
        app.wait("the button \(title)") {
            let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
            guard !context.backendStatus.busy, card.primaryActionTitleKey == title, card.primaryActionEnabled else { return model.connected }
            card.performPrimaryAction()
            return true
        }
    }
    app.wait("the connected game") { model.connected && !context.backendStatus.busy }
}

/// Quitting lets the request under way finish, then sends the quit command and nothing else.
@MainActor
private func ending(_ app: Journey, gameEnds: Bool) throws {
    app.application.selectedGameID = Journey.other
    let context = app.context(Journey.other)!, model = context.model, files = GameFiles()
    launchAndConnect(app, context)
    let before = files.commands.count, process = pid_t(context.services.targetObservation.processIdentifier!)
    // The report would make Core connect: there are settings to apply. If the game ends as well, Core would ask again.
    files.set("unapplied")
    files.set("hold")
    model.refresh()
    app.wait("the held report") { files.exists("held") }
    app.quit {
        guard !context.canTerminate else { fail("Quitting did not wait for the request") }
        if gameEnds {
            kill(process, SIGKILL)
            app.wait("the game's end while quitting") { context.services.refreshTargetPresence(); return !context.services.targetObservation.isRunning }
        }
        files.set("held", false)
    }
    guard files.commands[before...] == ["status", "disable_all"] else { fail("Wrong requests while quitting: \(files.commands[before...])") }
    if !gameEnds { kill(process, SIGKILL) }
    files.set("unapplied", false)
}

/// Preserve the former two-game fixture's actual Host lifecycle assertions with verified declarative packs.
@MainActor
private func multiGame(_ app: Journey, game: String) throws {
    let firstPack = try TrainerGamePack(verifying: app.pack("multi-game-v1"))
    let otherPack = try TrainerGamePack(verifying: app.pack("other"))
    let launchingPack = try TrainerGamePack(verifying: app.pack("launching"))
    guard firstPack.identity.presentationKeyPrefix == "referencePack.",
          otherPack.identity.presentationKeyPrefix == "otherPack.",
          launchingPack.identity.presentationKeyPrefix == "otherPack." else {
        fail("The verified multi-game pack manifests do not provide distinct presentation owners")
    }
    let defaults = InMemoryDefaults()
    func make(_ pack: TrainerGamePack, monitor: TrainerTargetProcessMonitor? = nil) -> TrainerGameContext<TrainerPackGame> {
        if let monitor {
            return TrainerGameContext<TrainerPackGame>(
                identity: pack.identity,
                session: TrainerBackendSession(packLocation: pack.location, descriptor: pack.identity.descriptor,
                                               admission: pack.commands, recoversLostOutcomes: pack.identity.recoversLostOutcomes),
                targetMonitor: monitor, startsBackendOnDemand: true,
                makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0, defaults: defaults) })
        }
        return TrainerGameContext<TrainerPackGame>(pack: pack, defaults: defaults)
    }
    func coordinator(_ first: TrainerGameContext<TrainerPackGame>, _ second: TrainerGameContext<TrainerPackGame>,
                     localization: TrainerLocalizationStore? = nil) -> TrainerApplicationCoordinator {
        // A subsequent application launch has a new presentation registry. Quitting
        // does not unregister the prior process's module prefixes.
        let store = localization ?? TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
        return TrainerApplicationCoordinator(contexts: [AnyTrainerGameContext(first), AnyTrainerGameContext(second)], localization: store)
    }
    func gold(_ c: TrainerGameContext<TrainerPackGame>) -> BackendValue? { c.model.state?.controls["gold"]?.value }
    func idle(_ c: TrainerGameContext<TrainerPackGame>) -> Bool { c.backendStatus.backendAvailable && !c.backendStatus.busy && c.model.state != nil }
    func stop(_ c: TrainerGameContext<TrainerPackGame>) {
        c.session.stop(suppressTerminationError: true)
        app.wait("the fixture Worker stopped") { !c.session.isStarted }
        c.session.releaseTargetOwnership()
    }

    let first = make(firstPack), second = make(otherPack)
    let localization = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: .en)
    let application = coordinator(first, second, localization: localization)
    guard application.mountedGameIDs == [Journey.game], first.session.isStarted, !second.session.isStarted,
          !second.canOpenSaveManagementFromHost else { fail("A dormant, unselected game was opened") }
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: TrainerGamePages(application: application)
        .trainerTheme(.standard).environmentObject(localization))
    window.contentView = host
    window.orderBack(nil)
    func scrollViews() -> Set<ObjectIdentifier> {
        host.layoutSubtreeIfNeeded()
        func collect(_ view: NSView) -> [ObjectIdentifier] {
            (view is NSScrollView ? [ObjectIdentifier(view)] : []) + view.subviews.flatMap(collect)
        }
        return Set(collect(host))
    }
    app.wait("the first page's scroll view") { !scrollViews().isEmpty }
    RunLoop.current.run(until: Date().addingTimeInterval(0.7))
    let initial = scrollViews()
    application.selectedGameID = Journey.other
    guard second.session.isStarted else { fail("Selecting the other game did not start its Worker") }
    app.wait("the other page builds only on selection") { scrollViews().isStrictSuperset(of: initial) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.7))
    let both = scrollViews()
    application.selectedGameID = Journey.game
    RunLoop.current.run(until: Date().addingTimeInterval(0.7))
    guard scrollViews() == both, application.mountedGameIDs == [Journey.game, Journey.other] else {
        fail("Switching games rebuilt a mounted page")
    }
    window.contentView = nil
    window.close()

    app.wait("both Workers and Save Management available") { idle(first) && idle(second) && second.canOpenSaveManagementFromHost }

    // The original two-game test used two connected Workers. Keep actual
    // distinct target lifetimes and record the Worker PIDs independently of Core.
    let firstData = BackendDataLayout.directory(gameID: Journey.game)
    let otherFiles = GameFiles()
    func gameProcess(_ executable: URL, data: URL) throws -> Process {
        let process = Process()
        process.executableURL = executable
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        try Data(String(process.processIdentifier).utf8).write(to: data.appendingPathComponent("external.pid"))
        return process
    }
    func endGame(_ process: Process, data: URL) {
        if process.isRunning { process.terminate(); process.waitUntilExit() }
        try? FileManager.default.removeItem(at: data.appendingPathComponent("external.pid"))
    }
    let firstTarget = try gameProcess(URL(fileURLWithPath: game), data: firstData)
    defer { endGame(firstTarget, data: firstData) }
    let otherTarget = try gameProcess(URL(fileURLWithPath: game).deletingLastPathComponent().appendingPathComponent("mgt-othergame"),
                                     data: otherFiles.data)
    defer { endGame(otherTarget, data: otherFiles.data) }
    func connect(_ context: TrainerGameContext<TrainerPackGame>, to process: Process) {
        context.services.refreshTargetPresence()
        app.wait("target \(process.processIdentifier) observed") {
            idle(context) && context.services.targetObservation.processIdentifier == process.processIdentifier
        }
        if !context.model.connected { context.performConnectionAction() }
        app.wait("connected to \(process.processIdentifier)") { idle(context) && context.model.connected }
    }
    func workerPID(_ data: URL) -> Int32? {
        (try? String(contentsOf: data.appendingPathComponent("worker.pid"), encoding: .utf8)).flatMap(Int32.init)
    }
    connect(first, to: firstTarget)
    connect(second, to: otherTarget)
    guard let firstPID = workerPID(firstData), let secondPID = workerPID(otherFiles.data),
          firstPID != secondPID else { fail("The two connected contexts did not start different actual Worker processes") }
    func setGold(_ c: TrainerGameContext<TrainerPackGame>, from old: Int, to new: Int, completion: @escaping (Bool) -> Void) {
        c.session.send(commandName: "set_gold", connected: c.model.connected, params: ["expectedGold": old, "value": new],
                       operation: "multi-game mutation", completion: completion)
    }
    application.selectedGameID = Journey.other
    var hidden: Bool?, visible: Bool?
    setGold(first, from: 100, to: 14) { hidden = $0 }
    setGold(second, from: 100, to: 21) { visible = $0 }
    guard first.backendStatus.busy, hidden == nil else { fail("The hidden request was not in flight") }
    application.selectedGameID = Journey.game
    app.wait("the two independently owned callbacks") { hidden != nil && visible != nil && idle(first) && idle(second) }
    guard hidden == true, visible == true, gold(first) == .integer(14), gold(second) == .integer(21),
          application.context(id: Journey.game)?.typed(as: TrainerPackGame.self) === first else {
        fail("Switching pages redirected a Worker callback or its receipt")
    }
    let oldFirst = first.session.lifecycleID, heldSecond = second.session.lifecycleID
    first.restartBackend()
    app.wait("the first Worker alone restarts") { idle(first) && first.session.lifecycleID != oldFirst && gold(first) == .integer(100) }
    guard let replacementPID = workerPID(firstData), replacementPID != firstPID,
          workerPID(otherFiles.data) == secondPID, second.session.lifecycleID == heldSecond,
          second.model.connected, gold(second) == .integer(21), idle(second) else {
        fail("Restarting one Worker restarted its connected sibling or replayed the old receipt")
    }
    connect(first, to: firstTarget)

    let firstJournal = BackendDataLayout.directory(gameID: Journey.game).appendingPathComponent("commands.log")
    func firstCommands() -> [String] {
        ((try? String(contentsOf: firstJournal, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    // The delayed write must drain before either game's shutdown proceeds.
    // The other game is idle, so only the quit fence rejects its connection request.
    guard second.model.hostActionsEnabled && second.model.connectionMode != .offlineOnly else {
        fail("The other game cannot exercise connection admission before quit")
    }
    hidden = nil
    setGold(first, from: 100, to: 14) { hidden = $0 }
    guard first.backendStatus.busy && hidden == nil else { fail("No pending write to drain at quit") }
    var done = false
    let beforeQuit = otherFiles.commands
    let hold = firstData.appendingPathComponent("quit-hold"), held = firstData.appendingPathComponent("quit-held")
    try Data().write(to: hold)
    application.prepareForTermination { done = $0 }
    guard !done && application.terminationRequested && !first.toolWindows.interactionEnabled &&
            !second.toolWindows.interactionEnabled && first.session.isStarted && second.session.isStarted else {
        fail("Quit bypassed a pending write or did not suspend both pages")
    }
    first.performConnectionAction()
    second.performConnectionAction()
    guard otherFiles.commands == beforeQuit else { fail("Quit admitted a new connection") }
    // Once the admitted write has settled, the first Worker's quit request
    // is itself held before acknowledgement; neither process may stop yet.
    app.wait("the pending write drains into the held quit hook") {
        hidden == true && FileManager.default.fileExists(atPath: held.path)
    }
    guard !done && first.session.isStarted && second.session.isStarted &&
          workerPID(firstData) == replacementPID && workerPID(otherFiles.data) == secondPID &&
          otherFiles.commands == beforeQuit else { fail("A Worker stopped or accepted work before the held quit hook finished") }
    guard second.model.hostActionsEnabled && !second.backendStatus.busy else { fail("The sibling cannot test its drained quit fence") }
    first.performConnectionAction()
    second.performConnectionAction()
    guard otherFiles.commands == beforeQuit && !second.backendStatus.busy else {
        fail("A new request entered the drained sibling during the held quit hook")
    }
    try FileManager.default.removeItem(at: held)
    app.wait("the held hook finishes and both Workers quit") { done && hidden == true && !first.session.isStarted && !second.session.isStarted }
    guard Array(otherFiles.commands.dropFirst(beforeQuit.count)) == ["disable_all"] else {
        fail("The other game received a connection request while quitting")
    }
    stop(first)
    stop(second)

    // Swap the held request. Now the first pack has a real declared connect
    // action and is idle while the other pack prevents finalization.
    let waitingFirst = make(firstPack), waitingSecond = make(otherPack)
    let waitingApplication = coordinator(waitingFirst, waitingSecond)
    waitingApplication.selectedGameID = Journey.other
    app.wait("both replacement Workers ready") { idle(waitingFirst) && idle(waitingSecond) }
    connect(waitingFirst, to: firstTarget)
    connect(waitingSecond, to: otherTarget)
    guard waitingFirst.model.hostActionsEnabled && waitingFirst.model.connectionMode == .attachable
          && waitingFirst.model.issue(waitingFirst.model.workbench.session.disconnect!) == nil else {
        fail("The first game cannot exercise connection admission before quit")
    }
    otherFiles.set("hold")
    waitingSecond.model.refresh()
    app.wait("the sibling's held report") { otherFiles.exists("held") }
    let beforeFirstQuit = firstCommands().count, beforeSecondQuit = otherFiles.commands.count
    try Data().write(to: hold)
    var waitingDone = false
    waitingApplication.prepareForTermination { waitingDone = $0 }
    guard !waitingDone && waitingApplication.terminationRequested &&
          !waitingFirst.backendStatus.busy && waitingSecond.backendStatus.busy &&
          waitingFirst.session.isStarted && waitingSecond.session.isStarted &&
          !FileManager.default.fileExists(atPath: held.path) else {
        fail("The sibling's admitted request did not hold the quit fence")
    }
    waitingFirst.performConnectionAction()
    guard !waitingFirst.backendStatus.busy && firstCommands().count == beforeFirstQuit else {
        fail("Quit admitted a connection in the first game")
    }
    otherFiles.set("held", false)
    app.wait("the sibling drains before the first quit hook starts") { FileManager.default.fileExists(atPath: held.path) }
    guard !waitingDone && waitingFirst.session.isStarted && waitingSecond.session.isStarted &&
          !waitingSecond.backendStatus.busy && waitingSecond.model.hostActionsEnabled &&
          otherFiles.commands.count == beforeSecondQuit else {
        fail("The sibling did not drain before finalization, or stopped before the first game")
    }
    waitingSecond.performConnectionAction()
    guard !waitingSecond.backendStatus.busy && otherFiles.commands.count == beforeSecondQuit else {
        fail("A drained second context admitted a connection while the first quit hook was held")
    }
    try FileManager.default.removeItem(at: held)
    app.wait("both held-quit Workers retire") { waitingDone && !waitingFirst.session.isStarted && !waitingSecond.session.isStarted }
    guard Array(firstCommands().dropFirst(beforeFirstQuit)) == ["disable_all"] &&
          Array(otherFiles.commands.dropFirst(beforeSecondQuit)) == ["disable_all"] else {
        fail("A game received a connection request while quitting")
    }
    stop(waitingFirst)
    stop(waitingSecond)
    endGame(firstTarget, data: firstData)
    endGame(otherTarget, data: otherFiles.data)

    // A genuine target exists but the page was never selected. The actual
    // declared Worker follows the target, not selection, with a definitive
    // synthetic monitor event of the kind used by the old fixture.
    let target = Process()
    target.executableURL = URL(fileURLWithPath: game).deletingLastPathComponent().appendingPathComponent("mgt-launched")
    target.standardOutput = FileHandle.nullDevice
    target.standardError = FileHandle.nullDevice
    try target.run()
    defer { if target.isRunning { target.terminate(); target.waitUntilExit() } }
    let external = otherFiles.data.appendingPathComponent("external.pid")
    try FileManager.default.createDirectory(at: otherFiles.data, withIntermediateDirectories: true)
    try Data(String(target.processIdentifier).utf8).write(to: external)
    defer { try? FileManager.default.removeItem(at: external) }
    let running = make(launchingPack)
    guard running.session.isStarted else { fail("A running game did not start its dormant Worker at construction") }
    app.wait("the already-running target report") { idle(running) }
    stop(running)
    app.wait("the previous target Worker stopped") { !running.session.isStarted }
    var observation = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
    let monitor = TrainerTargetProcessMonitor(snapshot: { observation })
    let late = make(launchingPack, monitor: monitor)
    guard !late.session.isStarted else { fail("A never-selected stopped game started its Worker") }
    let before = otherFiles.commands.count
    observation = TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: target.processIdentifier)
    monitor.refresh()
    guard late.session.isStarted else { fail("A definitive target launch did not start its dormant Worker") }
    app.wait("the late Worker connects to the one reported lifetime") { idle(late) && late.model.connected }
    let trace = Array(otherFiles.commands.dropFirst(before))
    guard let connect = trace.firstIndex(of: "connect"), let status = trace.firstIndex(of: "status"), status < connect,
          trace.filter({ $0 == "connect" }).count == 1,
          late.services.targetObservation == observation, !late.backendStatus.requiresTargetRestart else {
        fail("A late Worker rewrote its lifetime or connected before readiness: \(trace)")
    }
    stop(late)
    target.terminate()
    target.waitUntilExit()
    try FileManager.default.removeItem(at: external)
    app.wait("the late Worker stopped") { !late.session.isStarted }

    // A real backup and a restore staged by an earlier session wake a dormant Worker.
    let home = BackendDataLayout.home, slot = home.appendingPathComponent("ReferencePack/Saves/Slot1.sav")
    let original = "name=Hero\ngold=100\n"
    try FileManager.default.createDirectory(at: slot.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(original.utf8).write(to: slot)
    let backup = make(firstPack)
    guard !backup.session.isStarted else { fail("A stopped unselected save owner started") }
    backup.startBackendIfNeeded()
    app.wait("the backup Worker ready") { idle(backup) }
    backup.saveManager.backup(name: "staged")
    app.wait("the real backup snapshot") { !backup.saveManager.busy && !backup.saveManager.snapshots.isEmpty }
    guard backup.saveManager.error.isEmpty else { fail("The staged backup failed") }
    let snapshot = backup.saveManager.snapshots[0].id
    stop(backup)
    app.wait("the earlier backup Worker stopped") { !backup.session.isStarted }
    try Data("name=Hero\ngold=200\n".utf8).write(to: slot)
    let staged = BackendDataLayout.stagedRestore(in: BackendDataLayout.directory(gameID: Journey.game))
    try JSONSerialization.data(withJSONObject: ["snapshotId": snapshot, "preserveCurrent": true, "stagedAt": "2026-12-08T00:00:00"]).write(to: staged)
    let restored = make(firstPack)
    guard restored.session.isStarted else { fail("A staged restore did not wake its dormant Worker") }
    app.wait("the dormant staged restore applies on launch") {
        !restored.saveManager.busy && !FileManager.default.fileExists(atPath: staged.path) &&
            (try? String(contentsOf: slot, encoding: .utf8)) == original
    }
    stop(restored)
    app.wait("the restored Worker stopped") { !restored.session.isStarted }

    // Quitting resets persisted settings only when they exist. In each case
    // the other game is selected and this pack stays dormant until quit.
    let reset = BackendDataLayout.directory(gameID: Journey.game).appendingPathComponent("quit-reset")
    for hasSettings in [false, true] {
        if hasSettings {
            try Data("enabled".utf8).write(to: reset)
        }
        let chosen = make(otherPack), dormant = make(firstPack)
        let quitApplication = coordinator(chosen, dormant)
        let dormantLifecycle = dormant.session.lifecycleID
        guard chosen.session.isStarted && !dormant.session.isStarted else { fail("Quit test did not begin dormant") }
        app.wait("the selected Worker settles") { idle(chosen) }
        var quit = false
        quitApplication.prepareForTermination { quit = $0 }
        app.wait("the dormant-worker quit") { quit && !chosen.session.isStarted && !dormant.session.isStarted }
        if hasSettings {
            guard (try? String(contentsOf: reset, encoding: .utf8)) == "disabled" else { fail("Quit skipped dormant persisted settings") }
        } else {
            guard dormant.session.lifecycleID == dormantLifecycle && dormant.backendStatus.errorCode == nil else {
                fail("Quit started an unused Worker with no settings")
            }
        }
        stop(chosen)
        stop(dormant)
    }
}

/// Can be in front for Core without taking the keyboard from the person at the Mac.
private final class JourneyApplication: NSApplication {
    static var inFront = false
    override var isActive: Bool { Self.inFront }
}

@main
struct PackLifecycleJourney {
    @MainActor
    static func main() throws {
        JourneyApplication.shared.setActivationPolicy(.accessory)
        let packs = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        if CommandLine.arguments[1] == "startup" {
            try coldStart(packs)
        } else {
            let app = Journey(packs: packs)
            switch CommandLine.arguments[1] {
            case "changes": try changes(app, game: CommandLine.arguments[3])
            case "multi-game": try multiGame(app, game: CommandLine.arguments[3])
            case "recovery": try recovery(app)
            case "launch":
                try launch(app, game: CommandLine.arguments[3])
                try loading(app, game: CommandLine.arguments[3])
                try ending(app, gameEnds: false)
                app.open()
                try ending(app, gameEnds: true)
                app.open()
            case let name: fail("unknown journey \(name)")
            }
            app.quit()
        }
        print("pack_\(CommandLine.arguments[1])_journey_ok")
    }
}
