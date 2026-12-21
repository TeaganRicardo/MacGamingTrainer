import Darwin
import Foundation

/// The supervisor supplies a single heartbeat's launch evidence. The adapter
/// owns the same mailbox from bind through every control and EOF.
final class SelectedWorkerAdapter: WorkerAdapter {
    private let journal: RuntimeRecoveryJournal
    private let session: RuntimeTargetSession<Void, Void>
    private var mailbox: Hades2Mailbox?

    init(dataDirectory: URL) throws {
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("journal.json")
        journal = RuntimeRecoveryJournal(path: path, codec: JournalFormat.receipts(version: 1))
        session = RuntimeTargetSession(journal: journal, desired: ())
    }

    private func bind(_ params: [String: Any]) throws {
        let pid = params["pid"] as! pid_t
        let lifetime = ProcessLifetime(pid: pid, identity: params["identity"] as? String)
        guard mailbox == nil, ProcessLifetime.identify(pid)?.same(lifetime) == true,
              let path = TrainerTargetExecutable.path(for: pid), path == params["executable"] as? String else {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        }
        let owner = try session.bind(BackendTarget(lifetime: lifetime, executable: TrainerTargetExecutable(path)))
        do { try journal.requireClear(lifetime) }
        catch RecoveryFailure.unknown, RecoveryFailure.confirmed {
            throw WorkerFailure("restart_required", "hades2.error.restartRequired")
        }
        let endpoint = try MailboxEndpoint(
            tag: params["tag"] as! String, pid: pid, game: UUID(uuidString: params["game"] as! String)!,
            helperFile: URL(fileURLWithPath: params["helper"] as! String), cpu: CPU_TYPE_ARM64,
            isCurrent: { [session] in
                session.binding == owner && ProcessLifetime.identify(pid)?.same(lifetime) == true
            })
        guard try endpoint.ping()?.ready == true else {
            throw WorkerFailure("disconnected", "hades2.error.notAttached")
        }
        mailbox = try Hades2Mailbox(endpoint: endpoint, lifetime: lifetime, journal: journal,
                                   speedHelper: UUID(uuidString: params["speed"] as! String)!)
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        try dispatch(request.command, params: request.moduleParameters(), requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        if command == "bind" {
            try bind(params)
            return WorkerReply([:])
        }
        guard let mailbox else { throw WorkerFailure.invalid("Missing lifetime") }
        switch command {
        case "read": return WorkerReply(["speed": try mailbox.currentSpeed()])
        case "set": return WorkerReply(["speed": try mailbox.setSpeed(params["value"] as! Double, requestID: requestID)])
        case "retire": session.detach()
        case "close": try release()
        default: throw WorkerFailure.invalid(command)
        }
        return WorkerReply([:])
    }

    private func release() throws {
        defer { session.detach(); mailbox = nil }
        try mailbox?.close()
    }

    func close() {
        do { try release() }
        catch {
            fputs("EOF release failed: \(error)\n", stderr)
            exit(1)
        }
    }
}
