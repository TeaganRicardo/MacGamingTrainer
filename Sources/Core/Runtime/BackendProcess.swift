import Foundation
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

/// Game-agnostic JSONL worker process. It knows nothing about any specific game or
/// trainer command schema; game modules own request semantics and state decode.
final class BackendProcess {
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var errorOutput: FileHandle?
    private let readQueue = DispatchQueue(label: "com.gao.macgamingtrainer.backend-process")
    private let writeQueue = DispatchQueue(label: "com.gao.macgamingtrainer.backend-write")
    private let payloadQueue = DispatchQueue(label: "com.gao.macgamingtrainer.backend-payload")
    private var fileSession: BackendFileSession?
    private var buffer = Data()
    private var stderrBuffer = Data()
    private var stderrDroppedBytes = 0
    private var stderrDeliveryScheduled = false
    private var stdoutHandlerEnabled = false
    private var stderrHandlerEnabled = false
    private var stderrCallback: ((String) -> Void)?
    private var profileLog: ((String) -> Void)?
    private var pipeErrorCallback: ((String) -> Void)?

    private let executableURL: URL
    private let usesBundledPython: Bool
    private let argumentsPrefix: [String]
    private let maxStdoutBufferBytes: Int
    private let maxStderrBufferBytes: Int
    private let forceKillDelay: TimeInterval

    private static var bundledPythonExecutableURL: URL {
        guard let resources = Bundle.main.resourceURL else {
            preconditionFailure("Application resources are unavailable.")
        }
        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        preconditionFailure("Unsupported architecture for bundled Python runtime.")
        #endif
        return resources
            .appendingPathComponent("Python", isDirectory: true)
            .appendingPathComponent(architecture, isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("python3", isDirectory: false)
    }

    init(
        executableURL: URL? = nil,
        argumentsPrefix: [String] = ["-u"],
        maxStdoutBufferBytes: Int = 1_048_576,
        maxStderrBufferBytes: Int = 65_536,
        forceKillDelay: TimeInterval = 1.5
    ) {
        self.executableURL = executableURL ?? Self.bundledPythonExecutableURL
        self.usesBundledPython = executableURL == nil
        self.argumentsPrefix = executableURL == nil ? ["-I", "-B"] + argumentsPrefix : argumentsPrefix
        self.maxStdoutBufferBytes = max(4_096, maxStdoutBufferBytes)
        self.maxStderrBufferBytes = max(4_096, maxStderrBufferBytes)
        self.forceKillDelay = max(0.1, forceKillDelay)
    }

    var isRunning: Bool { process?.isRunning == true }
    var isStarted: Bool { process != nil }

    func start(
        scriptURL: URL,
        gameID: String,
        onMessage: @escaping ([String: Any]) -> Void,
        onProtocolError: @escaping (String) -> Void,
        onStderr: @escaping (String) -> Void,
        onTermination: @escaping (Int32) -> Void,
        onProfile: ((String) -> Void)? = nil
    ) throws {
        guard process == nil else { return }
        profileLog = onProfile
        stderrCallback = onStderr
        readQueue.sync {
            buffer.removeAll(keepingCapacity: false)
            stderrBuffer.removeAll(keepingCapacity: false)
            stderrDroppedBytes = 0
            stderrDeliveryScheduled = false
            stdoutHandlerEnabled = true
            stderrHandlerEnabled = true
        }

        let task = Process()
        let session = try BackendFileSession(inlineBytes: min(65_536, maxStdoutBufferBytes))
        fileSession = session
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        task.executableURL = executableURL
        task.arguments = argumentsPrefix + [scriptURL.path, "--game", gameID]
        var environment = ProcessInfo.processInfo.environment
        if usesBundledPython {
            environment.removeValue(forKey: "PYTHONPATH")
            environment.removeValue(forKey: "PYTHONHOME")
        }
        environment["PYTHONUNBUFFERED"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["MGT_GAME_ID"] = gameID
        environment["MGT_JSONL_SESSION_V1"] = session.directory.path
        task.environment = environment
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = stderr

        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        errorOutput = stderr.fileHandleForReading
        pipeErrorCallback = onProtocolError

        #if os(Linux)
        // FileHandle read-source teardown races epoll delivery on Linux
        // (swift-corelibs-libdispatch#949). Keep these pipes off that event loop.
        let readers = DispatchGroup()
        let cancellation = Pipe()
        #else
        // Drain before returning a level-triggered notification. Deferring the
        // read queues repeated callbacks for the same bytes and starves delivery.
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.readQueue.sync { [weak self] in
                guard let self, self.stdoutHandlerEnabled, self.output === handle,
                      let data = self.readPipeIfReadableLocked(handle) else { return }
                self.consume(data, onMessage: onMessage, onProtocolError: onProtocolError)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.readQueue.sync { [weak self] in
                guard let self, self.stderrHandlerEnabled, self.errorOutput === handle else { return }
                self.readStderrIfReadableLocked(handle)
            }
        }
        #endif
        let cleanupQueue = writeQueue
        task.terminationHandler = { [weak self] task in
            let status = task.terminationStatus
            #if os(Linux)
            // A descendant may still own a writer after this process exits.
            // Wake both readers to drain available bytes without waiting for EOF.
            try? cancellation.fileHandleForWriting.close()
            #endif
            guard let owner = self else {
                cleanupQueue.async { session.removeFiles() }
                #if os(Linux)
                readers.notify(queue: .main) { onTermination(status) }
                #else
                DispatchQueue.main.async { onTermination(status) }
                #endif
                return
            }
            let finish = {
                owner.flushStderr { message in
                    onStderr(message)
                }
                owner.pipeErrorCallback = nil
                #if !os(Linux)
                owner.output?.readabilityHandler = nil
                owner.errorOutput?.readabilityHandler = nil
                #endif
                owner.input = nil
                owner.output = nil
                owner.errorOutput = nil
                owner.stderrCallback = nil
                owner.process = nil
                owner.fileSession = nil
                owner.writeQueue.async { session.removeFiles() }
                owner.readQueue.sync {
                    owner.buffer.removeAll(keepingCapacity: false)
                    owner.stderrBuffer.removeAll(keepingCapacity: false)
                    owner.stderrDroppedBytes = 0
                    owner.stderrDeliveryScheduled = false
                    owner.stdoutHandlerEnabled = false
                    owner.stderrHandlerEnabled = false
                }
                onTermination(status)
            }
            #if os(Linux)
            readers.notify(queue: owner.payloadQueue) { DispatchQueue.main.async(execute: finish) }
            #else
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            owner.readQueue.async {
                owner.stdoutHandlerEnabled = false
                owner.stderrHandlerEnabled = false
                do {
                    try owner.drainPipeLocked(stdout.fileHandleForReading) { data in
                        owner.consume(data, onMessage: onMessage, onProtocolError: onProtocolError)
                    }
                } catch {
                    owner.reportProtocolError("Failed to read backend stdout: \(BackendDiagnostic.detail(for: error))", callback: onProtocolError)
                }
                owner.drainStderrPipeLocked(stderr.fileHandleForReading)
                owner.payloadQueue.async { DispatchQueue.main.async(execute: finish) }
            }
            #endif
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
            #if os(Linux)
            for handle in [stdout.fileHandleForReading, stderr.fileHandleForReading] {
                let flags = fcntl(handle.fileDescriptor, F_GETFL)
                guard flags >= 0, fcntl(handle.fileDescriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            startLinuxReader(stdout.fileHandleForReading, cancellation: cancellation.fileHandleForReading,
                             readers: readers, onProtocolError: onProtocolError) { [weak self] data in
                self?.consume(data, onMessage: onMessage, onProtocolError: onProtocolError)
            }
            startLinuxReader(stderr.fileHandleForReading, cancellation: cancellation.fileHandleForReading,
                             readers: readers, onProtocolError: onProtocolError) { [weak self] data in
                self?.enqueueStderrLocked(data)
            }
            #endif
            try task.run()
            process = task
        } catch {
            #if os(Linux)
            try? cancellation.fileHandleForWriting.close()
            readers.wait()
            #else
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            #endif
            pipeErrorCallback = nil
            try? stdin.fileHandleForWriting.close()
            input = nil
            output = nil
            errorOutput = nil
            stderrCallback = nil
            readQueue.sync {
                stderrBuffer.removeAll(keepingCapacity: false)
                stderrDroppedBytes = 0
                stderrDeliveryScheduled = false
                stdoutHandlerEnabled = false
                stderrHandlerEnabled = false
            }
            process = nil
            fileSession = nil
            writeQueue.async { session.removeFiles() }
            throw error
        }
    }

    /// Deliver all stderr already read or available from the worker without
    /// blocking on an empty pipe. Normal stderr delivery is coalesced and bounded
    /// so a burst cannot enqueue an unbounded number of main-thread callbacks.
    func flushStderr(_ onMessage: @escaping (String) -> Void) {
        guard let handle = errorOutput else { return }
        #if !os(Linux)
        handle.readabilityHandler = nil
        #endif
        readQueue.sync {
            stderrHandlerEnabled = false
            drainStderrPipeLocked(handle)
        }

        let message = readQueue.sync {
            takeStderrBufferLocked()
        }
        if let message {
            onMessage(message)
        }

        #if !os(Linux)
        readQueue.sync {
            stderrHandlerEnabled = true
        }
        handle.readabilityHandler = { [weak self] handle in
            self?.readQueue.sync { [weak self] in
                guard let self, self.stderrHandlerEnabled, self.errorOutput === handle else { return }
                self.readStderrIfReadableLocked(handle)
            }
        }
        #endif
    }

    struct SendFailure: Error {
        let error: Error
        let terminal: Bool
        var outcomeUnknown = false
    }

    func send(_ object: [String: Any], completion: @escaping (SendFailure?) -> Void) {
        guard let input, let task = process, let session = fileSession, task.isRunning else {
            completion(SendFailure(error: BackendFileSession.failure("Backend process is not running."), terminal: true))
            return
        }
        writeQueue.async {
            let data: Data
            do {
                data = try session.encode(object)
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

    /// Gracefully terminates the worker and escalates to SIGKILL if it ignores
    /// termination. The Process instance remains owned until terminationHandler
    /// runs, preventing a new backend from racing the old one.
    func stop() {
        let task = process
        let oldInput = input
        fileSession?.cancel()
        writeQueue.async { try? oldInput?.close() }
        #if !os(Linux)
        output?.readabilityHandler = nil
        errorOutput?.readabilityHandler = nil
        #endif
        readQueue.sync {
            stdoutHandlerEnabled = false
            stderrHandlerEnabled = false
        }
        guard let task, task.isRunning else { return }

        task.terminate()
        let pid = task.processIdentifier
        let delay = forceKillDelay
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            guard task.isRunning else { return }
            #if canImport(Darwin) || canImport(Glibc)
            _ = kill(pid, SIGKILL)
            #endif
        }
    }

    private func enqueueStderrLocked(_ data: Data) {
        guard !data.isEmpty else { return }
        let remaining = max(0, maxStderrBufferBytes - stderrBuffer.count)
        if remaining > 0 {
            stderrBuffer.append(data.prefix(remaining))
        }
        if data.count > remaining {
            stderrDroppedBytes = min(Int.max - (data.count - remaining), stderrDroppedBytes) + (data.count - remaining)
        }
        if !stderrDeliveryScheduled {
            stderrDeliveryScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.deliverStderr()
            }
        }
    }

    private func deliverStderr() {
        let message = readQueue.sync {
            takeStderrBufferLocked()
        }
        guard let message else { return }
        stderrCallback?(message)
    }

    private func takeStderrBufferLocked() -> String? {
        guard !stderrBuffer.isEmpty || stderrDroppedBytes > 0 else {
            stderrDeliveryScheduled = false
            return nil
        }
        var message = String(decoding: stderrBuffer, as: UTF8.self)
        if stderrDroppedBytes > 0 {
            if !message.isEmpty {
                message += "\n"
            }
            message += "[Trainer] stderr overflow droppedBytes=\(stderrDroppedBytes)"
        }
        stderrBuffer.removeAll(keepingCapacity: true)
        stderrDroppedBytes = 0
        stderrDeliveryScheduled = false
        return message.isEmpty ? nil : message
    }

    /// Every pipe read is serialized on readQueue. Multiple readability
    /// callbacks may have been queued for the same bytes; after the first one
    /// drains them, another availableData call would block on an open but quiet
    /// worker. Check readiness at execution time, not callback-enqueue time.
    private func readPipeIfReadableLocked(_ handle: FileHandle) -> Data? {
        #if canImport(Darwin) || canImport(Glibc)
        var descriptor = pollfd(
            fd: handle.fileDescriptor,
            events: Int16(POLLIN | POLLHUP),
            revents: 0
        )
        guard poll(&descriptor, 1, 0) > 0,
              descriptor.revents & Int16(POLLIN | POLLHUP) != 0 else { return nil }
        #endif
        let data = handle.availableData
        return data.isEmpty ? nil : data
    }

    private func readStderrIfReadableLocked(_ handle: FileHandle) {
        guard let data = readPipeIfReadableLocked(handle) else { return }
        enqueueStderrLocked(data)
    }

    private func drainStderrPipeLocked(_ handle: FileHandle) {
        do {
            try drainPipeLocked(handle, onData: enqueueStderrLocked)
        } catch {
            if let pipeErrorCallback {
                reportProtocolError("Failed to read backend stderr: \(BackendDiagnostic.detail(for: error))", callback: pipeErrorCallback)
            }
        }
    }

    #if os(Linux)
    private func startLinuxReader(
        _ handle: FileHandle, cancellation: FileHandle, readers: DispatchGroup,
        onProtocolError: @escaping (String) -> Void, onData: @escaping (Data) -> Void
    ) {
        readers.enter()
        DispatchQueue(label: "com.gao.macgamingtrainer.backend-pipe").async { [weak self] in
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
                    self?.reportProtocolError("Backend pipe wait failed: \(BackendDiagnostic.detail(for: error))", callback: onProtocolError)
                    return
                }
                guard let owner = self else { return }
                do {
                    try owner.readQueue.sync {
                        try owner.drainPipeLocked(handle, onData: onData)
                    }
                    if descriptors[0].revents & Int16(POLLHUP) != 0 || descriptors[1].revents != 0 { return }
                } catch {
                    owner.reportProtocolError("Failed to read backend pipe: \(BackendDiagnostic.detail(for: error))", callback: onProtocolError)
                    return
                }
            }
        }
    }
    #endif

    /// Called only on readQueue, including explicit stderr flushes.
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

    private func consume(
        _ data: Data,
        onMessage: @escaping ([String: Any]) -> Void,
        onProtocolError: @escaping (String) -> Void
    ) {
        buffer.append(data)

        // Parse every complete JSONL line first, then discard the consumed
        // prefix once. Removing from the front for every line turns a burst of
        // replies into repeated O(n) Data shifts. This keeps the same message
        // delivery semantics while making stdout handling linear in burst size.
        var cursor = buffer.startIndex
        while cursor < buffer.endIndex,
              let newline = buffer[cursor...].firstIndex(of: 10) {
            let line = Data(buffer[cursor..<newline])
            cursor = buffer.index(after: newline)
            guard !line.isEmpty else { continue }
            guard line.count <= maxStdoutBufferBytes else {
                reportProtocolError("Backend stdout line exceeds \(maxStdoutBufferBytes) bytes.", callback: onProtocolError)
                continue
            }
            do {
                let decodeStarted = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
                guard let envelope = try TrainerJSON.object(with: line) as? [String: Any] else {
                    reportProtocolError("Backend stdout contains a non-object JSON value.", callback: onProtocolError)
                    continue
                }
                let session = fileSession
                let log = profileLog
                payloadQueue.async {
                    do {
                        let object = try session?.decode(envelope) ?? envelope
                        let decodedAt = BackendOperationProfile.enabled ? BackendOperationProfile.now() : 0
                        // File decoding has already verified the actual payload length.
                        let fileBytes = BackendOperationProfile.enabled && envelope["type"] as? String == "mgt.file"
                            ? envelope["bytes"] as? Int : nil
                        DispatchQueue.main.async {
                            if BackendOperationProfile.enabled, let id = object["id"] as? String {
                                BackendOperationProfile.emit("host.payload_decode", id: id,
                                    seconds: decodedAt - decodeStarted,
                                    bytes: (line.count + 1, fileBytes ?? line.count), log: log)
                                BackendOperationProfile.emit("host.reply_delivery_queue", id: id,
                                    seconds: BackendOperationProfile.now() - decodedAt, log: log)
                            }
                            onMessage(object)
                        }
                    } catch {
                        DispatchQueue.main.async { onProtocolError("Invalid private backend message: \(BackendDiagnostic.detail(for: error))") }
                    }
                }
            } catch {
                reportProtocolError("Backend stdout contains invalid JSON: \(BackendDiagnostic.detail(for: error))", callback: onProtocolError)
            }
        }
        if cursor > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<cursor)
        }

        if buffer.count > maxStdoutBufferBytes {
            buffer.removeAll(keepingCapacity: false)
            reportProtocolError("Backend stdout buffer exceeded \(maxStdoutBufferBytes) bytes without a newline.", callback: onProtocolError)
        }
    }

    private func reportProtocolError(_ message: String, callback: @escaping (String) -> Void) {
        payloadQueue.async { DispatchQueue.main.async { callback(message) } }
    }
}

private final class BackendFileSession: BackendFileChannel {
    private let cancellationLock = NSLock()
    private var cancelled = false

    init(inlineBytes: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-ipc-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        do {
            try super.init(directory: directory, inlineBytes: inlineBytes)
            let configuration = try JSONSerialization.data(withJSONObject: ["version": 1, "inlineBytes": inlineBytes, "hostPID": getpid()])
            try configuration.write(to: directory.appendingPathComponent("session.json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func removeFiles() { try? FileManager.default.removeItem(at: directory) }

    func cancel() {
        cancellationLock.lock()
        cancelled = true
        cancellationLock.unlock()
    }

    private var isCancelled: Bool {
        cancellationLock.lock()
        defer { cancellationLock.unlock() }
        return cancelled
    }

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
                guard !isCancelled, process.isRunning else { throw Self.failure("Backend request was canceled.") }
                var writable = pollfd(fd: input.fileDescriptor, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&writable, 1, 100)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw Self.posixError()
                }
                if ready == 0 { continue }
                guard !isCancelled, process.isRunning else { throw Self.failure("Backend request was canceled.") }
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
                    throw Self.posixError()
                }
            }
        }
    }
}
