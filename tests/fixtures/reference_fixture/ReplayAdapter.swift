// Appended to a disposable copy of ReferenceWorker.swift, not a product worker.
// The synthetic target outlives the worker. Loading its state is not a command.
private struct SyntheticTarget: Codable {
    var generation = 1
    var gold = 0
    var enabled = false
    var sends: [String] = []
}

private extension ReferenceWorker {
    func mount(_ target: SyntheticTarget) {
        gold = target.gold
        enabled = target.enabled
    }
}

final class ReplayAdapter: WorkerAdapter {
    private typealias Session = RuntimeTargetSession<Bool, WorkerReply>
    private let adapter: ReferenceWorker
    private let journal: RuntimeRecoveryJournal
    private let session: Session
    private var delayed: (request: RecoveryRequest, owner: Session.Binding, due: Int)?
    private let file: URL
    private var target: SyntheticTarget

    init(dataDirectory: URL) throws {
        file = dataDirectory.appendingPathComponent("synthetic-target.json")
        target = try BackendFiles.read(file).map { try JSONDecoder().decode(SyntheticTarget.self, from: $0) }
            ?? SyntheticTarget()
        journal = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("journal.json"),
                                         codec: JournalFormat.receipts(version: 1))
        session = Session(journal: journal, desired: true)
        adapter = try ReferenceWorker(dataDirectory: dataDirectory)
    }

    private func send(_ command: String, _ params: [String: Any], _ id: String) throws {
        target.sends.append(id)
        let reply = try adapter.dispatch(command, params: params, requestID: id)
        guard let gold = reply.payload["gold"] as? Int, let enabled = reply.payload["enabled"] as? Bool else {
            throw WorkerFailure.invalid("missing target state")
        }
        target.gold = gold
        target.enabled = enabled
        try BackendFiles.write(JSONEncoder().encode(target), to: file)
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        guard ["connect", "status", "set_gold"].contains(command), let now = params["tickMs"] as? Int else {
            throw WorkerFailure.invalid("unknown replay step")
        }
        if command == "connect" {
            if params["replacement"] as? Bool == true {
                target = SyntheticTarget(generation: target.generation + 1, sends: target.sends)
            }
            adapter.mount(target)
            let lifetime = ProcessLifetime(pid: 4242, identity: "fixture-\(target.generation)")
            let owner = try session.bind(BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable(file.path)))
            let reply = try adapter.dispatch("connect", params: [:], requestID: requestID)
            try session.observe(reply, for: owner, verifiedReady: true)
            try session.restoreIfReady(owner, method: "set_enabled") { enabled, _ in
                try self.send("set_enabled", ["value": enabled], "restore")
            }
        }
        guard let owner = session.binding else { throw WorkerFailure.invalid("unbound fixture") }
        var late = false
        if let delayed, delayed.due <= now {
            self.delayed = nil
            do { try session.complete(delayed.request, for: delayed.owner) }
            catch RecoveryFailure.lifetime { late = true }
        }
        if command == "set_gold" {
            let request: RecoveryRequest
            do { request = try session.begin(owner, method: command, requestID: requestID) }
            catch RecoveryFailure.unknown { throw WorkerFailure("restart_required", "fixture.blocked") }
            do { try send(command, params, requestID) }
            catch let error as WorkerFailure {
                try session.complete(request, for: owner)
                throw error
            }
            if let due = params["deliverAtMs"] as? Int {
                delayed = (request, owner, due)
                throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown")
            }
            try session.complete(request, for: owner)
        }
        let reply = try adapter.dispatch("status", params: [:], requestID: requestID)
        try session.observe(reply, for: owner, verifiedReady: true)
        var fields = reply.payload
        fields["sends"] = target.sends
        fields["ready"] = session.ready
        fields["generation"] = target.generation
        fields["lateRejected"] = late
        fields["recovery"] = try journal.describe(observing: owner.lifetime) as Any
        return WorkerReply(fields, target: reply.target)
    }

    func close() { adapter.close() }
}
