import CoreFoundation
import Foundation

/// Keep durable settings separate from a session's observations and one-shot edits.
final class DaveLive {
    static let unavailable = WorkerFailure("runtime_unavailable", "daveTheDiver.status.unavailable")
    static let unknown = WorkerFailure("outcome_unknown", "daveTheDiver.status.restart")
    private let direct: DaveDirect
    private let journal: RuntimeRecoveryJournal
    private let session: RuntimeTargetSession<DavePreferences, Snapshot>
    private let store: VersionedDocumentStore
    private let trainer: String
    private let settingsAvailable: Bool

    init(directory: URL) throws {
        // The worker's validated parent is the trainer, not the game. A PID
        // alone is insufficient after a relaunch. An unverified lifetime
        // intentionally gives only this worker access to its own settings.
        let host = getppid()
        trainer = ProcessLifetime.identify(host)?.identity.map { "\(host)/\($0)" } ?? UUID().uuidString
        direct = try DaveDirect(manifest: WorkerConfiguration.manifestURL, directory: directory)
        journal = RuntimeRecoveryJournal(path: directory.appendingPathComponent("runtime-recovery.json"),
                                         codec: JournalFormat.receipts(version: 1))
        store = VersionedDocumentStore(path: directory.appendingPathComponent("dave-settings.json"), versions: 1...2)
        do {
            let settings = try DavePreferences.load(store, trainer: trainer)
            session = RuntimeTargetSession(journal: journal, desired: settings)
            settingsAvailable = true
        } catch {
            // Unknown versions and unreadable files must survive unchanged.
            session = RuntimeTargetSession(journal: journal, desired: DavePreferences())
            settingsAvailable = false
        }
    }

    func close() {
        direct.close()
        session.detach()
    }

    private enum StatusIssue: String {
        case discovery, restart, recovery, invalidSnapshot, observation, readback
    }

    private func reply(pid: Int32? = nil, restart: Bool = false, issue: StatusIssue? = nil) -> WorkerReply {
        var payload: [String: Any] = ["connected": session.observed != nil, "liveAvailable": pid != nil,
                                      "directState": direct.state.rawValue,
                                      "liveRestartRequired": restart || direct.state == .restart]
        payload.merge(session.desired.payload) { _, latest in latest }
        payload["settingsAvailable"] = settingsAvailable
        if let issue { payload["statusIssue"] = issue.rawValue }
        if pid == nil {
            payload["preparation"] = direct.preparation.rawValue
            payload["canLaunch"] = direct.canLaunch
        }
        guard let pid = pid ?? direct.observedPID else {
            return WorkerReply(payload, target: ["kind": "observation"])
        }
        payload["pid"] = Int(pid)
        if let snapshot = session.observed {
            payload["available"] = Self.features.filter { snapshot.available & $0.value != 0 }.keys.sorted()
            payload["active"] = Self.features.filter { snapshot.active & $0.value != 0 }.keys.sorted()
            payload["values"] = snapshot.values
            payload["locks"] = snapshot.locked
            payload["readOnly"] = snapshot.readOnly
            payload["frozenFish"] = snapshot.frozenFish
            payload["removedStops"] = snapshot.removedStops
            payload["region"] = snapshot.region
            payload["releases"] = snapshot.releases
            payload["runtimeRevision"] = Int(Packet.tag)
            payload["baseRounds"] = snapshot.baseRounds
            payload["generation"] = snapshot.generation
            payload["maxWasabi"] = snapshot.maxWasabi
        }
        return WorkerReply(payload, target: ["kind": "process", "pid": Int(pid)])
    }

    // Revalidate the existing connection through the same status path.
    // Never connect, reapply settings, or enumerate saves on a scene read.
    func observeScene() -> WorkerReply {
        guard session.binding != nil else { return reply() }
        return status()
    }

    /// Keep save inventory available even on Linux, on an unsupported build,
    /// or while the native runtime is unavailable. A scan never opens a new connection.
    func status() -> WorkerReply {
        guard let target = try? direct.locate() else {
            let hadSession = session.binding != nil
            close()
            return reply(issue: hadSession ? .discovery : nil)
        }
        if direct.state == .restart {
            close()
            return reply(pid: target.lifetime.pid, restart: true, issue: .restart)
        }
        if session.binding?.lifetime.same(target.lifetime) != true { close() }
        do {
            if let pending = try journal.read(), !target.lifetime.replaces(pending.lifetime),
               pending.requests.contains(where: { $0.outcome == .unknown }) {
                close()
                return reply(pid: target.lifetime.pid, restart: true, issue: .recovery)
            }
        } catch {
            close()
            return reply(pid: target.lifetime.pid, restart: true, issue: .recovery)
        }
        if let owner = session.binding {
            var stage = StatusIssue.readback
            do {
                let snapshot = try direct.exchange(Packet().frame) {
                    stage = .invalidSnapshot
                    return try Snapshot($0, request: Packet())
                }
                stage = .observation
                try session.observe(snapshot, for: owner, verifiedReady: true)
                return reply(pid: target.lifetime.pid, restart: !session.ready)
            } catch {
                close()
                return reply(pid: target.lifetime.pid, issue: stage)
            }
        }
        return reply(pid: target.lifetime.pid)
    }

    private func exchange(_ request: Packet) throws -> Snapshot {
        try direct.exchange(request.frame) { try Snapshot($0, request: request) }
    }

    func prepare(restore: Bool) throws -> WorkerReply {
        guard session.binding == nil else { throw Self.unavailable }
        try direct.prepare(restore: restore)
        return status()
    }

    func launch() throws -> WorkerReply {
        guard session.binding == nil else { throw Self.unavailable }
        try direct.launch()
        return WorkerReply([:], target: ["kind": "observation"])
    }

    private static let bootstrapRefusals: Set<String> = [
        "incompatible", "attach_denied", "runtime_not_ready", "not_connected", "debugger_lost",
    ]

    private static func bootstrapRefused(_ code: String, _ diagnostic: String?) -> WorkerFailure {
        switch code {
        case "attach_denied":
            return WorkerFailure("attach_denied", "daveTheDiver.error.attachDenied", diagnostic: diagnostic)
        case "runtime_not_ready":
            return WorkerFailure("not_ready", "daveTheDiver.status.waiting", diagnostic: diagnostic)
        case "incompatible":
            return WorkerFailure("incompatible", "daveTheDiver.status.incompatible", diagnostic: diagnostic)
        default:
            return WorkerFailure("runtime_unavailable", "daveTheDiver.status.unavailable", diagnostic: diagnostic)
        }
    }

    func connect() throws -> WorkerReply {
        guard let target = try? direct.locate() else { close(); throw Self.unavailable }
        guard direct.state != .restart else { close(); throw Self.unknown }
        do {
            if session.binding?.lifetime.same(target.lifetime) != true {
                close()
                let owner = try session.bind(target)
                do { try journal.prepare(owner.lifetime, allowConfirmed: true) }
                catch { throw Self.unknown }
                #if canImport(Darwin) && arch(arm64)
                if !direct.isWarmReady {
                    guard let socketPath = direct.socketPath else { throw Self.unavailable }
                    let deadline = ContinuousClock.now.advanced(by: .seconds(SelectedWorkerCommand.connect.timeout))
                    var diagnostic: String?
                    switch try session.bootstrapMailbox(
                        owner,
                        method: "transport.bootstrap_mailbox",
                        socketPath: socketPath,
                        deadline: deadline,
                        definiteRefusals: Self.bootstrapRefusals,
                        allowConfirmed: true,
                        current: { self.direct.currentTarget(target) },
                        dispatch: { request in
                            let reply = try DaveDirectBootstrap.handoff(request, target: target)
                            diagnostic = (reply["error"] as? [String: Any])?["diagnostic"] as? String
                            return reply
                        }
                    ) {
                    case .notSent:
                        throw Self.unavailable
                    case .refused(let code):
                        throw Self.bootstrapRefused(code, diagnostic)
                    case .unknown:
                        throw Self.unknown
                    case .released:
                        break
                    }
                    guard let pong = try direct.ping() else { throw Self.unavailable }
                    guard !pong.tainted else { throw Self.unknown }
                    guard pong.ready else { throw WorkerFailure("not_ready", "daveTheDiver.status.waiting") }
                }
                #endif
                try direct.connect()
            }
            guard let owner = session.binding else { throw Self.unavailable }
            let snapshot = try exchange(Packet())
            try session.observe(snapshot, for: owner, verifiedReady: true, retireConfirmed: true)
            guard session.ready else { throw Self.unknown }
            try restoreSettings()
            return reply(pid: target.lifetime.pid)
        } catch RecoveryFailure.unknown {
            close()
            throw Self.unknown
        } catch RecoveryFailure.confirmed {
            close()
            throw Self.unknown
        } catch {
            close()
            throw (error as? WorkerFailure) ?? Self.unavailable
        }
    }

    private func restoreSettings() throws {
        guard let owner = session.binding, session.desired != DavePreferences(), session.pending else { return }
        do {
            var result: Snapshot?
            try session.restoreIfReady(owner, method: "restore_desired") { [self] settings, _ in
                result = try exchange(Self.settingsPacket(settings))
            }
            if let result { try session.observe(result, for: owner, verifiedReady: true) }
        } catch { throw Self.unknown }
    }

    private func saveSettings(_ settings: DavePreferences) throws {
        guard settings != session.desired else { return }
        do {
            guard settingsAvailable else { throw BackendStorageError.malformed }
            try settings.save(store, trainer: trainer)
            session.stage(settings)
        } catch { throw WorkerFailure("settings_unavailable", "daveTheDiver.status.settings") }
    }

    func resetDesired() throws -> WorkerReply {
        try saveSettings(DavePreferences())
        return WorkerReply(session.desired.payload, target: ["kind": "independent"])
    }

    func change(_ command: SelectedWorkerCommand, params: [String: Any], requestID: String) throws -> WorkerReply {
        let settings = try session.desired.setting(command, params)
        if let settings, session.binding == nil {
            try saveSettings(settings)
            return WorkerReply(settings.payload, target: ["kind": "independent"])
        }
        let packet: Packet
        if let settings, command != .disableAll { packet = Self.settingsPacket(settings) }
        else { packet = try Self.packet(command, params, observed: session.observed) }
        guard let owner = session.binding, let target = try? direct.locate(), direct.state == .ready,
              target.lifetime.same(owner.lifetime) else { close(); throw Self.unavailable }
        guard session.ready else { throw Self.unknown }
        if let settings { try saveSettings(settings) }
        let result: Snapshot
        do {
            let request = try session.begin(owner, method: command.rawValue, requestID: requestID)
            result = try exchange(packet)
            try session.complete(request, for: owner)
            try session.observe(result, for: owner, verifiedReady: true)
        } catch {
            close()
            throw Self.unknown
        }
        if command == .disconnect { close() }
        guard result.accepted else { throw WorkerFailure("not_ready", "daveTheDiver.status.waiting") }
        return reply(pid: target.lifetime.pid)
    }

    func listItems(params: [String: Any]) throws -> WorkerReply {
        let group = params["group"] as? String
        let search = params["search"] as? String
        if let raw = params["group"], !(raw is String) {
            throw WorkerFailure.invalid("Invalid item group filter.")
        }
        if let raw = params["search"], !(raw is String) {
            throw WorkerFailure.invalid("Invalid item search filter.")
        }
        guard params.keys.allSatisfy({ $0 == "group" || $0 == "search" }) else {
            throw WorkerFailure.invalid("Unexpected list_items parameter.")
        }
        guard let owner = session.binding, let target = try? direct.locate(), direct.state == .ready,
              target.lifetime.same(owner.lifetime) else { throw Self.unavailable }
        guard session.ready else { throw Self.unknown }
        var request: [String: Any] = ["cmd": "list_items"]
        if let group, !group.isEmpty { request["group"] = group }
        if let search, !search.isEmpty { request["search"] = search }
        let response = try direct.exchangeJSON(request)
        guard response["ok"] as? Bool == true else {
            let code = response["error"] as? String ?? "not_ready"
            if code == "not_ready" { throw WorkerFailure("not_ready", "daveTheDiver.status.waiting") }
            throw WorkerFailure.invalid("Item query rejected.")
        }
        let items = response["items"] as? [[String: Any]] ?? []
        return WorkerReply(["items": items], target: ["kind": "process", "pid": Int(target.lifetime.pid)])
    }

    func setItemCount(params: [String: Any]) throws -> WorkerReply {
        guard params.count == 3,
              let idNum = params["item_id"] as? NSNumber, CFGetTypeID(idNum) != CFBooleanGetTypeID(),
              let itemID = Int(exactly: idNum.doubleValue), itemID > 0,
              let kind = params["kind"] as? String, kind == "ingredient" || kind == "item",
              let countNum = params["count"] as? NSNumber, CFGetTypeID(countNum) != CFBooleanGetTypeID(),
              let count = Int(exactly: countNum.doubleValue), (0...999999).contains(count) else {
            throw WorkerFailure.invalid("Invalid set_item_count parameters.")
        }
        guard let owner = session.binding, let target = try? direct.locate(), direct.state == .ready,
              target.lifetime.same(owner.lifetime) else { throw Self.unavailable }
        guard session.ready else { throw Self.unknown }
        let response = try direct.exchangeJSON([
            "cmd": "set_item_count",
            "item_id": itemID,
            "kind": kind,
            "count": count
        ])
        guard response["ok"] as? Bool == true else {
            let code = response["error"] as? String ?? "not_ready"
            if code == "not_ready" { throw WorkerFailure("not_ready", "daveTheDiver.status.waiting") }
            throw WorkerFailure.invalid("Item count update rejected.")
        }
        guard let respID = response["item_id"] as? NSNumber, CFGetTypeID(respID) != CFBooleanGetTypeID(),
              let confirmedID = Int(exactly: respID.doubleValue),
              let respPrev = response["previous_count"] as? NSNumber, CFGetTypeID(respPrev) != CFBooleanGetTypeID(),
              let previousCount = Int(exactly: respPrev.doubleValue),
              let respNew = response["new_count"] as? NSNumber, CFGetTypeID(respNew) != CFBooleanGetTypeID(),
              let newCount = Int(exactly: respNew.doubleValue) else {
            throw Self.unavailable
        }
        return WorkerReply([
            "ok": true,
            "item_id": confirmedID,
            "previous_count": previousCount,
            "new_count": newCount
        ], target: ["kind": "process", "pid": Int(target.lifetime.pid)])
    }

    private static let slice3Commands: Set<String> = [
        "farm_water_all", "farm_instant_ripe",
        "fishfarm_breed_hatch", "fishfarm_ignore_density"
    ]

    func slice3Action(params: [String: Any]) throws -> WorkerReply {
        guard let cmd = params["cmd"] as? String, Self.slice3Commands.contains(cmd) else {
            throw WorkerFailure.invalid("Invalid slice3_action command.")
        }
        var payload: [String: Any] = ["cmd": cmd]
        if cmd == "fishfarm_ignore_density" {
            guard let enabled = params["enabled"] as? Bool, params.count == 2 else {
                throw WorkerFailure.invalid("Invalid fishfarm_ignore_density parameters.")
            }
            payload["enabled"] = enabled
        } else if params.count != 1 {
            throw WorkerFailure.invalid("Unexpected slice3_action parameters.")
        }
        guard let owner = session.binding, let target = try? direct.locate(), direct.state == .ready,
              target.lifetime.same(owner.lifetime) else { throw Self.unavailable }
        guard session.ready else { throw Self.unknown }
        let response = try direct.exchangeJSON(payload)
        guard response["ok"] as? Bool == true else {
            let code = response["error"] as? String ?? "not_ready"
            if code == "not_ready" { throw WorkerFailure("not_ready", "daveTheDiver.status.waiting") }
            throw WorkerFailure.invalid("Slice 3 action rejected.")
        }
        return WorkerReply(response, target: ["kind": "process", "pid": Int(target.lifetime.pid)])
    }
}
