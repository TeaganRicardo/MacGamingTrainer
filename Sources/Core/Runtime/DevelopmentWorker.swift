#if MGT_DEVELOPMENT_WORKER
import Foundation

/// A private artifact per build. Rebuilding must never overwrite the executable
/// still selected by automatic recovery or the last known-good rollback.
final class DevelopmentWorker {
    let directory: URL
    let manifest: URL
    var executable: URL { directory.appendingPathComponent("worker") }

    private init(checkout: URL, gameID: String) throws {
        manifest = checkout.appendingPathComponent("Modules/\(gameID)/module.json")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-build-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    enum Failure: String, LocalizedError {
        case checkout = "Set MGT_DEVELOPMENT_CHECKOUT to an absolute source checkout."
        case busy = "Worker busy or context changed. Finish the request and try again."
        case workspace = "Close this module's tool windows and finish Save operations first."
        case build = "Build failed. The current worker was not replaced."
        case incompatible = "Candidate hello failed. Check the module and protocol versions."
        case startup = "Worker startup failed. Use Return to Last Working Worker."
        case missing = "No previous worker is available."

        var errorDescription: String? { rawValue }
    }

    @MainActor
    static func build(gameID: String) async throws -> DevelopmentWorker {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MGT_DEVELOPMENT_CHECKOUT"], path.hasPrefix("/") else { throw Failure.checkout }
        let checkout = URL(fileURLWithPath: path, isDirectory: true)
        let candidate = try DevelopmentWorker(checkout: checkout, gameID: gameID)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.currentDirectoryURL = checkout
        process.arguments = ["python3", "-B", "Tools/build_swift_worker.py", gameID,
                             "--development", "--output", candidate.executable.path]
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { task in continuation.resume(returning: task.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else { throw Failure.build }
        return candidate
    }

    /// Probe only hello, using a disposable home and independent file channel.
    /// Wait for actual retirement, not just the request to stop, before handoff.
    @MainActor
    func verify(_ descriptor: GameModuleDescriptor) async throws {
        let home = directory.appendingPathComponent("probe")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let process = BackendProcess(executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            argumentsPrefix: ["HOME=\(home.path)", "CFFIXED_USER_HOME=\(home.path)", executable.path])
        let probe = BackendClient(process: process)
        let ok: Bool = try await withCheckedThrowingContinuation { continuation in
            var accepted = false
            do {
                try probe.start(scriptURL: manifest, expectation: BackendProtocolExpectation(
                    gameID: descriptor.id, hostProtocolVersion: descriptor.expectedHostProtocolVersion,
                    moduleProtocolVersion: descriptor.expectedModuleProtocolVersion),
                    onRequestStarted: { _, _ in }, onReply: { _ in }, onProtocolMismatch: { _ in },
                    onStderr: { _ in }, onLog: { _ in },
                    onTermination: { _, _ in continuation.resume(returning: accepted) },
                    onClientError: { _, _ in })
                probe.send("hello", operation: "hello", completion: { success in
                    accepted = success
                    process.stop()
                })
            } catch { continuation.resume(throwing: error) }
        }
        withExtendedLifetime(probe) {}
        guard ok else { throw Failure.incompatible }
    }
}
#endif
