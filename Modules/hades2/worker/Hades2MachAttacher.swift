import Darwin
import Foundation
import MachO
import MGTMailboxClient

/// Loads the packaged mailbox into a running, prepared Hades II (#1488) without
/// `debugserver`, LLDB, Xcode or Command Line Tools.
///
/// The worker never traces, stops or suspends the game. It starts one thread
/// there, which loads the library and calls `MGTCommandMailboxDirectEntry`; the
/// library finds its own safe point. A worker that dies at any moment therefore
/// leaves a running game, and a started connection finishes without it.
enum Hades2MachAttacher {
    struct Request: Decodable {
        let id: String
        let pid: Int32
        let identity: String
        let executable: String
        let socketPath: String
        let milliseconds: Int

        var isCurrent: Bool {
            guard let path = TrainerTargetExecutable.path(for: pid) else { return false }
            return TrainerTargetExecutable(path).url.path == TrainerTargetExecutable(executable).url.path &&
                ProcessLifetime.identify(pid)?.same(ProcessLifetime(pid: pid, identity: identity)) == true
        }
    }

    struct Refusal: Error {
        let code: String
        let tainted: Bool
        let diagnostic: String

        init(_ code: String, _ diagnostic: String, tainted: Bool = false) {
            self.code = code
            self.tainted = tainted
            self.diagnostic = diagnostic
        }
    }

    private struct Symbols: Decodable {
        struct Symbol: Decodable { let rva: UInt64, prefix: String? }
        let symbols: [String: Symbol]
    }

    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }

    private struct LoadedImage { let address: UInt64, path: String }

    /// macOS takes most of a second to load a library it has not seen before, and
    /// longer on a busy Mac. With less time than this, the worker could give up
    /// before the library answers and report a clean refusal as unknown.
    private static let minimumMilliseconds = 3000

    static func install(_ request: Request, until end: ContinuousClock.Instant) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let mailbox = module.appendingPathComponent("native/libMGTCommandMailbox.dylib").resolvingSymlinksInPath().path
        let query = module.appendingPathComponent("native/libMGTNativeEffectQuery.dylib").resolvingSymlinksInPath().path
        guard mailbox.utf8.count < Block.pathCapacity, query.utf8.count < Arguments.queryPathCapacity,
              let mailboxUUID = packagedUUID(mailbox), let queryUUID = packagedUUID(query),
              let build = try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: WorkerConfiguration.manifestURL)),
              let table = try? JSONDecoder().decode(
                Symbols.self, from: Data(contentsOf: module.appendingPathComponent("backend/symbols.json")))
        else { throw Refusal("incompatible", "Missing or unreadable Hades II package metadata or native helper") }

        // The library opens the socket last, when the hook is already in place.
        guard request.socketPath.hasPrefix("/"),
              request.socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        else { throw Refusal("incompatible", "The mailbox socket path is not usable") }

        guard request.isCurrent else { throw Refusal("not_connected", "Target process is no longer current") }
        try requireModifiableCode(request.pid)
        var task = mach_port_t(MACH_PORT_NULL)
        let attached = task_for_pid(mach_task_self_, request.pid, &task)
        guard attached == KERN_SUCCESS else { throw Refusal("attach_denied", "task_for_pid denied (\(attached))") }
        defer { mach_port_deallocate(mach_task_self_, task) }
        guard request.isCurrent else { throw Refusal("not_connected", "Target process changed after task_for_pid") }

        // Prove the running image before changing anything in it.
        let images = try loadedImages(in: task, until: end)
        let executable = TrainerTargetExecutable(request.executable).url.path
        guard let main = images.first(where: { TrainerTargetExecutable($0.path).url.path == executable }),
              try uuid(in: task, of: main, type: MH_EXECUTE) == build.supportedBuild.uuid
        else { throw Refusal("incompatible", "Running Hades II executable does not match supported build UUID") }
        for (name, symbol) in table.symbols {
            guard let prefix = symbol.prefix else { continue }
            let bytes = try? read(task, main.address + symbol.rva, prefix.utf8.count / 2)
            guard let bytes, !bytes.isEmpty, bytes.map({ String(format: "%02x", $0) }).joined() == prefix else {
                throw Refusal("incompatible", "Hades II symbol prefix mismatch for \(name)")
            }
        }

        // An App updated while the game runs finds its old library there. Loading the
        // new one as well would only find App::Update already changed.
        for image in images where image.path.hasSuffix("/libMGTCommandMailbox.dylib") {
            guard try uuid(in: task, of: image, type: MH_DYLIB) == mailboxUUID else {
                throw Refusal("incompatible", "Hades II already has a different mailbox library; restart the game")
            }
        }

        // The library gives up first, so that its answer still arrives. It gets a
        // deadline rather than a duration, because loading it takes part of the time.
        let remaining = Int(ContinuousClock.now.duration(to: end) / .milliseconds(1))
        guard remaining >= minimumMilliseconds else { throw Refusal("runtime_not_ready", "No time left to connect") }
        let arguments = Arguments(imageBase: main.address, milliseconds: remaining - min(1000, remaining / 4),
                                  mailboxUUID: mailboxUUID, queryUUID: queryUUID,
                                  queryPath: query, socketPath: request.socketPath)
        try run(arguments, mailbox: mailbox, in: task, images: images, until: end)
    }

    // MARK: - Prerequisites

    @_silgen_name("csops")
    private static func codeSigningOperation(_ pid: pid_t, _ operation: UInt32,
                                             _ data: UnsafeMutableRawPointer, _ size: Int) -> Int32

    /// Reads the kernel's signing flags first: asking for the task port of a game
    /// that is not prepared makes macOS wait for an administrator's approval.
    /// Hades II is signed with `allow-unsigned-executable-memory`, which turns
    /// page enforcement off. With enforcement on, the hook would kill the game.
    private static func requireModifiableCode(_ pid: pid_t) throws {
        let status: UInt32 = 0, getTaskAllow: UInt32 = 0x4, enforcement: UInt32 = 0x1000
        var flags: UInt32 = 0
        guard codeSigningOperation(pid, status, &flags, MemoryLayout<UInt32>.size) == 0 else {
            throw Refusal("not_connected", "Cannot read the target's code-signing status")
        }
        guard flags & getTaskAllow != 0 else {
            throw Refusal("attach_denied", "Hades II is not prepared: its signature lacks get-task-allow")
        }
        guard flags & enforcement == 0 else {
            throw Refusal("incompatible", "Hades II's signature does not permit changing its code")
        }
    }

    // MARK: - The thread in the game

    /// `MGTDirectBootstrapArgs` in CommandMailbox.c.
    private struct Arguments {
        static let queryPathCapacity = 1024, outputCapacity = 4096
        static let done: UInt64 = 4, status: UInt64 = 8, output: UInt64 = 1344, size = 5440
        let imageBase: UInt64, milliseconds: Int
        let mailboxUUID: UUID, queryUUID: UUID
        let queryPath: String, socketPath: String

        var bytes: Data {
            var data = Data(count: Self.size)
            data.put(UInt32(1), at: 0)
            data.put(imageBase, at: 16)
            data.put(mgt_mailbox_monotonic_ns() + UInt64(milliseconds) * 1_000_000, at: 24)
            data.put(mailboxUUID.uuid, at: 32)
            data.put(queryUUID.uuid, at: 48)
            data.put(queryPath, at: 64)
            data.put(socketPath, at: 1088)
            return data
        }
    }

    /// One allocation in the game: a page of code, a stack for the thread that
    /// only calls pthread_create, and the data both stubs use.
    private enum Block {
        static let codeSize: UInt64 = 16384, stackSize: UInt64 = 65536, dataSize: UInt64 = 16384
        static let size = codeSize + stackSize + dataSize
        static let created: UInt64 = 0, loadFailed: UInt64 = 4 // UInt32 results, polled by the worker
        static let dlopen = 16, dlsym = 24, path = 32, symbol = 40, arguments = 48, thread: UInt64 = 56
        static let symbolText = 64, pathText = 256, pathCapacity = 1024, argumentsText = 2048
        static let pending = UInt32.max
    }

    /// A raw Mach thread may only create a pthread. It then sleeps until the
    /// worker ends it. x19 = data, x20 = pthread_create_from_mach_thread,
    /// x21 = thread_switch.
    private static let createStub: [UInt32] = [
        0xd63f_0280, // blr   x20
        0x889f_fe60, // stlr  w0, [x19]            created
        0xd280_0000, // mov   x0, #0
        0xd280_0041, // mov   x1, #2               SWITCH_OPTION_WAIT
        0x12b0_0002, // mov   w2, #0x7fffffff
        0xd63f_02a0, // blr   x21
        0x17ff_fffc, // b     #-16
    ]

    /// entry(arguments) with entry = dlsym(dlopen(path, RTLD_NOW | RTLD_LOCAL), symbol).
    /// The jump leaves nothing to return to here once the library has the thread.
    private static let loadStub: [UInt32] = [
        0xa9be_7bfd, // stp   x29, x30, [sp, #-32]!
        0xf900_0bf3, // str   x19, [sp, #16]
        0x9100_03fd, // mov   x29, sp
        0xaa00_03f3, // mov   x19, x0
        0xf940_0a68, // ldr   x8, [x19, #16]       dlopen
        0xf940_1260, // ldr   x0, [x19, #32]       path
        0x5280_00c1, // mov   w1, #6
        0xd63f_0100, // blr   x8
        0xb400_0140, // cbz   x0, failed
        0xf940_0e68, // ldr   x8, [x19, #24]       dlsym
        0xf940_1661, // ldr   x1, [x19, #40]       symbol
        0xd63f_0100, // blr   x8
        0xb400_00c0, // cbz   x0, failed
        0xaa00_03f0, // mov   x16, x0
        0xf940_1a60, // ldr   x0, [x19, #48]       arguments
        0xf940_0bf3, // ldr   x19, [sp, #16]
        0xa8c2_7bfd, // ldp   x29, x30, [sp], #32
        0xd61f_0200, // br    x16
        0x5280_0028, // failed: mov w8, #1
        0x9100_1269, // add   x9, x19, #4
        0x889f_fd28, // stlr  w8, [x9]             loadFailed
        0xf940_0bf3, // ldr   x19, [sp, #16]
        0xa8c2_7bfd, // ldp   x29, x30, [sp], #32
        0xd65f_03c0, // ret
    ]

    private static func run(_ arguments: Arguments, mailbox: String, in task: mach_port_t,
                            images: [LoadedImage], until end: ContinuousClock.Instant) throws {
        let pthreadCreate = try address(of: "pthread_create_from_mach_thread", in: images)
        let threadSwitch = try address(of: "thread_switch", in: images)
        let dlopen = try address(of: "dlopen", in: images), dlsym = try address(of: "dlsym", in: images)

        var block: mach_vm_address_t = 0
        guard mach_vm_allocate(task, &block, Block.size, VM_FLAGS_ANYWHERE) == KERN_SUCCESS else {
            throw Refusal("debugger_lost", "Cannot allocate memory in the target")
        }
        // A thread that may still run keeps its memory; the rest is given back.
        var retained = false
        defer { if !retained { mach_vm_deallocate(task, block, Block.size) } }
        let stack = block + Block.codeSize, data = stack + Block.stackSize
        let loadEntry = block + UInt64(createStub.count * 4), remoteArguments = data + UInt64(Block.argumentsText)

        var contents = Data(count: Int(Block.dataSize))
        contents.put(Block.pending, at: Int(Block.created))
        contents.put(dlopen, at: Block.dlopen)
        contents.put(dlsym, at: Block.dlsym)
        contents.put(data + UInt64(Block.pathText), at: Block.path)
        contents.put(data + UInt64(Block.symbolText), at: Block.symbol)
        contents.put(remoteArguments, at: Block.arguments)
        contents.put("MGTCommandMailboxDirectEntry", at: Block.symbolText)
        contents.put(mailbox, at: Block.pathText)
        contents.replaceSubrange(Block.argumentsText..<(Block.argumentsText + Arguments.size), with: arguments.bytes)
        try write(task, data, contents)
        try write(task, block, (createStub + loadStub).withUnsafeBytes { Data($0) })
        guard mach_vm_protect(task, block, Block.codeSize, 0, VM_PROT_READ | VM_PROT_EXECUTE) == KERN_SUCCESS else {
            throw Refusal("debugger_lost", "Cannot make the loader executable")
        }

        var state = arm_thread_state64_t()
        state.__x.0 = data + Block.thread
        state.__x.2 = loadEntry
        state.__x.3 = data
        state.__x.19 = data
        state.__x.20 = pthreadCreate
        state.__x.21 = threadSwitch
        state.__sp = data
        state.__pc = block
        let count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        var creator = thread_act_t(MACH_PORT_NULL)
        let started = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_create_running(task, ARM_THREAD_STATE64, $0, count, &creator)
            }
        }
        guard started == KERN_SUCCESS else { throw Refusal("debugger_lost", "thread_create_running failed (\(started))") }
        defer { mach_port_deallocate(mach_task_self_, creator) }

        retained = true
        func unknown(_ detail: String) -> Refusal { Refusal("outcome_unknown", detail, tainted: true) }
        func poll(_ ready: () throws -> Bool) throws {
            while try !ready() {
                guard ContinuousClock.now < end else { throw unknown("Direct bootstrap did not finish before its deadline") }
                usleep(500)
            }
        }
        func word(_ address: UInt64) throws -> UInt32 {
            guard let bytes = try? read(task, address, 4) else { throw unknown("The target exited during Direct bootstrap") }
            return bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        }

        var created = Block.pending
        try poll {
            created = try word(data + Block.created)
            return created != Block.pending
        }
        let ended = thread_terminate(creator) == KERN_SUCCESS
        guard created == 0 else {
            retained = !ended
            throw Refusal("debugger_lost", "The target could not create a thread (\(created))")
        }
        var loadFailed = false
        try poll {
            loadFailed = try word(data + Block.loadFailed) != 0
            return try loadFailed || word(remoteArguments + Arguments.done) != 0
        }
        // This exit still returns through the stub, so the block stays.
        guard !loadFailed else { throw Refusal("incompatible", "The target could not load the packaged mailbox library") }

        let status = Int32(bitPattern: try word(remoteArguments + Arguments.status))
        let output = (try? read(task, remoteArguments + Arguments.output, Arguments.outputCapacity)) ?? Data()
        let diagnostic = String(decoding: output.prefix { $0 != 0 }, as: UTF8.self)
        retained = !ended
        switch status {
        case 0: return
        case MGT_MAILBOX_INSTALL_FAILURE.rawValue: throw Refusal("incompatible", diagnostic)
        case -4: throw Refusal("runtime_not_ready", diagnostic) // INSTALL_NOT_READY
        default: throw unknown(diagnostic)
        }
    }

    // MARK: - Target inspection

    private static func loadedImages(in task: mach_port_t, until end: ContinuousClock.Instant) throws -> [LoadedImage] {
        var info = task_dyld_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_dyld_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task, task_flavor_t(TASK_DYLD_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, info.all_image_info_addr != 0 else {
            throw Refusal("incompatible", "Cannot read target dyld image list")
        }
        // dyld clears the array pointer while it changes the list.
        let waitEnd = min(end, ContinuousClock.now.advanced(by: .milliseconds(500)))
        var total: UInt32 = 0, array: UInt64 = 0
        while true {
            let header = try read(task, info.all_image_info_addr, 16)
            (total, array) = header.withUnsafeBytes {
                ($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            }
            if array != 0 { break }
            guard ContinuousClock.now < waitEnd else { throw Refusal("runtime_not_ready", "Target dyld image list is changing") }
            usleep(1000)
        }
        guard total > 0, total < 16384 else { throw Refusal("incompatible", "Target dyld image list is invalid") }
        let entries = try read(task, array, Int(total) * 24)
        return (0..<Int(total)).compactMap { index in
            let (base, path) = entries.withUnsafeBytes {
                ($0.loadUnaligned(fromByteOffset: index * 24, as: UInt64.self),
                 $0.loadUnaligned(fromByteOffset: index * 24 + 8, as: UInt64.self))
            }
            return string(task, path).map { LoadedImage(address: base, path: $0) }
        }
    }

    /// The shared cache gives a system library one layout in every process of an
    /// architecture, but not always one address.
    private static func address(of symbol: String, in images: [LoadedImage]) throws -> UInt64 {
        var info = Dl_info()
        guard let local = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol), dladdr(local, &info) != 0,
              let base = info.dli_fbase, let name = info.dli_fname,
              let image = images.first(where: { $0.path == String(cString: name) })
        else { throw Refusal("incompatible", "Cannot locate \(symbol) in the target") }
        return image.address + UInt64(UInt(bitPattern: local) - UInt(bitPattern: base))
    }

    private static func uuid(in task: mach_port_t, of image: LoadedImage, type: Int32) throws -> UUID? {
        let header = try read(task, image.address, 32).withUnsafeBytes { $0.loadUnaligned(as: mach_header_64.self) }
        guard header.magic == MH_MAGIC_64, header.cputype == CPU_TYPE_ARM64, header.filetype == UInt32(type),
              header.sizeofcmds <= 65536 else { return nil }
        return try read(task, image.address + 32, Int(header.sizeofcmds)).withUnsafeBytes { commands in
            var offset = 0
            for _ in 0..<header.ncmds where offset + 8 <= commands.count {
                let command = commands.loadUnaligned(fromByteOffset: offset, as: load_command.self)
                if command.cmd == UInt32(LC_UUID), offset + 24 <= commands.count {
                    return UUID(uuid: commands.loadUnaligned(fromByteOffset: offset + 8, as: uuid_t.self))
                }
                guard command.cmdsize >= 8 else { return nil }
                offset += Int(command.cmdsize)
            }
            return nil
        }
    }

    private static func packagedUUID(_ path: String) -> UUID? {
        var raw = UUID().uuid
        let readable = withUnsafeMutableBytes(of: &raw) {
            mgtRdvReadFileUuid(path, UInt32(CPU_TYPE_ARM64), UInt32(MH_DYLIB), $0.bindMemory(to: UInt8.self).baseAddress)
        }
        return readable != 0 ? UUID(uuid: raw) : nil
    }

    // MARK: - Target memory

    private static func write(_ task: mach_port_t, _ address: UInt64, _ data: Data) throws {
        let result = data.withUnsafeBytes {
            mach_vm_write(task, address, vm_offset_t(UInt(bitPattern: $0.baseAddress!)), mach_msg_type_number_t($0.count))
        }
        guard result == KERN_SUCCESS else { throw Refusal("debugger_lost", "Cannot write target memory (\(result))") }
    }

    private static func read(_ task: mach_port_t, _ address: UInt64, _ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count), size: mach_vm_size_t = 0
        let result = data.withUnsafeMutableBytes {
            mach_vm_read_overwrite(task, address, mach_vm_size_t(count),
                                   mach_vm_address_t(UInt(bitPattern: $0.baseAddress!)), &size)
        }
        guard result == KERN_SUCCESS, size == count else {
            throw Refusal("debugger_lost", "Cannot read target memory (\(result))")
        }
        return data
    }

    private static func string(_ task: mach_port_t, _ address: UInt64) -> String? {
        var bytes = Data(), cursor = address
        while cursor != 0, bytes.count < Int(PATH_MAX) {
            // Stay inside one page: the next one may not be mapped.
            guard let chunk = try? read(task, cursor, min(256, 4096 - Int(cursor % 4096))) else { return nil }
            bytes.append(chunk.prefix { $0 != 0 })
            if chunk.contains(0) { return String(decoding: bytes, as: UTF8.self) }
            cursor += UInt64(chunk.count)
        }
        return nil
    }
}

private extension Data {
    mutating func put<Value>(_ value: Value, at offset: Int) {
        Swift.withUnsafeBytes(of: value) { replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }

    /// The terminating zero comes from the cleared buffer.
    mutating func put(_ text: String, at offset: Int) {
        replaceSubrange(offset..<(offset + text.utf8.count), with: Data(text.utf8))
    }
}
