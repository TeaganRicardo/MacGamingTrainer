import Darwin
import Foundation
import MGTMailboxClient

/// The first connection to a running game: load the packaged mailbox library at
/// a main-thread boundary, start its rendezvous and let the game go.
///
/// The worker runs this in a short-lived copy of itself. There is no second
/// executable to package or select, and a worker that dies mid-connection
/// cannot leave the game stopped: the copy finishes releasing it first.
enum HadesDirect {
    static let mode = "--bootstrap-mailbox"
    private static let child = MailboxBootstrapChild()

    static func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        let remaining = ContinuousClock.now.duration(to: request.deadline) / .milliseconds(1)
        var frame = try JSONSerialization.data(withJSONObject: [
            "id": request.id, "pid": Int(request.lifetime.pid), "identity": request.lifetime.identity ?? "",
            "executable": target.executable.url.path, "socketPath": request.socketPath, "milliseconds": Int(remaining),
        ])
        frame.append(10)
        return try child.exchange(request, frame: frame) { task in
            guard let worker = TrainerTargetExecutable.path(for: getpid()) else { throw POSIXError(.ENOENT) }
            task.executableURL = URL(fileURLWithPath: worker)
            task.arguments = [WorkerConfiguration.manifestURL.path, mode]
            try task.run()
        } stillCurrent: {
            ProcessLifetime.identify(request.lifetime.pid)?.same(request.lifetime) == true
        }
    }

    // MARK: The short-lived copy

    private struct Request: Decodable {
        let id: String, pid: Int32, identity: String, executable: String, socketPath: String, milliseconds: Int
        var isCurrent: Bool {
            guard let path = TrainerTargetExecutable.path(for: pid) else { return false }
            return TrainerTargetExecutable(path).url.path == executable &&
                ProcessLifetime.identify(pid)?.same(ProcessLifetime(pid: pid, identity: identity)) == true
        }
    }
    private struct Refusal: Error { let code: String, tainted: Bool }
    private struct Symbols: Decodable {
        struct Symbol: Decodable { let rva: UInt64, prefix: String? }
        let symbols: [String: Symbol]
    }
    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }

    /// Immediately after `subq $0x58, %rsp` in HadesApp::Update, where the stack
    /// frame is established and past the prologue the mailbox hook verifies.
    private static let update = "_ZN3sgg8HadesApp6UpdateEf", boundaryOffset: UInt64 = 0x11

    static func serve() -> Int32 {
        // A parent that gives up must not interrupt the release of the game.
        signal(SIGTERM, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        guard let line = readLine(),
              let request = try? JSONDecoder().decode(Request.self, from: Data(line.utf8)) else { return EX_DATAERR }
        guard var reply = try? JSONSerialization.data(withJSONObject: perform(request)) else { return EX_SOFTWARE }
        reply.append(10)
        try? FileHandle.standardOutput.write(contentsOf: reply)
        while readLine() != nil {}
        return 0
    }

    private static func perform(_ request: Request) -> [String: Any] {
        func reply(_ refusal: Refusal?, released: Bool) -> [String: Any] {
            let state: [String: Any] = ["pid": released ? NSNull() : request.pid, "pendingResumePid": NSNull(),
                                        "cleanupPending": !released, "tainted": refusal?.tainted == true]
            if let refusal { return ["id": request.id, "state": state, "error": ["code": refusal.code]] }
            return ["id": request.id, "state": state, "result": true]
        }
        guard request.isCurrent else { return reply(Refusal(code: "not_connected", tainted: false), released: true) }
        guard let debugger = try? HadesDebugserver(pid: request.pid) else {
            return reply(Refusal(code: "debugger_start", tainted: false), released: true)
        }
        // Keep time to release the game and answer before the parent gives up.
        // The rest goes to attaching, which may wait for the player to approve it.
        let end = ContinuousClock.now.advanced(by: .milliseconds(request.milliseconds - 10_000))
        var refusal: Refusal?
        do { try install(request, through: debugger, until: end) } catch { refusal = classify(error) }
        return reply(refusal, released: debugger.close(within: 5))
    }

    private static func classify(_ error: Error) -> Refusal {
        switch error {
        case let refusal as Refusal: return refusal
        case HadesDebugserver.Failure.denied: return Refusal(code: "attach_denied", tainted: false)
        case HadesDebugserver.Failure.exited: return Refusal(code: "not_connected", tainted: false)
        default: return Refusal(code: "debugger_lost", tainted: false)
        }
    }

    private static func install(_ request: Request, through debugger: HadesDebugserver,
                                until end: ContinuousClock.Instant) throws {
        let incompatible = Refusal(code: "incompatible", tainted: false)
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let helper = module.appendingPathComponent("native/libMGTHadesCommandMailbox.dylib").resolvingSymlinksInPath()
        var packaged = UUID().uuid
        let readable = withUnsafeMutableBytes(of: &packaged) {
            mgtRdvReadFileUuid(helper.path, UInt32(CPU_TYPE_X86_64), UInt32(MH_DYLIB), $0.bindMemory(to: UInt8.self).baseAddress)
        }
        guard readable != 0,
              let build = try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: WorkerConfiguration.manifestURL)),
              let table = try? JSONDecoder().decode(
                Symbols.self, from: Data(contentsOf: module.appendingPathComponent("backend/symbols.json"))),
              let update = table.symbols[update] else { throw incompatible }

        try debugger.attach(until: end.advanced(by: .seconds(-15)))
        guard request.isCurrent else { throw Refusal(code: "not_connected", tainted: false) }

        // Prove the running image before changing anything in it.
        let loaded = try debugger.images(end)
        guard let main = loaded.first(where: { TrainerTargetExecutable($0.path).url.path == request.executable }),
              let dyld = loaded.first(where: { $0.path == "/usr/lib/system/libdyld.dylib" }),
              try debugger.images(at: [main.address], end).first?.uuid == build.supportedBuild.uuid else { throw incompatible }
        for symbol in table.symbols.values {
            guard let prefix = symbol.prefix else { continue }
            let bytes = try debugger.read(main.address + symbol.rva, prefix.utf8.count / 2, end)
            guard bytes.map({ String(format: "%02x", $0) }).joined() == prefix else { throw incompatible }
        }
        let dlopen = try debugger.export("dlopen", in: dyld.address, end)
        let entry = try entryPoint(main.address, debugger, end)

        do {
            try debugger.run(to: main.address + update.rva + boundaryOffset, thread: "MainThread",
                             min(end, .now.advanced(by: .seconds(3))))
        } catch HadesDebugserver.Failure.timedOut { throw Refusal(code: "runtime_not_ready", tainted: false) }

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
        let bootstrap = try debugger.export("MGTCommandMailboxBootstrap", in: image.address, end)
        try debugger.write(scratch, socket, end)
        let status = Int32(truncatingIfNeeded: try call(bootstrap, [main.address, scratch, output, UInt64(capacity)]))
        switch status {
        case 0: return
        case MGT_MAILBOX_INSTALL_FAILURE.rawValue: throw incompatible
        // The hook is in place without its channel, or the old mailbox is unusable.
        default: throw Refusal(code: "outcome_unknown", tainted: true)
        }
    }

    /// The game ran this instruction once at launch and never returns to it, so
    /// a breakpoint there can only be reached by the call that returns to it.
    private static func entryPoint(_ image: UInt64, _ debugger: HadesDebugserver,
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
            throw Refusal(code: "incompatible", tainted: false)
        }
    }
}
