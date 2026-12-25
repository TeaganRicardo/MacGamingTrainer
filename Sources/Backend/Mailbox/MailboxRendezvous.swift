#if canImport(Darwin)
import Darwin
import Foundation
import MGTMailboxClient

/// The adapter maps these transport facts to its own presentation and journal.
enum MailboxFailure: Error, Equatable {
    case notSent(Int32)
    case wrongPeer
    case incompatible
    case invalidRequest
    case rejected(Int32, String)
    case notStarted(targetLost: Bool)
    case unacknowledged
    case unknown(String)
    case restartRequired
    /// The game retains a different receipt than the key named; nothing changed.
    case receiptMismatch
}

struct MailboxControl {
    let operation: UInt32
    let payload: Data

    init(_ operation: UInt32, payload: Data = Data()) {
        self.operation = operation
        self.payload = payload
    }
}

struct MailboxReply {
    let status: Int32
    let value: UInt32
    let number: Double
    let ready: Bool
    let tainted: Bool
    let diagnostic: String
    /// A retired lease's receipt waits for this producer to accept or reject it.
    var receiptPending: Bool = false
}

/// The adapter binds isCurrent to its observed process lifetime, not just PID.
/// Only bootstrap can use a debugger. Every installation uses a fresh slot.
struct MailboxEndpoint {
    /// One deadline covers each rendezvous exchange: connect, send and reply.
    static let exchangeSeconds: TimeInterval = 3

    let pid: pid_t
    let path: String
    let isCurrent: () -> Bool
    private let game: UUID
    private let helper: UUID

    init(tag: String, pid: pid_t, game: UUID, helperFile: URL, cpu: cpu_type_t,
         isCurrent: @escaping () -> Bool) throws {
        let env = ProcessInfo.processInfo.environment
        guard pid > 0, !tag.isEmpty, tag.utf8.allSatisfy({ isalnum(Int32($0)) != 0 && $0 < 128 }),
              env["MGT_MAILBOX_RENDEZVOUS"] != "0" else {
            throw MailboxFailure.notSent(EINVAL)
        }
        let base: String
        if let override = env["MGT_MAILBOX_RENDEZVOUS_DIR"], !override.isEmpty {
            base = override
        } else {
            var temp = [CChar](repeating: 0, count: Int(PATH_MAX))
            let size = confstr(_CS_DARWIN_USER_TEMP_DIR, &temp, temp.count)
            guard size > 0, size <= temp.count else { throw MailboxFailure.notSent(ENOENT) }
            base = String(decoding: temp.prefix(size - 1).map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
        let directory = URL(fileURLWithPath: base, isDirectory: true).resolvingSymlinksInPath()
        var info = stat()
        guard stat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw MailboxFailure.notSent(EACCES)
        }
        path = directory.appendingPathComponent("mgt-r-\(tag)-\(pid).sock").path
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw MailboxFailure.notSent(ENAMETOOLONG)
        }
        var uuid = MGTMailboxRdvRequest().dylib_uuid
        guard withUnsafeMutableBytes(of: &uuid, { bytes in
            mgtRdvReadFileUuid(helperFile.path, UInt32(cpu), UInt32(MH_DYLIB),
                               bytes.bindMemory(to: UInt8.self).baseAddress)
        }) != 0 else { throw MailboxFailure.incompatible }
        self.helper = UUID(uuid: uuid)
        self.pid = pid
        self.game = game
        self.isCurrent = isCurrent
    }

    static func forTarget(
        _ target: BackendTarget, tag: String, game: UUID, helperFile: URL, cpu: cpu_type_t
    ) throws -> MailboxEndpoint {
        let owner = target.lifetime
        let executable = target.executable.url
        return try MailboxEndpoint(tag: tag, pid: owner.pid, game: game, helperFile: helperFile, cpu: cpu) {
            guard let live = ProcessLifetime.identify(owner.pid), live.same(owner),
                  let path = TrainerTargetExecutable.path(for: live.pid) else { return false }
            return TrainerTargetExecutable(path).url == executable
        }
    }

    func ping() throws -> MailboxReply? {
        let reply: MailboxReply
        do {
            reply = try exchange(opcode: UInt32(MGT_RDV_PING))
        } catch MailboxFailure.notSent(let code) where code == ENOENT || code == ECONNREFUSED {
            return nil
        }
        guard reply.status == MGT_RDV_OK, reply.value == pid else { throw MailboxFailure.incompatible }
        return reply
    }

    private typealias Generation = (hi: UInt64, lo: UInt64)

    @discardableResult
    func install(generation: (UInt64, UInt64), slot: Int32, wake: Int32) throws -> MailboxReply {
        let reply = try exchange(opcode: UInt32(MGT_RDV_INSTALL_SLOT), generation: generation,
                                 descriptors: (slot, wake))
        if reply.tainted || reply.status == MGT_MAILBOX_INSTALL_RESTART_REQUIRED.rawValue {
            throw MailboxFailure.restartRequired
        }
        guard reply.status == MGT_RDV_OK else { throw MailboxFailure.rejected(reply.status, reply.diagnostic) }
        return reply
    }

    /// Copy the retained receipt named by `key`, for the active lease `generation`.
    /// Changes nothing in the game.
    func readRetained(_ key: MailboxRetainedKey, generation: (UInt64, UInt64)) throws -> MailboxRetainedReceipt {
        let file = try RetainedReceiptFile()
        let reply = try retained(UInt32(MGT_RDV_RETAINED_READ), key, generation: generation, file: file.descriptor)
        return try file.receipt(key, length: reply.value)
    }

    /// Accept unblocks the game's mailbox; reject leaves the game needing a restart.
    func resolveRetained(_ key: MailboxRetainedKey, generation: (UInt64, UInt64), accept: Bool) throws {
        let operation = accept ? MGT_RDV_RETAINED_ACCEPT : MGT_RDV_RETAINED_REJECT
        _ = try retained(UInt32(operation), key, generation: generation, file: nil)
    }

    private func retained(_ operation: UInt32, _ key: MailboxRetainedKey, generation: (UInt64, UInt64),
                          file: Int32?) throws -> MailboxReply {
        var wire = MGTMailboxRdvRetainedKey(generation_hi: key.generationHigh, generation_lo: key.generationLow,
                                            sequence: key.sequence)
        let payload = withUnsafeBytes(of: &wire) { Data($0) }
        let reply = try exchange(opcode: UInt32(MGT_RDV_RETAINED_RECEIPT), generation: generation,
                                 descriptors: file.map { ($0, Int32(-1)) }, control: MailboxControl(operation, payload: payload))
        guard reply.status == MGT_RDV_OK else {
            if reply.status == MGT_RDV_MISMATCH { throw MailboxFailure.receiptMismatch }
            if reply.tainted || reply.status == MGT_MAILBOX_INSTALL_RESTART_REQUIRED.rawValue {
                throw MailboxFailure.restartRequired
            }
            throw MailboxFailure.rejected(reply.status, reply.diagnostic)
        }
        return reply
    }

    func control(_ request: MailboxControl, generation: (UInt64, UInt64), mutating: Bool) throws -> MailboxReply {
        try exchange(opcode: UInt32(MGT_RDV_CONTROL), generation: generation, control: request, mutating: mutating)
    }

    private func exchange(opcode: UInt32, generation: Generation = (0, 0), descriptors: (Int32, Int32)? = nil,
                          control: MailboxControl? = nil, mutating: Bool = false) throws -> MailboxReply {
        let payload = control?.payload ?? Data()
        guard payload.count <= MGT_RDV_MAX_PAYLOAD else { throw MailboxFailure.invalidRequest }
        var request = MGTMailboxRdvRequest()
        request.magic = UInt32(MGTClientMagic)
        request.version = UInt32(MGTClientVersion)
        request.opcode = opcode
        request.subop = control?.operation ?? 0
        request.payload_len = UInt32(payload.count)
        request.hi = generation.hi
        request.lo = generation.lo
        request.dylib_uuid = helper.uuid
        request.game_uuid = game.uuid
        var message = withUnsafeBytes(of: &request) { Data($0) }
        message.append(payload)

        let socket = try RendezvousSocket(path: path, pid: pid)
        guard isCurrent() else { throw MailboxFailure.notSent(ESRCH) }
        do {
            try socket.send(message, descriptors: descriptors)
            var response = MGTMailboxRdvResponse()
            try withUnsafeMutableBytes(of: &response) { try socket.receive($0) }
            // A retained receipt request may name another key; the identities still must match.
            guard response.magic == request.magic, response.version == request.version,
                  response.status != MGT_RDV_MISMATCH || opcode == UInt32(MGT_RDV_RETAINED_RECEIPT),
                  response.diag_len <= MGT_RDV_MAX_DIAG,
                  UUID(uuid: response.dylib_uuid) == helper, UUID(uuid: response.game_uuid) == game else {
                throw MailboxFailure.incompatible
            }
            var diagnostic = [UInt8](repeating: 0, count: Int(response.diag_len))
            try diagnostic.withUnsafeMutableBytes { try socket.receive($0) }
            return MailboxReply(status: response.status, value: response.u32_value, number: response.f64_value,
                                ready: response.flags & UInt32(MGT_RDV_RESP_READY) != 0,
                                tainted: response.flags & UInt32(MGT_RDV_RESP_TAINTED) != 0,
                                diagnostic: String(decoding: diagnostic, as: UTF8.self),
                                receiptPending: response.flags & UInt32(MGT_RDV_RESP_RECEIPT_PENDING) != 0)
        } catch {
            if mutating { throw MailboxFailure.unknown("Lost control receipt: \(error)") }
            throw error
        }
    }
}

/// An unlinked private file the game writes a retained receipt into.
private final class RetainedReceiptFile {
    let descriptor: Int32
    private static let headerSize = MemoryLayout<MGTMailboxRdvRetainedHeader>.size

    init() throws {
        var template = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-receipt-XXXXXX").path.utf8CString
        descriptor = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard descriptor >= 0 else { throw MailboxFailure.notSent(errno) }
        guard template.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0,
              fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0, fchmod(descriptor, 0o600) == 0 else {
            throw MailboxFailure.notSent(errno)
        }
    }

    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

    private func readExactly(_ bytes: UnsafeMutableRawBufferPointer, at offset: Int) throws {
        var done = 0
        while done < bytes.count {
            let count = pread(descriptor, bytes.baseAddress! + done, bytes.count - done, off_t(offset + done))
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw MailboxFailure.incompatible }
            done += count
        }
    }

    func receipt(_ key: MailboxRetainedKey, length: UInt32) throws -> MailboxRetainedReceipt {
        var header = MGTMailboxRdvRetainedHeader()
        try withUnsafeMutableBytes(of: &header) { try readExactly($0, at: 0) }
        guard header.magic == UInt32(MGTClientRetainedMagic), header.version == UInt32(MGTClientRetainedVersion),
              header.reserved == 0, header.length == length, length <= UInt32(MGTClientResultCapacity),
              MailboxRetainedKey(generationHigh: header.generation_hi, generationLow: header.generation_lo,
                                 sequence: header.sequence) == key else {
            throw MailboxFailure.incompatible
        }
        var bytes = Data(count: Int(length))
        try bytes.withUnsafeMutableBytes { try readExactly($0, at: Self.headerSize) }
        return MailboxRetainedReceipt(key: key, outcome: header.outcome, status: header.status, bytes: bytes)
    }
}

/// A single deadline covers connect, descriptor transfer and every partial read.
private final class RendezvousSocket {
    private let fd: Int32
    private let deadline: UInt64

    init(path: String, pid: pid_t) throws {
        // A newly bootstrapped Rosetta listener thread starts only after debugserver
        // detaches, so Ping shares Core's 3-second rendezvous budget with Install/Control.
        deadline = mgt_mailbox_monotonic_ns() + UInt64(MailboxEndpoint.exchangeSeconds * 1e9)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MailboxFailure.notSent(errno) }
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size) == 0 else {
            throw MailboxFailure.notSent(errno)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        var value: Int32 = 0
        var length = size
        if rc != 0 {
            guard errno == EINPROGRESS else { throw MailboxFailure.notSent(errno) }
            do { try wait(POLLOUT) } catch let error as POSIXError { throw MailboxFailure.notSent(error.code.rawValue) }
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &value, &length) == 0 else { throw MailboxFailure.notSent(errno) }
            guard value == 0 else { throw MailboxFailure.notSent(value) }
        }
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &value, &length) == 0 else { throw MailboxFailure.notSent(errno) }
        guard value == pid else { throw MailboxFailure.wrongPeer }
    }

    deinit { if fd >= 0 { Darwin.close(fd) } }

    private func wait(_ event: Int32) throws {
        var pollFD = pollfd(fd: fd, events: Int16(event), revents: 0)
        while true {
            let now = mgt_mailbox_monotonic_ns()
            guard now < deadline else { throw POSIXError(.ETIMEDOUT) }
            let result = poll(&pollFD, 1, Int32((deadline - now + 999_999) / 1_000_000))
            if result > 0 { return }
            if result == 0 { throw POSIXError(.ETIMEDOUT) }
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    func send(_ data: Data, descriptors: (Int32, Int32)?) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let result: Int
                if let (slot, wake) = descriptors, offset == 0 {
                    result = mgtSendInstall(fd, bytes.baseAddress, bytes.count, slot, wake)
                } else {
                    result = Darwin.send(fd, bytes.baseAddress! + offset, bytes.count - offset, 0)
                }
                if result < 0 && (errno == EINTR || errno == EAGAIN) {
                    try wait(POLLOUT)
                    continue
                }
                guard result > 0 else { throw POSIXError(.EPIPE) }
                offset += result
            }
        }
    }

    func receive(_ bytes: UnsafeMutableRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            try wait(POLLIN)
            let result = recv(fd, bytes.baseAddress! + offset, bytes.count - offset, 0)
            if result < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard result > 0 else { throw POSIXError(.ECONNRESET) }
            offset += result
        }
    }
}
#endif
