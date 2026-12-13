import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One serial, pre-established child channel. The caller owns the child; this
/// object consumes only the parent's two pipe ends. Never wait for child exit.
final class MailboxBootstrapPipes {
    struct NotSent: Error {
        let id: String
        fileprivate init(_ request: MailboxBootstrapRequest) { id = request.id }
    }

    private static let sidecarLimit = 8 * 1024 * 1024 // v1 framing, including newline
    private let input: FileHandle
    private let output: FileHandle
    private let limit: Int
    private var consumed = false

    init(toChild: Pipe, fromChild: Pipe, maximumLineBytes: Int = MailboxBootstrapPipes.sidecarLimit) {
        input = toChild.fileHandleForWriting
        output = fromChild.fileHandleForReading
        limit = min(maximumLineBytes, Self.sidecarLimit)
    }

    deinit {
        if !consumed { try? retire() }
    }

    private func retire(confirmEOFBy deadline: ContinuousClock.Instant? = nil) throws {
        do {
            try input.close()
            if let deadline {
                // A suffix in a later read is as invalid as one in the first
                // buffer. Read at most one more byte; never drain a bad peer.
                var byte: UInt8 = 0
                while true {
                    try wait(output.fileDescriptor, POLLIN | POLLHUP, until: deadline)
                    let count = read(output.fileDescriptor, &byte, 1)
                    if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    guard count == 0 else { throw POSIXError(.EIO) }
                    break
                }
            }
        } catch {
            try? output.close()
            throw error
        }
        try output.close()
    }

    fileprivate func cancel(_ request: MailboxBootstrapRequest) throws -> Never {
        guard !consumed else { throw POSIXError(.EBADF) }
        consumed = true
        try retire()
        throw NotSent(request)
    }

    /// The module encodes one request; the session owns receipt classification.
    func exchange(_ request: MailboxBootstrapRequest, frame: Data) throws -> [String: Any] {
        try exchange(request, frame: frame, confirmEOF: false)
    }

    fileprivate func exchange(
        _ request: MailboxBootstrapRequest, frame: Data, confirmEOF: Bool
    ) throws -> [String: Any] {
        guard !consumed else { throw POSIXError(.EBADF) }
        consumed = true
        var sent = 0
        let reply: [String: Any]
        do {
            guard ContinuousClock.now < request.deadline, frame.count <= limit, frame.last == 10, !frame.dropLast().contains(10),
                  try BackendFiles.json(frame)["id"] as? String == request.id else { throw POSIXError(.EINVAL) }
            for fd in [input.fileDescriptor, output.fileDescriptor] {
                let flags = fcntl(fd, F_GETFL)
                guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
            }
            try send(frame, deadline: request.deadline, sent: &sent)
            reply = try receive(deadline: request.deadline)
        } catch {
            // Uncertain closure is never evidence that a reservation can be withdrawn.
            try retire()
            if sent == 0 { throw NotSent(request) }
            throw error
        }
        try retire(confirmEOFBy: confirmEOF ? request.deadline : nil)
        return reply
    }

    private func wait(_ fd: Int32, _ events: Int32, until deadline: ContinuousClock.Instant) throws {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw POSIXError(.ETIMEDOUT) }
            let (seconds, fraction) = min(remaining, .seconds(1)).components
            let milliseconds = seconds * 1000 + fraction / 1_000_000_000_000_000
            let rc = poll(&descriptor, 1, Int32(max(1, milliseconds)))
            if rc < 0 && errno == EINTR { continue }
            guard rc >= 0 else { throw POSIXError(.EIO) }
            if rc == 0 { continue }
            guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            guard descriptor.revents & Int16(events) != 0 else { throw POSIXError(.EPIPE) }
            return
        }
    }

    private func send(_ frame: Data, deadline: ContinuousClock.Instant, sent: inout Int) throws {
        let fd = input.fileDescriptor
        #if canImport(Darwin)
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { throw POSIXError(.EIO) }
        #else
        // Same thread-local SIGPIPE policy as the Host's BackendFileSession writer.
        var blocked = sigset_t(), previous = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGPIPE)
        guard pthread_sigmask(SIG_BLOCK, &blocked, &previous) == 0 else { throw POSIXError(.EIO) }
        defer {
            if sigismember(&previous, SIGPIPE) == 0 {
                var zero = timespec()
                while sigtimedwait(&blocked, nil, &zero) < 0 && errno == EINTR {}
            }
            pthread_sigmask(SIG_SETMASK, &previous, nil)
        }
        #endif
        try frame.withUnsafeBytes { bytes in
            while sent < bytes.count {
                try wait(fd, POLLOUT, until: deadline)
                let n = write(fd, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw POSIXError(.EPIPE) }
                sent += n
            }
        }
    }

    private func receive(deadline: ContinuousClock.Instant) throws -> [String: Any] {
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while line.count < limit {
            try wait(output.fileDescriptor, POLLIN, until: deadline)
            let size = min(buffer.count, limit - line.count)
            let n = read(output.fileDescriptor, &buffer, size)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { throw POSIXError(.EPIPE) }
            line.append(contentsOf: buffer.prefix(n))
            if let end = buffer.prefix(n).firstIndex(of: 10) {
                guard end == n - 1 else { throw POSIXError(.EINVAL) }
                return try BackendFiles.json(line)
            }
        }
        throw POSIXError(.EMSGSIZE)
    }
}

/// One serial owner per backend. The module starts only its own child; there
/// is no command, executable or target selection on this boundary.
final class MailboxBootstrapChild {
    private var child: Process?
    var running: Bool { child?.isRunning == true }

    /// Launch only configures and starts the child; do not wait for a
    /// greeting or touch its streams. Recheck the binding after spawn.
    func exchange(
        _ request: MailboxBootstrapRequest, frame: Data,
        launch: (Process) throws -> Void, stillCurrent: () -> Bool
    ) throws -> [String: Any] {
        guard !running, ContinuousClock.now < request.deadline else {
            throw MailboxBootstrapPipes.NotSent(request)
        }
        let task = Process(), input = Pipe(), output = Pipe()
        let done = DispatchSemaphore(value: 0)
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { _ in done.signal() }
        child = task
        // Pipes are retired before signalling. Keep ownership through actual
        // exit even if cleanup outlasts this request; never wait indefinitely.
        defer {
            if task.isRunning { task.terminate() }
            else { child = nil }
        }
        let pipes = MailboxBootstrapPipes(toChild: input, fromChild: output)
        do {
            try start(task, launch)
            guard task.isRunning, stillCurrent() else { throw POSIXError(.ECANCELED) }
        } catch {
            // Launch or identity failed before we handed off a single byte.
            try pipes.cancel(request)
        }

        let reply = try pipes.exchange(request, frame: frame, confirmEOF: true)
        // EOF asks the one-shot child to close. A reply alone does not
        // establish clean shutdown, nor does process exit imply release.
        let (seconds, fraction) = ContinuousClock.now.duration(to: request.deadline).components
        let remaining = Double(seconds) + Double(fraction) / 1e18
        guard remaining > 0, done.wait(timeout: .now() + remaining) == .success,
              ContinuousClock.now < request.deadline else { throw POSIXError(.ETIMEDOUT) }
        guard task.terminationReason == .exit, task.terminationStatus == 0 else { throw POSIXError(.EIO) }
        return reply
    }

    // Dispatch threads can launch a backend with SIGTERM blocked. Inheriting
    // that mask again would make Process.terminate() ineffective at timeout.
    private func start(_ task: Process, _ launch: (Process) throws -> Void) throws {
        var term = sigset_t(), previous = sigset_t()
        sigemptyset(&term)
        sigaddset(&term, SIGTERM)
        guard pthread_sigmask(SIG_UNBLOCK, &term, &previous) == 0 else { throw POSIXError(.EIO) }
        defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
        try launch(task)
    }
}
