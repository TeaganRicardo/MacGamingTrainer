import Darwin
import Foundation
import MGTMailboxClient

/// First Direct connection to a running Hades II process (#1488): runs inside a
/// short-lived `--bootstrap-mailbox` copy of the worker so parent cancellation
/// or death never leaves an in-flight attach abandoned.
enum Hades2Direct {
    static let mode = "--bootstrap-mailbox"
    private static let child = MailboxBootstrapChild()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        let remaining = ContinuousClock.now.duration(to: request.deadline) / .milliseconds(1)
        var frame = try JSONSerialization.data(withJSONObject: [
            "id": request.id,
            "pid": Int(request.lifetime.pid),
            "identity": request.lifetime.identity ?? "",
            "executable": target.executable.url.path,
            "socketPath": request.socketPath,
            "milliseconds": Int(remaining),
        ])
        frame.append(10)
        return try child.exchange(request, frame: frame) { task in
            guard let worker = TrainerTargetExecutable.path(for: getpid()) else { throw POSIXError(.ENOENT) }
            task.executableURL = URL(fileURLWithPath: worker)
            task.arguments = [WorkerConfiguration.manifestURL.path, mode]
            try task.run()
        } stillCurrent: {
            ProcessLifetime.identify(request.lifetime.pid)?.same(request.lifetime) == true
        }
    }

    static func serve() -> Int32 {
        // Parent timeout or SIGKILL must not stop safe-point cleanup.
        signal(SIGTERM, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        guard let line = readLine(),
              let request = try? JSONDecoder().decode(Hades2MachAttacher.Request.self, from: Data(line.utf8)) else {
            return EX_DATAERR
        }
        guard var reply = try? JSONSerialization.data(withJSONObject: perform(request)) else {
            return EX_SOFTWARE
        }
        reply.append(10)
        try? FileHandle.standardOutput.write(contentsOf: reply)
        while readLine() != nil {}
        return 0
    }

    private static func perform(_ request: Hades2MachAttacher.Request) -> [String: Any] {
        func reply(_ refusal: Hades2MachAttacher.Refusal?) -> [String: Any] {
            let state: [String: Any] = [
                "pid": NSNull(),
                "pendingResumePid": NSNull(),
                "cleanupPending": false,
                "tainted": refusal?.tainted == true,
            ]
            if let refusal {
                var error: [String: Any] = ["code": refusal.code]
                if !refusal.diagnostic.isEmpty { error["diagnostic"] = refusal.diagnostic }
                return ["id": request.id, "state": state, "error": error]
            }
            return ["id": request.id, "state": state, "result": true]
        }

        guard request.isCurrent else {
            return reply(Hades2MachAttacher.Refusal(code: "not_connected", tainted: false,
                                                    diagnostic: "Target process is no longer current"))
        }
        let margin = min(2000, max(200, request.milliseconds / 5))
        let budget = max(100, request.milliseconds - margin)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(budget))
        do {
            try Hades2MachAttacher.install(request, until: deadline)
            return reply(nil)
        } catch let refusal as Hades2MachAttacher.Refusal {
            return reply(refusal)
        } catch {
            return reply(Hades2MachAttacher.Refusal(code: "debugger_lost", tainted: false,
                                                    diagnostic: String(describing: error)))
        }
    }
}
