#if canImport(Darwin)
import Darwin
import Foundation

/// One attachment to an Intel game through the debugserver that ships with
/// Rosetta, over a private socket. Nothing here belongs to one game.
///
/// Never kill debugserver while it is attached: the game dies with it. Closing
/// the socket instead makes it remove its breakpoints and detach.
final class RosettaDebugserver {
    typealias Instant = ContinuousClock.Instant
    enum Failure: Error { case denied, exited, lost, timedOut, rejected(String), stopped(String) }
    struct Image { let address: UInt64, path: String, uuid: UUID? }
    /// The thread that `run` waits for: one named by the game, or the first
    /// thread of the process, which is its main thread.
    enum ThreadChoice: Equatable { case named(String), first }

    /// What `run` saw at its boundary, from the stop replies it already reads.
    /// Diagnostics only: nothing decides on it.
    struct BoundaryEvidence {
        /// One stop at the boundary, as debugserver reported its thread. The
        /// dispatch queue is present only when debugserver reports one.
        struct Stop { let thread: String, name: String, queue: String?, queueSerial: String? }
        var choice = ""
        /// For `.first`: the first thread qfThreadInfo listed, and how many it listed.
        var firstListed: String?
        var listedCount = 0
        var chosen: Stop?
        var otherStops = 0
        var lastOther: Stop?

        var json: [String: Any]? {
            guard !choice.isEmpty else { return nil }
            func row(_ stop: Stop) -> [String: Any] {
                var value: [String: Any] = ["thread": stop.thread, "name": stop.name]
                value["queue"] = stop.queue
                value["queueSerial"] = stop.queueSerial
                return value
            }
            var value: [String: Any] = ["choice": choice, "listedCount": listedCount, "otherStops": otherStops]
            value["firstListed"] = firstListed
            value["chosen"] = chosen.map(row)
            value["lastOther"] = lastOther.map(row)
            return value
        }
    }

    static let executable = URL(fileURLWithPath: "/Library/Apple/usr/libexec/oah/debugserver")
    private static let registerNames: Set = ["rip", "rsp", "rax", "rdi", "rsi", "rdx", "rcx", "r8", "r9"]

    private let pid: Int32
    private let socket: Int32
    private let server = Process()
    private let serverExited = DispatchSemaphore(value: 0)
    private var buffer = [UInt8]()
    private var scanned = 0
    private var acknowledges = true
    private var attached = false
    private var registers = [String: Int]()
    private var thread = ""
    private(set) var boundary = BoundaryEvidence()

    init(pid: Int32) throws {
        self.pid = pid
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw POSIXError(.EMFILE) }
        // The default 8 KiB buffers add a context switch per fragment of every image list.
        var size: Int32 = 1 << 20
        for end in ends {
            setsockopt(end, SOL_SOCKET, SO_SNDBUF, &size, 4)
            setsockopt(end, SOL_SOCKET, SO_RCVBUF, &size, 4)
        }
        _ = fcntl(ends[0], F_SETFD, FD_CLOEXEC)
        socket = ends[0]
        let peer = FileHandle(fileDescriptor: ends[1], closeOnDealloc: true)
        server.executableURL = Self.executable
        server.arguments = ["--fd=0", "--native-regs", "--setsid"]
        server.standardInput = peer
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        server.terminationHandler = { [serverExited] _ in serverExited.signal() }
        do { try server.run() } catch {
            Darwin.close(socket)
            throw error
        }
        try? peer.close()
    }

    func attach(until deadline: Instant) throws {
        try expectOK("QStartNoAckMode", deadline)
        acknowledges = false
        try expectOK("QThreadSuffixSupported", deadline)
        try expectOK("QSetDetachOnError:1", deadline)
        do {
            guard try text("vAttach;" + hex(UInt64(pid)), deadline).hasPrefix("T") else { throw Failure.denied }
        } catch Failure.timedOut {
            // macOS asks for approval unless the game allows debugging. Nobody
            // gave it in time.
            throw Failure.denied
        }
        attached = true
        for index in 0..<64 where registers.count < Self.registerNames.count {
            let fields = Self.fields(try text("qRegisterInfo" + hex(UInt64(index)), deadline))
            if let name = fields["name"]?.first, Self.registerNames.contains(name) { registers[name] = index }
        }
        guard registers.count == Self.registerNames.count else { throw Failure.rejected("registers") }
    }

    /// Releases the game and reports whether that is proven: the server has
    /// gone and the kernel no longer marks the game as traced.
    func close(within limit: TimeInterval) -> Bool {
        if attached { _ = try? text("D", .now.advanced(by: .seconds(2))) }
        Darwin.close(socket)
        if serverExited.wait(timeout: .now() + limit) == .timedOut {
            // An attach that waits for approval ignores its socket and could still
            // take hold of the game later. Pause it, so it can't do that now, and
            // end it only if it never did.
            guard !attached else { return false }
            kill(server.processIdentifier, SIGSTOP)
            usleep(100_000)
            guard released else {
                kill(server.processIdentifier, SIGCONT)
                return false
            }
            kill(server.processIdentifier, SIGKILL)
            guard serverExited.wait(timeout: .now() + 1) == .success else { return false }
        }
        return released
    }

    private var released: Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return kill(pid, 0) != 0 }
        return info.pbi_flags & UInt32(PROC_FLAG_TRACED) == 0
    }

    // MARK: Images and memory

    /// Load commands for every image are slow to collect; ask for them by address.
    func images(at addresses: [UInt64]? = nil, _ deadline: Instant) throws -> [Image] {
        let query = addresses.map { #"{"solib_addresses":\#($0)}"# }
            ?? #"{"fetch_all_solibs":true,"report_load_commands":false}"#
        let reply = try JSONSerialization.jsonObject(
            with: Data(request("jGetLoadedDynamicLibrariesInfos:" + query, deadline)))
        guard let rows = (reply as? [String: Any])?["images"] as? [[String: Any]] else { throw Failure.rejected("images") }
        return rows.compactMap { row in
            guard let address = row["load_address"] as? NSNumber, let path = row["pathname"] as? String else { return nil }
            return Image(address: address.uint64Value, path: path,
                         uuid: (row["uuid"] as? String).flatMap(UUID.init(uuidString:)))
        }
    }

    func read(_ address: UInt64, _ count: Int, _ deadline: Instant) throws -> [UInt8] {
        var bytes = [UInt8]()
        while bytes.count < count {
            let size = min(count - bytes.count, 0x8000)
            let reply = try request("m\(hex(address + UInt64(bytes.count))),\(hex(UInt64(size)))", deadline)
            guard reply.count == size * 2 else { throw Failure.rejected("read") }
            for index in stride(from: 0, to: reply.count, by: 2) {
                guard let high = Self.digit(reply[index]), let low = Self.digit(reply[index + 1]) else {
                    throw Failure.rejected("read")
                }
                bytes.append(high << 4 | low)
            }
        }
        return bytes
    }

    func write(_ address: UInt64, _ bytes: [UInt8], _ deadline: Instant) throws {
        try expectOK("M\(hex(address)),\(hex(UInt64(bytes.count))):" + Self.hex(bytes), deadline)
    }

    func allocate(_ size: Int, _ deadline: Instant) throws -> UInt64 {
        guard let address = UInt64(try text("_M\(hex(UInt64(size))),rw", deadline), radix: 16), address != 0 else {
            throw Failure.rejected("allocate")
        }
        return address
    }

    func deallocate(_ address: UInt64, _ deadline: Instant) throws { try expectOK("_m" + hex(address), deadline) }

    /// Resolve an export of a loaded image from its own trie, so no symbol
    /// file, shared cache file or lookup inside the game is needed.
    func export(_ name: String, in image: UInt64, _ deadline: Instant) throws -> UInt64 {
        let malformed = Failure.rejected("export " + name)
        let header = try read(image, 32, deadline)
        guard Self.word(header, 0) == MH_MAGIC_64 else { throw malformed }
        let commands = try read(image + 32, Int(Self.word(header, 20)), deadline)
        var offset = 0, text: UInt64?, linkedit: (address: UInt64, file: UInt64)?, trie: (UInt64, Int)?
        for _ in 0..<Self.word(header, 16) {
            guard offset + 8 <= commands.count else { throw malformed }
            let kind = Self.word(commands, offset), size = Int(Self.word(commands, offset + 4))
            guard size >= 8, offset + size <= commands.count else { throw malformed }
            if kind == UInt32(LC_SEGMENT_64), size >= 72 {
                let segment = commands[(offset + 8)..<(offset + 24)].prefix { $0 != 0 }
                if segment.elementsEqual("__TEXT".utf8) { text = Self.long(commands, offset + 24) }
                if segment.elementsEqual("__LINKEDIT".utf8) {
                    linkedit = (Self.long(commands, offset + 24), Self.long(commands, offset + 40))
                }
            } else if kind == 0x8000_0033, size >= 16 { // LC_DYLD_EXPORTS_TRIE
                trie = (UInt64(Self.word(commands, offset + 8)), Int(Self.word(commands, offset + 12)))
            } else if kind == UInt32(LC_DYLD_INFO) || kind == 0x8000_0022, size >= 48, trie == nil {
                trie = (UInt64(Self.word(commands, offset + 40)), Int(Self.word(commands, offset + 44)))
            }
            offset += size
        }
        guard let text, let linkedit, let trie, trie.1 > 0, trie.1 < 1 << 24 else { throw malformed }
        let bytes = try read(image &- text &+ linkedit.address &+ trie.0 &- linkedit.file, trie.1, deadline)
        guard let address = Self.find(Array(("_" + name).utf8), in: bytes) else { throw malformed }
        return image + address
    }

    private static func find(_ name: [UInt8], in trie: [UInt8]) -> UInt64? {
        var cursor = 0, rest = name[...], steps = 0
        func uleb() -> UInt64? {
            var value: UInt64 = 0, shift = 0
            while cursor < trie.count, shift < 64 {
                let byte = trie[cursor]
                cursor += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
            return nil
        }
        while steps <= name.count {
            steps += 1
            guard let terminal = uleb(), terminal < trie.count else { return nil }
            let children = cursor + Int(terminal)
            if rest.isEmpty {
                // A re-export or resolver stub has no plain address here.
                guard terminal > 0, let flags = uleb(), flags & 0x18 == 0 else { return nil }
                return uleb()
            }
            guard children < trie.count else { return nil }
            cursor = children + 1
            var next: Int?
            for _ in 0..<trie[children] {
                guard let end = trie[cursor...].firstIndex(of: 0) else { return nil }
                let label = trie[cursor..<end]
                cursor = end + 1
                guard let child = uleb(), child < trie.count else { return nil }
                if next == nil, !label.isEmpty, rest.starts(with: label) {
                    rest = rest.dropFirst(label.count)
                    next = Int(child)
                }
            }
            guard let next else { return nil }
            cursor = next
        }
        return nil
    }

    // MARK: Execution

    /// Let the game run until the chosen thread reaches an instruction, then
    /// remove the breakpoint while that thread is stopped on it.
    func run(to address: UInt64, thread wanted: ThreadChoice, _ deadline: Instant) throws {
        let first: UInt64?
        boundary = BoundaryEvidence()
        switch wanted {
        case let .named(name):
            boundary.choice = "named:" + name
            first = nil
        case .first:
            boundary.choice = "first"
            first = try firstThread(deadline)
        }
        try expectOK("Z0,\(hex(address)),1", deadline)
        do {
            repeat {
                let stop = try resume(deadline)
                guard stop.breakpoint, try register("rip", of: stop.thread, deadline) == address else {
                    throw Failure.stopped(stop.description)
                }
                let chosen: Bool
                switch wanted {
                case let .named(name): chosen = stop.name == name
                case .first: chosen = UInt64(stop.thread, radix: 16) == first
                }
                thread = chosen ? stop.thread : ""
                let seen = BoundaryEvidence.Stop(thread: stop.thread, name: stop.name, queue: stop.queue,
                                                 queueSerial: stop.queueSerial)
                if chosen {
                    boundary.chosen = seen
                } else {
                    boundary.otherStops += 1
                    boundary.lastOther = seen
                }
            } while thread.isEmpty
        } catch {
            try? expectOK("z0,\(hex(address)),1", cleanup)
            throw error
        }
        try expectOK("z0,\(hex(address)),1", deadline)
    }

    /// The process's threads in creation order start with its main thread.
    private func firstThread(_ deadline: Instant) throws -> UInt64 {
        let reply = try text("qfThreadInfo", deadline)
        let listed = reply.dropFirst().split(separator: ",")
        guard reply.hasPrefix("m"), let first = listed.first,
              let id = UInt64(first, radix: 16) else { throw Failure.rejected("threads") }
        boundary.firstListed = String(first)
        boundary.listedCount = listed.count
        return id
    }

    /// Call a function with integer arguments on the thread `run` stopped, then
    /// put that thread back. If this throws, the function may have run in part.
    func call(_ function: UInt64, _ arguments: [UInt64], returningTo trap: UInt64, _ deadline: Instant) throws -> UInt64 {
        precondition(!thread.isEmpty && arguments.count <= 6)
        let saved = try text("QSaveRegisterState;thread:\(thread);", deadline)
        guard UInt64(saved) != nil else { throw Failure.rejected("save registers") }
        // Stay clear of the red zone, and enter as a call instruction would:
        // the return address on top of a 16-byte aligned stack.
        let stack = (try register("rsp", of: thread, deadline) - 512) & ~15 - 8
        // A thread that is not put back would run on from the wrong place, so a
        // failed restore is never hidden behind a value that did come back.
        func restore() throws {
            try expectOK("QRestoreRegisterState:\(saved);thread:\(thread);", cleanup)
            try expectOK("z0,\(hex(trap)),1", cleanup)
        }
        let value: UInt64
        do { value = try enter(function, arguments, stack: stack, trap: trap, deadline) } catch {
            try? restore()
            throw error
        }
        try restore()
        return value
    }

    private func enter(_ function: UInt64, _ arguments: [UInt64], stack: UInt64, trap: UInt64,
                       _ deadline: Instant) throws -> UInt64 {
        try write(stack, Self.bytes(trap), deadline)
        for (name, value) in zip(["rdi", "rsi", "rdx", "rcx", "r8", "r9"], arguments) + [("rsp", stack), ("rip", function)] {
            try expectOK("P\(hex(UInt64(registers[name]!)))=\(Self.hex(Self.bytes(value)));thread:\(thread);", deadline)
        }
        try expectOK("Z0,\(hex(trap)),1", deadline)
        let stop = try resume(deadline)
        guard stop.breakpoint, stop.thread == thread, try register("rip", of: thread, deadline) == trap else {
            throw Failure.stopped(stop.description)
        }
        return try register("rax", of: thread, deadline)
    }

    private var cleanup: Instant { .now.advanced(by: .seconds(2)) }

    private struct Stop {
        let description: String, thread: String, name: String
        /// The thread's dispatch queue name and serial number, when debugserver reports them.
        let queue: String?, queueSerial: String?
        let breakpoint: Bool, signal: UInt64?
    }

    private func resume(_ deadline: Instant) throws -> Stop {
        while true {
            try send("c")
            let reply: String
            do { reply = String(decoding: try receive(deadline), as: UTF8.self) } catch Failure.timedOut {
                // The stop is the reply to this resume, so take it before
                // anything else is sent. The caller can then clean up.
                try send(raw: [3])
                _ = try receive(cleanup)
                throw Failure.timedOut
            }
            guard reply.hasPrefix("T"), reply.count > 3 else {
                attached = false
                throw Failure.exited
            }
            let fields = Self.fields(String(reply.dropFirst(3)))
            let data = (fields["medata"] ?? []).compactMap { UInt64($0, radix: 16) }
            let kind = fields["metype"]?.first.flatMap { Int32($0, radix: 16) }
            let name = fields["name"]?.first ?? fields["hexname"]?.first.map { Self.unhex($0) } ?? ""
            let stop = Stop(description: String(reply.prefix(200)), thread: fields["thread"]?.first ?? "", name: name,
                            queue: fields["qname"]?.first.map { Self.unhex($0) },
                            queueSerial: fields["qserialnum"]?.first,
                            breakpoint: kind == EXC_BREAKPOINT,
                            signal: kind == EXC_SOFTWARE && data.first == UInt64(EXC_SOFT_SIGNAL) ? data.dropFirst().first : nil)
            // An ordinary signal belongs to the game. Rosetta's debugserver delivers it on
            // a plain continue. Naming it would deliver and report the same one forever.
            guard let signal = stop.signal, signal != UInt64(SIGSTOP), signal != UInt64(SIGTRAP) else { return stop }
        }
    }

    private func register(_ name: String, of thread: String, _ deadline: Instant) throws -> UInt64 {
        let reply = try text("p\(hex(UInt64(registers[name]!)));thread:\(thread);", deadline)
        guard reply.count == 16, let value = UInt64(reply, radix: 16) else { throw Failure.rejected("register " + name) }
        return value.byteSwapped
    }

    // MARK: Packets

    private func expectOK(_ packet: String, _ deadline: Instant) throws {
        var reply = try text(packet, deadline)
        // An interrupt that raced a real stop leaves one extra stop report.
        if reply.hasPrefix("T") { reply = String(decoding: try receive(deadline), as: UTF8.self) }
        guard reply == "OK" else { throw Failure.rejected(packet) }
    }

    private func text(_ packet: String, _ deadline: Instant) throws -> String {
        String(decoding: try request(packet, deadline), as: UTF8.self)
    }

    private func request(_ packet: String, _ deadline: Instant) throws -> [UInt8] {
        try send(packet)
        return try receive(deadline)
    }

    private func send(_ packet: String) throws {
        let sum = packet.utf8.reduce(UInt8(0), &+)
        try send(raw: Array("$\(packet)#\(Self.hex([sum]))".utf8))
    }

    private func send(raw bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(socket, $0.baseAddress!, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw Failure.lost }
            sent += count
        }
    }

    private func receive(_ deadline: Instant) throws -> [UInt8] {
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            if let packet = take() {
                if acknowledges { try send(raw: [UInt8(ascii: "+")]) }
                return packet
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw Failure.timedOut }
            var ready = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
            let count = poll(&ready, 1, Int32(min(1000, (remaining / .milliseconds(1)).rounded(.up))))
            if count == 0 || (count < 0 && errno == EINTR) { continue }
            let size = Darwin.read(socket, &chunk, chunk.count)
            if size < 0, errno == EINTR { continue }
            guard size > 0 else { throw Failure.lost }
            buffer += chunk[..<size]
        }
    }

    /// The next whole packet in the buffer, unescaped. Text outside a packet is an acknowledgement.
    private func take() -> [UInt8]? {
        guard let start = buffer.firstIndex(of: UInt8(ascii: "$")) else { return nil }
        guard let end = buffer[max(start, scanned)...].firstIndex(of: UInt8(ascii: "#")), end + 2 < buffer.count else {
            scanned = max(start, buffer.count - 2)
            return nil
        }
        var packet = [UInt8](), escaped = false
        packet.reserveCapacity(end - start)
        for byte in buffer[(start + 1)..<end] {
            if escaped { packet.append(byte ^ 0x20) } else if byte != UInt8(ascii: "}") { packet.append(byte) }
            escaped = !escaped && byte == UInt8(ascii: "}")
        }
        buffer.removeFirst(end + 3)
        scanned = 0
        return packet
    }

    private static func fields(_ text: String) -> [String: [String]] {
        text.split(separator: ";").reduce(into: [:]) { result, field in
            let pair = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { result[String(pair[0]), default: []].append(String(pair[1])) }
        }
    }

    private func hex(_ value: UInt64) -> String { String(value, radix: 16) }
    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
    private static func digit(_ byte: UInt8) -> UInt8? { Character(UnicodeScalar(byte)).hexDigitValue.map(UInt8.init) }
    private static func unhex(_ text: String) -> String {
        let digits = text.utf8.compactMap(digit)
        return String(decoding: stride(from: 0, to: digits.count - 1, by: 2).map { digits[$0] << 4 | digits[$0 + 1] },
                      as: UTF8.self)
    }
    private static func bytes(_ value: UInt64) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
    private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
    private static func long(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        bytes.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }
}
#endif
