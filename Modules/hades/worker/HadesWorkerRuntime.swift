import Foundation

/// Build-time dependencies only. Nothing in a Host request or the environment
/// can name a provider, an executable or a replacement route.
enum HadesWorkerRuntime {
    static func direct(_ target: BackendTarget, game: UUID) throws -> any HadesDirectMailbox {
        try HadesResidentMailbox(target, game: game, module: WorkerConfiguration.manifestURL.deletingLastPathComponent()) {
            try HadesDirect.handoff($0, target: target)
        }
    }

    static func launch(_ url: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = [url.absoluteString]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exited.signal() }
        try task.run()
        guard exited.wait(timeout: .now() + 10) == .success else {
            if task.isRunning { task.terminate() }
            throw WorkerFailure("outcome_unknown", "host.backend.error.outcomeUnknown",
                                diagnostic: "Steam launch was not confirmed before the deadline.")
        }
        guard task.terminationReason == .exit, task.terminationStatus == 0 else {
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Steam launch failed (open: \(task.terminationStatus)).")
        }
    }
}
