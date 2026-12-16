#if canImport(Darwin)
import Darwin
import Foundation
import MGTMailboxClient

/// What one Intel game supplies for its first connection under Rosetta. The
/// module reads it from its own files; nothing in a request names it.
struct RosettaDirectPlan {
    /// A loaded image: the game's executable, or the one whose file has this name.
    enum Image: Equatable { case main, file(String) }

    /// Where the chosen thread stops, between two frames of the game.
    enum Boundary: Equatable {
        /// An offset into the game's executable.
        case executable(rva: UInt64)
        /// An offset from an export of a loaded image.
        case export(String, image: Image, offset: UInt64)
    }

    /// One integer argument of the bootstrap export.
    enum Argument: Equatable {
        /// Where the image is loaded.
        case image(Image)
        /// The rendezvous socket path, as a C string.
        case socketPath
        /// A buffer for the library's diagnostic, and its size.
        case output, capacity
    }

    /// The image must be loaded and carry this UUID.
    struct Identity: Equatable { let image: Image, uuid: UUID }

    /// Lowercase hex the executable must hold at an offset.
    struct Code: Equatable { let rva: UInt64, hex: String }

    var identities: [Identity]
    var code: [Code]
    var boundary: Boundary
    var thread: RosettaDebugserver.ThreadChoice
    /// The packaged Intel mailbox library. A copy already loaded must be this one.
    var helper: URL
    /// Its export that starts the rendezvous and reports a Core mailbox install status.
    var bootstrap: String
    var arguments: [Argument]
}

/// The first connection to a running Intel game: load the packaged mailbox
/// library at a main-thread boundary, start its rendezvous and let the game go.
///
/// The worker runs this in a short-lived copy of itself. There is no second
/// executable to package or select, and a worker that dies mid-connection
/// cannot leave the game stopped: the copy finishes releasing it first.
enum RosettaDirectBootstrap {
    private struct Request: Decodable {
        let id: String, pid: Int32, identity: String, executable: String, socketPath: String, milliseconds: Int
        var isCurrent: Bool {
            guard let path = TrainerTargetExecutable.path(for: pid) else { return false }
            return TrainerTargetExecutable(path).url.path == executable &&
                ProcessLifetime.identify(pid)?.same(ProcessLifetime(pid: pid, identity: identity)) == true
        }
    }

    /// A definite answer. Only `outcome_unknown` taints the process.
    struct Refusal: Error, Equatable {
        let code: String, tainted: Bool
        static let incompatible = Refusal(code: "incompatible", tainted: false)
    }

    /// Answer the one request on standard input. `plan` runs once Rosetta's
    /// debugserver has started and before it attaches; it throws when the
    /// module's own files do not describe a supported build.
    static func serve(plan prepare: () throws -> RosettaDirectPlan) -> Int32 {
        // A parent that gives up must not interrupt the release of the game.
        signal(SIGTERM, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        guard let line = readLine(),
              let request = try? JSONDecoder().decode(Request.self, from: Data(line.utf8)) else { return EX_DATAERR }
        guard var reply = try? JSONSerialization.data(withJSONObject: perform(request, prepare)) else { return EX_SOFTWARE }
        reply.append(10)
        try? FileHandle.standardOutput.write(contentsOf: reply)
        while readLine() != nil {}
        return 0
    }

    private static func perform(_ request: Request, _ prepare: () throws -> RosettaDirectPlan) -> [String: Any] {
        func reply(_ refusal: Refusal?, released: Bool, boundary: [String: Any]? = nil) -> [String: Any] {
            let state: [String: Any] = ["pid": released ? NSNull() : request.pid, "pendingResumePid": NSNull(),
                                        "cleanupPending": !released, "tainted": refusal?.tainted == true]
            var answer: [String: Any] = ["id": request.id, "state": state]
            if let refusal { answer["error"] = ["code": refusal.code] } else { answer["result"] = true }
            // Which thread stopped at the boundary, for a module's diagnostics.
            // The outcome is classified from the fields above alone.
            answer["boundaryThread"] = boundary
            return answer
        }
        guard request.isCurrent else { return reply(Refusal(code: "not_connected", tainted: false), released: true) }
        guard let debugger = try? RosettaDebugserver(pid: request.pid) else {
            return reply(Refusal(code: "debugger_start", tainted: false), released: true)
        }
        // Keep time to release the game and answer before the parent gives up.
        // The rest goes to attaching, which may wait for the player to approve it.
        let end = ContinuousClock.now.advanced(by: .milliseconds(request.milliseconds - 10_000))
        var refusal: Refusal?
        do {
            let plan: RosettaDirectPlan
            do { plan = try prepare() } catch { throw Refusal.incompatible }
            try install(plan, request, through: debugger, until: end)
        } catch { refusal = classify(error) }
        return reply(refusal, released: debugger.close(within: 5), boundary: debugger.boundary.json)
    }

    private static func classify(_ error: Error) -> Refusal {
        switch error {
        case let refusal as Refusal: return refusal
        case RosettaDebugserver.Failure.denied: return Refusal(code: "attach_denied", tainted: false)
        case RosettaDebugserver.Failure.exited: return Refusal(code: "not_connected", tainted: false)
        default: return Refusal(code: "debugger_lost", tainted: false)
        }
    }

    private static func install(_ plan: RosettaDirectPlan, _ request: Request, through debugger: RosettaDebugserver,
                                until end: ContinuousClock.Instant) throws {
        let incompatible = Refusal.incompatible
        let helper = plan.helper.resolvingSymlinksInPath()
        var packaged = UUID().uuid
        let readable = withUnsafeMutableBytes(of: &packaged) {
            mgtRdvReadFileUuid(helper.path, UInt32(CPU_TYPE_X86_64), UInt32(MH_DYLIB), $0.bindMemory(to: UInt8.self).baseAddress)
        }
        guard readable != 0, plan.arguments.count <= 4 else { throw incompatible }

        try debugger.attach(until: end.advanced(by: .seconds(-15)))
        guard request.isCurrent else { throw Refusal(code: "not_connected", tainted: false) }

        // Prove the running images before changing anything in them.
        let loaded = try debugger.images(end)
        guard let main = loaded.first(where: { TrainerTargetExecutable($0.path).url.path == request.executable }),
              let dyld = loaded.first(where: { $0.path == "/usr/lib/system/libdyld.dylib" }) else { throw incompatible }
        func address(of image: RosettaDirectPlan.Image) throws -> UInt64 {
            switch image {
            case .main: return main.address
            case let .file(name):
                guard let found = loaded.first(where: { URL(fileURLWithPath: $0.path).lastPathComponent == name }) else {
                    throw incompatible
                }
                return found.address
            }
        }
        for identity in plan.identities {
            guard try debugger.images(at: [address(of: identity.image)], end).first?.uuid == identity.uuid else {
                throw incompatible
            }
        }
        for code in plan.code {
            let bytes = try debugger.read(main.address + code.rva, code.hex.utf8.count / 2, end)
            guard bytes.map({ String(format: "%02x", $0) }).joined() == code.hex else { throw incompatible }
        }
        let dlopen = try debugger.export("dlopen", in: dyld.address, end)
        let entry = try entryPoint(main.address, debugger, end)
        let boundary: UInt64
        switch plan.boundary {
        case let .executable(rva): boundary = main.address + rva
        case let .export(name, image, offset): boundary = try debugger.export(name, in: address(of: image), end) + offset
        }
        // Nothing after loading the library may find an image missing.
        for case let .image(image) in plan.arguments { _ = try address(of: image) }

        do {
            try debugger.run(to: boundary, thread: plan.thread, min(end, .now.advanced(by: .seconds(3))))
        } catch RosettaDebugserver.Failure.timedOut { throw Refusal(code: "runtime_not_ready", tainted: false) }

        let capacity = 4096, path = Array(helper.path.utf8) + [0], socket = Array(request.socketPath.utf8) + [0]
        guard path.count <= capacity, socket.count <= 256 else { throw incompatible }
        let scratch = try debugger.allocate(2 * capacity, end), output = scratch + UInt64(capacity)
        // An interrupted call may still hold these pointers, so only a call that
        // returned gives the memory back.
        var interrupted = false
        defer { if !interrupted { try? debugger.deallocate(scratch, .now.advanced(by: .seconds(1))) } }
        func call(_ function: UInt64, _ arguments: [UInt64]) throws -> UInt64 {
            do {
                return try debugger.call(function, arguments, returningTo: entry, min(end, .now.advanced(by: .seconds(8))))
            } catch {
                interrupted = true
                throw Refusal(code: "outcome_unknown", tainted: true)
            }
        }
        // Loading cannot be undone. Whatever follows, the library stays mapped,
        // and an already loaded copy must be the packaged one.
        try debugger.write(scratch, path, end)
        guard try call(dlopen, [scratch, UInt64(RTLD_NOW | RTLD_LOCAL)]) != 0,
              let image = try debugger.images(end).first(where: {
                  URL(fileURLWithPath: $0.path).resolvingSymlinksInPath() == helper
              }), try debugger.images(at: [image.address], end).first?.uuid == UUID(uuid: packaged) else { throw incompatible }
        let bootstrap = try debugger.export(plan.bootstrap, in: image.address, end)
        try debugger.write(scratch, socket, end)
        let arguments = try plan.arguments.map { argument -> UInt64 in
            switch argument {
            case let .image(image): return try address(of: image)
            case .socketPath: return scratch
            case .output: return output
            case .capacity: return UInt64(capacity)
            }
        }
        let status = Int32(truncatingIfNeeded: try call(bootstrap, arguments))
        switch status {
        case 0: return
        case MGT_MAILBOX_INSTALL_FAILURE.rawValue: throw incompatible
        // The hook is in place without its channel, or the old mailbox is unusable.
        default: throw Refusal(code: "outcome_unknown", tainted: true)
        }
    }

    /// The game ran this instruction once at launch and never returns to it, so
    /// a breakpoint there can only be reached by the call that returns to it.
    private static func entryPoint(_ image: UInt64, _ debugger: RosettaDebugserver,
                                   _ end: ContinuousClock.Instant) throws -> UInt64 {
        let header = try debugger.read(image, 32, end)
        let (count, size) = header.withUnsafeBytes {
            ($0.loadUnaligned(fromByteOffset: 16, as: UInt32.self), $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
        }
        let commands = try debugger.read(image + 32, Int(size), end)
        return try commands.withUnsafeBytes { bytes in
            var offset = 0
            for _ in 0..<count {
                guard offset + 16 <= bytes.count else { break }
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self))
                if bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self) == 0x8000_0028 { // LC_MAIN
                    return image + bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)
                }
                guard length >= 8 else { break }
                offset += length
            }
            throw Refusal.incompatible
        }
    }
}
#endif
