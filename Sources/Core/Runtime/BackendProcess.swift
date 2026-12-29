import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Body-free opt-in records carried by the existing diagnostic callback.
/// Local intervals are logged in milliseconds and can overlap; they do not measure view rendering or FPS.
struct BackendOperationProfile {
    static let enabled = ProcessInfo.processInfo.environment["MGT_PROFILE_OPERATIONS"] == "1"
    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    static func emit(_ phase: String, id: String, command: String = "", seconds: @autoclosure () -> TimeInterval,
                     bytes: (reply: Int, payload: Int)? = nil, log: ((String) -> Void)?) {
        guard enabled, let log else { return }
        var record: [String: Any] = ["schema": 2, "component": "host", "phase": phase,
            "request_id": id, "command": command, "elapsed_ms": seconds() * 1_000]
        if let bytes {
            record["reply_bytes"] = bytes.reply     // Stdout line including LF, possibly just a control frame.
            record["payload_bytes"] = bytes.payload // JSON body without framing.
        }
        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        log("OperationProfile " + text)
    }
}

/// Process ownership and request callbacks share the client’s actor. Each
/// launch has its own pipe buffers, payload FIFO and private file session.
@MainActor
final class BackendProcess {
    private struct Worker {
        let process: Process
        let input: FileHandle
        let pipes: BackendPipes
        var escalation: Task<Void, Never>?
    }

    private var worker: Worker?
    private let writeQueue = DispatchQueue(label: "com.gao.macgamingtrainer.backend-write")
    private let executableURL: URL
    private let argumentsPrefix: [String]
    private let maxStdoutBufferBytes: Int
    private let maxStderrBufferBytes: Int
    private let forceKillDelay: TimeInterval

    init(
        executableURL: URL,
        argumentsPrefix: [String] = [],
        maxStdoutBufferBytes: Int = 1_048_576,
        maxStderrBufferBytes: Int = 65_536,
        forceKillDelay: TimeInterval = 1.5
    ) {
        self.executableURL = executableURL
        self.argumentsPrefix = argumentsPrefix
        self.maxStdoutBufferBytes = max(4_096, maxStdoutBufferBytes)
        self.maxStderrBufferBytes = max(4_096, maxStderrBufferBytes)
        self.forceKillDelay = max(0.1, forceKillDelay)
    }

    var isRunning: Bool { worker?.process.isRunning == true }
    var isStarted: Bool { worker != nil }

    struct Received {
        let envelope: BackendReceiptEnvelope?
        let lifecycle: BackendLifecycleEvent?
        let isLifecycle: Bool
        let payload: Data
        let result: [String: Any]?
        let state: [String: Any]?
        let deferredBody: TrainerJSON.Receipt?
        // Only the raw-message fixture adapter receives the full projection.
        let legacyFields: [String: Any]
    }

    func start(
        scriptURL: URL,
        gameID: String,
        onMessage: @escaping @MainActor @Sendable ([String: Any]) -> Void,
        onProtocolError: @escaping @MainActor @Sendable (String) -> Void,
        onStderr: @escaping @MainActor @Sendable (String) -> Void,
        onTermination: @escaping @MainActor @Sendable (Int32) -> Void,
        onProfile: (@MainActor @Sendable (String) -> Void)? = nil
    ) throws {
        try start(scriptURL: scriptURL, gameID: gameID, onReceipt: { onMessage($0.legacyFields) },
                  onProtocolError: onProtocolError, onStderr: onStderr, onTermination: onTermination,
                  onProfile: onProfile, includeLegacyFields: true)
    }

    func start(
        scriptURL: URL,
        gameID: String,
        hostProtocolRange: BackendHostProtocolRange? = nil,
        capabilities: [String]? = nil,
        onReceipt: @escaping @MainActor @Sendable (Received) -> Void,
        onProtocolError: @escaping @MainActor @Sendable (String) -> Void,
        onStderr: @escaping @MainActor @Sendable (String) -> Void,
        onTermination: @escaping @MainActor @Sendable (Int32) -> Void,
        onProfile: (@MainActor @Sendable (String) -> Void)? = nil,
        includeLegacyFields: Bool = false
    ) throws {
        guard worker == nil else { return }
        let task = Process()
        let session = try BackendFileSession(
            inlineBytes: min(65_536, maxStdoutBufferBytes),
            hostProtocolRange: hostProtocolRange,
            capabilities: capabilities
        )
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        task.executableURL = executableURL
        task.arguments = argumentsPrefix + [scriptURL.path, "--game", gameID]
        var environment = ProcessInfo.processInfo.environment
        environment["MGT_GAME_ID"] = gameID
        environment["MGT_JSONL_SESSION_V1"] = session.channel.directory.path
        task.environment = environment
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = stderr

        let pipes = BackendPipes(output: stdout.fileHandleForReading, errorOutput: stderr.fileHandleForReading,
            session: session, maxStdoutBufferBytes: maxStdoutBufferBytes, maxStderrBufferBytes: maxStderrBufferBytes,
            includeLegacyFields: includeLegacyFields, onReceipt: onReceipt, onProtocolError: onProtocolError,
            onStderr: onStderr, onProfile: onProfile)
        let writer = writeQueue
        task.terminationHandler = { [weak self] child in
            let status = child.terminationStatus
            Task { @MainActor [weak self] in
                // Keep the slot occupied until every complete line and the
                // final stderr fragment have reached their original owner.
                async let writes: Void = Self.finishWrites(on: writer)
                await pipes.finish()
                await writes
                self?.worker?.escalation?.cancel()
                self?.worker = nil
                writer.async { session.removeFiles() }
                onTermination(status)
            }
        }

        do {
            let inputDescriptor = stdin.fileHandleForWriting.fileDescriptor
            let inputFlags = fcntl(inputDescriptor, F_GETFL)
            guard inputFlags >= 0, fcntl(inputDescriptor, F_SETFL, inputFlags | O_NONBLOCK) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            #if canImport(Darwin)
            guard fcntl(inputDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            #endif
            try pipes.start()
            try task.run()
            worker = Worker(process: task, input: stdin.fileHandleForWriting, pipes: pipes)
        } catch {
            pipes.abort()
            try? stdin.fileHandleForWriting.close()
            writer.async { session.removeFiles() }
            throw error
        }
    }

    // A completed write can still have a callback pending on the actor.
    // Join that FIFO alongside stdout before allowing a replacement launch.
    private nonisolated static func finishWrites(on writer: DispatchQueue) async {
        await withCheckedContinuation { continuation in
            writer.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }

    /// Independent of the serial request writer: a replaced target must
    /// retire log delivery even while an old business receipt is outstanding.
    func writeLifecycleObservation(_ observation: BackendLifecycleRequest) throws {
        guard let worker, worker.process.isRunning else { throw BackendFileChannel.failure("Backend process is not running.") }
        try worker.pipes.session.channel.writeLifecycleObservation(observation)
    }

    func flushStderr(_ onMessage: (String) -> Void) {
        worker?.pipes.flushStderr(onMessage)
    }

    struct SendFailure: Error {
        let error: Error
        let terminal: Bool
        var outcomeUnknown = false
    }

    func send(_ object: [String: Any], completion: @escaping @MainActor @Sendable (SendFailure?) -> Void) {
        send(preparingFrame: {
            let snapshot = try object.mapValues(Self.snapshot)
            return { try $0.encode(snapshot) }
        }, completion: completion)
    }

    /// `deadline` is the Host's `BackendRequestDeadline` for this request.
    func send(id: String, command: String, body: BackendRequestBody, deadline: UInt64? = nil,
              completion: @escaping @MainActor @Sendable (SendFailure?) -> Void) {
        switch body {
        case .typed(let parameters):
            let coreReply = command == "hello" || command.hasPrefix("core.save.")
            worker?.pipes.preferTypedReceipt(for: coreReply ? id : nil)
            send(preparingFrame: { { try $0.frame(parameters.encode(id, command, deadline), id: id) } },
                 completion: completion)
        case .legacy(let parameters):
            worker?.pipes.preferTypedReceipt(for: nil)
            send(preparingFrame: {
                // Freeze only the module's opaque fields; the wire envelope
                // stays typed even for callers that still own object models.
                let fields = try parameters.mapValues(Self.snapshot)
                return { channel in
                    let request = BackendRequest(id: id, command: command,
                                                 params: try fields.mapValues(BackendValue.init), deadline: deadline)
                    return try channel.encode(request)
                }
            }, completion: completion)
        }
    }

    private typealias Frame = @Sendable (BackendFileChannel) throws -> Data

    private func send(preparingFrame: () throws -> Frame, completion: @escaping @MainActor @Sendable (SendFailure?) -> Void) {
        guard let worker, worker.process.isRunning else {
            completion(SendFailure(error: BackendFileChannel.failure("Backend process is not running."), terminal: true))
            return
        }
        let frame: Frame
        do {
            frame = try preparingFrame()
        } catch {
            writeQueue.async {
                DispatchQueue.main.async { completion(SendFailure(error: error, terminal: false)) }
            }
            return
        }
        let input = worker.input, task = worker.process, session = worker.pipes.session
        writeQueue.async {
            let data: Data
            do {
                data = try frame(session.channel)
            } catch {
                DispatchQueue.main.async { completion(SendFailure(error: error, terminal: false)) }
                return
            }
            var wroteBytes = false
            do {
                try session.write(data, to: input, process: task, wroteBytes: &wroteBytes)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                let outcomeUnknown = wroteBytes
                DispatchQueue.main.async { completion(SendFailure(error: error, terminal: true, outcomeUnknown: outcomeUnknown)) }
            }
        }
    }

    /// Freeze Foundation containers on the owner before encoding elsewhere.
    /// Preserve NSNumber's integer width, Boolean identity and floating bits.
    private nonisolated static func snapshot(_ value: Any) throws -> any Sendable {
        switch value {
        case let value as String: return value
        case let value as NSNumber: return value
        case is NSNull: return NSNull()
        case let object as [String: Any]: return try object.mapValues(snapshot)
        case let array as [Any]: return try array.map(snapshot)
        default: throw BackendFileChannel.failure("Backend request contains an unencodable JSON value.")
        }
    }

    func stop() {
        guard let current = worker, current.escalation == nil else { return }
        current.pipes.session.cancel()
        let input = current.input
        writeQueue.async { try? input.close() }
        current.pipes.stopReading()
        let child = current.process
        guard child.isRunning else { return }
        child.terminate()
        let deadline = SuspendingClock.now + .seconds(forceKillDelay)
        // An unresponsive UI must not leave a worker ignoring SIGTERM alive.
        worker?.escalation = Task.detached(priority: .utility) {
            do { try await Task.sleep(until: deadline, clock: .suspending) }
            catch { return }
            guard !Task.isCancelled, child.isRunning else { return }
            _ = kill(child.processIdentifier, SIGKILL)
        }
    }
}

#if !os(Linux)
extension FileHandle {
    /// Recheck readiness under the buffer lock. A flush may have consumed
    /// the bytes and availableData on an empty open pipe would block.
    func readBackendPipeIfReady() -> Data? {
        #if canImport(Darwin) || canImport(Glibc)
        var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
        guard poll(&descriptor, 1, 0) > 0,
              descriptor.revents & Int16(POLLIN | POLLHUP) != 0 else { return nil }
        #endif
        let data = availableData
        guard !data.isEmpty else {
            // EOF stays readable. Retire just this handler, leaving the other
            // stream and the final synchronous drain available until exit.
            readabilityHandler = nil
            return nil
        }
        return data
    }
}
#endif

/// FileHandle callbacks and explicit flushes can race. Only the byte buffers
/// are shared: a synchronous drain must work even when the main actor is busy.
/// Keep blocking pipe waits, file decoding and writes off cooperative executors.
private final class BackendPipes: Sendable {
    private struct Buffers {
        var stdout = Data()
        var stderr = Data()
        var dropped = 0
        var scheduled = false
        var reading = true
    }

    private let buffers = Mutex(Buffers())
    private let payloadQueue = DispatchQueue(label: "com.gao.macgamingtrainer.backend-payload")
    private let output: FileHandle
    private let errorOutput: FileHandle
    let session: BackendFileSession
    private let maxStdoutBufferBytes: Int
    private let maxStderrBufferBytes: Int
    private let includeLegacyFields: Bool
    // BackendClient admits one request at a time. This preference only
    // controls projection, never receipt validation or settlement.
    private let typedReceiptID = Mutex<Data?>(nil)

    func preferTypedReceipt(for id: String?) {
        typedReceiptID.withLock { $0 = id.map { Data($0.utf8) } }
    }
    private let onReceipt: @MainActor @Sendable (BackendProcess.Received) -> Void
    private let onProtocolError: @MainActor @Sendable (String) -> Void
    private let onStderr: @MainActor @Sendable (String) -> Void
    private let onProfile: (@MainActor @Sendable (String) -> Void)?
    #if os(Linux)
    private let readers = DispatchGroup()
    private let cancellation = Pipe()
    #endif

    init(output: FileHandle, errorOutput: FileHandle, session: BackendFileSession,
         maxStdoutBufferBytes: Int, maxStderrBufferBytes: Int, includeLegacyFields: Bool,
         onReceipt: @escaping @MainActor @Sendable (BackendProcess.Received) -> Void,
         onProtocolError: @escaping @MainActor @Sendable (String) -> Void,
         onStderr: @escaping @MainActor @Sendable (String) -> Void,
         onProfile: (@MainActor @Sendable (String) -> Void)?) {
        self.output = output
        self.errorOutput = errorOutput
        self.session = session
        self.maxStdoutBufferBytes = maxStdoutBufferBytes
        self.maxStderrBufferBytes = maxStderrBufferBytes
        self.includeLegacyFields = includeLegacyFields
        self.onReceipt = onReceipt
        self.onProtocolError = onProtocolError
        self.onStderr = onStderr
        self.onProfile = onProfile
    }

    func start() throws {
        #if os(Linux)
        // FileHandle read-source teardown races epoll delivery on Linux
        // (swift-corelibs-libdispatch#949). Keep these pipes off that event loop.
        for handle in [output, errorOutput] {
            let flags = fcntl(handle.fileDescriptor, F_GETFL)
            guard flags >= 0, fcntl(handle.fileDescriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        startLinuxReader(output)
        startLinuxReader(errorOutput)
        #else
        for handle in [output, errorOutput] {
            handle.readabilityHandler = { [weak self] handle in
                guard let self else { return }
                // Drain before returning a level-triggered notification.
                self.buffers.withLock { state in
                    guard state.reading, let data = handle.readBackendPipeIfReady() else { return }
                    self.receive(data, from: handle, state: &state)
                }
            }
        }
        #endif
    }

    func stopReading() {
        #if !os(Linux)
        output.readabilityHandler = nil
        errorOutput.readabilityHandler = nil
        buffers.withLock { $0.reading = false }
        #endif
    }

    func abort() {
        #if os(Linux)
        try? cancellation.fileHandleForWriting.close()
        readers.wait()
        #else
        stopReading()
        #endif
    }

    @MainActor
    func finish() async {
        // A child may retain inherited descriptors indefinitely. Drain the
        // available bytes, then join the readers and the payload FIFO.
        await withCheckedContinuation { continuation in
            let drained: @Sendable () -> Void = {
                DispatchQueue.main.async { continuation.resume() }
            }
            #if os(Linux)
            try? cancellation.fileHandleForWriting.close()
            readers.notify(queue: payloadQueue, execute: drained)
            #else
            stopReading()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                buffers.withLock { state in
                    drain(output, state: &state)
                    drain(errorOutput, state: &state)
                }
                payloadQueue.async(execute: drained)
            }
            #endif
        }
        deliverStderr()
    }

    @MainActor
    func flushStderr(_ onMessage: (String) -> Void) {
        let message = buffers.withLock { state in
            drain(errorOutput, state: &state)
            return takeStderr(&state)
        }
        if let message { onMessage(message) }
    }

    private func receive(_ data: Data, from handle: FileHandle, state: inout Buffers) {
        if handle === output {
            consume(data, buffer: &state.stdout)
            return
        }
        guard !data.isEmpty else { return }
        let remaining = max(0, maxStderrBufferBytes - state.stderr.count)
        state.stderr.append(data.prefix(remaining))
        if data.count > remaining {
            let discarded = data.count - remaining
            state.dropped = min(Int.max - discarded, state.dropped) + discarded
        }
        if !state.scheduled {
            state.scheduled = true
            DispatchQueue.main.async { [weak self] in self?.deliverStderr() }
        }
    }

    @MainActor
    private func deliverStderr() {
        if let message = buffers.withLock({ takeStderr(&$0) }) {
            onStderr(message)
        }
    }

    private func takeStderr(_ state: inout Buffers) -> String? {
        state.scheduled = false
        guard !state.stderr.isEmpty || state.dropped > 0 else { return nil }
        var message = String(decoding: state.stderr, as: UTF8.self)
        if state.dropped > 0 {
            if !message.isEmpty { message += "\n" }
            message += "[Trainer] stderr overflow droppedBytes=\(state.dropped)"
        }
        state.stderr.removeAll(keepingCapacity: true)
        state.dropped = 0
        return message
    }

    private func drain(_ handle: FileHandle, state: inout Buffers) {
        do {
            try drainPipeLocked(handle) { receive($0, from: handle, state: &state) }
        } catch {
            let name = handle === output ? "stdout" : "stderr"
            reportProtocolError("Failed to read backend \(name): \(BackendDiagnostic.detail(for: error))")
        }
    }

    #if os(Linux)
    private func startLinuxReader(_ handle: FileHandle) {
        let cancellation = cancellation.fileHandleForReading
        readers.enter()
        DispatchQueue(label: "com.gao.macgamingtrainer.backend-pipe").async { [self] in
            defer {
                withExtendedLifetime((handle, cancellation)) {}
                readers.leave()
            }
            var descriptors = [
                pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN | POLLHUP), revents: 0),
                pollfd(fd: cancellation.fileDescriptor, events: Int16(POLLHUP), revents: 0)
            ]
            while true {
                let ready = poll(&descriptors, nfds_t(descriptors.count), -1)
                if ready < 0 {
                    if errno == EINTR { continue }
                    let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    reportProtocolError("Backend pipe wait failed: \(BackendDiagnostic.detail(for: error))")
                    return
                }
                buffers.withLock { drain(handle, state: &$0) }
                if descriptors[0].revents & Int16(POLLHUP) != 0 || descriptors[1].revents != 0 { return }
            }
        }
    }
    #endif

    /// A byte-count snapshot also bounds cancellation when a descendant keeps
    /// writing after the worker exits; later output cannot extend this drain.
    private func drainPipeLocked(_ handle: FileHandle, onData: (Data) -> Void) throws {
        #if os(Linux)
        var available: CInt = 0
        guard ioctl(handle.fileDescriptor, UInt(FIONREAD), &available) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var remaining = Int(available)
        #else
        let queue = kqueue()
        guard queue >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(queue) }
        var change = kevent64_s()
        change.ident = UInt64(handle.fileDescriptor)
        change.filter = Int16(EVFILT_READ)
        change.flags = UInt16(EV_ADD | EV_ONESHOT)
        var event = kevent64_s()
        var timeout = timespec()
        let count = kevent64(queue, &change, 1, &event, 1, 0, &timeout)
        guard count >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard count == 0 || event.flags & UInt16(EV_ERROR) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(event.data))
        }
        var remaining = count == 0 ? 0 : Int(event.data)
        #endif
        var bytes = [UInt8](repeating: 0, count: 8 * 1024)
        while remaining > 0 {
            let count = read(handle.fileDescriptor, &bytes, min(bytes.count, remaining))
            if count > 0 {
                onData(Data(bytes.prefix(count)))
                remaining -= count
            } else if count == 0 {
                return
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    private func consume(_ data: Data, buffer: inout Data) {
        buffer.append(data)
        // Remove consumed bytes once, avoiding repeated shifts on bursts.
        var cursor = buffer.startIndex
        while cursor < buffer.endIndex, let newline = buffer[cursor...].firstIndex(of: 10) {
            let line = Data(buffer[cursor..<newline])
            cursor = buffer.index(after: newline)
            guard !line.isEmpty else { continue }
            guard line.count <= maxStdoutBufferBytes else {
                reportProtocolError("Backend stdout line exceeds \(maxStdoutBufferBytes) bytes.")
                continue
            }
            let started = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
            payloadQueue.async { [self] in decode(line, started: started) }
        }
        if cursor > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<cursor)
        }
        if buffer.count > maxStdoutBufferBytes {
            buffer.removeAll(keepingCapacity: false)
            reportProtocolError("Backend stdout buffer exceeded \(maxStdoutBufferBytes) bytes without a newline.")
        }
    }

    private func decode(_ line: Data, started: TimeInterval) {
        do {
            let control = try session.channel.inspectControl(line, request: false)
            let inline: TrainerJSON.Receipt?
            if control == nil {
                guard let body = try TrainerJSON.receipt(with: line) else {
                    deliverError("Backend stdout contains a non-object JSON value.")
                    return
                }
                inline = body
            } else {
                inline = nil
            }
            do {
                var payload = line
                let body: TrainerJSON.Receipt
                if let inline {
                    guard inline.type != BackendFileChannel.controlType else {
                        throw BackendFileChannel.failure("Invalid private message descriptor.")
                    }
                    body = inline
                } else if let control {
                    body = try session.channel.readControl(control, parse: { data in
                        payload = data
                        return try TrainerJSON.receipt(with: data)
                    }, id: \.id)
                } else {
                    return
                }
                let isLifecycle = body.type == "lifecycle"
                let lifecycle = isLifecycle && body.id == nil && control == nil
                    ? BackendLifecycleEvent.parse(payload) : nil
                let typed = isLifecycle ? nil : try? JSONDecoder().decode(BackendReceiptEnvelope.self, from: payload)
                // The framing parser and receipt decoder must agree on the
                // exact ID before this receipt can settle a queued write.
                let admitted = typed.flatMap { receipt -> BackendReceiptEnvelope? in
                    guard let decodedID = receipt.id, let framedID = body.id,
                          framedID.utf8.elementsEqual(decodedID.utf8) else { return nil }
                    return receipt
                }
                // Keep legacy game projection off the main actor. Core
                // typed consumers can use the original body without building
                // a dictionary; an explicit compatibility read still works.
                let deferProjection = !includeLegacyFields && admitted?.id.map { id in
                    typedReceiptID.withLock { $0 == Data(id.utf8) }
                } == true
                let project = !includeLegacyFields && !deferProjection
                let receipt = BackendProcess.Received(envelope: admitted, lifecycle: lifecycle, isLifecycle: isLifecycle, payload: payload,
                    result: project ? body.object("result") : nil,
                    state: project ? body.object("state") : nil,
                    deferredBody: deferProjection ? body : nil,
                    legacyFields: includeLegacyFields ? body.legacyObject : [:])
                let decodedAt = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
                let fileBytes = BackendOperationProfile.enabled ? control?.payloadBytes : nil
                deliver(receipt, started: started, decodedAt: decodedAt, bytes: (line.count + 1, fileBytes ?? line.count))
            } catch {
                deliverError("Invalid private backend message: \(BackendDiagnostic.detail(for: error))")
            }
        } catch {
            deliverError("Backend stdout contains invalid JSON: \(BackendDiagnostic.detail(for: error))")
        }
    }

    private func deliver(_ receipt: sending BackendProcess.Received, started: TimeInterval, decodedAt: TimeInterval,
                         bytes: (reply: Int, payload: Int)) {
        DispatchQueue.main.async { [self] in
            if BackendOperationProfile.enabled, let id = receipt.envelope?.id, let onProfile {
                BackendOperationProfile.emit("host.payload_decode", id: id,
                    seconds: decodedAt - started, bytes: bytes, log: { onProfile($0) })
                BackendOperationProfile.emit("host.reply_delivery_queue", id: id,
                    seconds: BackendOperationProfile.now() - decodedAt, log: { onProfile($0) })
            }
            onReceipt(receipt)
        }
    }

    private func reportProtocolError(_ message: String) {
        payloadQueue.async { [self] in deliverError(message) }
    }

    private func deliverError(_ message: String) {
        DispatchQueue.main.async { [self] in onProtocolError(message) }
    }
}

private final class BackendFileSession: Sendable {
    let channel: BackendFileChannel
    private let cancelled = Mutex(false)

    init(inlineBytes: Int, hostProtocolRange: BackendHostProtocolRange? = nil, capabilities: [String]? = nil) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-ipc-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        do {
            channel = try BackendFileChannel(directory: directory, inlineBytes: inlineBytes)
            let configuration = BackendSessionConfiguration(
                inlineBytes: inlineBytes,
                hostPID: getpid(),
                hostProtocolRange: hostProtocolRange,
                capabilities: capabilities
            )
            try JSONEncoder().encode(configuration).write(to: directory.appendingPathComponent("session.json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func removeFiles() { try? FileManager.default.removeItem(at: channel.directory) }
    func cancel() { cancelled.withLock { $0 = true } }
    private var isCancelled: Bool { cancelled.withLock { $0 } }

    /// Cancellation also releases a writer when a descendant retains stdin.
    /// The original handle closes on its writer queue after this loop exits.
    func write(_ data: Data, to input: FileHandle, process: Process, wroteBytes: inout Bool) throws {
        #if os(Linux)
        // A reader can exit between poll and write. Keep its SIGPIPE local to
        // this writer rather than changing the application's signal policy.
        var blocked = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGPIPE)
        var previous = sigset_t()
        let maskError = pthread_sigmask(SIG_BLOCK, &blocked, &previous)
        guard maskError == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(maskError)) }
        defer {
            if sigismember(&previous, SIGPIPE) == 0 {
                var pending = sigset_t()
                sigpending(&pending)
                if sigismember(&pending, SIGPIPE) == 1 {
                    var signal: Int32 = 0
                    sigwait(&blocked, &signal)
                }
            }
            pthread_sigmask(SIG_SETMASK, &previous, nil)
        }
        #endif
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                guard !isCancelled, process.isRunning else { throw BackendFileChannel.failure("Backend request was canceled.") }
                var writable = pollfd(fd: input.fileDescriptor, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&writable, 1, 100)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw BackendFileChannel.posixError()
                }
                if ready == 0 { continue }
                guard !isCancelled, process.isRunning else { throw BackendFileChannel.failure("Backend request was canceled.") }
                #if canImport(Darwin)
                let count = Darwin.write(input.fileDescriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                #else
                let count = Glibc.write(input.fileDescriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                #endif
                if count > 0 {
                    wroteBytes = true
                    offset += count
                } else if count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) {
                    continue
                } else {
                    throw BackendFileChannel.posixError()
                }
            }
        }
    }
}
