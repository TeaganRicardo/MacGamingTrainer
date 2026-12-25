import AppKit
import Combine
import Foundation

/// Keeps the games in the App the same as the packs in the Modules folder.
///
/// A change waits for its own game's idle moment and for nothing else. Until
/// then the version in use keeps running from Core's copy.
@MainActor
package final class TrainerPackLibrary: ObservableObject {
    package enum Status: Equatable {
        case installed
        /// Its Worker has not greeted the Host yet.
        case starting
        /// Another version is ready and takes over once `hold` ends.
        case updating(version: String, hold: TrainerGameHold?)
        case removing(hold: TrainerGameHold?)
        case refused(TrainerTextToken)
    }

    package struct Row: Identifiable, Equatable {
        package let id: String
        package let gameID: String?
        package let name: String
        package let version: String?
        package let status: Status
        /// Technical detail for the tooltip and the log.
        package let detail: String?
    }

    @Published package private(set) var rows: [Row] = []
    /// Why the last dropped item was not installed.
    @Published package var notice: TrainerTextToken?
    @Published package var isPresented = false

    let store: TrainerPackStore
    private let application: TrainerApplicationCoordinator
    private let log: (String) -> Void
    private var watcher: TrainerFolderWatcher?
    private var changes: AnyCancellable?

    private var items: [TrainerPackStore.Item] = []
    private var active: [String: TrainerPackStore.Version] = [:]
    /// Versions that did not start, by fingerprint. The same content is not tried again.
    private var failed: [String: TrainerTextToken] = [:]
    /// A version that has not proved itself. Until Core has recorded that its
    /// Worker greeted the Host, the previous version and its copy stay available.
    private struct Trial {
        enum Phase { case starting, greeted, failed }
        /// The version to return to. A first installation has none.
        var previous: TrainerPackStore.Version?
        let deadline: Date
        var phase = Phase.starting
    }
    private var trials: [String: Trial] = [:]
    private var changing = false
    private var scanning = false
    private var scanAgain = false
    private var recheck = false
    private var logged: Set<String> = []
    /// How long a new version has to greet the Host before the previous one returns.
    private let trialSeconds: TimeInterval

    package init(application: TrainerApplicationCoordinator, store: TrainerPackStore = TrainerPackStore(),
                 trialSeconds: TimeInterval = 15,
                 log: @escaping (String) -> Void = { NSLog("%@", $0) }) {
        self.application = application
        self.store = store
        self.trialSeconds = trialSeconds
        self.log = log
    }

    /// Open the installed packs, then follow the folder.
    package func start() {
        items = store.items()
        openAtLaunch()
        reconcile()
        changes = application.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, !self.trials.isEmpty || self.rows.contains(where: { $0.status.isPending }) else { return }
            self.reconcile()
        }
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        watcher = TrainerFolderWatcher(store.directory) { [weak self] in self?.scan() }
    }

    // MARK: Player actions

    package func install(_ sources: [URL]) {
        let store = store
        Task { [weak self] in
            for source in sources {
                let problem = await Task.detached { () -> TrainerPackStore.Problem? in
                    do { try store.install(from: source); return nil } catch { return .init(error) }
                }.value
                guard let self else { return }
                if let problem {
                    self.log("Game pack \(source.lastPathComponent) not installed: \(problem)")
                    self.notice = problem.token(source.lastPathComponent)
                } else { self.notice = nil }
            }
            self?.scan()
        }
    }

    package func remove(_ row: Row) {
        let names = items.filter { item in
            guard let id = row.gameID else { return item.name == row.id }
            // A damaged item of a running game no longer says which game it is.
            return item.candidate?.manifest.id == id || item.name == active[id]?.item
        }.map(\.name)
        do {
            for name in names { try store.removeItem(name) }
            notice = nil
        } catch {
            log("Game pack \(row.id) not removed: \(error)")
            notice = TrainerTextToken(key: "host.modules.removeFailed", arguments: [row.name])
        }
        scan()
    }

    package func showFolder() { NSWorkspace.shared.open(store.directory) }

    // MARK: Folder

    private func scan() {
        guard !scanning else { scanAgain = true; return }
        scanning = true
        let store = store
        Task { [weak self] in
            let items = await Task.detached { store.items() }.value
            guard let self else { return }
            self.scanning = false
            self.items = items
            self.reconcile()
            if self.scanAgain { self.scanAgain = false; self.scan() }
        }
    }

    /// The usable item of each game. The highest version wins; a tie keeps the one in use.
    private var candidates: [String: TrainerPackStore.Candidate] {
        Dictionary(grouping: items.compactMap(\.candidate), by: \.manifest.id).compactMapValues { offered in
            offered.max { first, second in
                let order = first.manifest.packVersion.compare(second.manifest.packVersion, options: .numeric)
                if order != .orderedSame { return order == .orderedAscending }
                let current = active[first.manifest.id]
                func rank(_ offer: TrainerPackStore.Candidate) -> Int {
                    offer.fingerprint != current?.fingerprint ? 0 : offer.item != current?.item ? 1 : 2
                }
                return rank(first) < rank(second)
            }
        }
    }

    // MARK: Changes

    /// Open the version that worked last, then let `reconcile` update it like at
    /// any other time: a new version has not proved itself yet, a game left
    /// running can still hold the old code, and an item can be half copied.
    private func openAtLaunch() {
        let candidates = candidates
        for id in store.lastActiveIDs() where application.context(id: id) == nil {
            guard let last = store.lastActive(id: id) else { continue }
            if candidates[id] != nil || items.contains(where: { $0.name == last.item })
                || last.holdsGameCode && TrainerTargetProcessMonitor(last.manifest).isRunning {
                if open(last) { store.discardCopies(id: id, keeping: last) }
            } else {
                store.discardCopies(id: id)
            }
        }
    }

    private func reconcile() {
        settleTrials()
        guard !changing, !application.terminationRequested else { publish(); return }
        let candidates = candidates
        for id in Set(active.keys).union(candidates.keys).sorted() where trials[id].map({ $0.phase == .failed }) ?? true {
            guard let current = active[id] else {
                if let next = candidates[id], failed[next.fingerprint] == nil, !needsReservedPrefix(next) { install(next) }
                continue
            }
            if let next = candidates[id] {
                if next.fingerprint == current.fingerprint { follow(next, renamedFrom: current); continue }
                guard failed[next.fingerprint] == nil, !needsReservedPrefix(next),
                      hold(id, current, next) == nil else { continue }
                replace(id, current, with: next)
            } else if !items.contains(where: { $0.name == current.item }) {
                guard hold(id, current, nil) == nil else { continue }
                remove(id)
            }
            if changing { break }
        }
        publish()
    }

    /// Why this game cannot change now. Another game never appears here.
    private func hold(_ id: String, _ current: TrainerPackStore.Version, _ next: TrainerPackStore.Candidate?) -> TrainerGameHold? {
        if let hold = application.hold(on: id) { return hold }
        // Removing counts too: the next version would meet the same game process.
        let changesGameCode = next.map { current.manifest.changesResidentCode(to: $0.manifest) } ?? current.holdsGameCode
        return changesGameCode && application.targetIsRunning(id) ? .gameRunning : nil
    }

    /// A game on trial may still return to its previous version, which needs its text prefix back.
    private func needsReservedPrefix(_ next: TrainerPackStore.Candidate) -> Bool {
        let prefix = next.manifest.capabilities.presentationKeyPrefix
        return trials.contains { id, trial in
            guard id != next.manifest.id, let previous = trial.previous else { return false }
            return TrainerLocalizationStore.prefixOverlaps(prefix, previous.manifest.capabilities.presentationKeyPrefix)
        }
    }

    /// The player renamed the item. Its content is already in use.
    private func follow(_ item: TrainerPackStore.Candidate, renamedFrom current: TrainerPackStore.Version) {
        guard item.item != current.item else { return }
        let renamed = TrainerPackStore.Version(manifest: current.manifest, fingerprint: current.fingerprint,
                                               item: item.item, directory: current.directory)
        active[current.manifest.id] = renamed
        guard trials[current.manifest.id] == nil else { return }
        do { try store.recordActive(renamed) } catch { log("Game pack \(item.item): \(error)") }
    }

    private func recheckSoon() {
        guard !recheck else { return }
        recheck = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.recheck = false
            self?.reconcile()
        }
    }

    private func install(_ candidate: TrainerPackStore.Candidate) {
        do {
            if open(try store.prepare(candidate)) { tryOut(candidate.manifest.id, returningTo: nil) }
        } catch { fail(candidate.fingerprint, candidate.item, error) }
    }

    /// Core's copy, verified again, or an error if it is no longer that version.
    private func pack(_ version: TrainerPackStore.Version) throws -> TrainerGamePack {
        let pack = try TrainerGamePack(verifying: version.directory, name: version.name)
        guard pack.location.manifest == version.manifest else {
            throw GamePackValidationError.unreadableManifest("Core's copy is another version.")
        }
        return pack
    }

    private func open(_ version: TrainerPackStore.Version) -> Bool {
        let id = version.manifest.id
        do {
            let pack = try pack(version)
            if let refusal = application.addGame(TrainerModuleVersion(pack)) {
                // The player may still cancel a quit; that says nothing about the pack.
                if refusal == .quitting || refusal == .anotherChangeRunning { recheckSoon(); return false }
                failed[version.fingerprint] = refusal.token
                log("Game pack \(version.item) refused: \(id) \(version.manifest.packVersion), \(refusal).")
                return false
            }
            active[id] = version
            log("Game pack \(version.item) opened: \(id) \(version.manifest.packVersion).")
            return true
        } catch {
            fail(version.fingerprint, version.item, error)
            return false
        }
    }

    private func replace(_ id: String, _ current: TrainerPackStore.Version, with candidate: TrainerPackStore.Candidate) {
        do {
            let next = try store.prepare(candidate)
            let pack = try pack(next)
            changing = true
            application.replaceGame(with: TrainerModuleVersion(pack)) { [self] refusal in
                changing = false
                guard refusal == nil else {
                    if refusal == .presentationPrefix { failed[candidate.fingerprint] = refusal!.token }
                    log("Game pack \(id) update waits: \(refusal!).")
                    return
                }
                active[id] = next
                log("Game pack \(id) updated from \(current.name) to \(next.name).")
                // A version that did not start is nothing to return to.
                tryOut(id, returningTo: trials[id].map(\.previous) ?? current)
            }
        } catch { fail(candidate.fingerprint, candidate.item, error) }
    }

    private func tryOut(_ id: String, returningTo previous: TrainerPackStore.Version?) {
        trials[id] = Trial(previous: previous, deadline: Date().addingTimeInterval(trialSeconds))
        application.context(id: id)?.startBackendIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + trialSeconds + 0.1) { [weak self] in self?.reconcile() }
        DispatchQueue.main.async { [weak self] in self?.reconcile() }
    }

    private func settleTrials() {
        for id in trials.keys.sorted() where !changing {
            guard let trial = trials[id], let current = active[id],
                  let status = application.context(id: id)?.backendStatus else { trials[id] = nil; continue }
            if trial.phase == .greeted || status.backendProtocolVersion != nil && status.protocolCompatible {
                trials[id]!.phase = .greeted
                failed[current.fingerprint] = nil
                accept(id, current)
                continue
            }
            if trial.phase == .starting {
                guard status.isStartFailure || !status.protocolCompatible || Date() >= trial.deadline else { continue }
                trials[id]!.phase = .failed
                failed[current.fingerprint] = TrainerTextToken(key: "host.modules.refused.notStarted",
                                                               arguments: [current.manifest.packVersion])
                log("Game pack \(id) \(current.name) did not start: \(status.errorCode ?? "no greeting").")
            }
            guard let previous = trial.previous else { continue }
            guard application.hold(on: id) == nil else { recheckSoon(); continue }
            goBack(id, to: previous)
        }
    }

    /// Record the version before anything the previous one needs is removed. A
    /// failed record keeps the trial, so the next look tries again.
    private func accept(_ id: String, _ version: TrainerPackStore.Version) {
        do {
            try store.recordActive(version)
            store.discardCopies(id: id, keeping: version)
        } catch is TrainerPackStore.NewerRecord {
            log("Game pack \(id): a newer App keeps the record of this game. It stays as it is.")
        } catch {
            logOnce("Game pack \(id) \(version.name) not recorded: \(error.localizedDescription)")
            return
        }
        trials[id] = nil
    }

    /// The trial ends only when the previous version is back.
    private func goBack(_ id: String, to previous: TrainerPackStore.Version) {
        guard let pack = try? pack(previous) else {
            log("Game pack \(id) \(previous.name) is no longer intact.")
            trials[id]!.previous = nil
            return
        }
        changing = true
        application.replaceGame(with: TrainerModuleVersion(pack)) { [self] refusal in
            changing = false
            if let refusal {
                logOnce("Game pack \(id) cannot return to \(previous.name) yet: \(refusal).")
                return
            }
            log("Game pack \(id) returned to \(previous.name).")
            active[id] = previous
            trials[id] = nil
            store.discardCopies(id: id, keeping: previous)
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        }
    }

    private func remove(_ id: String) {
        changing = true
        application.removeGame(id: id) { [self] refusal in
            changing = false
            guard refusal == nil else { return }
            active[id] = nil
            trials[id] = nil
            store.discardCopies(id: id)
            log("Game pack \(id) removed.")
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        }
    }

    private func fail(_ fingerprint: String, _ item: String, _ error: Error) {
        failed[fingerprint] = TrainerPackStore.Problem(error).token(item)
        log("Game pack \(item) refused: \(error)")
    }

    private func logOnce(_ line: String) {
        if logged.insert(line).inserted { log(line) }
    }

    private func logOnce(_ item: String, _ problem: TrainerPackStore.Problem) {
        logOnce("Game pack \(item) refused: \(problem)")
    }

    // MARK: Presentation

    private func publish() {
        let candidates = candidates
        var next: [Row] = active.keys.sorted().map { id in
            let current = active[id]!
            var status = Status.installed
            var detail: String?
            if trials[id]?.phase == .starting { status = .starting }
            else if let offered = candidates[id] {
                if let reason = failed[offered.fingerprint] { status = .refused(reason) }
                else if offered.fingerprint != current.fingerprint {
                    status = .updating(version: offered.manifest.packVersion, hold: hold(id, current, offered))
                }
            } else if let item = items.first(where: { $0.name == current.item }) {
                if case .failure(let problem) = item.result {
                    status = .refused(problem.token(item.name))
                    detail = problem.description
                    logOnce(item.name, problem)
                }
            } else { status = .removing(hold: hold(id, current, nil)) }
            return Row(id: id, gameID: id, name: current.manifest.displayName, version: current.manifest.packVersion,
                       status: status, detail: detail)
        }
        for item in items where !active.values.contains(where: { $0.item == item.name }) {
            switch item.result {
            case .failure(let problem):
                next.append(Row(id: item.name, gameID: nil, name: item.name, version: nil,
                                status: .refused(problem.token(item.name)), detail: problem.description))
                logOnce(item.name, problem)
            case .success(let candidate):
                let reason = candidates[candidate.manifest.id]?.item == item.name ? failed[candidate.fingerprint]
                    : TrainerTextToken(key: "host.modules.refused.otherCopy")
                guard let reason else { continue }
                next.append(Row(id: item.name, gameID: nil, name: candidate.manifest.displayName,
                                version: candidate.manifest.packVersion, status: .refused(reason), detail: item.name))
            }
        }
        if rows != next { rows = next }
        // Nothing announces the end of an edit.
        if next.contains(where: { $0.status.hold == .editing }) { recheckSoon() }
    }
}

extension TrainerPackLibrary.Status {
    var hold: TrainerGameHold? {
        switch self {
        case .updating(_, let hold), .removing(let hold): hold
        case .installed, .starting, .refused: nil
        }
    }

    var isPending: Bool {
        switch self {
        case .updating, .removing: true
        case .installed, .starting, .refused: false
        }
    }
}

private extension TrainerPackStore.Item {
    var candidate: TrainerPackStore.Candidate? { try? result.get() }
}

private extension TrainerPackStore.Problem {
    func token(_ item: String) -> TrainerTextToken {
        TrainerTextToken(key: kind == .incompatible ? "host.modules.refused.incompatible" : "host.modules.refused.damaged",
                         arguments: [item])
    }
}

private extension TrainerGameChangeRefusal {
    var token: TrainerTextToken {
        TrainerTextToken(key: self == .alreadyInstalled ? "host.modules.refused.builtIn" : "host.modules.refused.conflict")
    }
}

private extension TrainerTargetProcessMonitor {
    convenience init(_ manifest: GamePackManifest) {
        let target = manifest.targetApplication
        self.init(processName: target.processName, bundleIdentifier: target.bundleIdentifier,
                  executablePathSuffix: target.executablePathSuffix ?? "")
    }
}

/// Reports changes anywhere below a folder, once per burst.
final class TrainerFolderWatcher {
    private var stream: FSEventStreamRef?
    private let changed: () -> Void

    init(_ folder: URL, changed: @escaping @MainActor () -> Void) {
        self.changed = { MainActor.assumeIsolated(changed) }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, count, paths, _, _ in
            guard let info else { return }
            // Core's own copies live below the same folder.
            let changedPaths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            guard count == 0 || changedPaths.contains(where: { !$0.contains("/.active") && !$0.contains("/.incoming-") }) else { return }
            Unmanaged<TrainerFolderWatcher>.fromOpaque(info).takeUnretainedValue().changed()
        }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
