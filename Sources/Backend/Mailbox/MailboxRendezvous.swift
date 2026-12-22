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
}

/// The adapter binds isCurrent to its observed process lifetime, not just PID.
/// Only bootstrap can use a debugger. Every installation uses a fresh slot.
struct MailboxEndpoint {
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

    func install(generation: (UInt64, UInt64), slot: Int32, wake: Int32) throws {
        let reply = try exchange(opcode: UInt32(MGT_RDV_INSTALL_SLOT), generation: generation,
                                 descriptors: (slot, wake))
        if reply.tainted || reply.status == MGT_MAILBOX_INSTALL_RESTART_REQUIRED.rawValue {
            throw MailboxFailure.restartRequired
        }
        guard reply.status == MGT_RDV_OK else { throw MailboxFailure.rejected(reply.status, reply.diagnostic) }
    }

    func control(_ request: MailboxControl, generation: (UInt64, UInt64), mutating: Bool) throws -> MailboxReply {
        try exchange(opcode: UInt32(MGT_RDV_CONTROL), generation: generation, control: request, mutating: mutating)
    }

    /// Read-only cross-process receipt query over rendezvous v2. Always fails
    /// closed to .inFlightOrUnknown on version mismatch, taint, or I/O failure.
    func queryReceipt(generation: (UInt64, UInt64), sequence: UInt64,
                      requestID: String, startToken: String) -> OwnedMailboxReceipt {
        let idBytes = Array(requestID.utf8)
        let tokenBytes = Array(startToken.utf8)
        guard (generation.0 != 0 || generation.1 != 0), sequence != 0,
              idBytes.count <= 512, tokenBytes.count <= 512,
              isCurrent() else {
            return .inFlightOrUnknown
        }
        var header = MGTMailboxRdvReceiptQuery(
            sequence: sequence,
            request_id_len: UInt32(idBytes.count),
            start_token_len: UInt32(tokenBytes.count)
        )
        var payload = withUnsafeBytes(of: &header) { Data($0) }
        payload.append(contentsOf: idBytes)
        payload.append(contentsOf: tokenBytes)
        guard payload.count <= Int(MGT_RDV_MAX_RECEIPT_QUERY) else {
            return .inFlightOrUnknown
        }
        var request = MGTMailboxRdvRequest()
        request.magic = UInt32(MGTClientMagic)
        request.version = UInt32(MGTClientVersion)
        request.opcode = UInt32(MGT_RDV_QUERY_RECEIPT)
        request.payload_len = UInt32(payload.count)
        request.hi = generation.0
        request.lo = generation.1
        request.dylib_uuid = helper.uuid
        request.game_uuid = game.uuid
        var message = withUnsafeBytes(of: &request) { Data($0) }
        message.append(payload)

        do {
            let socket = try RendezvousSocket(path: path, pid: pid)
            guard isCurrent() else { return .inFlightOrUnknown }
            try socket.send(message, descriptors: nil)
            var response = MGTMailboxRdvResponse()
            try withUnsafeMutableBytes(of: &response) { try socket.receive($0) }
            guard response.magic == request.magic, response.version == request.version,
                  response.status == MGT_RDV_OK,
                  response.flags & UInt32(MGT_RDV_RESP_TAINTED) == 0,
                  UUID(uuid: response.dylib_uuid) == helper, UUID(uuid: response.game_uuid) == game else {
                return .inFlightOrUnknown
            }
            var rhdr = MGTMailboxRdvReceiptReply()
            try withUnsafeMutableBytes(of: &rhdr) { try socket.receive($0) }
            let length = Int(rhdr.receipt_len)
            guard length <= Int(MGTClientResultCapacity) else { return .inFlightOrUnknown }
            var body = Data(count: length)
            if length > 0 {
                try body.withUnsafeMutableBytes { try socket.receive($0) }
            }
            switch response.u32_value {
            case 1 where rhdr.receipt_status == 0:
                return .completedOK(body)
            case 2 where rhdr.receipt_status != 0:
                return .completedError(status: rhdr.receipt_status, detail: body)
            case 3 where rhdr.receipt_status == 0 && length == 0:
                return .notClaimedProven
            default:
                return .inFlightOrUnknown
            }
        } catch {
            return .inFlightOrUnknown
        }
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
            guard response.magic == request.magic, response.version == request.version,
                  response.status != MGT_RDV_MISMATCH, response.diag_len <= MGT_RDV_MAX_DIAG,
                  UUID(uuid: response.dylib_uuid) == helper, UUID(uuid: response.game_uuid) == game else {
                throw MailboxFailure.incompatible
            }
            var diagnostic = [UInt8](repeating: 0, count: Int(response.diag_len))
            try diagnostic.withUnsafeMutableBytes { try socket.receive($0) }
            return MailboxReply(status: response.status, value: response.u32_value, number: response.f64_value,
                                ready: response.flags & UInt32(MGT_RDV_RESP_READY) != 0,
                                tainted: response.flags & UInt32(MGT_RDV_RESP_TAINTED) != 0,
                                diagnostic: String(decoding: diagnostic, as: UTF8.self))
        } catch {
            if mutating { throw MailboxFailure.unknown("Lost control receipt: \(error)") }
            throw error
        }
    }
}

/// A single deadline covers connect, descriptor transfer and every partial read.
private final class RendezvousSocket {
    private let fd: Int32
    private let deadline: UInt64

    init(path: String, pid: pid_t) throws {
        // A newly bootstrapped Rosetta listener thread starts only after debugserver
        // detaches, so Ping shares Core's 3-second rendezvous budget with Install/Control.
        deadline = mgt_mailbox_monotonic_ns() + 3_000_000_000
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
/// Read-only cross-process receipt client backed by rendezvous v2.
/// A reconnecting worker uses this to observe a prior request without replay.
struct RendezvousReceiptClient {
    let endpoint: MailboxEndpoint

    func query(_ key: OwnedMailboxReceiptKey, _ lifetime: ProcessLifetime) -> OwnedMailboxReceipt {
        guard let start = lifetime.nativeReceiptStartToken,
              lifetime.pid == endpoint.pid else {
            return .inFlightOrUnknown
        }
        return endpoint.queryReceipt(
            generation: (key.generationHigh, key.generationLow),
            sequence: key.sequence,
            requestID: key.requestID,
            startToken: start
        )
    }
}
#endif
