import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

extension MailboxBootstrapChild {
    /// Hands off a one-shot mailbox bootstrap request to a short-lived copy of
    /// the current worker executable so parent termination cannot cut off release.
    func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget, mode: String) throws -> [String: Any] {
        let remaining = max(1, Int(ContinuousClock.now.duration(to: request.deadline) / .milliseconds(1)))
        var frame = try JSONSerialization.data(withJSONObject: [
            "id": request.id,
            "pid": Int(request.lifetime.pid),
            "identity": request.lifetime.identity ?? "",
            "executable": target.executable.url.path,
            "socketPath": request.socketPath,
            "milliseconds": remaining,
        ])
        frame.append(10)
        return try exchange(request, frame: frame) { task in
            guard let worker = TrainerTargetExecutable.path(for: getpid()) else { throw POSIXError(.ENOENT) }
            task.executableURL = URL(fileURLWithPath: worker)
            task.arguments = [WorkerConfiguration.manifestURL.path, mode]
            try task.run()
        } stillCurrent: {
            ProcessLifetime.identify(request.lifetime.pid)?.same(request.lifetime) == true
        }
    }
}
