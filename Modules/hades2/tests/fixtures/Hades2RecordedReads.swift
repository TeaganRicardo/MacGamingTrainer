import Darwin
import Foundation
import MGTMailboxClient

/// The selected diagnostic uses the same manifest, Host, adapter and wire as the regular build.
/// Only this fixture can turn a synthetic transcript into resident reads.
private final class RecordedReads: Hades2ResidentSource {
    private struct Transcript: Decodable {
        let pid: Int32
        let identity: String?
        let refused: Bool?
        let connect: String?
        let profiles: Bool?
        let declaredWorkbench: Bool?
        let resultLimit: Int
        let seconds: Int
        let frames: [[String]]
    }

    private let transcript: Transcript
    private let closeLog: URL
    private var events: [String] = []
    private var deadline: ContinuousClock.Instant?
    private var connecting = false
    private var leaseCurrent: (() -> Bool)?
    private var closeCount = 0
    private var cursor = 0
    private var terminalTicket = false
    private var peerTainted = false
    private var retainedAfterFailedACK = false
    var hasPendingReceipt: Bool { terminalTicket && !tainted && (leaseCurrent?() ?? true) }
    var resourceRecovery: Hades2ResourceRecovery?
    var tainted = false
    var lifetime: ProcessLifetime { ProcessLifetime(pid: transcript.pid, identity: transcript.identity) }
    var refused: ProcessLifetime? { transcript.refused == true ? lifetime : nil }

    func targets() throws -> [String: String?] {
        let data = read("observe")
        guard let rows = try JSONDecoder().decode([String: String?]?.self, from: data) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "[Errno 5] fixture"])
        }
        return rows
    }

    var resultLimit: Int { transcript.resultLimit }
    var pageTimeout: Duration { .seconds(transcript.seconds) }

    init(_ file: URL) throws {
        closeLog = file.appendingPathExtension("closed")
        transcript = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: file))
    }

    func close(allowSpeedReset: Bool) throws {
        closeCount += 1
        try record("close")
        let record: [String: Any] = ["calls": closeCount, "frames": cursor, "allowSpeedReset": allowSpeedReset]
        try JSONSerialization.data(withJSONObject: record).write(to: closeLog)
        if transcript.connect == "closeLost" {
            peerTainted = true
            throw MailboxFailure.restartRequired
        }
    }

    private func read(_ command: String) -> Data {
        let frame = transcript.frames[cursor]
        precondition(frame[0] == command, "Expected \(frame[0]); received \(command)")
        if connecting { precondition(ContinuousClock.now < deadline!) }
        if transcript.connect != nil { try! record(command) }
        cursor += 1
        return Data(frame[1].utf8)
    }

    /// Explicit transcript witness: an authenticated terminal ERROR is
    /// distinct from lost/corrupt transport. A terminal: prefix similarly
    /// represents an intact success envelope with a malformed business body.
    private func result(_ command: String) throws -> Data {
        let data = read(command)
        if data == Data("terminal-error".utf8) {
            terminalTicket = true
            throw Hades2CompletedFailure(sequence: UInt64(cursor), acknowledge: {
                precondition(self.terminalTicket && !self.tainted)
                let detail = self.read("ack")
                if !detail.isEmpty {
                    throw Hades2ResidentObservation.Failure(String(decoding: detail, as: UTF8.self))
                }
                self.terminalTicket = false
            })
        }
        let prefix = Data("terminal:".utf8)
        terminalTicket = data.starts(with: prefix)
        return terminalTicket ? Data(data.dropFirst(prefix.count)) : data
    }

    func recordUnknown(_ receipt: [String: Any]?) throws {
        try resourceRecovery?.recordUnknown(receipt)
    }

    func acknowledgeUnconfirmed(_ release: () throws -> Void) throws {
        if let resourceRecovery { try resourceRecovery.acknowledge(nil, release: release) }
        else { try release() }
    }

    func requireUsable() throws { try resourceRecovery?.requireUsable(tainted: tainted) }
    func status(acknowledgedRevision: Int?) throws -> Data {
        let data = try result("status:\(acknowledgedRevision ?? 0)")
        if data == Data("disconnected".utf8) {
            throw WorkerFailure("disconnected", "hades2.error.notConnected")
        }
        if transcript.connect == "notStarted" || data == Data("refusal".utf8) {
            throw WorkerFailure("waiting", "hades2.error.commandNotExecuted")
        }
        return data
    }
    func catalog(generation: String) -> Data { read("catalog:" + generation) }
    func page(offset: Int, catalogGeneration: String?) throws -> Data { try result("page:\(catalogGeneration ?? ""):\(offset)") }
    func setResource(_ change: Hades2ResourceChange, acknowledgedRevision: Int) throws -> Data {
        guard let resourceRecovery else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
        return try resourceRecovery.send(change, tainted: { tainted }) {
            let data = try result("set:\(change.generation):\(acknowledgedRevision):\(change.requestID):\(change.resource):\(change.amount)")
            if data == Data("refusal".utf8) { throw WorkerFailure("waiting", "hades2.error.commandNotExecuted") }
            if data == Data("lost".utf8) {
                tainted = true
                throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
            }
            return data
        }
    }
    func mutate(command: String, params: [String: Any], generation: String, requestID: String?,
                acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data {
        guard let resourceRecovery else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
        return try resourceRecovery.send(method: command, requestID: requestID, tainted: { self.tainted }) {
            let data = try result("mutate:\(command):\(generation):\(acknowledgedRevision ?? 0)")
            if data == Data("refusal".utf8) { throw WorkerFailure("waiting", "hades2.error.commandNotExecuted") }
            if data == Data("lost".utf8) {
                tainted = true
                throw WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown")
            }
            return data
        }
    }

    /// The event names the features the saved settings turn on.
    func reconcile(calls: [(command: String, params: [String: Any])], generation: String,
                   acknowledgedRevision: Int?, timeout: TimeInterval?) throws -> Data {
        guard let resourceRecovery else { throw WorkerFailure("operation_failed", "host.backend.error.operationFailed") }
        let enabled = calls.filter { $0.command == "set_feature" && $0.params["value"] as? Bool == true }
            .compactMap { $0.params["feature"] as? String }.sorted().joined(separator: ",")
        return try resourceRecovery.send(method: "replay_preferences", requestID: nil, tainted: { self.tainted }) {
            try result("replay:\(generation):\(acknowledgedRevision ?? 0):\(enabled)")
        }
    }

    func acknowledge(_ receipt: [String: Any]?) throws {
        func release() throws {
            let detail = read("ack")
            if !detail.isEmpty {
                retainedAfterFailedACK = true
                throw Hades2ResidentObservation.Failure(String(decoding: detail, as: UTF8.self))
            }
            terminalTicket = false
        }
        if let resourceRecovery { try resourceRecovery.acknowledge(receipt, release: release) }
        else { try release() }
    }
}

extension RecordedReads: Hades2PreparedPeer, Hades2ConnectingSource {
    var scripted: Bool { transcript.connect != nil }
    var includesProfiles: Bool { transcript.profiles == true }
    var projectsWorkbench: Bool { transcript.declaredWorkbench == true }
    var socketPath: String { "/fixture/recorded" }
    var target: BackendTarget {
        BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable("/fixture/Hades II"))
    }

    private func record(_ event: String) throws {
        guard scripted else { return }
        events.append(event)
        try JSONEncoder().encode(events).write(to: closeLog.appendingPathExtension("events"))
    }

    func now(journal: RuntimeRecoveryJournal) -> ContinuousClock.Instant {
        if transcript.connect == "lateDeferred" && events.last == "observe" ||
           transcript.connect == "latePing" && events.last == "ping" ||
           transcript.connect == "lateStatus" && events.last == "status:0" ||
           (transcript.connect == "lateACK" || transcript.connect == "latePage") && events.last == "ack" ||
           transcript.connect == "lateConfirm" && events.last == "status:0" &&
           (try? journal.read()?.requests.last?.outcome) == .confirmed {
            return deadline!
        }
        return .now
    }

    func current() -> ProcessLifetime? {
        if (transcript.connect == "replacedDeferred" && events.last == "observe") ||
            (transcript.connect == "replaced" && events.last == "ack") ||
            (transcript.connect == "beforeACK" && events.last == "status:0") ||
            (transcript.connect == "replacedLease" && events.last == "lease") ||
            (transcript.connect == "beforeSend" && events.isEmpty) {
            return ProcessLifetime(pid: lifetime.pid, identity: "birth-B")
        }
        return lifetime
    }

    func warmPing(until deadline: ContinuousClock.Instant) throws -> MailboxReply? {
        if peerTainted || tainted || retainedAfterFailedACK {
            self.deadline = deadline
            try record("warmPing")
            return MailboxReply(status: 0, value: UInt32(lifetime.pid), number: 0, ready: true,
                                tainted: peerTainted || tainted, diagnostic: "",
                                receiptPending: retainedAfterFailedACK)
        }
        guard let mode = transcript.connect, mode.hasPrefix("warm:") else { return nil }
        self.deadline = deadline
        try record("warmPing")
        let kind = String(mode.dropFirst("warm:".count))
        if kind == "wrongPeer" { throw MailboxFailure.wrongPeer }
        if kind == "absent" { return nil }
        return MailboxReply(status: kind == "rejected" ? 1 : 0, value: UInt32(lifetime.pid), number: 0,
                            ready: kind != "notReady", tainted: kind == "tainted", diagnostic: "")
    }

    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any] {
        precondition(request.lifetime.same(lifetime) && request.socketPath == socketPath)
        deadline = request.deadline
        try record("bootstrap")
        let state: [String: Any] = ["pid": NSNull(), "pendingResumePid": NSNull(), "tainted": false,
                                    "cleanupPending": transcript.connect == "pending"]
        if let mode = transcript.connect, mode.hasPrefix("refusal:") {
            let error = ["code": String(mode.dropFirst("refusal:".count)), "diagnostic": "recorded reason"]
            return ["id": request.id, "error": error, "state": state]
        }
        return ["id": request.id, "result": true, "state": state]
    }

    func ping(until deadline: ContinuousClock.Instant) throws -> MailboxReply? {
        precondition(self.deadline == deadline)
        try record("ping")
        if transcript.connect == "wrongPeer" { throw MailboxFailure.wrongPeer }
        if transcript.connect == "tainted" { peerTainted = true }
        return MailboxReply(status: transcript.connect == "rejectedPing" ? 1 : 0, value: UInt32(lifetime.pid), number: 0,
                            ready: transcript.connect != "notReady", tainted: transcript.connect == "tainted",
                            diagnostic: "")
    }

    func acquire(until deadline: ContinuousClock.Instant, isCurrent: @escaping () -> Bool) throws -> any Hades2ConnectingSource {
        // Even the same PID and birth token cannot keep the old binding alive.
        precondition(leaseCurrent?() != true && isCurrent() && self.deadline == deadline)
        if transcript.connect == "stalledLease" {
            throw MailboxFailure.rejected(Int32(MGT_RDV_WAITING), "Game mailbox stalled")
        }
        leaseCurrent = isCurrent
        try record("lease")
        connecting = true
        tainted = transcript.connect == "taintedLease"
        return self
    }

    func didConnect() {
        precondition(connecting)
        connecting = false
    }
}

extension Hades2Worker {
    convenience init(dataDirectory: URL) throws {
        let root = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let scans = root.appendingPathComponent("scans.json")
        if FileManager.default.fileExists(atPath: scans.path) {
            let metrics = FileManager.default.fileExists(atPath: root.appendingPathComponent("metric-scan-fixture").path)
            var frames = try JSONDecoder().decode([[String: String]?].self, from: Data(contentsOf: scans)).makeIterator()
            var selected = [String: String]()
            let probe = try BackendTargetProbe(targetApplication: manifest["targetApplication"] as! Object,
                candidates: {
                    guard let rows = frames.next()! else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: 5,
                                      userInfo: [NSLocalizedDescriptionKey: "[Errno 5] fixture"])
                    }
                    selected = rows
                    return rows.keys.map { .init(pid: Int32($0)!, command: "Hades II") }
                }, path: { selected[String($0)]! + "/Contents/MacOS/Hades II" }, identify: { pid in
                    metrics ? ProcessLifetime(pid: pid, identity: "fixture-birth-\(pid)") : nil
                })
            let presence = Hades2Presence(directory: dataDirectory, probe: probe)
            let pinned = root.appendingPathComponent("Selected.app").resolvingSymlinksInPath()
            let startup: Hades2Installation = FileManager.default.fileExists(atPath: pinned.path)
                ? .selected(bundle: pinned, text: Hades2InstalledText(game: pinned)) : .missing
            let codec = Hades2SaveCodec(installation: startup, manifest: manifest)
            let saves = try WorkerSave(dataDirectory: dataDirectory, codec: codec, running: { false })
            self.init(reader: nil, presence: presence, saves: (saves, codec),
                      profiles: try Hades2Profiles(directory: dataDirectory, home: root, manifest: manifest, recovery: presence.recovery()),
                      declaredWorkbench: metrics)
            return
        }
        let transcript = root.appendingPathComponent("transcript.json")
        let owned = FileManager.default.fileExists(atPath: root.appendingPathComponent("child").path)
        let recorded = !owned && FileManager.default.fileExists(atPath: transcript.path) ? try RecordedReads(transcript) : nil
        var candidates: [String: String?] = [:]
        let probe = try BackendTargetProbe(targetApplication: ["executablePathSuffix": "Fixture.app/Contents/MacOS/Sample"],
            candidates: {
                candidates = try recorded?.targets() ?? [:]
                return candidates.keys.map { .init(pid: Int32($0)!, command: "Sample") }
            }, path: { _ in root.appendingPathComponent("Fixture.app/Contents/MacOS/Sample").path },
            identify: { pid in
                guard let token = candidates[String(pid)] ?? nil else { return nil }
                return ProcessLifetime(pid: pid, identity: token)
            })
        let presence = Hades2Presence(directory: dataDirectory, probe: probe, refusedImage: recorded?.refused)
        if let recorded, recorded.scripted {
            // The worker's own journal, as production shares it: one file, one format.
            let journal = presence.journal
            let text = Hades2InstalledText(game: root.appendingPathComponent("Fixture.app"))
            recorded.resourceRecovery = Hades2ResourceRecovery(journal: journal, lifetime: recorded.lifetime)
            let attempt = Hades2Connection(peer: recorded, journal: journal, text: text, now: { recorded.now(journal: journal) })
            let profiles = try recorded.includesProfiles
                ? Hades2Profiles(directory: dataDirectory, home: root, manifest: manifest, recovery: presence.recovery()) : nil
            self.init(reader: nil, presence: presence, profiles: profiles, connection: attempt)
            return
        }
        let source: any Hades2ResidentSource
        if owned {
            source = try Self.ownedMailbox(root)
        } else if let recorded {
            if recorded.projectsWorkbench {
                recorded.resourceRecovery = Hades2ResourceRecovery(journal: presence.journal, lifetime: recorded.lifetime)
            }
            source = recorded
        } else {
            self.init(reader: nil, presence: presence,
                      profiles: try Hades2Profiles(directory: dataDirectory, home: root, manifest: manifest, recovery: presence.recovery()))
            return
        }
        let text = Hades2InstalledText(game: root.appendingPathComponent("Fixture.app"))
        self.init(reader: Hades2SnapshotReader(source: source, text: text), presence: presence,
                  declaredWorkbench: recorded?.projectsWorkbench == true)
    }

    private static func ownedMailbox(_ root: URL) throws -> Hades2Mailbox {
        let info = try String(contentsOf: root.appendingPathComponent("child"), encoding: .utf8).split(separator: " ")
        let pid = pid_t(info[0])!
        let lifetime = ProcessLifetime.identify(pid)!
        let target = BackendTarget(lifetime: lifetime,
                                   executable: TrainerTargetExecutable(TrainerTargetExecutable.path(for: pid)!))
        let journal = RuntimeRecoveryJournal(path: root.appendingPathComponent("recovery-\(info[1]).json"),
                                             codec: Hades2RecoveryJournal.format)
        let session = RuntimeTargetSession<Void, String>(journal: journal, desired: ())
        let binding = try session.bind(target)
        let endpoint = try MailboxEndpoint(
            tag: "ownedh2", pid: pid, game: UUID(uuidString: "01020304-0506-0708-090a-0b0c0d0e0f10")!,
            helperFile: root.appendingPathComponent("owned.dylib"), cpu: CPU_TYPE_ARM64,
            isCurrent: {
                session.binding == binding && ProcessLifetime.identify(pid)?.same(lifetime) == true
            })
        let mailbox = try Hades2Mailbox(endpoint: endpoint, lifetime: lifetime, journal: journal,
                                       timeout: ["stopped", "expired"].contains(String(info[1])) ? 0.1 : 2)
        if info[1] == "rebound" { _ = try session.bind(target) }
        return mailbox
    }
}
