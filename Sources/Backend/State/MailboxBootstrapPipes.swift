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

    private func retire() throws {
        let sentEOF = (try? input.close()) != nil
        let closed = (try? output.close()) != nil
        guard sentEOF && closed else { throw POSIXError(.EIO) }
    }

    /// The module encodes one request; the session owns receipt classification.
    func exchange(_ request: MailboxBootstrapRequest, frame: Data) throws -> [String: Any] {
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
        try retire()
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
