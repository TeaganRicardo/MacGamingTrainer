#if canImport(Darwin)
import Darwin
import Foundation
import MachO
import MGTMailboxClient

/// What one arm64 game supplies for its first connection over Mach injection.
/// The module reads it from its own files; nothing in a request names it.
struct Arm64MachPlan {
    /// Runtime facts discovered after verifying the running executable, used to
    /// encode the module's opaque entry-point argument block.
    struct EntryContext {
        /// Runtime load address of the verified main executable.
        let imageBase: UInt64
        /// Monotonic nanosecond deadline (`CLOCK_MONOTONIC`) by which the entry
        /// function must stop attempting changes to the target.
        let deadlineNanoseconds: UInt64
        /// Verified `LC_UUID` of the packaged helper dylib.
        let helperUUID: UUID
        /// Validated rendezvous socket path from the bootstrap request.
        let socketPath: String
    }

    /// Byte offsets inside the opaque entry-point argument block that
    /// `Arm64MachBootstrap` polls after `dlopen` + `dlsym(entrySymbol)`.
    struct CompletionLayout: Equatable {
        /// Byte offset of the `_Atomic uint32_t` completion flag (non-zero when finished).
        let doneOffset: UInt64
        /// Byte offset of the `int32_t` install status written before setting `done`.
        let statusOffset: UInt64
        /// Optional byte offset and byte capacity of a NUL-terminated UTF-8 diagnostic buffer.
        let outputOffset: UInt64?
        let outputCapacity: Int

        init(doneOffset: UInt64, statusOffset: UInt64, outputOffset: UInt64? = nil, outputCapacity: Int = 0) {
            self.doneOffset = doneOffset
            self.statusOffset = statusOffset
            self.outputOffset = outputOffset
            self.outputCapacity = outputCapacity
        }

        func fits(in size: Int) -> Bool {
            guard size > 0, outputCapacity >= 0 else { return false }
            let limit = UInt64(size)
            guard doneOffset <= limit, limit - doneOffset >= 4,
                  statusOffset <= limit, limit - statusOffset >= 4 else { return false }
            if let outputOffset {
                guard outputOffset <= limit, limit - outputOffset >= UInt64(outputCapacity) else { return false }
            }
            return true
        }
    }

    /// Expected `LC_UUID` of the running arm64 main executable.
    var executableUUID: UUID
    /// Optional code-prefix checks at offsets in the main executable.
    var code: [DirectBootstrapCodeCheck]
    /// Packaged arm64 helper dylib. Any already-loaded copy with the same filename must carry its UUID.
    var helper: URL
    /// Exported `void *(*)(void *)` entry symbol inside `helper`.
    var entrySymbol: String
    /// Where the entry function writes completion, status, and optional diagnostic bytes.
    var completion: CompletionLayout
    /// Status code indicating nothing changed yet and the caller may retry (`runtime_not_ready`).
    var notReadyStatus: Int32 = -4
    /// Builds the opaque byte payload passed as `raw_arg` to `entrySymbol`.
    var makeArguments: (EntryContext) throws -> Data
}

/// The first connection to a running native arm64 game: verify signing flags
/// and the supported executable UUID, load the packaged helper library via a
/// short-lived Mach thread, invoke its entry symbol with opaque arguments, and
/// wait within the request budget for completion.
///
/// The worker never traces, stops, or suspends the target. A worker that dies
/// at any moment leaves a running target, and an in-flight entry finishes on
/// its own.
enum Arm64MachBootstrap {
    typealias Request = DirectBootstrapRequest
    typealias Refusal = DirectBootstrapRefusal

    private struct LoadedImage { let address: UInt64, path: String }

    /// Maximum opaque argument payload size accepted by the loader block.
    static let maximumArgumentsSize = Block.argumentsCapacity

    /// macOS takes most of a second to load a library it has not seen before, and
    /// longer on a busy Mac. With less time than this, the worker could give up
    /// before the library answers and report a clean refusal as unknown.
    private static let minimumMilliseconds = 3000

    /// Reads the `LC_UUID` of a packaged arm64 dynamic library on disk.
    static func packagedDylibUUID(at url: URL) -> UUID? {
        var raw = UUID().uuid
        let readable = withUnsafeMutableBytes(of: &raw) {
            mgtRdvReadFileUuid(url.path, UInt32(CPU_TYPE_ARM64), UInt32(MH_DYLIB),
                               $0.bindMemory(to: UInt8.self).baseAddress)
        }
        return readable != 0 ? UUID(uuid: raw) : nil
    }

    /// Answer the one request on standard input. `plan` throws when the module's
    /// own files do not describe a supported build.
    static func serve(plan prepare: () throws -> Arm64MachPlan) -> Int32 {
        DirectBootstrapWire.serve { request in perform(request, prepare) }
    }

    private static func perform(_ request: Request, _ prepare: () throws -> Arm64MachPlan) -> [String: Any] {
        // Keep time to answer before the parent gives up.
        let budget = request.milliseconds - min(2000, request.milliseconds / 5)
        let end = ContinuousClock.now.advanced(by: .milliseconds(budget))
        do {
            let plan: Arm64MachPlan
            do {
                plan = try prepare()
            } catch let refusal as Refusal {
                throw refusal
            } catch {
                throw Refusal.incompatible("Missing or unreadable package metadata or native helper")
            }
            try install(plan, request, until: end)
            return DirectBootstrapWire.reply(to: request, refusal: nil)
        } catch let refusal as Refusal {
            return DirectBootstrapWire.reply(to: request, refusal: refusal)
        } catch {
            return DirectBootstrapWire.reply(to: request, refusal: .debuggerLost(String(describing: error)))
        }
    }

    private static func install(_ plan: Arm64MachPlan, _ request: Request, until end: ContinuousClock.Instant) throws {
        let helper = plan.helper.resolvingSymlinksInPath()
        var helperPath = helper.path
        guard helperPath.utf8.count < Block.pathCapacity,
              !plan.entrySymbol.isEmpty, plan.entrySymbol.utf8.count < Block.symbolCapacity,
              let helperUUID = packagedDylibUUID(at: helper)
        else { throw Refusal.incompatible("Missing or unreadable packaged helper library") }

        // The library opens the socket last, when the hook is already in place.
        guard request.socketPath.hasPrefix("/"),
              request.socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        else { throw Refusal.incompatible("The mailbox socket path is not usable") }

        guard request.isCurrent else { throw Refusal.notConnected("Target process is no longer current") }
        try requireModifiableCode(request.pid)
        var task = mach_port_t(MACH_PORT_NULL)
        let attached = task_for_pid(mach_task_self_, request.pid, &task)
        guard attached == KERN_SUCCESS else { throw Refusal.attachDenied("task_for_pid denied (\(attached))") }
        defer { mach_port_deallocate(mach_task_self_, task) }
        guard request.isCurrent else { throw Refusal.notConnected("Target process changed after task_for_pid") }

        // Prove the running image before changing anything in it.
        let images = try loadedImages(in: task, until: end)
        let executable = TrainerTargetExecutable(request.executable).url.path
        guard let main = images.first(where: { TrainerTargetExecutable($0.path).url.path == executable }),
              try uuid(in: task, of: main, type: MH_EXECUTE) == plan.executableUUID
        else { throw Refusal.incompatible("Running executable does not match supported build UUID") }
        for check in plan.code {
            let bytes = try? read(task, main.address + check.rva, check.hex.utf8.count / 2)
            guard let bytes, !bytes.isEmpty, bytes.map({ String(format: "%02x", $0) }).joined() == check.hex else {
                let detail = check.label.map { "Executable code prefix mismatch for \($0)" }
                    ?? "Executable code prefix mismatch at 0x\(String(check.rva, radix: 16))"
                throw Refusal.incompatible(detail)
            }
        }

        // An App updated while the target runs finds its old library there. Loading
        // a second one would collide with the already-installed hook, so use the
        // loaded copy, which may come from an App in another folder.
        let helperSuffix = "/" + helper.lastPathComponent
        for image in images where image.path.hasSuffix(helperSuffix) {
            guard try uuid(in: task, of: image, type: MH_DYLIB) == helperUUID,
                  image.path.utf8.count < Block.pathCapacity else {
                throw Refusal.incompatible("Target already has a different helper library; restart the target")
            }
            helperPath = image.path
        }

        // The library gives up first, so that its answer still arrives. It gets a
        // deadline rather than a duration, because loading it takes part of the time.
        let remaining = Int(ContinuousClock.now.duration(to: end) / .milliseconds(1))
        guard remaining >= minimumMilliseconds else { throw Refusal.runtimeNotReady("No time left to connect") }
        let deadlineNS = mgt_mailbox_monotonic_ns() + UInt64(remaining - min(1000, remaining / 4)) * 1_000_000
        let context = Arm64MachPlan.EntryContext(
            imageBase: main.address,
            deadlineNanoseconds: deadlineNS,
            helperUUID: helperUUID,
            socketPath: request.socketPath
        )
        let arguments: Data
        do {
            arguments = try plan.makeArguments(context)
        } catch let refusal as Refusal {
            throw refusal
        } catch {
            throw Refusal.incompatible("Cannot encode direct bootstrap arguments")
        }
        guard !arguments.isEmpty, arguments.count <= Block.argumentsCapacity, plan.completion.fits(in: arguments.count) else {
            throw Refusal.incompatible("Direct bootstrap arguments exceed layout bounds")
        }

        try run(
            arguments,
            helperPath: helperPath,
            entrySymbol: plan.entrySymbol,
            completion: plan.completion,
            notReadyStatus: plan.notReadyStatus,
            in: task,
            images: images,
            until: end
        )
    }

    // MARK: - Prerequisites

    @_silgen_name("csops")
    private static func codeSigningOperation(_ pid: pid_t, _ operation: UInt32,
                                             _ data: UnsafeMutableRawPointer, _ size: Int) -> Int32

    /// Read-only discovery: the same prerequisite as the actual attach, with
    /// no task port request and no claim that attachment will succeed.
    static func isEligible(_ pid: pid_t) -> Bool {
        pid > 0 && (try? requireModifiableCode(pid)) != nil
    }

    /// Reads the kernel's signing flags first: asking for the task port of a
    /// target that is not prepared makes macOS wait for an administrator's approval.
    /// Prepared targets also carry `allow-unsigned-executable-memory`, turning
    /// page enforcement off so installing a code hook does not kill the process.
    private static func requireModifiableCode(_ pid: pid_t) throws {
        let status: UInt32 = 0, getTaskAllow: UInt32 = 0x4, enforcement: UInt32 = 0x1000
        var flags: UInt32 = 0
        guard codeSigningOperation(pid, status, &flags, MemoryLayout<UInt32>.size) == 0 else {
            throw Refusal.notConnected("Cannot read the target's code-signing status")
        }
        guard flags & getTaskAllow != 0 else {
            throw Refusal.attachDenied("Target is not prepared: its signature lacks get-task-allow")
        }
        guard flags & enforcement == 0 else {
            throw Refusal.incompatible("Target's signature does not permit changing its code")
        }
    }

    // MARK: - The thread in the target

    /// One allocation in the target: a page of code, a stack for the thread that
    /// only calls pthread_create, and the data both stubs use.
    private enum Block {
        static let codeSize: UInt64 = 16384, stackSize: UInt64 = 65536, dataSize: UInt64 = 16384
        static let size = codeSize + stackSize + dataSize
        static let created: UInt64 = 0, loadFailed: UInt64 = 4 // UInt32 results, polled by the worker
        static let dlopen = 16, dlsym = 24, path = 32, symbol = 40, arguments = 48, thread: UInt64 = 56
        static let symbolText = 64, symbolCapacity = 192
        static let pathText = 256, pathCapacity = 1024
        static let argumentsText = 2048
        static let argumentsCapacity = Int(dataSize) - argumentsText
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

    private static func run(
        _ arguments: Data,
        helperPath: String,
        entrySymbol: String,
        completion: Arm64MachPlan.CompletionLayout,
        notReadyStatus: Int32,
        in task: mach_port_t,
        images: [LoadedImage],
        until end: ContinuousClock.Instant
    ) throws {
        let pthreadCreate = try address(of: "pthread_create_from_mach_thread", in: images)
        let threadSwitch = try address(of: "thread_switch", in: images)
        let dlopen = try address(of: "dlopen", in: images), dlsym = try address(of: "dlsym", in: images)

        var block: mach_vm_address_t = 0
        guard mach_vm_allocate(task, &block, Block.size, VM_FLAGS_ANYWHERE) == KERN_SUCCESS else {
            throw Refusal.debuggerLost("Cannot allocate memory in the target")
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
        contents.put(entrySymbol, at: Block.symbolText)
        contents.put(helperPath, at: Block.pathText)
        contents.replaceSubrange(Block.argumentsText..<(Block.argumentsText + arguments.count), with: arguments)
        try write(task, data, contents)
        try write(task, block, (createStub + loadStub).withUnsafeBytes { Data($0) })
        guard mach_vm_protect(task, block, Block.codeSize, 0, VM_PROT_READ | VM_PROT_EXECUTE) == KERN_SUCCESS else {
            throw Refusal.debuggerLost("Cannot make the loader executable")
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
        guard started == KERN_SUCCESS else { throw Refusal.debuggerLost("thread_create_running failed (\(started))") }
        defer { mach_port_deallocate(mach_task_self_, creator) }

        retained = true
        func poll(_ ready: () throws -> Bool) throws {
            while try !ready() {
                guard ContinuousClock.now < end else {
                    throw Refusal.outcomeUnknown("Direct bootstrap did not finish before its deadline")
                }
                usleep(500)
            }
        }
        func word(_ address: UInt64) throws -> UInt32 {
            guard let bytes = try? read(task, address, 4) else {
                throw Refusal.outcomeUnknown("The target exited during Direct bootstrap")
            }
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
            throw Refusal.debuggerLost("The target could not create a thread (\(created))")
        }
        var loadFailed = false
        try poll {
            loadFailed = try word(data + Block.loadFailed) != 0
            return try loadFailed || word(remoteArguments + completion.doneOffset) != 0
        }
        // This exit still returns through the stub, so the block stays.
        guard !loadFailed else { throw Refusal.incompatible("The target could not load the packaged helper library") }

        let status = Int32(bitPattern: try word(remoteArguments + completion.statusOffset))
        let diagnostic: String?
        if let outputOffset = completion.outputOffset, completion.outputCapacity > 0 {
            let output = (try? read(task, remoteArguments + outputOffset, completion.outputCapacity)) ?? Data()
            let text = String(decoding: output.prefix { $0 != 0 }, as: UTF8.self)
            diagnostic = text.isEmpty ? nil : text
        } else {
            diagnostic = nil
        }
        retained = !ended
        switch status {
        case 0: return
        case MGT_MAILBOX_INSTALL_FAILURE.rawValue: throw Refusal.incompatible(diagnostic)
        case notReadyStatus: throw Refusal.runtimeNotReady(diagnostic)
        default: throw Refusal.outcomeUnknown(diagnostic)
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
            throw Refusal.incompatible("Cannot read target dyld image list")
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
            guard ContinuousClock.now < waitEnd else { throw Refusal.runtimeNotReady("Target dyld image list is changing") }
            usleep(1000)
        }
        guard total > 0, total < 16384 else { throw Refusal.incompatible("Target dyld image list is invalid") }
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
        else { throw Refusal.incompatible("Cannot locate \(symbol) in the target") }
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

    // MARK: - Target memory

    private static func write(_ task: mach_port_t, _ address: UInt64, _ data: Data) throws {
        let result = data.withUnsafeBytes {
            mach_vm_write(task, address, vm_offset_t(UInt(bitPattern: $0.baseAddress!)), mach_msg_type_number_t($0.count))
        }
        guard result == KERN_SUCCESS else { throw Refusal.debuggerLost("Cannot write target memory (\(result))") }
    }

    private static func read(_ task: mach_port_t, _ address: UInt64, _ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count), size: mach_vm_size_t = 0
        let result = data.withUnsafeMutableBytes {
            mach_vm_read_overwrite(task, address, mach_vm_size_t(count),
                                   mach_vm_address_t(UInt(bitPattern: $0.baseAddress!)), &size)
        }
        guard result == KERN_SUCCESS, size == count else {
            throw Refusal.debuggerLost("Cannot read target memory (\(result))")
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
#endif
