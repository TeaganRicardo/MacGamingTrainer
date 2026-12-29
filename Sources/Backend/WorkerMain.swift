import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
enum WorkerMain {
    // Only the signal handler and normal teardown can take this private
    // writer. Its hangup wakes poll even if SIGTERM reaches another thread.
    private static let shutdownWriter = Atomic<Int32>(-1)
    private static var stopping: Bool { shutdownWriter.load(ordering: .relaxed) < 0 }

    private static func requestStop() {
        let saved = errno
        let writer = shutdownWriter.exchange(-1, ordering: .relaxed)
        if writer >= 0 { _ = close(writer) }
        errno = saved
    }

    private static func shutdownNotification() throws -> Int32 {
        // Never close or reuse the Host's input from a signal handler. A
        // concurrent read can otherwise restart on an unrelated descriptor.
        var wakeup: [Int32] = [-1, -1]
        guard fcntl(STDIN_FILENO, F_GETFD) >= 0, pipe(&wakeup) == 0 else {
            throw BackendFileChannel.posixError()
        }
        guard fcntl(wakeup[0], F_SETFD, FD_CLOEXEC) == 0,
              fcntl(wakeup[1], F_SETFD, FD_CLOEXEC) == 0 else {
            let error = BackendFileChannel.posixError()
            _ = close(wakeup[0])
            _ = close(wakeup[1])
            throw error
        }
        shutdownWriter.store(wakeup[1], ordering: .relaxed)
        signal(SIGTERM) { _ in WorkerMain.requestStop() }
        return wakeup[0]
    }

    static func main() {
        if CommandLine.arguments.count == 3 { exit(SelectedWorkerAdapter.helper(CommandLine.arguments[2])) }
        do {
            let notification = try shutdownNotification()
            defer {
                requestStop()
                _ = close(notification)
            }
            try run(notification: notification)
        } catch {
            let detail = (error as? WorkerFailure)?.diagnostic ?? BackendDiagnostic.detail(for: error)
            fputs("Worker failed: \(detail)\n", stderr)
            exit(1)
        }
    }

    private static func run(notification: Int32) throws {
        let args = CommandLine.arguments
        let env = ProcessInfo.processInfo.environment
        let identity = WorkerConfiguration.identity
        guard args.count == 4, args[2] == "--game", args[3] == identity.gameID,
              let home = env["HOME"], let directory = env["MGT_JSONL_SESSION_V1"] else {
            throw WorkerFailure.invalid("Worker expects its module manifest, --game and a Host session.")
        }
        let module = try BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL)
        guard module["id"] as? String == identity.gameID else {
            throw WorkerFailure.invalid("Selected module does not match the worker.")
        }
        if module["packSchemaVersion"] != nil {
            guard BackendFiles.integer(module["moduleProtocolVersion"]) == identity.moduleProtocolVersion else {
                throw WorkerFailure.invalid("Selected module does not match the worker.")
            }
        } else {
            guard BackendFiles.integer(module["protocolVersion"]) == identity.moduleProtocolVersion else {
                throw WorkerFailure.invalid("Selected module does not match the worker.")
            }
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let config = try JSONDecoder().decode(BackendSessionConfiguration.self,
            from: Data(contentsOf: root.appendingPathComponent("session.json")))
        guard config.matches(parentPID: getppid()) else {
            throw WorkerFailure.invalid("Invalid private JSONL session configuration.")
        }
        guard let negotiatedHostVersion = config.negotiatedHostProtocolVersion(
            workerRange: identity.hostProtocolRange
        ) else {
            throw WorkerFailure.invalid("Host protocol range is incompatible with this worker.")
        }
        let sessionIdentity = BackendProtocolExpectation(
            gameID: identity.gameID,
            hostProtocolVersion: negotiatedHostVersion,
            moduleProtocolVersion: identity.moduleProtocolVersion,
            hostProtocolRange: identity.hostProtocolRange
        )
        let channel = try BackendFileChannel(directory: root, inlineBytes: config.inlineBytes)
        defer {
            if getppid() != config.hostPID, root.lastPathComponent.hasPrefix("mgt-ipc-") {
                try? FileManager.default.removeItem(at: root)
            }
        }
        let adapter = try SelectedWorkerAdapter(dataDirectory: dataDirectory(home: home))
        defer { adapter.close() }
        // FileChannel and stdout are shared by the request loop and native
        // event delivery. Serialize complete frames; never interleave bytes.
        let output = NSLock()
        func write(_ data: Data, id: String?) throws {
            output.lock(); defer { output.unlock() }
            guard !stopping else { return }
            try FileHandle.standardOutput.write(contentsOf: channel.frame(data, id: id))
        }
        let router = try WorkerRouter(adapter: adapter, identity: sessionIdentity, emitLifecycle: { subscription, sequence, signal in
            let event = BackendLifecycleEvent(identity: sessionIdentity, subscription: subscription, sequence: sequence, signal: signal)
            do { try write(JSONEncoder().encode(event), id: nil) }
            catch { /* The pipe owner will retire the Worker on transport loss. */ }
        })
        #if canImport(Darwin)
        let lifecycle = router.lifecycle.map { WorkerLifecycleMonitor(channel: channel, observer: $0) }
        defer { lifecycle?.stop(); router.stopLifecycle() }
        try serve(channel, router, notification: notification, write: write, greeted: { lifecycle?.start() })
        #else
        defer { router.stopLifecycle() }
        try serve(channel, router, notification: notification, write: write, greeted: {})
        #endif
    }

    /// The game's own data, shared by every worker for it, so a recovery
    /// journal fences a game process across workers.
    static func dataDirectory(home: String) -> URL {
        BackendDataLayout.directory(gameID: WorkerConfiguration.identity.gameID,
                                    home: URL(fileURLWithPath: home, isDirectory: true))
    }

    private static func serve(_ channel: BackendFileChannel, _ router: WorkerRouter, notification: Int32,
                              write: (Data, String?) throws -> Void, greeted: () -> Void) throws {
        func accept(_ line: Data, oversized: Bool) throws {
            var id: String?
            var hello = false
            let response: Data
            do {
                guard !oversized else { throw WorkerFailure.invalid("Request is too long.") }
                let request: BackendInboundRequest
                if let control = try channel.inspectControl(line, request: true) {
                    id = control.id
                    request = try channel.readControl(control, parse: BackendInboundRequest.parse, id: { $0.id })
                } else {
                    request = try BackendInboundRequest.parse(line) ?? BackendInboundRequest(fields: [:])
                    id = request.id
                    guard request.fields["type"] != .string(BackendFileChannel.controlType) else {
                        throw BackendFileChannel.failure("Invalid private message descriptor.")
                    }
                }
                response = try router.route(request)
                hello = request.command == "hello" && (try? JSONDecoder().decode(BackendHello.Read.self, from: response)) != nil
            } catch let failure as WorkerFailure {
                response = try router.errorReply(id, failure)
            } catch {
                response = try router.errorReply(id, .invalid(BackendDiagnostic.detail(for: error)))
            }
            if stopping { return }
            try write(response, id)
            if hello { greeted() }
        }

        // Drain an overlong control as a single error, without buffering the
        // remainder or consuming the next line. Large valid messages use files.
        var bytes = [UInt8](repeating: 0, count: 8192)
        var line = Data()
        var oversized = false
        var inputs = [
            pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
            pollfd(fd: notification, events: Int16(POLLIN), revents: 0),
        ]
        while !stopping {
            let ready = poll(&inputs, 2, -1)
            if stopping { return }
            if ready < 0 {
                if errno == EINTR { continue }
                throw BackendFileChannel.posixError()
            }
            if inputs[1].revents != 0 { return }
            // POLLHUP can arrive together with final input. Read through EOF.
            let count = read(STDIN_FILENO, &bytes, bytes.count)
            if stopping { return }
            if count < 0 {
                if errno == EINTR { continue }
                throw BackendFileChannel.posixError()
            }
            if count == 0 {
                if !line.isEmpty || oversized { try accept(line, oversized: oversized) }
                return
            }
            var offset = 0
            while offset < count {
                let end = bytes[offset..<count].firstIndex(of: 10).map { $0 + 1 } ?? count
                if line.count + end - offset > channel.inlineBytes { oversized = true }
                if !oversized { line.append(contentsOf: bytes[offset..<end]) }
                if bytes[end - 1] == 10 {
                    if stopping { return }
                    try accept(line, oversized: oversized)
                    line.removeAll(keepingCapacity: true)
                    oversized = false
                }
                offset = end
            }
        }
    }
}
