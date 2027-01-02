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
        package var gameID: String? { removal.gameID }
        package let name: String
        package let version: String?
        package let status: Status
        /// Technical detail for the tooltip and the log.
        package let detail: String?

        // A game row removes every copy, while a refused item removes only
        // itself. Neither the display name nor the version identifies that set.
        struct Removal: Hashable {
            let gameID: String?
            let targets: [TrainerPackStore.Item.RemovalTarget]
            let listingID: UUID?
        }
        let removal: Removal
    }

    @Published package private(set) var rows: [Row] = []
    /// Why the last drop or removal did not work.
    @Published package var notice: TrainerTextToken?
    // AppKit can retain the old sheet's controls beyond dismissal, even while
    // a new one is visible. Retire their actions when the binding changes.
    private(set) var sheetLifetime = TrainerSheetLifetime()
    @Published package var isPresented = false {
        didSet {
            if isPresented { sheetLifetime.appear() }
            else { sheetLifetime.invalidate() }
        }
    }

    let store: TrainerPackStore
    private let application: TrainerApplicationCoordinator
    private let log: (String) -> Void
    private var watcher: TrainerFolderWatcher?
    private var changes: Set<AnyCancellable> = []

    /// Counts drops and removals.
    private var lastRequest = 0
    private let history = TrainerPackStore.Request.History()
    private var items: [TrainerPackStore.Item] = []
    // Keep the last known items through a read failure, but retire their
    // Remove actions even if the same items reappear on the next scan.
    @Published private var listingID: UUID? = UUID()
    var unlisted: Bool { listingID == nil }
    private var launched = false
    private var active: [String: TrainerPackStore.Version] = [:]
    private var records: [String: TrainerPackStore.Record] = [:]
    /// Versions that did not start, by fingerprint. The same content is not tried again.
    private var failed: [String: TrainerTextToken] = [:]
    /// Why the last attempt changed nothing. The next look at the folder tries again.
    private var refused: [String: TrainerTextToken] = [:]
    /// A version that has not proved itself. Until Core has recorded that its
    /// Worker greeted the Host, the copy of the previous version stays.
    private struct Trial {
        enum Phase { case starting, greeted, failed }
        /// The version to return to. A first installation has none.
        var previous: TrainerPackStore.Version?
        /// In time that the Mac was awake: a Worker cannot start while it sleeps.
        let deadline: TimeInterval
        var phase = Phase.starting
    }
    private var trials: [String: Trial] = [:]
    private var trialDeadlines: [String: Task<Void, Never>] = [:]
    private var changing = false
    private var reconciling = false
    private var reconcileAgain = false
    private var scanning = false
    private var scanAgain = false
    private var pendingReconcile = false
    private var logged: Set<String> = []
    /// Each game's shortcut changes until the App closes.
    private var shortcutDrafts: [String: TrainerShortcutDraft] = [:]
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

    isolated deinit {
        for task in trialDeadlines.values { task.cancel() }
        trialDeadlines.removeAll()
    }

    /// Watch before taking the first snapshot. Finder may finish copying
    /// another Pack while Core verifies and opens the ones already listed.
    package func start() {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        scanning = true
        watcher = TrainerFolderWatcher(store.directory) { [weak self] in self?.scan() }
        take(Result { try store.items(atLaunch: true) })
        application.objectWillChange.merge(with: application.lifecycleChanges).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.pendingReconcile || !self.trials.isEmpty || self.rows.contains(where: { $0.status.isPending }) else { return }
            self.reconcile()
        }.store(in: &changes)
        // An editing hold ends when text editing finishes or a window resigns/closes.
        Publishers.MergeMany(
            NotificationCenter.default.publisher(for: NSText.didEndEditingNotification),
            NotificationCenter.default.publisher(for: NSWindow.willCloseNotification),
            NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification),
            NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)
        ).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.pendingReconcile || !self.trials.isEmpty || self.rows.contains(where: { $0.status.hold == .editing }) else { return }
            self.reconcile()
        }.store(in: &changes)
        // The player may have made room on the disk.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in
            guard let self else { return }
            self.retryListing()
            guard !self.refused.isEmpty || !self.trials.isEmpty || self.pendingReconcile || self.rows.contains(where: { $0.status.hold == .editing }) else { return }
            self.refused = [:]
            self.reconcile()
        }.store(in: &changes)
    }

    // MARK: Player actions

    func retryListing() {
        if unlisted { scan() }
    }

    private func nextRequest() -> TrainerPackStore.Request {
        lastRequest += 1
        return .init(number: lastRequest, history: history)
    }

    package func install(_ sources: [URL]) {
        let store = store
        notice = nil
        let request = nextRequest()
        Task { [weak self] in
            for source in sources {
                let problem = await Task.detached { () -> TrainerPackStore.Problem? in
                    do { try store.install(from: source, request: request); return nil } catch { return .init(error) }
                }.value
                guard let self else { return }
                if let problem {
                    self.log("Game pack \(source.lastPathComponent) not installed: \(problem)")
                    // A slow earlier request does not talk over the last one.
                    if request.number == self.lastRequest { self.notice = problem.token(source.lastPathComponent) }
                }
            }
            self?.scan()
        }
    }

    package func remove(_ row: Row) {
        guard rows.contains(row), unlisted || row.removal.listingID == listingID else { return }
        let listed = items.filter { item in
            guard let id = row.gameID else { return item.name.utf8.elementsEqual(row.id.utf8) }
            return belongs(item, to: id, named: active[id]?.item)
        }
        // Folder observations can advance before reconciliation publishes
        // the next rows. Never substitute the newly listed items here.
        guard listed.map(\.removalTarget) == row.removal.targets else { return }
        let request = nextRequest()
        // The name may stand for another pack by now.
        guard !unlisted else {
            notice = TrainerTextToken(key: "host.modules.removeFailed", arguments: [row.name])
            scan()
            return
        }
        let store = store, gameID = row.gameID
        notice = nil
        Task { [weak self] in
            let failure = await Task.detached { () -> String? in
                do { try store.remove(listed, for: gameID, request: request); return nil } catch { return String(describing: error) }
            }.value
            guard let self else { return }
            if let failure {
                self.log("Game pack \(row.id) not removed: \(failure)")
                if request.number == self.lastRequest {
                    self.notice = TrainerTextToken(key: "host.modules.removeFailed", arguments: [row.name])
                }
            }
            self.scan()
        }
    }

    package func showFolder() { NSWorkspace.shared.open(store.directory) }

    // MARK: Folder

    private func scan() {
        guard !scanning else { scanAgain = true; return }
        scanning = true
        let store = store
        Task { [weak self] in
            let found = await Task.detached { () -> Result<[TrainerPackStore.Item], Error> in Result { try store.items() } }.value
            guard let self else { return }
            self.take(found)
        }
    }

    /// A folder that cannot be listed says nothing about its items, so nothing changes, also at launch.
    private func take(_ found: Result<[TrainerPackStore.Item], Error>) {
        switch found {
        case .success(let items):
            self.items = items
            if unlisted { listingID = UUID() }
            refused = [:]
            reconcile()
        case .failure(let error):
            // Log once per unreadable episode, not via string deduplication of
            // `NSError` descriptions whose `NSUnderlyingError` heap addresses
            // can either collide after recovery or churn while still unlisted.
            if !unlisted {
                listingID = nil
                log("Modules folder not listed: \(error)")
            }
        }
        // Opening a context can briefly run the main loop. Coalesce any
        // events it delivered without applying a nested, newer scan first.
        scanning = false
        if scanAgain { scanAgain = false; scan() }
    }

    /// Whether an item is this game's. An unusable one no longer says whose it is, so its name has to do.
    private func belongs(_ item: TrainerPackStore.Item, to id: String, named name: String?) -> Bool {
        if let candidate = item.candidate { return candidate.manifest.id == id }
        guard let name else { return false }
        return item.name.utf8.elementsEqual(name.utf8)
    }

    /// The usable item of each game. The highest version wins; a tie keeps the one in use.
    private var candidates: [String: TrainerPackStore.Candidate] {
        Dictionary(grouping: items.compactMap(\.candidate), by: \.manifest.id).compactMapValues { offered in
            offered.max { $0.ranksBelow($1, current: active[$0.manifest.id]) }
        }
    }

    // MARK: Changes

    /// Release the reconciliation's temporary Version references before
    /// collecting copies. An open page or rollback trial retains its own lease.
    private func collectCopies(_ id: String, removing expected: TrainerPackStore.Record? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.store.discardCopies(id: id, keeping: self.active[id], removing: expected)
        }
    }

    /// Open the version that was open last, then let `reconcile` update it like
    /// at any other time: a game left running can still hold its code, a new
    /// version has not proved itself yet, and an item can be half copied.
    private func openAtLaunch() {
        for id in store.lastActiveIDs() where application.context(id: id) == nil {
            guard let last = store.recoverLastActive(id: id) else { continue }
            let version = last.version
            if items.contains(where: { belongs($0, to: id, named: version.item) })
                || version.holdsGameCode && TrainerTargetProcessMonitor(version.manifest).isRunning {
                do { guard try open(version, pack(version), onTrial: last.onTrial) else { continue } }
                catch { fail(version.fingerprint, version.item, error); continue }
                records[id] = last.record
                if last.onTrial { tryOut(id, returningTo: last.previous) }
                else { collectCopies(id) }
            } else {
                collectCopies(id, removing: last.record)
            }
        }
    }

    private func reconcile() {
        // A target probe can run the main loop while a context is opening.
        // A previous Worker's greeting must not install that same pack again.
        guard !reconciling else { reconcileAgain = true; return }
        reconciling = true
        defer {
            reconciling = false
            if reconcileAgain {
                reconcileAgain = false
                DispatchQueue.main.async { [weak self] in self?.reconcile() }
            }
        }
        if !launched, !unlisted {
            launched = true
            application.openGamesAtLaunch {
                openAtLaunch()
                reconcileChanges()
            }
        } else {
            reconcileChanges()
        }
    }

    private func reconcileChanges() {
        settleTrials()
        // `items` may be out of date while the folder cannot be listed.
        guard !changing, !unlisted, !application.terminationRequested else { publish(); return }
        pendingReconcile = false
        let candidates = candidates
        for id in Set(active.keys).union(candidates.keys).sorted() where trials[id]?.phase != .starting {
            guard let current = active[id] else {
                if let next = candidates[id], reason(next) == nil, !needsReservedPrefix(next) { install(next) }
                continue
            }
            if let next = candidates[id] {
                if next.fingerprint == current.fingerprint { follow(next, renamedFrom: current); continue }
                guard reason(next) == nil, !needsReservedPrefix(next),
                      hold(id, current, next) == nil else { continue }
                replace(id, current, with: next)
            } else if !items.contains(where: { belongs($0, to: id, named: current.item) }) {
                guard hold(id, current, nil) == nil else { continue }
                remove(id)
            }
            if changing { break }
        }
        publish()
    }

    /// Why this content is not in use.
    private func reason(_ candidate: TrainerPackStore.Candidate) -> TrainerTextToken? {
        failed[candidate.fingerprint] ?? refused[candidate.fingerprint]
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
        guard !item.item.utf8.elementsEqual(current.item.utf8) else { return }
        let renamed = TrainerPackStore.Version(manifest: current.manifest, fingerprint: current.fingerprint,
                                               item: item.item, directory: current.directory, lease: current.lease)
        let id = current.manifest.id
        do {
            if let trial = trials[id] {
                records[id] = try store.recordTrial(renamed, previous: trial.previous, replacing: records[id]!)
            } else {
                records[id] = try store.recordActive(renamed, replacing: records[id]!)
            }
            active[id] = renamed
        } catch { logOnce("Game pack \(item.item): \(error)") }
    }

    private func endTrial(for id: String) {
        trials[id] = nil
        trialDeadlines.removeValue(forKey: id)?.cancel()
    }

    private func install(_ candidate: TrainerPackStore.Candidate) {
        let id = candidate.manifest.id
        if let refusal = application.refusal(adding: id, prefix: candidate.manifest.capabilities.presentationKeyPrefix) {
            // The player may still cancel a quit or finish another change; wait for that state transition.
            if refusal == .quitting || refusal == .anotherChangeRunning {
                pendingReconcile = true
                return
            }
            refuse(candidate, refusal)
            return
        }
        do {
            let next = try store.prepare(candidate), pack = try pack(next)
            records[id] = try store.recordTrial(next, previous: nil)
            if open(next, pack, onTrial: true) { tryOut(id, returningTo: nil) }
        } catch { fail(candidate.fingerprint, candidate.item, error) }
    }

    /// Core's copy, verified again, or an error if it is no longer that version.
    private func pack(_ version: TrainerPackStore.Version) throws -> TrainerGamePack {
        let pack = try TrainerGamePack(verifying: version.directory, name: version.name, versionLease: version.lease)
        guard pack.location.manifest == version.manifest else {
            throw GamePackValidationError.unreadableManifest("Core's copy is another version.")
        }
        return pack
    }

    /// A version on trial edits a copy, which replaces the game's draft only when the version is accepted.
    private func shortcutDraft(_ id: String, onTrial: Bool) -> TrainerShortcutDraft {
        if onTrial { return TrainerShortcutDraft(payload: shortcutDrafts[id]?.payload ?? [:]) }
        let draft = shortcutDrafts[id] ?? TrainerShortcutDraft()
        shortcutDrafts[id] = draft
        return draft
    }

    private func open(_ version: TrainerPackStore.Version, _ pack: TrainerGamePack, onTrial: Bool) -> Bool {
        let id = version.manifest.id
        if let refusal = application.addGame(TrainerModuleVersion(pack, shortcutDraft: self.shortcutDraft(id, onTrial: onTrial))) {
            log("Game pack \(version.item) not opened: \(id) \(version.manifest.packVersion), \(refusal).")
            return false
        }
        active[id] = version
        log("Game pack \(version.item) opened: \(id) \(version.manifest.packVersion).")
        return true
    }

    private func replace(_ id: String, _ current: TrainerPackStore.Version, with candidate: TrainerPackStore.Candidate) {
        guard application.canPresent(candidate.manifest.capabilities.presentationKeyPrefix, for: id) else {
            refuse(candidate, .presentationPrefix)
            return
        }
        // A version that did not start is nothing to return to.
        let previous = trials[id]?.phase == .failed ? trials[id]!.previous : current
        let replaced = records[id]!
        do {
            let next = try store.prepare(candidate), pack = try pack(next)
            change(id, to: pack, "updated from \(current.name) to \(next.name)", onTrial: true, record: { [self] in
                do { records[id] = try store.recordTrial(next, previous: previous, replacing: replaced); return true }
                catch { fail(candidate.fingerprint, candidate.item, error); return false }
            }) { [self] in
                active[id] = next
                tryOut(id, returningTo: previous)
            }
        } catch { fail(candidate.fingerprint, candidate.item, error) }
    }

    /// The new version may reach the game as soon as it opens, so `record` comes first.
    private func change(_ id: String, to pack: TrainerGamePack, _ done: String, onTrial: Bool,
                        record: @escaping () -> Bool, completion: @escaping () -> Void) {
        changing = true
        application.replaceGame(with: TrainerModuleVersion(pack, shortcutDraft: self.shortcutDraft(id, onTrial: onTrial)),
                                record: record) { [self] refusal in
            changing = false
            if let refusal {
                if refusal != .notRecorded { log("Game pack \(id) not \(done): \(refusal).") }
                // A refusal is not a new retry stimulus. Publish the current
                // hold and let the next independent event decide whether to retry.
                publish()
                return
            }
            log("Game pack \(id) \(done).")
            completion()
        }
    }

    private func tryOut(_ id: String, returningTo previous: TrainerPackStore.Version?) {
        trials[id] = Trial(previous: previous, deadline: ProcessInfo.processInfo.systemUptime + trialSeconds)
        application.context(id: id)?.startBackendIfNeeded()
        trialDeadlines.removeValue(forKey: id)?.cancel()
        let waitDuration = Duration.seconds(trialSeconds + 0.1)
        trialDeadlines[id] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: waitDuration)
            } catch {
                return
            }
            guard let self else { return }
            self.trialDeadlines[id] = nil
            self.reconcile()
        }
        DispatchQueue.main.async { [weak self] in self?.reconcile() }
    }

    private func settleTrials() {
        for id in trials.keys.sorted() where !changing {
            guard let trial = trials[id], let current = active[id],
                  let status = application.context(id: id)?.backendStatus else { endTrial(for: id); continue }
            if trial.phase == .greeted || status.backendProtocolVersion != nil && status.protocolCompatible {
                trials[id]!.phase = .greeted
                failed[current.fingerprint] = nil
                accept(id, current)
                continue
            }
            if trial.phase == .starting {
                guard status.isStartFailure || !status.protocolCompatible || ProcessInfo.processInfo.systemUptime >= trial.deadline else { continue }
                trials[id]!.phase = .failed
                failed[current.fingerprint] = TrainerTextToken(key: "host.modules.refused.notStarted",
                                                               arguments: [current.manifest.packVersion])
                log("Game pack \(id) \(current.name) did not start: \(status.errorCode ?? "no greeting").")
            }
            guard let previous = trial.previous else { continue }
            guard application.hold(on: id) == nil else { pendingReconcile = true; continue }
            // A version that did not start may still have been in the game before: during
            // an earlier run of the App, or as another version with the same code.
            if current.manifest.changesResidentCode(to: previous.manifest), application.targetIsRunning(id) { continue }
            goBack(id, to: previous)
        }
    }

    /// The trial ends once that is recorded. Until then the record names this
    /// version and the one before it, and the next look tries again.
    private func accept(_ id: String, _ version: TrainerPackStore.Version) {
        do { records[id] = try store.recordActive(version, replacing: records[id]!) } catch {
            logOnce("Game pack \(id) \(version.name) still recorded as on trial: \(error.localizedDescription)")
            return
        }
        if let context = application.context(id: id) as? TrainerPackContext { shortcutDrafts[id] = context.model.shortcutDraft }
        endTrial(for: id)
        collectCopies(id)
    }

    /// The trial ends only when the previous version is back.
    private func goBack(_ id: String, to previous: TrainerPackStore.Version) {
        func wait(_ reason: String) { logOnce("Game pack \(id) cannot return to \(previous.name) yet: \(reason)") }
        guard application.canPresent(previous.manifest.capabilities.presentationKeyPrefix, for: id) else {
            wait("its text prefix is taken.")
            return
        }
        guard let pack = try? pack(previous) else {
            log("Game pack \(id) \(previous.name) is no longer intact.")
            trials[id]!.previous = nil
            return
        }
        let replaced = records[id]!
        change(id, to: pack, "returned to \(previous.name)", onTrial: false, record: { [self] in
            do { records[id] = try store.recordActive(previous, replacing: replaced); return true } catch { wait(error.localizedDescription); return false }
        }) { [self] in
            active[id] = previous
            endTrial(for: id)
            collectCopies(id)
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        }
    }

    private func remove(_ id: String) {
        let removed = records[id]!
        changing = true
        application.removeGame(id: id) { [self] refusal in
            changing = false
            guard refusal == nil else {
                publish()
                return
            }
            active[id] = nil
            records[id] = nil
            endTrial(for: id)
            // Another pack may have wanted its text prefix.
            refused = [:]
            collectCopies(id, removing: removed)
            log("Game pack \(id) removed.")
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        }
    }

    private func fail(_ fingerprint: String, _ item: String, _ error: Error) {
        refused[fingerprint] = TrainerPackStore.Problem(error).token(item)
        logOnce("Game pack \(item) refused: \(error)")
    }

    private func refuse(_ candidate: TrainerPackStore.Candidate, _ refusal: TrainerGameChangeRefusal) {
        refused[candidate.fingerprint] = refusal.token
        logOnce("Game pack \(candidate.item) refused: \(candidate.manifest.id) \(candidate.manifest.packVersion), \(refusal).")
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
            let listed = items.filter { belongs($0, to: id, named: current.item) }
            var status = Status.installed
            var detail: String?
            if trials[id]?.phase == .starting { status = .starting }
            else if let offered = candidates[id] {
                if let reason = reason(offered) { status = .refused(reason) }
                else if offered.fingerprint != current.fingerprint {
                    status = .updating(version: offered.manifest.packVersion, hold: hold(id, current, offered))
                }
            } else if let item = listed.first {
                if case .failure(let problem) = item.result {
                    status = .refused(problem.token(item.name))
                    detail = problem.description
                    logOnce(item.name, problem)
                }
            } else { status = .removing(hold: hold(id, current, nil)) }
            return Row(id: id, name: current.manifest.displayName, version: current.manifest.packVersion,
                       status: status, detail: detail,
                       removal: .init(gameID: id, targets: listed.map(\.removalTarget), listingID: listingID))
        }
        for item in items where !active.contains(where: {
            $0.value.item.utf8.elementsEqual(item.name.utf8) && belongs(item, to: $0.key, named: $0.value.item)
        }) {
            let removal = Row.Removal(gameID: nil, targets: [item.removalTarget], listingID: listingID)
            switch item.result {
            case .failure(let problem):
                next.append(Row(id: item.name, name: item.name, version: nil,
                                status: .refused(problem.token(item.name)), detail: problem.description, removal: removal))
                logOnce(item.name, problem)
            case .success(let candidate):
                let reason = candidates[candidate.manifest.id]?.item.utf8.elementsEqual(item.name.utf8) == true ? reason(candidate)
                    : TrainerTextToken(key: "host.modules.refused.otherCopy")
                guard let reason else { continue }
                next.append(Row(id: item.name, name: candidate.manifest.displayName,
                                version: candidate.manifest.packVersion, status: .refused(reason), detail: item.name, removal: removal))
            }
        }
        if rows != next { rows = next }
        if next.contains(where: { $0.status.hold == .editing }) { pendingReconcile = true }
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
        let reason = switch kind {
        case .needsNewerApp: "needsNewerApp"
        case .outdated: "outdated"
        case .damaged: "damaged"
        case .archive: "archive"
        case .notSaved: "notSaved"
        case .unreadableRecord: "unreadableRecord"
        }
        return TrainerTextToken(key: "host.modules.refused." + reason, arguments: [item])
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

/// Reports changes to the items listed by TrainerPackStore, once per burst.
final class TrainerFolderWatcher {
    struct Listing {
        private let hiddenPrefixes: Set<String>

        init(_ folder: URL) {
            // FSEvents can use /private/var for a folder opened as /var.
            // Resolve the root once, since a deleted item no longer resolves.
            let resolved = folder.resolvingSymlinksInPath()
            let canonical = try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
            hiddenPrefixes = [folder.path + "/.", resolved.path + "/.", (canonical ?? resolved.path) + "/."]
        }

        func needsScan(_ path: String, flags: FSEventStreamEventFlags) -> Bool {
            if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 { return true }
            // Only a hidden first component is excluded from the listing.
            // A visible Pack may contain files with any of these names.
            return !hiddenPrefixes.contains(where: path.hasPrefix)
        }
    }

    private let listing: Listing
    private var stream: FSEventStreamRef?
    private let changed: () -> Void

    init(_ folder: URL, changed: @escaping @MainActor () -> Void) {
        listing = Listing(folder)
        self.changed = { MainActor.assumeIsolated(changed) }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<TrainerFolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let changedPaths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            guard count == 0 || changedPaths.count != count || changedPaths.indices.contains(where: {
                watcher.listing.needsScan(changedPaths[$0], flags: flags[$0])
            }) else { return }
            watcher.changed()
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
