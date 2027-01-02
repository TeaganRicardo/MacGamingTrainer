import AppKit
import Combine
import Foundation
import SwiftUI
import Synchronization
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
    let directory: URL?
    let defaults = InMemoryDefaults()
    var log: [String] = []
    var logged: ((String) -> Void)?
    var readManifest: @Sendable (URL) throws -> Data
    var localization = TrainerLocalizationStore(defaultLanguage: .en)
    var application: TrainerApplicationCoordinator!
    var library: TrainerPackLibrary!

    init(packs: URL, directory: URL? = nil,
         readManifest: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }) {
        self.packs = packs
        self.directory = directory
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
        let activeRecord = (try? String(contentsOf: record, encoding: .utf8)) ?? "<none>"
        fail("timed out: \(message)\n\(library.rows)\n\(String(describing: context()?.backendStatus))\nCopies: \(copies)\nRecord: \(activeRecord)\n" + log.joined(separator: "\n"))
    }

    func open(selectReference: Bool = true) {
        // A restarted App starts without registered texts.
        localization = TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en)
        localization.language = .en
        application = TrainerApplicationCoordinator(contexts: [], localization: localization, sidebarDefaults: defaults)
        library = TrainerPackLibrary(application: application, store: TrainerPackStore(directory: directory, readManifest: readManifest),
                                     trialSeconds: Self.trialSeconds) { [weak self] in
            self?.log.append($0)
            self?.logged?($0)
        }
        library.start()
        // Only the selected game starts its Worker without being asked.
        if selectReference, application.context(id: Self.game) != nil { application.selectedGameID = Self.game }
    }

    func quit() {
        var approved: Bool?
        application.prepareForTermination { approved = $0 }
        wait("quit") { approved == true }
        // The real App exits after approval, abandoning its whole address
        // space. This journey restarts inside the same process and holds old
        // contexts for identity assertions. Retire their leases only after
        // their Workers have actually exited, just as a replaced page does.
        let closing = application.contexts.map { $0 as! TrainerPackContext }
        wait("the old Workers exited") { closing.allSatisfy { !$0.session.isStarted } }
        library = nil
        closing.forEach { $0.release(localization) }
        application = nil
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
        let watching = application.objectWillChange.merge(with: application.lifecycleChanges).sink { last = Date() }
        wait("a quiet App") { Date().timeIntervalSince(last) > seconds }
        watching.cancel()
    }

    func install(_ names: String...) { library.install(names.map(pack)) }
    func remove() { library.remove(row(Self.game)!) }
    func row(_ id: String) -> TrainerPackLibrary.Row? { library.rows.first { $0.id == id } }
    func status(_ id: String = game) -> TrainerPackLibrary.Status? { row(id)?.status }
    func version(_ id: String = game) -> String? { row(id)?.version }
    func context(_ id: String = game) -> TrainerPackContext? {
        application.context(id: id) as? TrainerPackContext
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
    let store = TrainerPackStore(directory: directory) { try change.read($0) }
    try store.install(from: packs.appendingPathComponent("v1"))
    try FileManager.default.copyItem(at: packs.appendingPathComponent("v1"),
                                     to: directory.appendingPathComponent("second.mgtpack"))
    let listed = try store.items()
    guard listed.count == 2 else { fail("Missing concurrent removal targets") }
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

private func reviewedInstall(_ packs: URL) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("pack-update-" + UUID().uuidString)
    defer { try? files.removeItem(at: directory) }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = TrainerPackStore(directory: directory)
    let first = directory.appendingPathComponent("a"), last = directory.appendingPathComponent("b")
    let v1 = packs.appendingPathComponent("v1"), v2 = packs.appendingPathComponent("v2")
    try files.copyItem(at: v2, to: first)
    try files.copyItem(at: v1, to: last)
    let before = try store.items().map(\.removalTarget)
    for source in [first, last] {
        try store.install(from: source)
        guard try store.items().map(\.removalTarget) == before else {
            fail("Dropping an installed copy overwrote its neighbour")
        }
    }
    let replacement = directory.appendingPathComponent(".other")
    try files.copyItem(at: last, to: replacement)
    let swapping = TrainerPackStore(directory: directory) { url in
        if url.deletingLastPathComponent().lastPathComponent == "b",
           FileManager.default.fileExists(atPath: replacement.path) {
            _ = try FileManager.default.replaceItemAt(last, withItemAt: replacement)
        }
        return try Data(contentsOf: url)
    }
    try swapping.install(from: last)
    guard !files.fileExists(atPath: replacement.path), try store.items().first?.removalTarget == before.first else {
        fail("A replacement of the dropped item overwrote its neighbour")
    }
    try files.removeItem(at: last)

    // Swap in an identical directory during discovery, then during the
    // final verification. The replacement never authorized this update.
    for phase in [1, 2] {
        let copy = directory.appendingPathComponent(".replacement")
        try files.copyItem(at: first, to: copy)
        let reads = Mutex(0)
        let changing = TrainerPackStore(directory: directory) { url in
            if url.deletingLastPathComponent().lastPathComponent == "a",
               reads.withLock({ $0 += 1; return $0 }) == phase {
                _ = try FileManager.default.replaceItemAt(first, withItemAt: copy)
            }
            return try Data(contentsOf: url)
        }
        guard (try? changing.install(from: v1)) == nil, !files.fileExists(atPath: copy.path),
              try store.items().first?.result.get().manifest.packVersion == "2.0.0" else {
            fail("Update overwrote a new owner during read \(phase)")
        }
    }
    try store.install(from: v1)
    guard try store.items().first?.result.get().manifest.packVersion == "1.0.0" else {
        fail("A fresh installation could not update the stable owner")
    }
    let older = try store.items().first!.removalTarget
    try files.copyItem(at: v2, to: last)
    try store.install(from: packs.appendingPathComponent("redeclared"))
    let updated = try store.items()
    guard updated.first?.removalTarget == older,
          try updated.last?.result.get().manifest.packVersion == "2.0.1" else {
        fail("Update replaced the first copy instead of the highest version")
    }
}

private func reviewedBatchRemoval(_ packs: URL) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("pack-removal-" + UUID().uuidString)
    defer { try? files.removeItem(at: directory) }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = TrainerPackStore(directory: directory)
    let first = directory.appendingPathComponent("a"), last = directory.appendingPathComponent("b")
    let extra = directory.appendingPathComponent("c"), replacement = directory.appendingPathComponent(".new")
    for url in [first, last] { try files.copyItem(at: packs.appendingPathComponent("v1"), to: url) }
    let reviewed = try store.items()
    guard reviewed.map(\.name) == ["a", "b"] else { fail("Missing batch fixtures") }

    // Simulate an external replacement of the first copy while checking the
    // last. The preflight alone cannot authorize a later deletion.
    try files.copyItem(at: first, to: replacement)
    let changing = TrainerPackStore(directory: directory) { url in
        let files = FileManager.default
        if url.deletingLastPathComponent().lastPathComponent == "b", files.fileExists(atPath: replacement.path) {
            _ = try files.replaceItemAt(first, withItemAt: replacement)
        }
        return try Data(contentsOf: url)
    }
    guard (try? changing.remove(reviewed)) == nil, !files.fileExists(atPath: replacement.path),
          files.fileExists(atPath: first.path), files.fileExists(atPath: last.path) else {
        fail("A replacement during batch verification was deleted")
    }

    let current = try store.items()
    try files.removeItem(at: last)
    try Data("ordinary file".utf8).write(to: last)
    guard (try? store.remove(current)) == nil, files.fileExists(atPath: first.path),
          try Data(contentsOf: last) == Data("ordinary file".utf8) else { fail("Ignored a non-Pack replacement") }
    try files.removeItem(at: last)
    try files.copyItem(at: first, to: extra)
    try store.remove(current)
    try store.remove(current)
    guard try store.items().map(\.name) == ["c"] else { fail("Removal acquired an unreviewed copy") }
    try files.copyItem(at: extra, to: first)
    let both = try store.items()
    try files.copyItem(at: extra, to: last)
    try store.remove(both)
    guard try store.items().map(\.name) == ["b"] else { fail("Failed to remove exactly the two reviewed copies") }
}

/// File URLs can decompose names on macOS. Preserve the new spelling with
/// a direct filesystem operation, as another writer can do.
private let decomposedPack = "cafe\u{301}.mgtpack", composedPack = "caf\u{e9}.mgtpack"

private func damagedOwnerAlias(_ packs: URL) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("pack-owner-" + UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: directory) }
    let store = TrainerPackStore(directory: directory)
    let previous = directory.appendingPathComponent(decomposedPack)
    try files.copyItem(at: packs.appendingPathComponent("v1"), to: previous)
    let prepared = try store.prepare(store.items().first!.result.get())
    try store.recordActive(prepared)
    try files.removeItem(at: previous)
    guard mkdir(directory.path + "/" + composedPack, 0o755) == 0 else { fail("Missing damaged owner alias") }
    let marker = previous.appendingPathComponent("user-note")
    try Data("keep".utf8).write(to: marker)
    guard try store.items().first!.name.utf8.elementsEqual(composedPack.utf8) else { fail("Lost owner spelling") }
    try store.install(from: packs.appendingPathComponent("v2"))
    guard files.fileExists(atPath: marker.path), try Data(contentsOf: marker) == Data("keep".utf8),
          try store.items().compactMap({ try? $0.result.get().manifest.packVersion }) == ["2.0.0"] else {
        fail("Installation overwrote a different damaged folder")
    }
}

@MainActor
private func equivalentRename(_ app: Journey) throws {
    let files = FileManager.default, store = app.library.store
    let original = store.directory.appendingPathComponent(Journey.game + ".mgtpack")
    let renamed = store.directory.appendingPathComponent(decomposedPack)
    let staged = store.directory.appendingPathComponent(".renaming")
    let destination = store.directory.path + "/" + composedPack
    func waitForRow(_ name: String) {
        app.becomeActive()
        app.wait("the exact renamed Pack") {
            app.row(Journey.game)?.removal.targets.map(\.name) == [Data(name.utf8)]
        }
    }
    try files.moveItem(at: original, to: renamed)
    waitForRow(decomposedPack)
    guard let listed = try store.items().first(where: { $0.name.utf8.elementsEqual(decomposedPack.utf8) }),
          let before = store.lastActive(id: Journey.game), before.record.item.utf8.elementsEqual(decomposedPack.utf8)
    else { fail("Missing first spelling of renamed Pack") }
    try files.moveItem(at: renamed, to: staged)
    guard rename(staged.path, destination) == 0 else { fail("Could not preserve renamed Pack spelling") }
    waitForRow(composedPack)
    let after = store.lastActive(id: Journey.game)
    _ = try? store.remove(listed)
    guard let after, after.record.item.utf8.elementsEqual(composedPack.utf8), after.version != before.version,
          after.record.generation != before.record.generation, access(destination, F_OK) == 0 else {
        fail("The renamed Pack lost its active spelling or was removed by a stale request")
    }
    guard rename(destination, original.path) == 0 else { fail("Could not restore original Pack name") }
    waitForRow(original.lastPathComponent)
}

private func launchListing(_ packs: URL) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("pack-listing-" + UUID().uuidString)
    defer { try? files.removeItem(at: directory) }
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    func entry(_ name: String) -> URL { directory.appendingPathComponent(name) }
    // The watcher's decision must agree with the root listing even after
    // a rename or deletion, when the reported item cannot be resolved.
    let listing = TrainerFolderWatcher.Listing(directory)
    let canonical = try directory.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
    for root in Set([directory.path, canonical ?? directory.path]) {
        for hidden in [".DS_Store", ".active/copy", ".incoming-download/work", ".hidden/item"] {
            let path = root + "/" + hidden
            guard !listing.needsScan(path, flags: 0),
                  listing.needsScan(path, flags: FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs))
            else { fail("Incorrect listing decision for \(hidden)") }
        }
        for path in [root, root + "/a", root + "/a/.active-history", root + "/a/.incoming-copy", root + "/a/.hidden"] {
            guard listing.needsScan(path, flags: 0) else { fail("Missed a visible module change at \(path)") }
        }
    }
    for (name, version) in [("d", "v1"), ("b", "other"), ("a", "v1"), ("e", "v2"), (".hidden", "v1")] {
        try files.copyItem(at: packs.appendingPathComponent(version), to: entry(name))
    }
    try files.createDirectory(at: entry("c"), withIntermediateDirectories: false)
    try Data("{}".utf8).write(to: entry("c/pack.json"))
    try Data().write(to: entry("f.zip"))
    try Data().write(to: entry("notes.txt"))
    try files.createSymbolicLink(at: entry("link"), withDestinationURL: entry("a"))
    let alias = TrainerFolderWatcher.Listing(entry("link"))
    let target = try entry("a").resourceValues(forKeys: [.canonicalPathKey]).canonicalPath ?? entry("a").path
    guard !alias.needsScan(target + "/.active/local", flags: 0),
          alias.needsScan(target + "/visible/.active", flags: 0)
    else { fail("A linked Modules directory lost the boundary of its listing") }

    func check() throws -> [TrainerPackStore.Item] {
        let serial = try TrainerPackStore(directory: directory).items()
        let reads = Mutex((active: 0, peak: 0, counts: [String: Int]()))
        let store = TrainerPackStore(directory: directory) { url in
            let name = url.deletingLastPathComponent().lastPathComponent
            reads.withLock {
                $0.active += 1
                $0.peak = max($0.peak, $0.active)
                $0.counts[name, default: 0] += 1
            }
            defer { reads.withLock { $0.active -= 1 } }
            if name == "a" { Thread.sleep(forTimeInterval: 0.02) }
            return try Data(contentsOf: url)
        }
        let listed = try store.items(atLaunch: true)
        guard listed.map(\.name) == ["a", "b", "c", "d", "e", "f.zip"],
              listed.count == serial.count,
              reads.withLock({ $0.peak <= 3 && $0.counts == ["a": 1, "b": 1, "c": 1, "d": 1, "e": 1] })
        else { fail("Unexpected launch listing or manifest reads") }
        for (item, original) in zip(listed, serial) {
            guard item.name == original.name, item.trace == original.trace else { fail("Launch reordered an item") }
            switch (item.result, original.result) {
            case let (.success(found), .success(expected)) where found.isSameContent(as: expected): break
            case let (.failure(found), .failure(expected)) where found == expected: break
            default: fail("Launch changed validation for \(item.name)")
            }
        }
        return listed
    }
    let before = try check()
    try files.removeItem(at: entry("a"))
    try files.copyItem(at: packs.appendingPathComponent("v2"), to: entry("a"))
    try Data("in-game code 2".utf8).write(to: entry("d/resident.txt"))
    let after = try check()
    guard try before[0].result.get().manifest.packVersion == "1.0.0",
          try after[0].result.get().manifest.packVersion == "2.0.0",
          case .success = before[3].result, case .failure = after[3].result
    else { fail("Launch reused stale verification after external changes") }
}

/// A record that cannot be interpreted might own any of the unleased copies.
private func opaqueActiveRecord(_ packs: URL) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("pack-record-" + UUID().uuidString)
    defer { try? files.removeItem(at: directory) }
    let store = TrainerPackStore(directory: directory)
    try store.install(from: packs.appendingPathComponent("v1"))
    let first = try store.items().first!.result.get()
    let original = try { () -> URL in
        let copy = try store.prepare(first)
        try store.recordActive(copy)
        return copy.directory
    }()
    try store.install(from: packs.appendingPathComponent("v2"))
    let replacement = try store.items().first!.result.get()
    let prepared = try store.prepare(replacement)
    let record = original.deletingLastPathComponent().appendingPathComponent("active.json")
    let valid = try Data(contentsOf: record)
    func refuse(_ reason: TrainerPackStore.Problem.Kind = .unreadableRecord) {
        guard store.recoverLastActive(id: Journey.game) == nil else { fail("An opaque record was opened") }
        do {
            _ = try store.prepare(replacement)
            fail("An opaque record admitted a replacement")
        } catch {
            guard TrainerPackStore.Problem(error).kind == reason else { fail("Wrong record refusal: \(error)") }
        }
        // This copy was prepared before the record changed. Publication must check again.
        if (try? store.recordTrial(prepared, previous: nil)) != nil { fail("An opaque record was overwritten") }
        store.discardCopies(id: Journey.game)
        guard files.fileExists(atPath: original.path) else { fail("An opaque record lost its unleased copy") }
    }
    let fields = #""version":"\#(original.lastPathComponent)","item":"\#(first.item)","onTrial":false"#
    let badVersions = ["0", "-1", "1.0", "1e0", "1.5", "true", #""2""#]
    let malformed = ["{", #"{"schemaVersion":1}"#, #"{\#(fields)}"#,
                     #"{"schemaVersion":1,"schemaVersion":2,\#(fields)}"#,
                     #"{"schemaVersion":1,"previous":"../bad",\#(fields)}"#,
                     #"{"schemaVersion":1,"version":"","item":"bad","onTrial":false}"#]
    for text in malformed + badVersions.map({ #"{"schemaVersion":\#($0),\#(fields)}"# }) {
        let bytes = Data(text.utf8)
        try bytes.write(to: record)
        refuse()
        guard try Data(contentsOf: record) == bytes else { fail("An opaque record changed") }
    }
    for version in ["2", "18446744073709551616"] {
        let future = Data(#"{"schemaVersion":\#(version)}"#.utf8)
        try future.write(to: record)
        refuse(.needsNewerApp)
        guard try Data(contentsOf: record) == future else { fail("A newer record changed") }
    }
    try valid.write(to: record)
    if geteuid() != 0 {
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: record.path)
        refuse()
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.path)
    }
    guard try Data(contentsOf: record) == valid, store.lastActive(id: Journey.game)?.version.directory == original else {
        fail("The original version did not reopen after read access returned")
    }
    try files.removeItem(at: record)
    try files.createSymbolicLink(atPath: record.path, withDestinationPath: "missing")
    refuse()
    guard try files.destinationOfSymbolicLink(atPath: record.path) == "missing" else { fail("A dangling record was replaced") }
}

/// A second Core may publish a Worker update while the first owns its
/// immutable copy. The first can still start its exact Worker after collection.
@MainActor
private func protectedActiveCopy(_ packs: URL) throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("pack-copies-" + UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: directory) }
    let store = TrainerPackStore(directory: directory)
    let unrelated = directory.appendingPathComponent(Journey.game + ".mgtpack")
    let original = Data("not a pack".utf8)
    try original.write(to: unrelated)
    try store.install(from: packs.appendingPathComponent("v1"))
    guard try Data(contentsOf: unrelated) == original,
          let item = try store.items().first(where: { $0.name == Journey.game + "-2.mgtpack" }),
          let candidate = try? item.result.get() else { fail("Installation overwrote an unrelated file") }
    let oldDirectory = try { () -> URL in
        let version = try store.prepare(candidate)
        try store.recordActive(version)
        return version.directory
    }()
    // A release before generation-bearing records can still be reopened.
    let ownerFile = directory.appendingPathComponent(".active/" + Journey.game + "/active.json")
    var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: ownerFile)) as! [String: Any]
    legacy.removeValue(forKey: "generation")
    try JSONSerialization.data(withJSONObject: legacy).write(to: ownerFile)
    let oldRecord = store.lastActive(id: Journey.game)!.record
    guard oldRecord.generation == nil else { fail("The legacy active record was not recognized") }
    let lock = directory.appendingPathComponent(".active/.leases/" + Journey.game + "/" + oldDirectory.lastPathComponent + ".lock")
    let inode = try files.attributesOfItem(atPath: lock.path)[.systemFileNumber] as! NSNumber

    let child = Process(), fromChild = Pipe(), toChild = Pipe()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["hold-copy", directory.path]
    child.standardInput = toChild
    child.standardOutput = fromChild
    try child.run()
    defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
    let ready = Data("copy-held\n".utf8)
    guard fromChild.fileHandleForReading.readData(ofLength: ready.count) == ready else {
        fail("The other Core did not hold its mounted copy")
    }

    try store.install(from: packs.appendingPathComponent("v2"))
    // The updating Core records v2 and releases its lease. This disk record
    // must survive a later stale cleanup from another already open Core.
    let replacementDirectory = try { () -> URL in
        let replacement = try store.prepare(store.items().first(where: { $0.name == item.name })!.result.get())
        try store.recordActive(replacement, replacing: oldRecord)
        store.discardCopies(id: Journey.game, keeping: replacement)
        return replacement.directory
    }()
    guard files.fileExists(atPath: oldDirectory.path) else { fail("An update deleted another Core's mounted version") }
    try { () -> Void in
        let stale = try store.prepare(candidate)
        store.discardCopies(id: Journey.game, keeping: stale)
        do {
            try store.recordActive(stale, replacing: oldRecord)
            fail("A stale Core republished its old active record")
        } catch {}
    }()
    store.discardCopies(id: Journey.game, removing: oldRecord)
    guard files.fileExists(atPath: oldDirectory.path), files.fileExists(atPath: replacementDirectory.path),
          store.lastActive(id: Journey.game)?.version.directory == replacementDirectory else {
        fail("Stale uninstall collection deleted a mounted or newly recorded version")
    }
    // A persisted trial must retain both versions, even after both Apps exit.
    let trialRecord = try { () -> TrainerPackStore.Record in
        let previous = try store.prepare(candidate)
        let current = store.lastActive(id: Journey.game)!
        return try store.recordTrial(current.version, previous: previous, replacing: current.record)
    }()

    try toChild.fileHandleForWriting.write(contentsOf: Data("verify\n".utf8))
    try toChild.fileHandleForWriting.close()
    child.waitUntilExit()
    guard child.terminationStatus == 0 else { fail("Another Core lost its original Worker") }
    store.discardCopies(id: Journey.game)
    guard files.fileExists(atPath: oldDirectory.path), files.fileExists(atPath: replacementDirectory.path),
          store.lastActive(id: Journey.game)?.previous?.directory == oldDirectory else {
        fail("Collection discarded the recorded rollback after its leases ended")
    }
    let accepted = try { () -> TrainerPackStore.Record in
        let trial = store.lastActive(id: Journey.game)!
        let rolled = try store.recordActive(trial.previous!, replacing: trial.record)
        let retried = try store.recordTrial(trial.version, previous: trial.previous, replacing: rolled)
        guard retried.sameState(as: trialRecord), retried.generation != trialRecord.generation else {
            fail("The repeated trial reused its retired record authority")
        }
        do {
            try store.recordActive(trial.previous!, replacing: trialRecord)
            fail("The first trial rolled back a later structurally identical trial")
        } catch {}
        do {
            try store.recordActive(trial.version, replacing: trialRecord)
            fail("The first trial accepted a later structurally identical trial")
        } catch {}
        let accepted = try store.recordActive(trial.version, replacing: retried)
        guard try store.recordActive(trial.version, replacing: trialRecord) == accepted else {
            fail("Idempotent acceptance replaced the current record identity")
        }
        // Same version, different trial authority: stale rollback is refused.
        do {
            try store.recordActive(trial.previous!, replacing: trialRecord)
            fail("An obsolete trial rolled back another Core's accepted version")
        } catch {}
        do {
            try store.recordTrial(trial.version, previous: trial.previous, replacing: trialRecord)
            fail("An obsolete trial republished a rollback over the accepted version")
        } catch {}
        return accepted
    }()
    try { () -> Void in
        let current = store.lastActive(id: Journey.game)!.version
        store.discardCopies(id: Journey.game, keeping: current)
    }()
    guard !files.fileExists(atPath: oldDirectory.path), files.fileExists(atPath: replacementDirectory.path),
          try files.attributesOfItem(atPath: lock.path)[.systemFileNumber] as! NSNumber == inode else {
        fail("Collection did not reclaim the released version or recycled its lease inode")
    }
    store.discardCopies(id: Journey.game, removing: accepted)
    guard !files.fileExists(atPath: replacementDirectory.path), store.lastActive(id: Journey.game) == nil else {
        fail("Explicit removal did not reclaim the unleased, matching record")
    }

    // Preserve the established cold-start repair path: a record whose copy
    // is positively broken, unlike a valid foreign copy, can be replaced.
    try store.install(from: packs.appendingPathComponent("v1"))
    let broken = try { () -> URL in
        let version = try store.prepare(store.items().first(where: { $0.name == item.name })!.result.get())
        try store.recordActive(version)
        return version.directory
    }()
    try files.removeItem(at: broken.appendingPathComponent(GamePackManifest.fileName))
    guard store.lastActive(id: Journey.game) == nil else { fail("A broken copy was treated as intact") }
    try store.install(from: packs.appendingPathComponent("v2"))
    let repairedDirectory = try { () -> URL in
        let repaired = try store.prepare(store.items().first(where: { $0.name == item.name })!.result.get())
        try store.recordTrial(repaired, previous: nil)
        return repaired.directory
    }()
    guard store.lastActive(id: Journey.game)?.version.directory == repairedDirectory else {
        fail("A valid incoming copy could not replace an invalid cold-start record")
    }

    // A corrupt current trial does not strand its verified rollback.
    let rolledBack = try { () -> URL in
        let rollback = try store.prepare(store.items().first(where: { $0.name == item.name })!.result.get())
        let previous = store.lastActive(id: Journey.game)!
        // Prepare the original v1 from its intact source, not the v2 item.
        try store.install(from: packs.appendingPathComponent("v1"))
        let trial = try store.prepare(store.items().first(where: { $0.name == item.name })!.result.get())
        try store.recordTrial(trial, previous: rollback, replacing: previous.record)
        return trial.directory
    }()
    try files.removeItem(at: rolledBack.appendingPathComponent(GamePackManifest.fileName))
    guard store.recoverLastActive(id: Journey.game)?.version.directory == repairedDirectory else {
        fail("A corrupt trial stranded its verified predecessor")
    }

    // Same exact copy name repaired after a missing manifest remains a valid
    // cold-start candidate, without letting a stale App rewrite a valid record.
    try store.install(from: packs.appendingPathComponent("v2"))
    try files.removeItem(at: repairedDirectory.appendingPathComponent(GamePackManifest.fileName))
    let same = try store.prepare(store.items().first(where: { $0.name == item.name })!.result.get())
    try store.recordTrial(same, previous: nil)
    guard store.lastActive(id: Journey.game)?.version.directory == repairedDirectory else {
        fail("A repaired same-content active copy could not be remounted")
    }
}

@MainActor
private func holdCopy(_ directory: URL) throws {
    let context = try { () -> TrainerPackContext in
        let version = TrainerPackStore(directory: directory).lastActive(id: Journey.game)!.version
        let pack = try TrainerGamePack(verifying: version.directory, name: version.name, versionLease: version.lease)
        return TrainerPackContext(pack: pack)
    }()
    try FileHandle.standardOutput.write(contentsOf: Data("copy-held\n".utf8))
    guard readLine() == "verify" else { fail("Missing verification request") }
    context.startBackendIfNeeded()
    let deadline = Date().addingTimeInterval(12)
    while Date() < deadline, context.backendStatus.backendProtocolVersion == nil {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard context.backendStatus.backendProtocolVersion != nil else { fail("The original Worker no longer starts") }
    // This subprocess does not submit a game mutation. Its lifetime owns the
    // lease; its actual Worker must stop before releasing it.
    context.session.stop()
    let stopDeadline = Date().addingTimeInterval(12)
    while Date() < stopDeadline, context.session.isStarted { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    guard !context.session.isStarted else { fail("The original Worker did not exit") }
}

@MainActor
private func withPacksSheet(_ app: Journey, retainingRemoveID: String? = nil,
                            _ inspect: (NSView) throws -> Void) rethrows {
    // This journey simulates multiple process restarts in one run. Drain
    // the dismissed AppKit sheet before retiring its library and copy leases.
    try autoreleasepool {
        prepareNativeFixture()
        let host = NSHostingView(rootView: Color.clear
            .modifier(TrainerPacksPresentation(library: app.library))
            .trainerTheme(.standard).environmentObject(app.localization))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 900, height: 670),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        let done = app.localization.localized("host.done")
        @MainActor func open() -> NSView {
            app.library.isPresented = true
            app.wait("the Modules sheet") {
                guard let sheet = window.attachedSheet?.contentView else { return false }
                return namedNativeControl(sheet, role: "AXButton", name: done)?.enabled == true
            }
            return window.attachedSheet!.contentView!
        }
        let sheet: NSView
        if let id = retainingRemoveID {
            // Closing the presentation binding bypasses the Done action. A
            // retained native control must not act on the reopened sheet.
            let retired = open()
            guard let remove = namedNativeControl(retired, role: "AXButton", name: id), remove.enabled,
                  let dismiss = namedNativeControl(retired, role: "AXButton", name: done),
                  let notice = app.library.notice else { fail("Missing original Modules controls or notice") }
            app.library.isPresented = false
            app.wait("externally dismissed Modules sheet") { window.attachedSheet == nil }
            for gesture in [FixtureSheetGesture.returnKey, .escape] {
                _ = open()
                gesture.send(toSheetOf: window)
                app.wait("Modules dismissal by \(gesture)") {
                    !app.library.isPresented && window.attachedSheet == nil
                }
                guard app.library.notice == notice else { fail("Modules dismissal removed a folder") }
            }
            let blocked = open()
            FixtureSheetGesture.parentClick.send(toSheetOf: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            guard app.library.isPresented, window.attachedSheet?.contentView === blocked,
                  app.library.notice == notice else { fail("Blocked parent click dismissed Modules or removed a folder") }
            guard namedNativeControl(blocked, role: "AXButton", name: done)?.press() == true else {
                fail("Missing Modules Done button after blocked click")
            }
            app.wait("explicit Modules dismissal") { !app.library.isPresented && window.attachedSheet == nil }
            sheet = open()
            _ = remove.press()
            _ = dismiss.press()
            // Removal clears the notice synchronously before touching disk.
            guard app.library.notice == notice && app.library.isPresented else {
                fail("Dismissed Modules controls removed a folder or closed the new sheet")
            }
        } else {
            sheet = open()
        }
        try inspect(sheet)
        guard namedNativeControl(sheet, role: "AXButton", name: done)?.press() == true else {
            fail("Missing Modules Done button")
        }
        app.wait("dismissed Modules presentation") { !app.library.isPresented && window.attachedSheet == nil }
    }
}

@MainActor
private func verifyPendingModule(_ app: Journey, update: String? = nil, hold: String) {
    withPacksSheet(app) { sheet in
        for language in [TrainerPresentationLanguage.zhCN, .en] {
            let strings = app.localization
            strings.language = language
            let status = update.map { strings.localized("host.modules.updating", arguments: [$0]) }
                ?? strings.localized("host.modules.removing")
            let message = status + " " + strings.localized(hold)
            app.wait("localized pending module status and per-row actions in \(language)") {
                sheet.layoutSubtreeIfNeeded()
                let controls = nativeAccessibilityControls(sheet)
                func removable(_ id: String) -> Bool? {
                    controls.first { $0.role == "AXButton" && $0.identifier == "host.modules.remove." + id }?.enabled
                }
                return controls.contains { $0.text == message }
                    && controls.contains { $0.text == strings.localized("host.modules.installed") }
                    && removable(Journey.game) == (update != nil) && removable(Journey.other) == true
            }
        }
    }
}

/// Verify actual viewport reachability before and after new entries arrive.
@MainActor
private func verifyLongModuleList(_ app: Journey, _ sheet: NSView, last: NativeAccessibilityControl,
                                  insertingEarlier archive: URL) throws {
    func scroller(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap(scroller).first
    }
    guard let window = sheet.window, let scroll = scroller(sheet), let document = scroll.documentView else {
        fail("A long Modules list cannot scroll")
    }
    func visible() -> Bool {
        window.convertToScreen(scroll.convert(scroll.bounds, to: nil)).contains(last.frame)
    }
    guard !visible(), document.frame.height > scroll.contentView.bounds.height else {
        fail("The last module should start outside the viewport")
    }
    // This fixture keeps its accessory window non-key. System keyboard
    // navigation preferences determine which native views Tab can reach.
    // Instead, verify the actual scroll viewport and retained row after a
    // Finder-style earlier insertion, without taking the user's keyboard.
    let height = document.frame.height
    try Data("PK".utf8).write(to: archive)
    app.wait("an earlier insertion growing the Modules list") {
        app.row(archive.lastPathComponent) != nil && document.frame.height > height
    }
    window.displayIfNeeded()
    app.settle(0.02)
    func scrollTo(_ y: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        app.settle(0.02)
    }
    scrollTo(0)
    app.wait("scrolling back to the first modules") { !visible() }
    scrollTo(document.frame.height - scroll.contentView.bounds.height)
    app.wait("scrolling to the last module") { visible() }
}

/// The first trial schedules a check on the main queue. Give it a turn
/// during the next install, as a target probe can do while opening a page.
@MainActor
private func coldStart(_ packs: URL) throws {
    try launchListing(packs)
    try concurrentInstallAndRemove(packs)
    try reviewedInstall(packs)
    try reviewedBatchRemoval(packs)
    try damagedOwnerAlias(packs)
    try opaqueActiveRecord(packs)
    func refusal(pack: GamePackManifest.ProtocolRange) -> TrainerPackStore.Problem.Kind {
        TrainerPackStore.Problem(GamePackValidationError.incompatibleHostProtocol(pack: pack, core: .init(minimum: 3, maximum: 4))).kind
    }
    guard refusal(pack: .init(exact: 5)) == .needsNewerApp, refusal(pack: .init(exact: 2)) == .outdated else {
        fail("A pack and the App disagree on which one is old")
    }
    try protectedActiveCopy(packs)
    let store = TrainerPackStore()
    for name in ["v1", "other"] { try store.install(from: packs.appendingPathComponent(name)) }
    let incoming = store.directory.appendingPathComponent("arriving.mgtpack")
    let arriving = Mutex(true)
    let app = Journey(packs: packs) { url in
        // The first listing already captured its names. This completed
        // Finder copy must appear without a second, unrelated folder event.
        if url.deletingLastPathComponent().lastPathComponent == Journey.game + ".mgtpack",
           arriving.withLock({ pending in defer { pending = false }; return pending }) {
            try FileManager.default.copyItem(at: packs.appendingPathComponent("v1"), to: incoming)
        }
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
    app.wait("the copy that arrived during the initial listing") { app.row(incoming.lastPathComponent) != nil }
    try FileManager.default.removeItem(at: incoming)
    app.wait("the startup copy leaving") { app.row(incoming.lastPathComponent) == nil }
    try equivalentRename(app)
    // With both trials accepted, only the first visible game should start.
    guard app.application.moveGame(app.context()!, relativeTo: app.context(Journey.other)!, after: false) else {
        fail("Could not customize the sidebar before restarting")
    }
    app.quit()
    app.open(selectReference: false)
    app.wait("the preferred game opened") { app.context()?.model.state != nil }
    guard app.application.contexts.map(\.id) == [Journey.other, Journey.game],
          app.application.sidebarGames.map(\.id) == [Journey.game, Journey.other],
          app.application.selectedGameID == Journey.game, app.application.mountedGameIDs == [Journey.game],
          app.context(Journey.other)?.session.isStarted == false else {
        fail("Restoring sidebar order mounted or started the wrong game")
    }
    app.application.resetSidebarOrder()
    guard app.application.selectedGameID == Journey.game, app.context(Journey.other)?.session.isStarted == false else {
        fail("Restoring the default order changed the active game")
    }
    // Resume a first pack still on trial while opening the other recorded copy.
    let start = app.log.count
    guard let other = store.lastActive(id: Journey.other) else { fail("Missing installed pack") }
    try store.recordTrial(other.version, previous: nil, replacing: other.record)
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
    try withPacksSheet(app) { sheet in
        let strings = app.localization
        func remove(_ id: String) -> NativeAccessibilityControl? {
            namedNativeControl(sheet, role: "AXButton", name: "host.modules.remove." + id)
        }
        @MainActor func refresh() -> NativeAccessibilityControl? {
            namedNativeControl(sheet, role: "AXButton", name: strings.localized("host.refresh"))
        }
        @MainActor func warning() -> NativeAccessibilityControl? {
            namedNativeControl(sheet, role: "AXStaticText", name: strings.localized("host.modules.unavailable"))
        }
        guard let window = sheet.window, let original = remove(Journey.other), original.enabled,
              let reviewed = app.row(Journey.other), warning() == nil, refresh() == nil else {
            fail("Unexpected Modules controls before a failed scan")
        }
        let shortSize = window.frame.size
        let archives = (10...25).map { store.directory.appendingPathComponent("download-\($0).zip") }
        for url in archives.dropFirst() { try Data("PK".utf8).write(to: url) }
        let tail = archives.last!.lastPathComponent
        app.wait("the additional modules") {
            sheet.layoutSubtreeIfNeeded()
            return app.library.rows.count == archives.count + 1 && remove(tail)?.enabled == true
        }
        let retained = remove(tail)!
        try verifyLongModuleList(app, sheet, last: retained, insertingEarlier: archives[0])
        try allow(0o600)
        app.install("damaged")
        app.wait("the items that cannot be read") { unlisted() && app.library.notice != nil }
        let notice = app.library.notice
        for language in [TrainerPresentationLanguage.zhCN, .en] {
            strings.language = language
            app.wait("localized folder warning and disabled removals in \(language)") {
                sheet.layoutSubtreeIfNeeded()
                guard let warning = warning(),
                      let done = namedNativeControl(sheet, role: "AXButton", name: strings.localized("host.done")),
                      let retry = refresh(), retry.enabled else { return false }
                return window.frame.height <= 670 && [warning, done, retry].allSatisfy { window.frame.contains($0.frame) }
                    && [Journey.game, Journey.other, tail].allSatisfy { remove($0)?.enabled == false }
            }
        }
        let disabled = remove(Journey.other)!
        _ = original.press()
        guard app.library.notice == notice else { fail("Retained Remove acted on an unreadable folder") }
        try allow(0o755)
        guard refresh()?.press() == true else { fail("Could not retry the listing") }
        app.wait("recovered Modules actions") {
            sheet.layoutSubtreeIfNeeded()
            return warning() == nil && refresh() == nil && remove(Journey.other)?.enabled == true
        }
        // Even an identical listing needs newly reviewed actions. Removal
        // clears the earlier drop notice synchronously before touching disk.
        _ = original.press()
        _ = disabled.press()
        _ = retained.press()
        app.library.remove(reviewed)
        guard app.library.notice == notice, app.status(Journey.other) == .installed,
              remove(Journey.other)?.object !== original.object else {
            fail("A previous listing could remove a game after the folder recovered")
        }
        guard remove(tail)?.press() == true else { fail("The refreshed archive cannot be removed") }
        app.wait("removing the refreshed archive") { app.row(tail) == nil }
        for url in archives.dropLast() { try FileManager.default.removeItem(at: url) }
        app.wait("the compact Modules sheet") {
            guard let button = remove(Journey.other) else { return false }
            return app.library.rows.count == 2 && window.frame.size == shortSize && window.frame.contains(button.frame)
        }
    }
    guard app.application.contexts.map({ ObjectIdentifier($0) }) == games, app.copies.count == 1 else { fail("Unreadable items removed a game") }
    // Nor does a removal that was waiting go on from what the folder held before.
    let item = store.directory.appendingPathComponent("reference_pack.mgtpack")
    let note = app.context()!.toolWindows.open(id: "note", title: "Note", localization: app.localization, theme: .standard) {
        TrainerToolWindowContent { Text("note") }
    }
    try FileManager.default.removeItem(at: item)
    app.wait("the removal that waits") { app.status() == .removing(hold: .toolWindow) }
    verifyPendingModule(app, hold: "host.modules.hold.toolWindow")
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
    guard app.log[seen...].filter({ $0.contains("folder not listed") }).count == 1 else {
        fail("Repeated unreadable scans logged duplicates")
    }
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
    let removeID = "host.modules.remove.saved.zip"
    withPacksSheet(app, retainingRemoveID: removeID) { sheet in
        let archive = app.localization.localized("host.modules.refused.archive", arguments: [zip.lastPathComponent])
        let damaged = app.localization.localized("host.modules.refused.damaged", arguments: ["saved.zip"])
        app.wait("the drop notice and the refused folder are distinct") {
            sheet.layoutSubtreeIfNeeded()
            let controls = nativeAccessibilityControls(sheet)
            return controls.contains { $0.text == archive } && controls.contains { $0.text == damaged }
                && controls.contains { $0.identifier == removeID && $0.enabled }
        }
        // Keep this presentation mounted as the player replaces a directory
        // with a byte-identical copy. The displayed row must look unchanged,
        // but neither a retained button nor a stale model call owns the copy.
        @MainActor func verifyChangedRemoval(_ url: URL, rowID: String, change: () throws -> Void) rethrows {
            let buttonID = "host.modules.remove." + rowID
            guard let row = app.row(rowID), let notice = app.library.notice,
                  let old = namedNativeControl(sheet, role: "AXButton", name: buttonID)
            else { fail("Missing original removal subject: \(rowID)") }
            try change()
            app.wait("the replacement's own Remove button for \(rowID)") {
                sheet.layoutSubtreeIfNeeded()
                guard let current = app.row(rowID), current.status == row.status, current.version == row.version,
                      let button = namedNativeControl(sheet, role: "AXButton", name: buttonID) else { return false }
                return button.enabled && button.object !== old.object
            }
            _ = old.press()
            app.library.remove(row)
            guard app.library.notice == notice, FileManager.default.fileExists(atPath: url.path) else {
                fail("An obsolete Remove action accepted a replacement: \(rowID)")
            }
        }
        do {
            for (url, id) in [(saved, "saved.zip"), (item, Journey.game)] {
                try verifyChangedRemoval(url, rowID: id) {
                    guard let listed = try store.items().first(where: { $0.name == url.lastPathComponent }) else {
                        fail("Missing listed fixture: \(id)")
                    }
                    let copy = store.directory.appendingPathComponent(".replacement-" + UUID().uuidString)
                    try FileManager.default.copyItem(at: url, to: copy)
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: copy)
                    guard (try? store.remove(listed)) == nil else { fail("Removed a replacement before the scan") }
                }
            }
            // The old button for an installed game must not gain authority
            // over another copy that appeared while the sheet was open.
            let duplicate = store.directory.appendingPathComponent("another-copy.mgtpack")
            try verifyChangedRemoval(item, rowID: Journey.game) {
                try FileManager.default.copyItem(at: item, to: duplicate)
            }
            // Replace the last reviewed copy before a folder observation can
            // reach Core. A stale request must not consume the first one.
            guard let reviewed = app.row(Journey.game), reviewed.removal.targets.map(\.name) ==
                [duplicate, item].map({ Data($0.lastPathComponent.utf8) }) else { fail("Missing reviewed copies") }
            let replacement = store.directory.appendingPathComponent(".replacement-" + UUID().uuidString)
            try FileManager.default.copyItem(at: item, to: replacement)
            _ = try FileManager.default.replaceItemAt(item, withItemAt: replacement)
            app.library.notice = nil
            app.library.remove(reviewed)
            app.wait("refusal of a stale multi-copy removal") { app.library.notice?.key == "host.modules.removeFailed" }
            guard [duplicate, item].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                fail("A stale multi-copy removal deleted an earlier reviewed copy")
            }
            try FileManager.default.removeItem(at: duplicate)
            app.wait("retiring the duplicate") { app.row(duplicate.lastPathComponent) == nil }
        } catch { fail("Could not replace the mounted Modules fixtures: \(error)") }
        guard namedNativeControl(sheet, role: "AXButton", name: removeID)?.press() == true else {
            fail("Could not remove the refused fixture folder")
        }
        app.wait("the removed item") {
            app.row("saved.zip") == nil && !FileManager.default.fileExists(atPath: saved.path)
                && namedNativeControl(sheet, role: "AXButton", name: removeID) == nil
        }
    }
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

/// Pause the first source until a second action on its game has completed.
/// The other game in the original drop must still finish.
@MainActor
private func delayedDrops(_ packs: URL) throws {
    for removing in [false, true] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pack-drop-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paused = Mutex(false), resume = DispatchSemaphore(value: 0)
        let app = Journey(packs: packs, directory: directory) { url in
            if url.deletingLastPathComponent().lastPathComponent == "v1" {
                paused.withLock { $0 = true }
                guard resume.wait(timeout: .now() + 15) == .success else { fail("Earlier drop never resumed") }
            }
            return try Data(contentsOf: url)
        }
        defer { app.quit() }
        func installSecond() {
            app.install("v2")
            app.wait("completed version 2") { app.version() == "2.0.0" && app.status() == .installed }
        }
        if removing { installSecond() }
        app.install("v1", "other")
        app.wait("a drop waiting on its source") { paused.withLock { $0 } }
        if removing {
            app.remove()
            app.wait("the requested removal") { app.context() == nil && app.row(Journey.game) == nil }
        } else { installSecond() }
        resume.signal()
        app.wait("the next source in the earlier drop") { app.status(Journey.other) == .installed }
        let installed = try app.library.store.items().map { try $0.result.get().manifest }
        guard installed.filter({ $0.id == Journey.game }).map(\.packVersion) == (removing ? [] : ["2.0.0"]),
              app.version() == (removing ? nil : "2.0.0") else {
            fail("A late drop undid a later update or removal")
        }
    }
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
    // An identical spare sorts before the active item. It must neither be
    // overwritten by the drop nor take over after the update.
    let spare = app.library.store.directory.appendingPathComponent("backup.mgtpack")
    try FileManager.default.copyItem(at: app.pack("v1"), to: spare)
    app.wait("both development copies") { app.row(spare.lastPathComponent) != nil }
    let spareRow = app.row(spare.lastPathComponent)!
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
    guard app.row(spare.lastPathComponent) == spareRow else { fail("Development update replaced the spare") }
    app.library.remove(spareRow)
    app.wait("only the spare was removed") {
        app.row(spare.lastPathComponent) == nil && app.status() == .installed && fingerprint() == developmentFingerprint
    }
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
    app.wait("the incompatible update") { app.library.notice?.key == "host.modules.refused.needsNewerApp" }
    guard app.context() === first, app.status() == .installed, app.version() == "1.0.0", try contents(installed) == files else {
        fail("An incompatible pack changed the installed one")
    }

    // The player edits a save. Version 1's Worker holds the draft.
    let save = BackendDataLayout.home.appendingPathComponent("ReferencePack/Saves/Slot1.sav")
    func saved(_ gold: Int) throws -> Bool { try String(contentsOf: save, encoding: .utf8) == "name=Hero\ngold=\(gold)\n" }
    func openSave(in context: TrainerPackContext) -> (TrainerSaveEditorModel, NSWindow) {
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

    let page = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1160, height: 860),
                        styleMask: .titled, backing: .buffered, defer: false)
    page.isReleasedWhenClosed = false
    page.contentView = NSHostingView(rootView: TrainerGamePages(application: app.application)
        .trainerTheme(.standard).environmentObject(app.localization))
    page.orderBack(nil)
    func speedField(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityIdentifier() == "trainer.speed.gameSpeed.field" { return field }
        return view.subviews.lazy.compactMap(speedField).first
    }
    func editWorkbench() {
        app.wait("the selected Workbench's native editor") {
            guard let host = page.contentView else { return false }
            host.layoutSubtreeIfNeeded()
            guard let viewport = first.navigation.viewport?.workbenchViewport, viewport.window === page,
                  !viewport.isHiddenOrHasHiddenAncestor else { return false }
            return speedField(viewport)?.isEnabled == true
        }
        guard let viewport = first.navigation.viewport?.workbenchViewport, let field = speedField(viewport),
              field.enclosingScrollView === viewport, page.makeFirstResponder(field),
              (page.firstResponder as? NSTextView)?.isFieldEditor == true else {
            fail("The selected Workbench field is not being edited")
        }
    }
    editWorkbench()
    app.toggleEnabled()
    app.wait("the connection") { first.model.connected }
    func held(by hold: TrainerGameHold) -> Bool { app.status() == .updating(version: "2.0.0", hold: hold) }
    app.install("v2")
    app.wait("the connected game") { held(by: .connected) }
    verifyPendingModule(app, update: "2.0.0", hold: "host.modules.hold.connected")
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
    // The earlier manual page switch may have retired its native edit.
    // Witness the actual selected Workbench rather than a spare window.
    editWorkbench()
    app.wait("the edited page") { held(by: .editing) }
    app.setGold(14)
    app.wait("the running request") { held(by: .busy) }
    app.wait("the edited page again") { held(by: .editing) && app.value("gold") == .integer(14) }

    // An actual editor write can commit just before its Worker loses the
    // receipt. Closing the editor must not erase the context's upgrade hold.
    let (lostEditor, lostWindow) = openSave(in: first)
    _ = lostEditor.commitText(lostEditor.rows[0], text: "300", workspace: lostEditor.workspaceID)
    app.wait("the second actual draft") { lostEditor.review.count == 1 && lostEditor.canApply && !lostEditor.queryLoading }
    let data = BackendDataLayout.directory(gameID: Journey.game)
    let crash = data.appendingPathComponent("fixture-save-write-crash")
    try Data().write(to: crash)
    lostEditor.apply(baseline: lostEditor.baselineGeneration)
    app.wait("the lost editor write recorded in the context") {
        !lostEditor.applying && !first.backendStatus.busy && first.session.isRunning &&
            first.saveManager.unconfirmedWrites.count == 1
    }
    guard try saved(300), first.saveManager.unconfirmedWrites[0].operation == "host.saveEditor.applyChanges" else {
        fail("Actual editor receipt loss was not attributed to its committed write")
    }
    lostEditor.close()
    lostWindow.close()
    page.makeFirstResponder(nil)
    page.contentView = nil; page.close()
    app.wait("the closed editor still holds the update") { held(by: .saveUnconfirmed) }
    app.settle(0.5)
    let saveWriteTrace = try String(contentsOf: data.appendingPathComponent("fixture-commands"), encoding: .utf8)
    guard saveWriteTrace.components(separatedBy: "fixture_save_write_lost:").count == 2,
          first.saveManager.unconfirmedWrites.count == 1, app.context() === first else {
        fail("The closed editor's unknown write was erased or replayed")
    }

    // A typed, authenticated success for another destination is not this
    // save's receipt, even when the actual write committed.
    let (wrongEditor, wrongWindow) = openSave(in: first)
    _ = wrongEditor.commitText(wrongEditor.rows[0], text: "350", workspace: wrongEditor.workspaceID)
    app.wait("the wrong-target receipt draft") { wrongEditor.review.count == 1 && wrongEditor.canApply && !wrongEditor.queryLoading }
    try Data().write(to: data.appendingPathComponent("fixture-save-wrong-target"))
    wrongEditor.apply(baseline: wrongEditor.baselineGeneration)
    app.wait("the wrong-target receipt retained") {
        first.saveManager.unconfirmedWrites.count == 2 && !wrongEditor.applying && !first.backendStatus.busy
    }
    guard try saved(350), wrongEditor.receipt == nil,
          wrongEditor.failures["apply"]?.key == "host.save.error.applyUnconfirmed" else {
        fail("A typed receipt for another target confirmed the selected save")
    }
    wrongEditor.close()
    wrongWindow.close()
    app.wait("both closed editor writes hold the update") { held(by: .saveUnconfirmed) }

    // The Worker is lost during another save write. The game keeps each
    // independent warning until the player explicitly clears it.
    app.wait("the idle Worker before the write") { !first.backendStatus.busy }
    first.saveManager.backup()
    first.session.restart()
    app.wait("the unconfirmed write") { held(by: .saveUnconfirmed) && first.session.isRunning && !first.backendStatus.busy }
    // Outlast the last look for the end of the edit, so that only the player's click lets the update go on.
    app.settle(1.1)
    guard app.context() === first, held(by: .saveUnconfirmed), first.saveManager.unconfirmedWrites.count == 3 else {
        fail("The update took an unconfirmed write with it")
    }
    for remaining in [2, 1] {
        first.saveManager.acknowledgeUnconfirmedWrite(id: first.saveManager.unconfirmedWrites[0].id)
        guard first.saveManager.unconfirmedWrites.count == remaining, app.context() === first else {
            fail("Reviewing one save write cleared the other")
        }
    }
    first.saveManager.acknowledgeUnconfirmedWrite(id: first.saveManager.unconfirmedWrites[0].id)

    // Screen, texts and Worker change together, and only for this game.
    app.wait("version 2") { app.version() == "2.0.0" && app.status() == .installed && app.value("gifts") == .integer(0) }
    let second = app.context()!
    guard second !== first, app.localization.string("referencePack.addGold") == "Add More Gold" else { fail("Version 2 kept old texts") }
    app.addGold()
    app.wait("version 2's Worker") { app.value("gifts") == .integer(2) }
    let (reopened, reopenedWindow) = openSave(in: second)
    guard reopened.rows[0].value == .int(350), reopened.review.count == 0 else { fail("Version 2 opened another save: \(reopened.rows)") }
    reopenedWindow.close()
    // The preset saves both sides of a shortcut swap. A later reset does not change it.
    func shortcutKeys() -> [String?] { ["enabled", "addGold"].map { app.context()?.model.shortcutText($0) } }
    guard shortcutKeys() == ["⌃⌥1", "⌃⌥2"],
          second.model.setShortcut("enabled", chord: HotkeyChord.controlOptionDigit(2)!) == .applied,
          shortcutKeys() == ["⌃⌥2", "⌃⌥1"] else { fail("Two controls did not swap keys: \(shortcutKeys())") }
    var preset: Bool?
    second.model.saveProfile("Kept") { preset = $0 }
    app.wait("the saved preset") { preset == true && !second.backendStatus.busy }
    second.model.resetShortcuts()
    guard shortcutKeys() == ["⌃⌥1", "⌃⌥2"] else { fail("Shortcuts were not reset: \(shortcutKeys())") }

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
    app.logged = { if updated($0, to: "4.0.0") { try? app.lockRecord(true) } }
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

    // The App has restarted since the preset was saved. Only loading it brings its shortcuts back.
    app.wait("the idle Worker before the preset") { !app.context()!.backendStatus.busy }
    guard shortcutKeys() == ["⌃⌥1", "⌃⌥2"],
          app.context()!.model.setShortcut("addGold", chord: HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")) == .applied else {
        fail("A preset's shortcuts returned by themselves: \(shortcutKeys())")
    }
    app.context()!.model.loadProfile("Kept")
    app.wait("the preset's shortcuts") { shortcutKeys() == ["⌃⌥2", "⌃⌥1"] && !app.context()!.backendStatus.busy }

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
    app.logged = { if updated($0, to: "3.2.0") { try? app.lockRecord(true) } }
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

    // Same compiled Worker, explicit session commands: one completed
    // unconfirmed operation is not a transport fault, while a genuinely
    // blocked route permits local intent clearing and release only.
    app.install("availability")
    app.wait("the local session contract") { app.version() == "6.0.0" && app.status() == .installed }
    let available = app.context()!
    process = try start()
    func trace() -> [String] {
        let url = app.settings.deletingLastPathComponent().appendingPathComponent("fixture-commands")
        return (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }
    func count(_ command: String) -> Int { trace().filter { $0 == command }.count }
    app.wait("the idle availability Worker's first report") {
        available.model.state?.connectionMode == .attachable && !available.backendStatus.busy
    }
    if !available.model.connected { available.model.connectFromHost(reason: .manual) }
    app.wait("the attached surrogate") { available.model.connected && !available.backendStatus.busy }
    if app.value("enabled") != .bool(true) { app.toggleEnabled() }
    app.wait("durable enabled intent") { app.value("enabled") == .bool(true) && !available.backendStatus.busy }

    let fixtureRoot = app.settings.deletingLastPathComponent()
    // The dot follows this game's connection alone. Settings keep the color
    // that was observed before them, while a click on the card shows at once.
    let indicator = TrainerGameStatusIndicator(context: available)
    // Nothing that this game does may redraw the other one or the App menu.
    let unaffected = app.context(Journey.other)!, otherState = TrainerGameStatusIndicator(context: unaffected).state
    var otherRedraws = 0, menuRedraws = 0
    let otherDrawn = unaffected.objectWillChange.sink { otherRedraws += 1 }
    let menuDrawn = app.application.objectWillChange.sink { menuRedraws += 1 }
    // What the App menu reads once a game is selected.
    func trackMenu(_ context: TrainerGameContext) -> () -> Bool {
        let source = context.managementSource(localization: app.localization), told = Mutex(false)
        withObservationTracking {
            for action in source.groups.flatMap(\.actions) { _ = source.availability(of: action) }
        } onChange: { told.withLock { $0 = true } }
        return { told.withLock { $0 } }
    }
    let otherMenuChanged = trackMenu(unaffected), menuChanged = trackMenu(available)
    func colors(_ work: () -> Void, until message: String, _ ready: () -> Bool) -> Set<TrainerGameStatusIndicator.State> {
        var seen: Set<TrainerGameStatusIndicator.State> = [], reserved = false
        let observer = available.session.observeStatus { _, status in
            guard status.busy else { return }
            reserved = true
            seen.insert(indicator.state)
        }
        work()
        app.wait(message) { ready() && available.session.hasNothingPending }
        available.session.removeStatusObserver(observer)
        guard reserved else { fail("\(message) never reached the Worker") }
        return seen
    }
    // This surrogate answers 14 late. Its switch also ends the connection, so gold is the setting here.
    func checkSetting(_ gold: Int64, keeps state: TrainerGameStatusIndicator.State) {
        let before = indicator.state
        let seen = colors({ app.setGold(Double(gold)) }, until: "the setting \(gold)") { app.value("gold") == .integer(gold) }
        guard before == state, seen == [state], indicator.state == state else {
            fail("a setting changed the dot from \(before) to \(seen), then \(indicator.state); expected \(state)")
        }
    }
    checkSetting(14, keeps: .connected)
    guard colors(available.performConnectionAction, until: "a manual disconnect", { !available.model.connected }) == [.busy] else {
        fail("a manual disconnect was not shown")
    }
    checkSetting(20, keeps: .running)
    // A Connect that waits behind a read leaves only if that report still allows it.
    let connects = count("fixture_connect"), refusal = fixtureRoot.appendingPathComponent("fixture-declarative-refusal")
    try Data("host.status.incompatible".utf8).write(to: refusal)
    available.model.refresh()
    available.performConnectionAction()
    guard indicator.state == .busy else { fail("a waiting Connect was not shown") }
    app.wait("the refused Connect") { available.session.hasNothingPending && !available.model.hostActionsEnabled }
    guard count("fixture_connect") == connects, indicator.state == .running else { fail("a refused Connect was sent") }
    try FileManager.default.removeItem(at: refusal)
    available.model.refresh()
    app.wait("the withdrawn refusal") { available.session.hasNothingPending && available.model.hostActionsEnabled }
    // macOS may hold a connection until the player allows it. The App says so while it waits.
    var asked = false
    let center = available.model.services.feedback
    func watchNotice() {
        withObservationTracking { asked = asked || center.notice?.text.key == "host.connect.approval" } onChange: {
            Task { @MainActor in watchNotice() }
        }
    }
    guard available.model.approvalDelay == nil else { fail("a native game waits for no approval") }
    available.model.approvalDelay = 0
    watchNotice()
    guard colors(available.performConnectionAction, until: "a manual connect", { available.model.connected }) == [.busy],
          indicator.state == .connected else { fail("a manual connect was not shown") }
    guard asked, center.notice?.text.key != "host.connect.approval" else { fail("the wait for an approval was not shown, or stayed") }
    available.model.approvalDelay = nil
    guard otherRedraws == 0, menuRedraws == 0, TrainerGameStatusIndicator(context: unaffected).state == otherState else {
        fail("one game's work redrew the other game \(otherRedraws) times and the App menu \(menuRedraws) times")
    }
    guard menuChanged(), !otherMenuChanged() else { fail("a permission did not reach just its own game's menu") }
    otherDrawn.cancel()
    menuDrawn.cancel()
    let writes = count("set_gold")

    // The installed declaration (not a caller's interaction label) proves
    // this read cannot write. Lose the actual Worker before its first
    // reply while no mutation uncertainty exists at all.
    let initialReadWorker = available.session.lifecycleID
    let initialRevision = available.backendStatus.outcomeRevision
    let initialReadLosses = count("fixture_pure_read_lost")
    try Data().write(to: fixtureRoot.appendingPathComponent("fixture-terminal-read-crash"))
    var pureReadFailure: BackendFailure?
    available.model.send(available.model.workbench.session.refresh, operation: "host.refreshStatus",
                         interaction: .observation, announceSuccess: false, failed: { pureReadFailure = $0 })
    app.wait("replacement after the declared pure read lost its reply") {
        pureReadFailure != nil && available.session.lifecycleID != initialReadWorker && available.backendStatus.backendAvailable
            && !available.backendStatus.busy && available.model.state?.connectionMode == .attachable
            && app.value("enabled") == .bool(true)
    }
    guard pureReadFailure?.code == "backend_interrupted", pureReadFailure?.outcomeUnknown == false,
          !available.backendStatus.requiresTargetRestart, available.backendStatus.unresolvedOutcome == nil,
          available.backendStatus.outcomeRevision == initialRevision,
          count("fixture_pure_read_lost") == initialReadLosses + 1, count("set_gold") == writes else {
        fail("a declared pure read invented mutation uncertainty or replayed a write")
    }
    if !available.model.connected { available.model.connectFromHost(reason: .manual) }
    app.wait("the same target attached after pure read loss") { available.model.connected && !available.backendStatus.busy }

    app.setGold(16)
    app.wait("completed unconfirmed operation") { available.backendStatus.unresolvedOutcome != nil && !available.backendStatus.busy }
    guard !available.backendStatus.requiresTargetRestart else { fail("a completed business receipt blocked its transport") }
    available.model.refresh()
    app.wait("a new observation after the unresolved edit") { app.value("gold") == .integer(16) && !available.backendStatus.busy }
    app.setGold(18)
    app.wait("the new edit") { app.value("gold") == .integer(18) && !available.backendStatus.busy }
    guard count("set_gold") == writes + 2, available.backendStatus.unresolvedOutcome != nil else {
        fail("a new edit replayed or hid the earlier uncertain effect")
    }

    // A Worker can finish the write but fail to confirm its effect. Its own
    // receipt retires this observation before the shortcut sees the result.
    let beforeSpeed = available.backendStatus.outcomeRevision
    var sounds: [TrainerHotkeyFeedback] = [], steps: [Bool] = []
    available.model.performShortcut("increaseGameSpeed", play: { sounds.append($0) }, receipt: { steps.append($0) })
    app.wait("the unconfirmed speed receipt and read-only reconciliation") {
        !steps.isEmpty && !available.backendStatus.busy && app.value("gameSpeed")?.number == 1.1
    }
    guard steps == [false], sounds == [.unconfirmed], count("fixture_speed_unknown") == 1,
          available.backendStatus.outcomeRevision == beforeSpeed &+ 1, !available.backendStatus.requiresTargetRestart,
          available.model.services.feedback.notice?.text.key != "host.hotkeys.speedTarget" else {
        fail("unconfirmed speed write lost its feedback, claimed success, or repeated: \(sounds), \(steps)")
    }

    // A refusal about a different operation is still a rejection of this tap.
    let beforeRefusal = available.backendStatus.outcomeRevision
    available.model.performShortcut("addGold", play: { sounds.append($0) })
    app.wait("the shortcut refused due to an earlier action") {
        available.backendStatus.outcomeRevision != beforeRefusal && !available.backendStatus.busy
    }
    guard sounds == [.unconfirmed, .rejected], count("fixture_shortcut_refused") == 1,
          app.value("gold") == .integer(18) else {
        fail("an earlier outcome was attributed to a new shortcut: \(sounds)")
    }

    // An unrelated one-shot unknown must not discard the known durable
    // settings just because its first fresh observation loses the Worker.
    let beforeOneShot = available.session.lifecycleID
    let earlierWarning = available.backendStatus.unresolvedOutcome
    let earlierRevision = available.backendStatus.outcomeRevision
    let beforeReadLosses = count("fixture_pure_read_lost")
    app.setGold(19)
    app.wait("replacement after uncertain one-shot") {
        available.session.lifecycleID != beforeOneShot && available.backendStatus.backendAvailable
            && !available.backendStatus.busy && app.value("enabled") == .bool(true)
    }
    guard count("set_gold") == writes + 3, !available.backendStatus.requiresTargetRestart,
          available.backendStatus.unresolvedOutcome == earlierWarning,
          available.backendStatus.outcomeRevision == earlierRevision &+ 1,
          count("fixture_pure_read_lost") == beforeReadLosses + 1 else {
        fail("uncertain one-shot lost unrelated desired settings, replaced the original warning, invented read uncertainty, or replayed itself")
    }

    if !available.model.connected { available.model.connectFromHost(reason: .manual) }
    app.wait("fresh attachment after replacement") { available.model.connected && !available.backendStatus.busy }
    // This genuinely submitted mutation loses the transport before replying.
    // The persisted original request ID, not the next request, owns the fence.
    let withheldWorker = available.session.lifecycleID
    app.setGold(17)
    app.wait("replacement after a withheld live write on a truly blocked route") {
        available.session.lifecycleID != withheldWorker && available.backendStatus.backendAvailable
            && available.backendStatus.requiresTargetRestart && !available.backendStatus.busy
            && app.value("enabled") == .bool(true)
    }
    let blocked = fixtureRoot.appendingPathComponent("fixture-blocked")
    let originalWriteID = try String(contentsOf: blocked, encoding: .utf8)
    guard !originalWriteID.isEmpty, count("fixture_live_write_lost:" + originalWriteID) == 1,
          count("set_gold") == writes + 4 else { fail("lost write replayed or lost its durable identity") }
    let nativeReset = count("disable_all"), nativeDisconnect = count("fixture_disconnect")
    let localReset = count("fixture_local_disable_all"), localDisconnect = count("fixture_local_disconnect")
    var resetReceipt: BackendReply?
    var resetDone: Bool?
    available.model.disableAll(reply: { resetReceipt = $0 }, completion: { resetDone = $0 })
    app.wait("local intent settled") { resetDone != nil && app.value("enabled") == .bool(false) && !available.backendStatus.busy }
    let resetState = resetReceipt?.result?["workbench"] as? [String: Any]
    let resetNotice = resetState?["notice"] as? [String: Any]
    guard resetDone == true, resetNotice?["tone"] as? String == "warning",
          count("fixture_local_disable_all") == localReset + 1, count("disable_all") == nativeReset,
          available.backendStatus.unresolvedOutcome != nil else {
        fail("local intent reset claimed a game-side reset or lost the uncertainty")
    }
    // An independent intent can still be edited with no live route. Then
    // lose the Worker while clearing that intent locally. Only the idempotent
    // local clear may run once more, never the original native reset.
    app.toggleEnabled()
    app.wait("new detached intent") { app.value("enabled") == .bool(true) && !available.backendStatus.busy }
    let localCrash = app.settings.deletingLastPathComponent().appendingPathComponent("fixture-local-reset-crash")
    try Data().write(to: localCrash)
    let retryWorker = available.session.lifecycleID
    let beforeLocalRetry = count("fixture_local_disable_all")
    available.model.disableAll()
    app.wait("bounded local clear retry") {
        available.session.lifecycleID != retryWorker && available.backendStatus.backendAvailable
            && !available.backendStatus.busy && app.value("enabled") == .bool(false)
            && count("fixture_local_disable_all") == beforeLocalRetry + 2
    }
    guard count("disable_all") == nativeReset, count("stale_restore") == 0 else {
        fail("local recovery restored an older intent or repeated the native reset")
    }
    available.model.disconnectFromHost()
    app.wait("local disconnect") { !available.model.connected && !available.backendStatus.busy }
    guard count("fixture_local_disconnect") == localDisconnect + 1,
          count("fixture_disconnect") == nativeDisconnect else {
        fail("disconnect attempted a mutation over the poisoned route")
    }
    let attaches = count("fixture_connect")
    app.becomeActive()
    app.settle(0.3)
    guard count("fixture_connect") == attaches, count("set_gold") == writes + 4,
          available.model.isHeld, app.value("gold") == nil else {
        fail("passive observation replayed work, reconnected an explicitly disconnected target, or invented missing readback")
    }

    // App replacement is local teardown, not a claim of game reset.
    let quits = count("fixture_local_quit")
    let declaredRefusal = app.settings.deletingLastPathComponent().appendingPathComponent("fixture-declarative-refusal")
    let incompatible = "host.status.incompatible"
    try Data(incompatible.utf8).write(to: declaredRefusal)
    guard app.restart() == "6.0.0." else { fail("relaunch lost the active pack") }
    app.wait("fresh app, same lifetime") { app.context() != nil && !app.context()!.backendStatus.busy }
    guard count("fixture_local_quit") == quits + 1, count("fixture_disconnect") == nativeDisconnect,
          count("set_gold") == writes + 4 else { fail("App replacement reran a live mutation or skipped local quit") }
    let reopenedContext = app.context()!
    app.wait("detached Connect refusal") {
        reopenedContext.model.state?.sessionIssues?["connect"]?.key == incompatible && !reopenedContext.backendStatus.busy
    }
    guard !reopenedContext.model.localDisconnectAvailable, !reopenedContext.model.hostActionsEnabled,
          case .unavailable(let title, let reason)? = reopenedContext.model.primaryConnectionAction,
          title.key == "host.connectGame", reason.key == incompatible else {
        fail("a detached Connect refusal offered to release an unconfirmed live session")
    }
    try Data("host.status.restartRequired".utf8).write(to: declaredRefusal, options: .atomic)
    reopenedContext.model.refresh()
    // A fresh Host has not seen a failed command. The successfully projected
    // route refusal itself must expose the real sidebar local-release action.
    app.wait("local detach from a declaratively refused route") {
        reopenedContext.model.localDisconnectAvailable && reopenedContext.model.hostActionsEnabled
            && !reopenedContext.backendStatus.requiresTargetRestart && !reopenedContext.backendStatus.busy
    }
    let freshLocalDetach = count("fixture_local_disconnect"), nativeBeforeFreshDetach = count("fixture_disconnect")
    reopenedContext.performConnectionAction()
    app.wait("fresh local detach settled") {
        count("fixture_local_disconnect") == freshLocalDetach + 1 && !reopenedContext.backendStatus.busy
    }
    guard count("fixture_disconnect") == nativeBeforeFreshDetach,
          !reopenedContext.backendStatus.requiresTargetRestart else {
        fail("declarative local detach issued native work or invented a new mutation fence")
    }
    try FileManager.default.removeItem(at: declaredRefusal)
    reopenedContext.model.refresh()
    app.wait("the declaration withdrew its connect refusal") {
        !reopenedContext.backendStatus.busy && reopenedContext.model.state?.connectionMode == .attachable
            && reopenedContext.model.state?.sessionIssues?["connect"] == nil
    }
    // Send the declared connect action through the real model/Worker wire,
    // capturing its refusal to distinguish the earlier action from this new
    // request. The Reference peer deliberately cannot settle lost receipts.
    var earlierRefusal: BackendReply?
    reopenedContext.model.send(reopenedContext.model.workbench.session.connect!, operation: "host.connectGame",
                               announceSuccess: false, reply: { earlierRefusal = $0 })
    app.wait("old route acknowledged by the replacement") {
        earlierRefusal != nil && reopenedContext.backendStatus.requiresTargetRestart && !reopenedContext.backendStatus.busy
    }
    guard earlierRefusal?.failure?.earlierAction == true,
          earlierRefusal?.failure?.earlierRequestID == originalWriteID,
          earlierRefusal?.requestID != originalWriteID,
          reopenedContext.backendStatus.unresolvedOutcome != nil,
          try String(contentsOf: blocked, encoding: .utf8) == originalWriteID,
          count("fixture_live_write_lost:" + originalWriteID) == 1 else {
        fail("replacement App invented a fresh unknown, erased the original identity, or replayed the old write")
    }
    // The fixture marker is state of this simulated game, not the shipped
    // trainer data. Retire it only after that game's verified process exit.
    exit(process)
    try FileManager.default.removeItem(at: app.settings.deletingLastPathComponent().appendingPathComponent("fixture-blocked"))
    try FileManager.default.removeItem(at: app.settings.deletingLastPathComponent().appendingPathComponent("fixture-intent-cleared"))
    process = try start()
    app.wait("the verified replacement released admission") {
        !reopenedContext.backendStatus.requiresTargetRestart && !reopenedContext.backendStatus.busy
            && (reopenedContext.model.connected || reopenedContext.model.connectionMode == .attachable)
    }
    if !reopenedContext.model.connected { reopenedContext.model.connectFromHost(reason: .manual) }
    app.wait("the replacement game attached") { reopenedContext.model.connected && !reopenedContext.backendStatus.busy }
    guard count("set_gold") == writes + 4 else { fail("target replacement replayed an old edit") }

    // Disable All commits durable intent but loses the Worker before the
    // receipt. The discarded previous setting must not be sent to its
    // replacement, even though the game-side cleanup is unconfirmed.
    if app.value("enabled") != .bool(true) { app.toggleEnabled() }
    app.wait("intent before lost Disable All") { app.value("enabled") == .bool(true) && !reopenedContext.backendStatus.busy }
    try Data().write(to: fixtureRoot.appendingPathComponent("fixture-reset-crash"))
    let beforeReset = count("disable_all"), resetWorker = reopenedContext.session.lifecycleID
    reopenedContext.model.disableAll()
    app.wait("replacement after lost Disable All") {
        reopenedContext.session.lifecycleID != resetWorker && reopenedContext.backendStatus.backendAvailable
            && !reopenedContext.backendStatus.busy && app.value("enabled") == .bool(false)
    }
    guard count("disable_all") == beforeReset + 1 && count("stale_restore") == 0,
          try String(contentsOf: fixtureRoot.appendingPathComponent("fixture-intent-cleared"), encoding: .utf8) == "disabled" else {
        fail("a lost Disable All response restored stale enable intent or replayed cleanup")
    }
    exit(process)

    // A newer App's record and copies stay, whatever happens to the item. That App may have left its code in the game.
    let future = Data("{\"schemaVersion\":2,\"version\":\"9.0.0-0000000000000000\"}".utf8), copies = app.copies
    try future.write(to: app.record)
    func untouched() throws -> Bool { try Data(contentsOf: app.record) == future && app.copies == copies }
    app.remove()
    app.wait("the removal beside a newer record") { app.context() == nil }
    guard try untouched() else { fail("Removing the pack took a newer record") }
    app.install("v2")
    app.wait("the refused pack") { app.status("reference_pack.mgtpack") == app.refused("needsNewerApp") }
    _ = app.restart()
    app.wait("the refused pack after a restart") { app.status("reference_pack.mgtpack") == app.refused("needsNewerApp") }
    guard try untouched(), app.context() == nil, app.status(Journey.other) != nil else { fail("A newer record was changed") }
}

/// The log line of an accepted update. A busy Worker first logs "not updated from ... to ...".
private func updated(_ line: String, to version: String) -> Bool {
    line.contains("Game pack \(Journey.game) updated from ") && line.contains(" to \(version)")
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

    // Shortcut changes last until the App closes and move to an accepted version by ID. What
    // earlier versions of Core stored stays as it is for a return to them, and has no effect.
    let own = HotkeyChord(keyCode: 5, modifiers: 0, keyLabel: "G")
    let another = HotkeyChord(keyCode: 4, modifiers: 0, keyLabel: "H")
    let attempted = HotkeyChord(keyCode: 6, modifiers: 0, keyLabel: "Z")
    let prefix = Journey.game + ".shortcut."
    let stored: [String: Any] = [
        prefix + "layoutVersion": 1, prefix + "enabled": HotkeyChord(keyCode: 7, modifiers: 0, keyLabel: "X").payload,
        prefix + "addGold": attempted.payload, prefix + "retiredBinding": own.payload,
    ]
    for (key, value) in stored { UserDefaults.standard.set(value, forKey: key) }
    defer { for key in stored.keys { UserDefaults.standard.removeObject(forKey: key) } }
    func expectKeys(_ expected: [String?], _ milestone: String) {
        let keys = ["enabled", "addGold"].map { app.context()?.model.shortcutText($0) }
        guard keys == expected else { fail("Wrong shortcuts, \(milestone): \(keys)") }
        let current = stored.keys.reduce(into: [String: Any]()) { $0[$1] = UserDefaults.standard.object(forKey: $1) }
        guard NSDictionary(dictionary: current) == NSDictionary(dictionary: stored) else {
            fail("Earlier shortcut preferences changed, \(milestone): \(current)")
        }
    }
    func assign(_ id: String, _ chord: HotkeyChord) {
        guard app.context()?.model.setShortcut(id, chord: chord) == .applied else { fail("\(id) did not take \(chord.displayText)") }
    }
    let pageOrder = ["⌃⌥1", "⌃⌥2"]

    // A first version that never starts is not installed, also after a restart, and gives way to one that does.
    app.install("broken_shortcuts")
    app.wait("a trial of a pack with its own shortcut order") { app.status() == .starting && app.recorded("3.0.0", onTrial: true) }
    expectKeys(pageOrder, "first trial")
    assign("enabled", attempted)
    app.wait("the broken first version") { app.status() == app.notStarted("3.0.0") }
    guard app.recorded("3.0.0", onTrial: true) else { fail("A version that never started was recorded as working") }
    // An item that changes only while Core copies it is tried again once it is back.
    let passing = PassingChange(Journey.other, app.pack("taking"))
    app.readManifest = { try passing.read($0) }
    _ = app.restart()
    app.wait("the broken first version again") { app.status() == app.notStarted("3.0.0") }
    guard app.recorded("3.0.0", onTrial: true) else { fail("A version that never started was recorded as working") }
    app.install("v1", "other")
    app.wait("version 1") { app.version() == "1.0.0" && app.recorded("1.0.0") }
    expectKeys(pageOrder, "accepted version 1")
    assign("enabled", own)
    assign("addGold", another)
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
    expectKeys(pageOrder, "restarted App")
    assign("enabled", own)
    assign("addGold", another)
    try app.lockRecord(false)
    app.wait("version 2") { app.version() == "2.0.0" && app.status() == .installed && app.recorded("2.0.0") && app.copies.count == 1 }
    expectKeys(["G", "H"], "accepted version 2")

    // The previous version keeps its text prefix during a trial, and a refused return is tried again.
    let other = app.context(Journey.other)!
    app.install("moved")
    app.wait("the trial") { app.status() == .starting && app.version() == "3.1.0" }
    expectKeys(["G", "H"], "trial")
    assign("enabled", attempted)
    app.install("taking")
    app.wait("the pack that wants the prefix") { app.status(Journey.other) == .updating(version: "2.0.0", hold: nil) }
    guard app.localization.registerModulePresentation(prefix: "referencePack.", resolver: { key, _, _ in key }) else { fail("The prefix was taken") }
    app.wait("the refused return") { app.log.contains { $0.contains("cannot return to 2.0.0") } }
    guard app.version() == "3.1.0", app.status() == app.notStarted("3.1.0"), app.context(Journey.other) === other else {
        fail("The return was given up: \(app.library.rows)")
    }
    app.localization.unregisterModulePresentation(prefix: "referencePack.")
    app.application.lifecycleChanges.send()
    app.wait("the return to version 2") { app.version() == "2.0.0" && app.status() == app.notStarted("3.1.0") && app.value("gifts") == .integer(0) }
    expectKeys(["G", "H"], "rejected trial with an edit")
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

    // A failed Worker cannot return until Core can record the previous
    // version. The failed durable write must not schedule its own next attempt.
    var blockedRollback = false
    let failureLogStart = app.log.count
    app.logged = { line in
        guard !blockedRollback, updated(line, to: "3.0.0") else { return }
        blockedRollback = true
        try! app.lockRecord(true)
    }
    app.install("broken_shortcuts")
    app.wait("rollback refused by the immutable active record") {
        blockedRollback && app.version() == "3.0.0"
            && app.recorded("3.0.0", onTrial: true)
            && app.log.dropFirst(failureLogStart).contains { $0.contains("cannot return to 2.0.0") }
    }
    // Outlast the one trial deadline. A repeating rollback/finish notification
    // (rather than any real change) kept this App continually active.
    app.settle()
    guard app.version() == "3.0.0", app.recorded("3.0.0", onTrial: true) else {
        fail("An unrecorded rollback was installed")
    }
    app.logged = nil
    try app.lockRecord(false)
    // The broken item is still in the folder after a restart. The version that worked opens first.
    app.wait("the rollback") { app.version() == "2.0.0" && app.status() == app.notStarted("3.0.0") }
    expectKeys(["G", "H"], "rollback")
    guard app.restart() == "2.0.0." else { fail("A version that never started replaced the working one") }
    app.wait("the second rollback") { app.version() == "2.0.0" && app.status() == app.notStarted("3.0.0") }
    expectKeys(pageOrder, "rollback after a restart")
    assign("enabled", own)
    assign("addGold", another)

    // Even a real successful greeting is not authority until Core records
    // the acceptance. Hold the actual record immutable through the greeting.
    var keptTrial = false
    app.logged = { line in
        guard !keptTrial, line.contains("Game pack " + Journey.game + " updated from") else { return }
        keptTrial = true
        try! app.lockRecord(true)
    }
    app.install("good_shortcuts")
    app.wait("a greeted version that is not recorded") {
        keptTrial && app.recorded("5.0.0", onTrial: true) &&
        app.context()?.backendStatus.backendProtocolVersion != nil
    }
    expectKeys(["G", "H"], "greeted trial")
    assign("enabled", another)
    app.logged = nil
    try app.lockRecord(false)
    // An accepted version keeps the edits of its trial, for the versions after it too.
    app.wait("the accepted trial") { app.status() == .installed && app.recorded("5.0.0") }
    expectKeys(["H", "G"], "accepted trial with a swap")
    app.install("v2")
    app.wait("the version after it") { app.status() == .installed && app.recorded("2.0.0") }
    expectKeys(["H", "G"], "another accepted version")
    _ = app.restart()
    app.wait("the last version again") { app.status() == .installed && app.recorded("2.0.0") }
    expectKeys(pageOrder, "last restart")
}

/// Keep the fixture inactive so it does not take the keyboard.
private final class JourneyApplication: NSApplication {
    override var isActive: Bool { false }
}

@main
struct PackRootJourney {
    @MainActor
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "declared" {
            try DeclaredPackJourney.main()
            return
        }
        JourneyApplication.shared.setActivationPolicy(.accessory)
        prepareNativeFixture()
        let packs = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        if CommandLine.arguments[1] == "hold-copy" {
            try holdCopy(packs)
        } else if CommandLine.arguments[1] == "startup" {
            try coldStart(packs)
            try delayedDrops(packs)
        } else {
            let app = Journey(packs: packs)
            switch CommandLine.arguments[1] {
            case "changes": try changes(app, game: CommandLine.arguments[3])
            case "recovery": try recovery(app)
            case let name: fail("unknown journey \(name)")
            }
            app.quit()
        }
        print("pack_\(CommandLine.arguments[1])_journey_ok")
    }
}
