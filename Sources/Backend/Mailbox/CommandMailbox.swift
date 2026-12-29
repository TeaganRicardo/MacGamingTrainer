#if canImport(Darwin)
import Darwin
import Foundation
import MGTMailboxClient

/// A ticket belongs to one response of one lease. A delayed acceptance from
/// an old context must never acknowledge another command.
final class MailboxTicket {
    fileprivate enum Kind {
        case command(UInt64)
        case control(MailboxControl)
    }

    fileprivate let kind: Kind
    fileprivate init(_ kind: Kind) { self.kind = kind }
}

struct MailboxCommandReply {
    let ticket: MailboxTicket
    let sequence: UInt64
    let text: String
    let roundTripNS: UInt64
    let queueNS: UInt64
    let executionNS: UInt64
}

/// An authenticated COMPLETE envelope whose business outcome the adapter
/// cannot prove. Persist the uncertainty, then acknowledge its exact ticket.
/// This does not imply that a corrupt or unfinished native route is reusable.
struct MailboxUnconfirmed: Error {
    let ticket: MailboxTicket
    let detail: String
    let sequence: UInt64
}

/// An authenticated terminal no-start reply, whose journal must be settled
/// before the exact ticket is acknowledged. Opt-in for owned receipt ledgers.
struct MailboxRefusal: Error {
    let ticket: MailboxTicket
    let status: Int32
    let failure: any Error
}

enum MailboxErrorVerdict {
    case refusal(any Error)
    case unknown(String)
}

enum MailboxControlVerdict {
    case accepted
    case acknowledgeWith(MailboxControl)
    case failed(MailboxErrorVerdict)
}

/// Serialized, single-producer lease. The adapter owns the durable journal:
/// record intent before sending, accept a decoded result, then acknowledge.
/// No reconnect or command retry is implicit in this type.
final class CommandMailbox {
    private let endpoint: MailboxEndpoint
    private var slot: MailboxSlot?
    private var sequence: UInt64 = 0
    private var pending: MailboxTicket?
    private(set) var tainted = false
    /// The game keeps a lost worker's receipt and runs nothing until this
    /// lease accepts or rejects it. Until then, commands and controls fail
    /// as restartRequired before they are sent.
    private(set) var receiptPending: Bool
    private let generation: (UInt64, UInt64)

    /// Opt-in for a resident with explicit request wakeups. Existing frame-
    /// driven mailbox consumers retain their unchanged producer behavior.
    init(_ endpoint: MailboxEndpoint, wakeConsumer: Bool = false,
         onWakeEvent: (@Sendable (UInt8) -> Void)? = nil) throws {
        self.endpoint = endpoint
        let slot = try MailboxSlot(endpoint, wakeConsumer: wakeConsumer, onWakeEvent: onWakeEvent)
        self.slot = slot
        generation = (slot.hi, slot.lo)
        receiptPending = slot.receiptPending
    }

    /// The key of the next command's receipt. Journal it before execute().
    var nextReceiptKey: MailboxRetainedKey {
        MailboxRetainedKey(generationHigh: generation.0, generationLow: generation.1, sequence: sequence &+ 1)
    }

    func readRetained(_ key: MailboxRetainedKey) throws -> MailboxRetainedReceipt {
        guard !tainted else { throw MailboxFailure.restartRequired }
        return try endpoint.readRetained(key, generation: generation)
    }

    /// Accept only a receipt the caller's journal proves; anything else is rejected
    /// and the game then needs a restart.
    func resolveRetained(_ key: MailboxRetainedKey, accept: Bool) throws {
        guard !tainted else { throw MailboxFailure.restartRequired }
        if !accept { tainted = true }
        try endpoint.resolveRetained(key, generation: generation, accept: accept)
        if accept { receiptPending = false }
    }

    private func current() throws -> MailboxSlot {
        guard !tainted, !receiptPending else { throw MailboxFailure.restartRequired }
        guard pending == nil else { throw MailboxFailure.unacknowledged }
        guard let slot, endpoint.isCurrent() else { throw MailboxFailure.notSent(ESRCH) }
        return slot
    }

    func poison() {
        tainted = true
        if let slot {
            mgt_mailbox_poison(slot.memory, slot.hi, slot.lo)
            _ = slot.notifyConsumer()
        }
    }

    private func unknown(_ detail: String) -> MailboxFailure {
        poison()
        return .unknown(detail)
    }

    func close() throws {
        guard let slot else { return }
        if pending != nil { poison() }
        try slot.close()
        self.slot = nil
    }

    deinit {
        if pending != nil { poison() }
    }

    func acknowledge(_ ticket: MailboxTicket) throws {
        guard !tainted else { throw MailboxFailure.restartRequired }
        guard pending === ticket, let slot else { throw MailboxFailure.unacknowledged }
        switch ticket.kind {
        case .command(let sequence):
            guard mgt_mailbox_ack(slot.memory, slot.hi, slot.lo, sequence) == MGT_MAILBOX_OK else {
                throw unknown("Cannot acknowledge command \(sequence)")
            }
        case .control(let control):
            do {
                let reply = try endpoint.control(control, generation: (slot.hi, slot.lo), mutating: true)
                guard reply.status == MGT_RDV_OK, !reply.tainted else {
                    throw MailboxFailure.rejected(reply.status, reply.diagnostic)
                }
            } catch {
                throw unknown("Cannot acknowledge control: \(error)")
            }
        }
        pending = nil
    }

    /// The module owns control payloads, readback checks, and reset policy.
    func control(_ request: MailboxControl, mutating: Bool,
                 classify: (MailboxReply) -> MailboxControlVerdict) throws -> (MailboxReply, MailboxTicket?) {
        let slot = try current()
        guard !Task.isCancelled else { throw MailboxFailure.notSent(ECANCELED) }
        let reply: MailboxReply
        do {
            reply = try endpoint.control(request, generation: (slot.hi, slot.lo), mutating: mutating)
        } catch MailboxFailure.unknown(let detail) {
            throw unknown(detail)
        }
        // A failed readback can both describe this mutation and retire the
        // lease. Report the mutation once; future calls see restartRequired.
        switch classify(reply) {
        case .failed(.unknown(let detail)): throw unknown(detail)
        case _ where reply.tainted || reply.status == MGT_MAILBOX_INSTALL_RESTART_REQUIRED.rawValue:
            poison()
            throw MailboxFailure.restartRequired
        case .accepted: break
        case .acknowledgeWith(let control):
            pending = MailboxTicket(.control(control))
        case .failed(.refusal(let error)): throw error
        }
        return (reply, pending)
    }

    func execute(_ source: String, timeout: TimeInterval, claimedTimeout: TimeInterval? = nil,
                 classifyError: (Int32, String) -> MailboxErrorVerdict) throws -> MailboxCommandReply {
        try execute(timeout: timeout, claimedTimeout: claimedTimeout, classifyError: classifyError) { _ in
            Data(source.utf8)
        }
    }

    /// For a consumer whose request is a binary packet that names its own
    /// command sequence. `packet` gets the sequence this command will carry;
    /// if it throws, nothing was published.
    ///
    /// `timeout` bounds the wait for the game to claim the request; an
    /// unclaimed request is cancelled and was never run. A claimed request
    /// cannot be cancelled, and abandoning it makes the outcome unknown even
    /// if the game then finishes cleanly. `claimedTimeout`, when longer,
    /// keeps waiting for that request's own receipt, measured from
    /// publication. Pass only what the caller's own caller still allows.
    func execute(timeout: TimeInterval, claimedTimeout: TimeInterval? = nil,
                 deferRefusalACK: Bool = false, classifyError: (Int32, String) -> MailboxErrorVerdict,
                 packet: (UInt64) throws -> Data) throws -> MailboxCommandReply {
        let slot = try current()
        guard sequence < .max else { throw MailboxFailure.restartRequired }
        let source = try packet(sequence + 1)
        guard !source.isEmpty, source.count <= MGTClientSourceCapacity,
              timeout > 0, timeout <= 30,
              claimedTimeout.map({ $0.isFinite && $0 <= 600 }) ?? true else { throw MailboxFailure.invalidRequest }
        guard !Task.isCancelled else { throw MailboxFailure.notStarted(targetLost: false) }
        sequence += 1
        let started = mgt_mailbox_monotonic_ns()
        var deadline = started + UInt64(timeout * 1e9)
        let claimedDeadline = started + UInt64(max(timeout, claimedTimeout ?? 0) * 1e9)
        let published = source.withUnsafeBytes {
            mgt_mailbox_submit(slot.memory, slot.hi, slot.lo, sequence, $0.baseAddress, $0.count)
        }
        if published == MGT_MAILBOX_POISONED { throw unknown("Poisoned lease") }
        guard published == MGT_MAILBOX_OK else {
            throw MailboxFailure.rejected(Int32(published.rawValue), "Mailbox rejected publication")
        }
        // A failed wake follows publication, not the pre-send failure path.
        // Resolve the posted/claimed race through the ordinary cancellation
        // and retained receipt logic; never publish that mutation twice.
        if !slot.notifyConsumer() { deadline = started }
        var checkAt = started + 50_000_000
        var receipt = MGTMailboxReceipt()
        func read() throws -> Bool {
            let status = mgt_mailbox_read(slot.memory, slot.hi, slot.lo, sequence, &receipt,
                                          slot.output, Int(MGTClientResultCapacity))
            if status == MGT_MAILBOX_BUSY || status == MGT_MAILBOX_EMPTY { return false }
            guard status == MGT_MAILBOX_OK, receipt.sequence == sequence,
                  receipt.generation_hi == slot.hi, receipt.generation_lo == slot.lo,
                  receipt.length <= MGTClientResultCapacity else {
                throw unknown("Invalid receipt for command \(sequence): \(status.rawValue)")
            }
            return true
        }

        var targetLost = false
        while try !read() {
            let now = mgt_mailbox_monotonic_ns()
            if now >= checkAt {
                targetLost = !endpoint.isCurrent()
                checkAt = now + 50_000_000
            }
            if targetLost || now >= deadline || Task.isCancelled {
                // A claim may race the deadline. Resolve the terminal receipt
                // once, regardless of who won, without ever republishing.
                let cancel = mgt_mailbox_cancel(slot.memory, slot.hi, slot.lo, sequence)
                let cancelled = cancel == MGT_MAILBOX_OK
                // BUSY: the game claimed this request and is still running it.
                // Its own receipt, within the claimed budget, decides the outcome.
                if cancel == MGT_MAILBOX_BUSY, !targetLost, !Task.isCancelled, deadline < claimedDeadline, try !read() {
                    deadline = claimedDeadline
                    continue
                }
                guard try read(), !cancelled || receipt.outcome == MGT_MAILBOX_CANCELLED.rawValue else {
                    throw unknown("Lost receipt for command \(sequence)")
                }
                break
            }
            slot.wait(nanoseconds: min(deadline, checkAt) - now)
        }

        let bytes = UnsafeRawBufferPointer(start: slot.output, count: receipt.length)
        guard let text = String(validating: bytes, as: UTF8.self) else { throw unknown("Invalid UTF-8 receipt") }
        let ticket = MailboxTicket(.command(sequence))
        pending = ticket
        switch receipt.outcome {
        case MGT_MAILBOX_SUCCESS.rawValue where receipt.status == 0:
            return MailboxCommandReply(ticket: ticket, sequence: receipt.sequence, text: text, roundTripNS: mgt_mailbox_monotonic_ns() - started,
                                       queueNS: receipt.queue_ns, executionNS: receipt.execution_ns)
        case MGT_MAILBOX_CANCELLED.rawValue where receipt.status == 0 && receipt.length == 0
            && receipt.queue_ns == 0 && receipt.execution_ns == 0:
            let failure = MailboxFailure.notStarted(targetLost: targetLost)
            if deferRefusalACK { throw MailboxRefusal(ticket: ticket, status: 0, failure: failure) }
            try acknowledge(ticket)
            throw failure
        case MGT_MAILBOX_ERROR.rawValue where receipt.status != 0:
            switch classifyError(receipt.status, text) {
            case .refusal(let error):
                if deferRefusalACK { throw MailboxRefusal(ticket: ticket, status: receipt.status, failure: error) }
                try acknowledge(ticket)
                throw error
            case .unknown(let detail): throw MailboxUnconfirmed(ticket: ticket, detail: detail, sequence: sequence)
            }
        case MGT_MAILBOX_UNKNOWN.rawValue: throw unknown(text)
        default: throw unknown("Contradictory completion evidence")
        }
    }
}

/// The file is unlinked before SCM_RIGHTS transfer. Only the two mappings
/// survive installation; the wake socket exists only for this generation.
private final class MailboxSlot: @unchecked Sendable {
    let memory: UnsafeMutablePointer<MGTMailboxSlot>
    let output: UnsafeMutableRawPointer
    let hi = UInt64.random(in: 0 ... .max)
    let lo = UInt64.random(in: 1 ... .max)
    private(set) var receiptPending = false
    private let wakeLock = NSLock()
    private var wake: Int32 = -1
    private var consumerWakeFD: Int32 = -1 // guarded by wakeLock; source owns the fd
    private let wakeConsumer: Bool
    private var wakeSource: DispatchSourceRead?
    private let wakeQueue = DispatchQueue(label: "MacGamingTrainer.MailboxWake")
    private let commandWake = DispatchSemaphore(value: 0)
    private let wakeClosed = DispatchGroup()
    private static let size = MemoryLayout<MGTMailboxSlot>.size

    init(_ endpoint: MailboxEndpoint, wakeConsumer: Bool,
         onWakeEvent: (@Sendable (UInt8) -> Void)? = nil) throws {
        self.wakeConsumer = wakeConsumer
        var template = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-slot-XXXXXX").path.utf8CString
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw MailboxFailure.notSent(errno) }
        defer { Darwin.close(fd) }
        guard template.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, ftruncate(fd, off_t(Self.size)) == 0,
              let mapping = mmap(nil, Self.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0),
              mapping != MAP_FAILED else { throw MailboxFailure.notSent(errno) }
        memory = mapping.assumingMemoryBound(to: MGTMailboxSlot.self)
        output = .allocate(byteCount: Int(MGTClientResultCapacity), alignment: 1)
        guard mgt_mailbox_init(memory, hi, lo, UInt32(getpid()), UInt32(endpoint.pid)) == MGT_MAILBOX_OK else {
            throw MailboxFailure.incompatible
        }
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &pair) == 0 else { throw MailboxFailure.notSent(errno) }
        wake = pair[0]
        defer { Darwin.close(pair[1]) }
        let flags = fcntl(wake, F_GETFL)
        guard flags >= 0, fcntl(wake, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(wake, F_SETFD, FD_CLOEXEC) == 0, fcntl(pair[1], F_SETFD, FD_CLOEXEC) == 0 else {
            throw MailboxFailure.notSent(errno)
        }
        if wakeConsumer {
            var yes: Int32 = 1
            guard setsockopt(wake, SOL_SOCKET, SO_NOSIGPIPE, &yes,
                             socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                throw MailboxFailure.notSent(errno)
            }
        }
        receiptPending = try endpoint.install(generation: (hi, lo), slot: fd, wake: pair[1]).receiptPending
        let readFD = wake
        wake = -1
        let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: wakeQueue)
        let semaphore = commandWake
        source.setEventHandler { [weak self] in
            var byte: UInt8 = 0
            while self?.hasWakeSource == true {
                let received = recv(readFD, &byte, 1, MSG_DONTWAIT)
                if received > 0 {
                    if byte == 1 {
                        semaphore.signal()
                    } else if byte >= 2, self?.hasWakeSource == true {
                        // Cancellation may leave an already scheduled handler.
                        // Never dispatch a hint from a retired wake source.
                        onWakeEvent?(byte)
                    }
                    continue
                }
                if received < 0 && errno == EINTR { continue }
                if received < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { break }
                self?.cancelWakeSource()
                break
            }
        }
        let completion = wakeClosed
        completion.enter()
        source.setCancelHandler {
            Darwin.close(readFD)
            completion.leave()
        }
        wakeSource = source
        if wakeConsumer { consumerWakeFD = readFD }
        source.resume()
    }

    private var closed = false

    private func cancelWakeSource() {
        let source: DispatchSourceRead?
        let rawFD: Int32
        wakeLock.lock()
        source = wakeSource
        wakeSource = nil
        consumerWakeFD = -1
        rawFD = wake
        wake = -1
        wakeLock.unlock()
        source?.cancel()
        if rawFD >= 0 { Darwin.close(rawFD) }
    }

    private var hasWakeSource: Bool {
        wakeLock.lock()
        let active = wakeSource != nil
        wakeLock.unlock()
        return active
    }

    /// The reverse datagram is only a wake hint. The generation's mapped
    /// slot remains the sole command/close authority. A full datagram queue
    /// already contains a hint, so it needs no additional publication.
    func notifyConsumer() -> Bool {
        guard wakeConsumer else { return true }
        wakeLock.lock()
        defer { wakeLock.unlock() }
        guard consumerWakeFD >= 0 else { return false }
        var byte: UInt8 = 1
        while true {
            let sent = Darwin.send(consumerWakeFD, &byte, 1, MSG_DONTWAIT)
            if sent == 1 { return true }
            if sent < 0 && errno == EINTR { continue }
            return sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)
        }
    }

    func close() throws {
        // An event consumer cannot observe a closed slot after we close the
        // only notification endpoint. Publish the close first and wake once.
        let earlyStatus = wakeConsumer ? mgt_mailbox_close(memory, hi, lo) : nil
        if wakeConsumer { _ = notifyConsumer() }
        cancelWakeSource()
        // The serialized producer owns explicit close. Complete the descriptor
        // release before handing back the retired lease. The read handler and
        // deinit only request cancellation, since either can run on wakeQueue.
        wakeClosed.wait()
        let status = earlyStatus ?? mgt_mailbox_close(memory, hi, lo)
        guard status == MGT_MAILBOX_OK else {
            throw MailboxFailure.rejected(Int32(status.rawValue), "Mailbox close failed")
        }
        closed = true
    }

    deinit {
        if wakeConsumer, !closed {
            mgt_mailbox_close(memory, hi, lo)
            _ = notifyConsumer()
        }
        cancelWakeSource()
        if !wakeConsumer, !closed { mgt_mailbox_close(memory, hi, lo) }
        munmap(memory, Self.size)
        output.deallocate()
    }

    func wait(nanoseconds: UInt64) {
        guard hasWakeSource else {
            usleep(UInt32(min(nanoseconds / 1_000, 1_000)))
            return
        }
        let clamped = Int(min(nanoseconds, UInt64(Int.max)))
        _ = commandWake.wait(timeout: .now() + .nanoseconds(clamped))
    }
}
#endif
