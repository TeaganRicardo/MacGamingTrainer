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

/// Shared bounded Steam URL launcher used by Swift workers (Hades I & Hades II).
enum WorkerSteamLaunch {
    static func open(
        _ url: URL,
        timeout: TimeInterval = 10,
        onSpawnError: ((Error) -> WorkerFailure)? = nil
    ) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = [url.absoluteString]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exited.signal() }
        do {
            try task.run()
        } catch {
            if let mapped = onSpawnError?(error) { throw mapped }
            throw error
        }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            if task.isRunning { task.terminate() }
            throw WorkerFailure(
                "outcome_unknown",
                "host.backend.error.outcomeUnknown",
                diagnostic: "Steam launch was not confirmed before the deadline."
            )
        }
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            throw WorkerFailure(
                "operation_failed",
                "host.backend.error.operationFailed",
                diagnostic: "Steam launch failed (open: \(task.terminationStatus))."
            )
        }
    }
}
