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
    private var trial: (id: String, previous: TrainerPackStore.Version, deadline: Date)?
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
            guard let self, self.trial != nil || self.rows.contains(where: { $0.status.isPending }) else { return }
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
        let names = items.filter { $0.name == row.id || row.gameID != nil && $0.candidate?.manifest.id == row.gameID }.map(\.name)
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
                return second.fingerprint == active[second.manifest.id]?.fingerprint
            }
        }
    }

    // MARK: Changes

    /// Before any game is open. A game that was left running can still hold the
    /// code of the version that was in use, and an item can be half copied.
    private func openAtLaunch() {
        let candidates = candidates
        for id in store.lastActiveIDs() where application.context(id: id) == nil {
            guard let last = store.lastActive(id: id) else { continue }
            if let next = candidates[id] {
                guard next.fingerprint != last.fingerprint, last.manifest.changesResidentCode(to: next.manifest),
                      TrainerTargetProcessMonitor(last.manifest).isRunning else { continue }
                open(last)
            } else if items.contains(where: { $0.name == last.item }) {
                open(last)
            } else {
                store.discardCopies(id: id)
            }
        }
    }

    private func reconcile() {
        settleTrial()
        guard !changing, trial == nil, !application.terminationRequested else { publish(); return }
        let candidates = candidates
        for id in Set(active.keys).union(candidates.keys).sorted() {
            guard let current = active[id] else {
                if let next = candidates[id], failed[next.fingerprint] == nil { install(next) }
                continue
            }
            if let next = candidates[id] {
                guard next.fingerprint != current.fingerprint, failed[next.fingerprint] == nil,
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
        if let next, current.manifest.changesResidentCode(to: next.manifest), application.targetIsRunning(id) { return .gameRunning }
        return nil
    }

    private func install(_ candidate: TrainerPackStore.Candidate) {
        do { open(try store.prepare(candidate)) }
        catch { fail(candidate.fingerprint, candidate.item, error) }
    }

    private func open(_ version: TrainerPackStore.Version) {
        let id = version.manifest.id
        do {
            let pack = try TrainerGamePack(verifying: version.directory, name: version.name)
            if let refusal = application.addGame(TrainerModuleVersion(pack)) {
                failed[version.fingerprint] = refusal.token
                log("Game pack \(version.item) refused: \(id) \(version.manifest.packVersion), \(refusal).")
                return
            }
            active[id] = version
            try store.recordActive(version)
            store.discardCopies(id: id, keeping: version)
            log("Game pack \(version.item) opened: \(id) \(version.manifest.packVersion).")
        } catch { fail(version.fingerprint, version.item, error) }
    }

    private func replace(_ id: String, _ current: TrainerPackStore.Version, with candidate: TrainerPackStore.Candidate) {
        do {
            let next = try store.prepare(candidate)
            let pack = try TrainerGamePack(verifying: next.directory, name: next.name)
            changing = true
            application.replaceGame(with: TrainerModuleVersion(pack)) { [self] refusal in
                changing = false
                guard refusal == nil else {
                    log("Game pack \(id) update waits: \(refusal!).")
                    return
                }
                active[id] = next
                log("Game pack \(id) updated from \(current.name) to \(next.name).")
                // The previous copy stays until the new Worker has greeted the Host.
                trial = (id, current, Date().addingTimeInterval(trialSeconds))
                application.context(id: id)?.startBackendIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + trialSeconds + 0.1) { [weak self] in self?.reconcile() }
                DispatchQueue.main.async { [weak self] in self?.reconcile() }
            }
        } catch { fail(candidate.fingerprint, candidate.item, error) }
    }

    private func settleTrial() {
        guard !changing, let trial, let next = active[trial.id], let context = application.context(id: trial.id) else { return }
        let status = context.backendStatus
        if status.backendProtocolVersion != nil, status.protocolCompatible {
            self.trial = nil
            do { try store.recordActive(next) } catch { log("Game pack \(trial.id): \(error)") }
            store.discardCopies(id: trial.id, keeping: next)
        } else if status.isStartFailure || !status.protocolCompatible || Date() >= trial.deadline {
            guard application.hold(on: trial.id) == nil,
                  let pack = try? TrainerGamePack(verifying: trial.previous.directory, name: trial.previous.name) else { return }
            self.trial = nil
            failed[next.fingerprint] = TrainerTextToken(key: "host.modules.refused.notStarted", arguments: [next.manifest.packVersion])
            log("Game pack \(trial.id) \(next.name) did not start: \(status.errorCode ?? "no greeting"). Returning to \(trial.previous.name).")
            changing = true
            application.replaceGame(with: TrainerModuleVersion(pack)) { [self] refusal in
                changing = false
                if refusal == nil {
                    active[trial.id] = trial.previous
                    store.discardCopies(id: trial.id, keeping: trial.previous)
                }
                DispatchQueue.main.async { [weak self] in self?.reconcile() }
            }
        }
    }

    private func remove(_ id: String) {
        changing = true
        application.removeGame(id: id) { [self] refusal in
            changing = false
            guard refusal == nil else { return }
            active[id] = nil
            store.discardCopies(id: id)
            log("Game pack \(id) removed.")
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        }
    }

    private func fail(_ fingerprint: String, _ item: String, _ error: Error) {
        failed[fingerprint] = TrainerPackStore.Problem(error).token(item)
        log("Game pack \(item) refused: \(error)")
    }

    private func logOnce(_ item: String, _ problem: TrainerPackStore.Problem) {
        if logged.insert(item + problem.description).inserted { log("Game pack \(item) refused: \(problem)") }
    }

    // MARK: Presentation

    private func publish() {
        let candidates = candidates
        var next: [Row] = active.keys.sorted().map { id in
            let current = active[id]!
            var status = Status.installed
            var detail: String?
            if let offered = candidates[id] {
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
        if next.contains(where: { $0.status.hold == .editing }), !recheck {
            recheck = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.recheck = false
                self?.reconcile()
            }
        }
    }
}

extension TrainerPackLibrary.Status {
    var hold: TrainerGameHold? {
        switch self {
        case .updating(_, let hold), .removing(let hold): hold
        case .installed, .refused: nil
        }
    }

    var isPending: Bool {
        switch self {
        case .updating, .removing: true
        case .installed, .refused: false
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
