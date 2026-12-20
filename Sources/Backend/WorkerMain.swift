import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
enum WorkerMain {
    // BackendProcess.stop closes stdin and sends SIGTERM concurrently. Keep
    // adapter cleanup on the serial request thread, never inside the handler.
    private static let stopping = Atomic(false)

    static func main() {
        if CommandLine.arguments.count == 3 { exit(SelectedWorkerAdapter.helper(CommandLine.arguments[2])) }
        stopping.store(false, ordering: .relaxed)
        signal(SIGTERM) { _ in
            if !WorkerMain.stopping.exchange(true, ordering: .relaxed) { _ = close(STDIN_FILENO) }
        }
        do {
            try run()
        } catch {
            let detail = (error as? WorkerFailure)?.diagnostic ?? BackendDiagnostic.detail(for: error)
            fputs("Worker failed: \(detail)\n", stderr)
            exit(1)
        }
    }

    private static func run() throws {
        let args = CommandLine.arguments
        let env = ProcessInfo.processInfo.environment
        let identity = WorkerConfiguration.identity
        guard args.count == 4, args[2] == "--game", args[3] == identity.gameID,
              let home = env["HOME"], let directory = env["MGT_JSONL_SESSION_V1"] else {
            throw WorkerFailure.invalid("Worker expects its module manifest, --game and a Host session.")
        }
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: WorkerConfiguration.manifestURL))
        guard let module = manifest as? [String: Any], module["id"] as? String == identity.gameID,
              module["protocolVersion"] as? Int == identity.moduleProtocolVersion else {
            throw WorkerFailure.invalid("Selected module does not match the worker.")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let config = try JSONDecoder().decode(BackendSessionConfiguration.self,
            from: Data(contentsOf: root.appendingPathComponent("session.json")))
        guard config.matches(parentPID: getppid()) else {
            throw WorkerFailure.invalid("Invalid private JSONL session configuration.")
        }
        let channel = try BackendFileChannel(directory: root, inlineBytes: config.inlineBytes)
        defer {
            if getppid() != config.hostPID, root.lastPathComponent.hasPrefix("mgt-ipc-") {
                try? FileManager.default.removeItem(at: root)
            }
        }
        let adapter = try SelectedWorkerAdapter(dataDirectory: dataDirectory(home: home))
        defer { adapter.close() }
        let router = try WorkerRouter(adapter: adapter)
        try serve(channel, router)
    }

    /// The game's own data, shared by every worker for it, so a recovery
    /// journal fences a game process across workers.
    static func dataDirectory(home: String) -> URL {
        URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/MacGamingTrainer", isDirectory: true)
            .appendingPathComponent(WorkerConfiguration.identity.gameID, isDirectory: true)
    }

    private static func serve(_ channel: BackendFileChannel, _ router: WorkerRouter) throws {
        func accept(_ line: Data, oversized: Bool) throws {
            var id: String?
            let response: Data
            do {
                guard !oversized else { throw WorkerFailure.invalid("Request is too long.") }
                var payload = line
                let request: BackendFields
                if let control = try channel.inspectControl(line, request: true) {
                    id = control.id
                    request = try channel.readControl(control, parse: { data in
                        payload = data
                        return try BackendInboundRequest.parse(data)
                    }, id: { BackendInboundRequest(fields: $0).id })
                } else {
                    request = try BackendInboundRequest.parse(line) ?? [:]
                    id = BackendInboundRequest(fields: request).id
                    guard request["type"] != .string(BackendFileChannel.controlType) else {
                        throw BackendFileChannel.failure("Invalid private message descriptor.")
                    }
                }
                response = try router.route(BackendInboundRequest(fields: request), payload: payload)
            } catch let failure as WorkerFailure {
                response = try router.errorReply(id, failure)
            } catch {
                response = try router.errorReply(id, .invalid(BackendDiagnostic.detail(for: error)))
            }
            if stopping.load(ordering: .relaxed) { return }
            try FileHandle.standardOutput.write(contentsOf: channel.frame(response, id: id))
        }

        // Drain an overlong control as a single error, without buffering the
        // remainder or consuming the next line. Large valid messages use files.
        var bytes = [UInt8](repeating: 0, count: 8192)
        var line = Data()
        var oversized = false
        while !stopping.load(ordering: .relaxed) {
            let count = read(STDIN_FILENO, &bytes, bytes.count)
            if stopping.load(ordering: .relaxed) { return }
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
                    if stopping.load(ordering: .relaxed) { return }
                    try accept(line, oversized: oversized)
                    line.removeAll(keepingCapacity: true)
                    oversized = false
                }
                offset = end
            }
        }
    }
}
