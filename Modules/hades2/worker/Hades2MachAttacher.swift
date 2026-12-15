import Darwin
import Foundation
import MachO
import MGTMailboxClient

/// Out-of-process arm64 Mach attacher for Hades II (#1488).
///
/// Connects without `debugserver`, LLDB, Xcode, or Command Line Tools:
/// verifies the running executable and symbol prefixes, injects the packaged
/// mailbox library via a short-lived pthread, installs the safe-point hook,
/// and starts the local rendezvous socket. Never leaves target threads
/// suspended on return.
enum Hades2MachAttacher {
    struct Request: Decodable {
        let id: String
        let pid: Int32
        let identity: String
        let executable: String
        let socketPath: String
        let milliseconds: Int
        let safePointMilliseconds: Int?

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
    }

    private struct Symbols: Decodable {
        struct Symbol: Decodable {
            let rva: UInt64
            let prefix: String?
        }
        let symbols: [String: Symbol]
    }

    private struct Manifest: Decodable {
        struct Build: Decodable { let uuid: UUID }
        let supportedBuild: Build
    }

    private struct LoadedImage {
        let address: UInt64
        let path: String
    }

    private struct RemoteFunctions {
        let pthreadCreate: UInt64
        let dlopen: UInt64
        let pthreadExit: UInt64
        let sleep: UInt64
    }

    private static let arm64ThreadStateCount =
        mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
    private static let threadIdentifierInfoCount =
        mach_msg_type_number_t(MemoryLayout<thread_identifier_info_data_t>.size / MemoryLayout<integer_t>.size)
    private static let threadBasicInfoCount =
        mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)

    private static let directEntrySymbol = "_MGTCommandMailboxDirectEntry"
    private static let directArgsVersion: UInt32 = 1
    private static let directArgsSize = 5424
    private static let installSafePointTimeout: Int32 = -4
    private static let scratchStackSize: UInt64 = 65536
    private static let scratchTotalSize: UInt64 = scratchStackSize + 16384

    static func install(_ request: Request, until end: ContinuousClock.Instant) throws {
        func incompatible(_ detail: String) -> Refusal {
            Refusal(code: "incompatible", tainted: false, diagnostic: detail)
        }

        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let mailboxURL = module.appendingPathComponent("native/libMGTCommandMailbox.dylib").resolvingSymlinksInPath()
        let queryURL = module.appendingPathComponent("native/libMGTNativeEffectQuery.dylib").resolvingSymlinksInPath()

        guard request.socketPath.utf8.count < 256,
              queryURL.path.utf8.count < 1024,
              mailboxURL.path.utf8.count < 1024,
              let packagedMailboxUUID = readPackagedArm64DylibUUID(mailboxURL.path),
              let packagedQueryUUID = readPackagedArm64DylibUUID(queryURL.path),
              let directEntryRVA = try? readExportedSymbolRVA(inArm64MachO: mailboxURL, symbol: directEntrySymbol),
              let build = try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: WorkerConfiguration.manifestURL)),
              let table = try? JSONDecoder().decode(
                Symbols.self, from: Data(contentsOf: module.appendingPathComponent("backend/symbols.json")))
        else {
            throw incompatible("Missing or unreadable Hades II package metadata or native helper")
        }

        for symbol in table.symbols.values {
            if let prefix = symbol.prefix, (prefix.isEmpty || prefix.utf8.count % 2 != 0 || parseHex(prefix) == nil) {
                throw incompatible("Invalid symbol prefix declaration in symbols.json")
            }
        }

        guard request.isCurrent else {
            throw Refusal(code: "not_connected", tainted: false, diagnostic: "Target process is no longer current")
        }

        var task: mach_port_t = mach_port_t(MACH_PORT_NULL)
        let attachResult = task_for_pid(mach_task_self_, request.pid, &task)
        guard attachResult == KERN_SUCCESS, task != mach_port_t(MACH_PORT_NULL) else {
            throw Refusal(code: "attach_denied", tainted: false,
                          diagnostic: "task_for_pid denied (\(attachResult))")
        }
        defer { mach_port_deallocate(mach_task_self_, task) }

        guard request.isCurrent else {
            throw Refusal(code: "not_connected", tainted: false, diagnostic: "Target process changed after task_for_pid")
        }

        let loaded = try readLoadedImages(in: task, until: end)
        let expectedExecutable = TrainerTargetExecutable(request.executable).url.path
        guard let main = loaded.first(where: { TrainerTargetExecutable($0.path).url.path == expectedExecutable }),
              let mainUUID = try readMemoryMachOUUID(in: task, base: main.address,
                                                     expectedCPUType: CPU_TYPE_ARM64,
                                                     expectedFileType: UInt32(MH_EXECUTE)),
              mainUUID == build.supportedBuild.uuid
        else {
            throw incompatible("Running Hades II executable does not match supported build UUID")
        }

        for (name, symbol) in table.symbols {
            guard let prefix = symbol.prefix, let expected = parseHex(prefix) else { continue }
            guard let actual = try? readMemory(in: task, address: main.address + symbol.rva, count: expected.count),
                  actual == expected else {
                throw incompatible("Hades II symbol prefix mismatch for \(name)")
            }
        }

        let remote = try resolveRemoteFunctions(in: loaded)

        let mailboxBase: UInt64
        if let existing = loaded.first(where: {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == mailboxURL.path
        }) {
            guard let loadedUUID = try readMemoryMachOUUID(in: task, base: existing.address,
                                                           expectedCPUType: CPU_TYPE_ARM64,
                                                           expectedFileType: UInt32(MH_DYLIB)),
                  loadedUUID == packagedMailboxUUID
            else {
                throw incompatible("Already-loaded mailbox library UUID does not match package")
            }
            mailboxBase = existing.address
        } else {
            try enableDebuggedCodeSigning(in: task, pid: request.pid, until: end)
            try loadMailboxLibrary(in: task, path: mailboxURL.path, expectedUUID: packagedMailboxUUID,
                                   remote: remote, until: end)
            let updatedImages = try readLoadedImages(in: task, until: end)
            guard let loadedMailbox = updatedImages.first(where: {
                URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == mailboxURL.path
            }), let loadedUUID = try readMemoryMachOUUID(in: task, base: loadedMailbox.address,
                                                         expectedCPUType: CPU_TYPE_ARM64,
                                                         expectedFileType: UInt32(MH_DYLIB)),
                  loadedUUID == packagedMailboxUUID
            else {
                throw incompatible("Loaded mailbox library is missing or UUID does not match")
            }
            mailboxBase = loadedMailbox.address
        }

        let remainingMs = max(50, Int(ContinuousClock.now.duration(to: end) / .milliseconds(1)))
        let safePointMs: Int
        if let requested = request.safePointMilliseconds {
            safePointMs = max(50, min(remainingMs, requested))
        } else {
            safePointMs = min(3000, max(200, remainingMs / 2))
        }
        try runDirectBootstrap(in: task, entryAddress: mailboxBase + directEntryRVA,
                               imageBase: main.address, safePointMs: safePointMs,
                               queryPath: queryURL.path, queryUUID: packagedQueryUUID,
                               socketPath: request.socketPath, remote: remote, until: end)
    }

    // MARK: - CS_DEBUGGED activation & remote pthread / dlopen injection

    @_silgen_name("ptrace")
    private static func darwinPtrace(_ request: Int32, _ pid: pid_t, _ addr: UnsafeMutableRawPointer?, _ data: Int32) -> Int32

    private static let ptDetach: Int32 = 11
    private static let ptAttachExc: Int32 = 14

    /// Hardened-runtime targets require sticky CS_DEBUGGED on the process before
    /// modifying signed __TEXT pages via VM_PROT_COPY. A single PT_ATTACHEXC ->
    /// PT_DETACH round-trip sets CS_DEBUGGED without retaining a debugger.
    private static func enableDebuggedCodeSigning(in task: mach_port_t, pid: pid_t,
                                                  until end: ContinuousClock.Instant) throws {
        let excPort = try createExceptionPort()
        defer { _ = mach_port_destruct(mach_task_self_, excPort, -1, 0) }

        let capacity = Int(EXC_TYPES_COUNT)
        var oldMasks = [exception_mask_t](repeating: 0, count: capacity)
        var oldPorts = [exception_handler_t](repeating: mach_port_t(MACH_PORT_NULL), count: capacity)
        var oldBehaviors = [exception_behavior_t](repeating: 0, count: capacity)
        var oldFlavors = [thread_state_flavor_t](repeating: 0, count: capacity)
        var oldCount = mach_msg_type_number_t(capacity)

        let behavior = exception_behavior_t(bitPattern: UInt32(EXCEPTION_DEFAULT) | UInt32(MACH_EXCEPTION_CODES))
        let swapKR = task_swap_exception_ports(
            task,
            exception_mask_t(EXC_MASK_SOFTWARE),
            excPort,
            behavior,
            ARM_THREAD_STATE64,
            &oldMasks,
            &oldCount,
            &oldPorts,
            &oldBehaviors,
            &oldFlavors
        )
        guard swapKR == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false,
                          diagnostic: "task_swap_exception_ports failed (\(swapKR))")
        }

        var portsRestored = false
        func restoreExceptionPorts() {
            guard !portsRestored else { return }
            portsRestored = true
            if oldCount == 0 {
                _ = task_set_exception_ports(task, exception_mask_t(EXC_MASK_SOFTWARE),
                                             mach_port_t(MACH_PORT_NULL), EXCEPTION_DEFAULT, ARM_THREAD_STATE64)
            } else {
                for index in 0..<Int(oldCount) {
                    _ = task_set_exception_ports(task, oldMasks[index], oldPorts[index],
                                                 oldBehaviors[index], oldFlavors[index])
                    if oldPorts[index] != mach_port_t(MACH_PORT_NULL) {
                        _ = mach_port_deallocate(mach_task_self_, oldPorts[index])
                    }
                }
            }
        }
        defer { restoreExceptionPorts() }

        errno = 0
        if darwinPtrace(ptAttachExc, pid, nil, 0) != 0 {
            let err = errno
            switch err {
            case EPERM, EACCES, EBUSY:
                throw Refusal(code: "attach_denied", tainted: false, diagnostic: "ptrace(PT_ATTACHEXC) denied (\(err))")
            case ESRCH:
                throw Refusal(code: "not_connected", tainted: false, diagnostic: "Target process exited before attach")
            default:
                throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "ptrace(PT_ATTACHEXC) failed (\(err))")
            }
        }

        var attached = true
        defer {
            if attached {
                _ = darwinPtrace(ptDetach, pid, UnsafeMutableRawPointer(bitPattern: 1), 0)
                _ = kill(pid, SIGCONT)
            }
        }

        let remainingMs = max(1, Int(ContinuousClock.now.duration(to: end) / .milliseconds(1)))
        let waitMs = mach_msg_timeout_t(min(remainingMs, 2000))
        let msgBuffer = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 16)
        defer { msgBuffer.deallocate() }
        let header = msgBuffer.assumingMemoryBound(to: mach_msg_header_t.self)
        header.pointee = mach_msg_header_t()

        let kr = mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, 512, excPort, waitMs,
                          mach_port_name_t(MACH_PORT_NULL))
        guard kr == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false,
                          diagnostic: "Did not receive PT_ATTACHEXC software exception (\(kr))")
        }

        // Restore exception ports and let XNU finish SIGSTOP delivery so the
        // process enters SSTOP, which PT_DETACH requires before resuming it.
        restoreExceptionPorts()
        finishHandledException(header)

        let stopDeadline = min(end, ContinuousClock.now.advanced(by: .seconds(1)))
        var stopped = false
        while ContinuousClock.now < stopDeadline {
            var status: Int32 = 0
            let wp = waitpid(pid, &status, WUNTRACED | WNOHANG)
            if wp == pid && (status & 0x7f) == 0x7f {
                stopped = true
                break
            }
            if wp < 0 && errno != EINTR { break }
            usleep(200)
        }
        guard stopped else {
            throw Refusal(code: "debugger_lost", tainted: false,
                          diagnostic: "Target did not stop after PT_ATTACHEXC")
        }

        errno = 0
        guard darwinPtrace(ptDetach, pid, UnsafeMutableRawPointer(bitPattern: 1), 0) == 0 else {
            throw Refusal(code: "debugger_lost", tainted: false,
                          diagnostic: "ptrace(PT_DETACH) failed (\(errno))")
        }
        attached = false

        let detachDeadline = min(end, ContinuousClock.now.advanced(by: .milliseconds(200)))
        while isProcessTraced(pid) {
            guard ContinuousClock.now < detachDeadline else {
                throw Refusal(code: "debugger_lost", tainted: false,
                              diagnostic: "Target remained traced after PT_DETACH")
            }
            usleep(500)
        }

        // Always send SIGCONT after PT_DETACH (clearing any stop state left or
        // racing with SSTOP) and confirm both process status and task suspend count resume.
        _ = kill(pid, SIGCONT)
        usleep(1000)
        if isProcessStopped(pid) {
            _ = kill(pid, SIGCONT)
        }
        let resumeDeadline = min(end, ContinuousClock.now.advanced(by: .milliseconds(500)))
        while isProcessStopped(pid) || (readTaskSuspendCount(task) ?? 0) != 0 {
            guard ContinuousClock.now < resumeDeadline else {
                throw Refusal(code: "debugger_lost", tainted: false,
                              diagnostic: "Target remained stopped or suspended after SIGCONT")
            }
            if isProcessStopped(pid) { _ = kill(pid, SIGCONT) }
            usleep(500)
        }
    }

    private static func readProcBSDInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    private static func readTaskSuspendCount(_ task: mach_port_t) -> Int32? {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.suspend_count : nil
    }

    private static func isProcessTraced(_ pid: pid_t) -> Bool {
        guard let info = readProcBSDInfo(pid) else { return false }
        return (info.pbi_flags & UInt32(PROC_FLAG_TRACED)) != 0
    }

    private static func isProcessStopped(_ pid: pid_t) -> Bool {
        readProcBSDInfo(pid)?.pbi_status == 4 // SSTOP
    }

    private static func loadMailboxLibrary(in task: mach_port_t, path: String, expectedUUID: UUID,
                                           remote: RemoteFunctions, until end: ContinuousClock.Instant) throws {
        _ = expectedUUID
        let scratch = try allocateMemory(in: task, size: scratchTotalSize)
        var keepScratchForFault = false
        defer { if !keepScratchForFault { _ = mach_vm_deallocate(task, scratch, scratchTotalSize) } }

        let stackTop = (scratch + scratchStackSize - 16) & ~UInt64(0xF)
        let outTidAddr = scratch + scratchStackSize
        let pathAddr = scratch + scratchStackSize + 16
        var pathBytes = Array(path.utf8)
        pathBytes.append(0)
        try writeMemory(in: task, address: pathAddr, data: Data(pathBytes))

        let beforeIDs = try readThreadIDs(in: task)
        try spawnPthreadFromMachThread(in: task, pthreadCreate: remote.pthreadCreate,
                                       outTidAddr: outTidAddr, startRoutine: remote.sleep, arg: 30,
                                       stackTop: stackTop, until: end)

        let helper = try waitForSleepingHelperThread(in: task, excluding: beforeIDs,
                                                     sleepAddress: remote.sleep, until: end)
        defer { mach_port_deallocate(mach_task_self_, helper) }

        let excPort = try createExceptionPort()
        defer { _ = mach_port_destruct(mach_task_self_, excPort, -1, 0) }

        guard thread_suspend(helper) == KERN_SUCCESS else {
            throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "Failed to suspend helper pthread")
        }
        var helperResumed = false
        defer {
            if !helperResumed {
                _ = thread_resume(helper)
            }
        }

        _ = thread_abort(helper)
        var state = arm_thread_state64_t()
        var count = arm64ThreadStateCount
        let getResult = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(arm64ThreadStateCount)) {
                thread_get_state(helper, ARM_THREAD_STATE64, $0, &count)
            }
        }
        guard getResult == KERN_SUCCESS else {
            throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "Failed to read helper pthread state")
        }

        state.__x.0 = pathAddr
        state.__x.1 = UInt64(RTLD_NOW | RTLD_LOCAL)
        state.__lr = remote.pthreadExit
        state.__pc = remote.dlopen
        state.__sp = (state.__sp - 128) & ~UInt64(0xF)

        let mask = exception_mask_t(EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_BREAKPOINT)
        let behavior = exception_behavior_t(bitPattern: UInt32(EXCEPTION_DEFAULT) | UInt32(MACH_EXCEPTION_CODES))
        _ = thread_set_exception_ports(helper, mask, excPort, behavior, ARM_THREAD_STATE64)

        let setResult = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(arm64ThreadStateCount)) {
                thread_set_state(helper, ARM_THREAD_STATE64, $0, arm64ThreadStateCount)
            }
        }
        guard setResult == KERN_SUCCESS else {
            throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "Failed to redirect helper pthread to dlopen")
        }

        guard thread_resume(helper) == KERN_SUCCESS else {
            throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "Failed to resume helper pthread")
        }
        helperResumed = true

        do {
            try waitForThreadExitOrException(helper, excPort: excPort, until: end, context: "dlopen helper")
        } catch {
            keepScratchForFault = true
            throw error
        }
    }

    private static func runDirectBootstrap(in task: mach_port_t, entryAddress: UInt64, imageBase: UInt64,
                                           safePointMs: Int, queryPath: String, queryUUID: UUID,
                                           socketPath: String, remote: RemoteFunctions,
                                           until end: ContinuousClock.Instant) throws {
        let scratch = try allocateMemory(in: task, size: scratchTotalSize)
        var keepScratch = false
        defer { if !keepScratch { _ = mach_vm_deallocate(task, scratch, scratchTotalSize) } }

        let stackTop = (scratch + scratchStackSize - 16) & ~UInt64(0xF)
        let outTidAddr = scratch + scratchStackSize
        let argsAddr = scratch + scratchStackSize + 16

        var argsData = Data(count: directArgsSize)
        argsData.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: directArgsVersion.littleEndian, toByteOffset: 0, as: UInt32.self)
            raw.storeBytes(of: UInt32(0).littleEndian, toByteOffset: 4, as: UInt32.self)
            raw.storeBytes(of: Int32(0).littleEndian, toByteOffset: 8, as: Int32.self)
            raw.storeBytes(of: UInt32(0).littleEndian, toByteOffset: 12, as: UInt32.self)
            raw.storeBytes(of: imageBase.littleEndian, toByteOffset: 16, as: UInt64.self)
            raw.storeBytes(of: (UInt64(safePointMs) * 1_000_000).littleEndian, toByteOffset: 24, as: UInt64.self)
            withUnsafeBytes(of: queryUUID.uuid) { uuidBytes in
                raw.baseAddress!.advanced(by: 32).copyMemory(from: uuidBytes.baseAddress!, byteCount: 16)
            }
            let queryUTF8 = Array(queryPath.utf8)
            raw.baseAddress!.advanced(by: 48).copyMemory(from: queryUTF8, byteCount: queryUTF8.count)
            let socketUTF8 = Array(socketPath.utf8)
            raw.baseAddress!.advanced(by: 1072).copyMemory(from: socketUTF8, byteCount: socketUTF8.count)
        }
        try writeMemory(in: task, address: argsAddr, data: argsData)

        let beforeIDs = try readThreadIDs(in: task)
        try spawnPthreadFromMachThread(in: task, pthreadCreate: remote.pthreadCreate,
                                       outTidAddr: outTidAddr, startRoutine: entryAddress, arg: argsAddr,
                                       stackTop: stackTop, until: end)

        let bootstrapThread = findNewThread(in: task, excluding: beforeIDs)
        defer { if let bootstrapThread { mach_port_deallocate(mach_task_self_, bootstrapThread) } }

        var finished = false
        while ContinuousClock.now < end {
            if let done = try? readUInt32(in: task, address: argsAddr + 4), done != 0 {
                finished = true
                break
            }
            if let bootstrapThread, !isThreadAlive(bootstrapThread) {
                if let done = try? readUInt32(in: task, address: argsAddr + 4), done != 0 {
                    finished = true
                }
                break
            }
            usleep(1000)
        }

        if !finished, let done = try? readUInt32(in: task, address: argsAddr + 4), done != 0 {
            finished = true
        }
        guard finished else {
            keepScratch = true
            throw Refusal(code: "outcome_unknown", tainted: true,
                          diagnostic: "Direct bootstrap did not finish before deadline")
        }

        let status = try readInt32(in: task, address: argsAddr + 8)
        let outputBytes = try readMemory(in: task, address: argsAddr + 1328, count: 4096)
        let message = outputBytes.prefix(while: { $0 != 0 })
        let diagnostic = String(decoding: message, as: UTF8.self)

        // Ensure MGTCommandMailboxDirectEntry has returned before freeing args memory.
        if let bootstrapThread {
            let drainDeadline = min(end, ContinuousClock.now.advanced(by: .milliseconds(500)))
            while ContinuousClock.now < drainDeadline && isThreadAlive(bootstrapThread) {
                usleep(500)
            }
            if isThreadAlive(bootstrapThread) {
                keepScratch = true
            }
        }

        switch status {
        case 0:
            return
        case MGT_MAILBOX_INSTALL_FAILURE.rawValue:
            throw Refusal(code: "incompatible", tainted: false, diagnostic: diagnostic)
        case installSafePointTimeout:
            throw Refusal(code: "runtime_not_ready", tainted: false, diagnostic: diagnostic)
        default:
            throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: diagnostic)
        }
    }

    private static func spawnPthreadFromMachThread(in task: mach_port_t, pthreadCreate: UInt64,
                                                   outTidAddr: UInt64, startRoutine: UInt64, arg: UInt64,
                                                   stackTop: UInt64, until end: ContinuousClock.Instant) throws {
        let excPort = try createExceptionPort()
        defer { _ = mach_port_destruct(mach_task_self_, excPort, -1, 0) }

        var machThread = mach_port_t(MACH_PORT_NULL)
        guard thread_create(task, &machThread) == KERN_SUCCESS, machThread != mach_port_t(MACH_PORT_NULL) else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "thread_create failed")
        }
        defer {
            _ = thread_terminate(machThread)
            mach_port_deallocate(mach_task_self_, machThread)
        }

        var state = arm_thread_state64_t()
        var count = arm64ThreadStateCount
        let getResult = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(arm64ThreadStateCount)) {
                thread_get_state(machThread, ARM_THREAD_STATE64, $0, &count)
            }
        }
        guard getResult == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "thread_get_state failed on new Mach thread")
        }

        let sentinelLR: UInt64 = 0x4140
        state.__x.0 = outTidAddr
        state.__x.1 = 0
        state.__x.2 = startRoutine
        state.__x.3 = arg
        state.__sp = stackTop
        state.__lr = sentinelLR
        state.__pc = pthreadCreate

        let mask = exception_mask_t(EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_BREAKPOINT)
        let behavior = exception_behavior_t(bitPattern: UInt32(EXCEPTION_DEFAULT) | UInt32(MACH_EXCEPTION_CODES))
        guard thread_set_exception_ports(machThread, mask, excPort, behavior, ARM_THREAD_STATE64) == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "thread_set_exception_ports failed")
        }

        let setResult = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(arm64ThreadStateCount)) {
                thread_set_state(machThread, ARM_THREAD_STATE64, $0, arm64ThreadStateCount)
            }
        }
        guard setResult == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "thread_set_state failed on Mach thread")
        }

        guard thread_resume(machThread) == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "thread_resume failed on Mach thread")
        }

        let remainingMs = max(1, Int(ContinuousClock.now.duration(to: end) / .milliseconds(1)))
        let waitMs = mach_msg_timeout_t(min(remainingMs, 2000))
        let msgBuffer = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 16)
        defer { msgBuffer.deallocate() }
        let header = msgBuffer.assumingMemoryBound(to: mach_msg_header_t.self)
        header.pointee = mach_msg_header_t()

        let msgResult = mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, 512, excPort, waitMs,
                                 mach_port_name_t(MACH_PORT_NULL))
        guard msgResult == KERN_SUCCESS else {
            let tinfo = readThreadBasicInfo(machThread)
            let taskSusp = readTaskSuspendCount(task)
            _ = thread_suspend(machThread)
            var failState = arm_thread_state64_t()
            var failCount = arm64ThreadStateCount
            let hasState = withUnsafeMutablePointer(to: &failState) {
                $0.withMemoryRebound(to: natural_t.self, capacity: Int(arm64ThreadStateCount)) {
                    thread_get_state(machThread, ARM_THREAD_STATE64, $0, &failCount)
                }
            } == KERN_SUCCESS
            var taskPid: pid_t = 0
            _ = pid_for_task(task, &taskPid)
            let pbsd = taskPid > 0 ? readProcBSDInfo(taskPid) : nil
            let regDesc = hasState
                ? String(format: "pc=0x%llx lr=0x%llx sp=0x%llx", failState.__pc, failState.__lr, failState.__sp)
                : "pc=unavailable"
            throw Refusal(code: "outcome_unknown", tainted: true,
                          diagnostic: "Mach bootstrap thread did not return in time (\(msgResult); "
                            + "pbi_status=\(pbsd?.pbi_status ?? 999) pbi_flags=\(pbsd?.pbi_flags ?? 0) "
                            + "task_susp=\(taskSusp ?? -1) th_state=\(tinfo?.run_state ?? -1) "
                            + "th_susp=\(tinfo?.suspend_count ?? -1) \(regDesc))")
        }

        _ = thread_suspend(machThread)
        var afterState = arm_thread_state64_t()
        var afterCount = arm64ThreadStateCount
        let afterResult = withUnsafeMutablePointer(to: &afterState) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(arm64ThreadStateCount)) {
                thread_get_state(machThread, ARM_THREAD_STATE64, $0, &afterCount)
            }
        }
        // Terminate the suspended Mach thread BEFORE replying KERN_SUCCESS so
        // XNU never resumes 0x4140 or escalates to the task exception handler.
        _ = thread_terminate(machThread)
        finishHandledException(header)
        guard afterResult == KERN_SUCCESS,
              afterState.__pc == sentinelLR,
              afterState.__x.0 == 0
        else {
            throw Refusal(code: "outcome_unknown", tainted: true,
                          diagnostic: "pthread_create_from_mach_thread failed or faulted")
        }
    }

    private static func finishHandledException(_ header: UnsafeMutablePointer<mach_msg_header_t>) {
        let replySize = mach_msg_size_t(MemoryLayout<__Reply__exception_raise_t>.size)
        var reply = __Reply__exception_raise_t()
        reply.Head.msgh_bits = mach_msg_bits_t(MACH_MSG_TYPE_MOVE_SEND_ONCE)
        reply.Head.msgh_size = replySize
        reply.Head.msgh_remote_port = header.pointee.msgh_remote_port
        reply.Head.msgh_local_port = mach_port_t(MACH_PORT_NULL)
        reply.Head.msgh_id = header.pointee.msgh_id + 100
        reply.NDR = NDR_record
        reply.RetCode = KERN_SUCCESS
        if reply.Head.msgh_remote_port != mach_port_t(MACH_PORT_NULL) {
            header.pointee.msgh_remote_port = mach_port_t(MACH_PORT_NULL)
            _ = withUnsafeMutablePointer(to: &reply) {
                $0.withMemoryRebound(to: mach_msg_header_t.self, capacity: 1) {
                    mach_msg($0, MACH_SEND_MSG, replySize, 0,
                             mach_port_t(MACH_PORT_NULL), MACH_MSG_TIMEOUT_NONE, mach_port_t(MACH_PORT_NULL))
                }
            }
        }
        mach_msg_destroy(header)
    }

    private static func createExceptionPort() throws -> mach_port_t {
        var excPort = mach_port_t(MACH_PORT_NULL)
        guard mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &excPort) == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "Cannot allocate Mach exception port")
        }
        guard mach_port_insert_right(mach_task_self_, excPort, excPort,
                                     mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS else {
            _ = mach_port_mod_refs(mach_task_self_, excPort, MACH_PORT_RIGHT_RECEIVE, -1)
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "Cannot prepare Mach exception port")
        }
        return excPort
    }

    private static func waitForSleepingHelperThread(in task: mach_port_t, excluding beforeIDs: Set<UInt64>,
                                                    sleepAddress: UInt64,
                                                    until end: ContinuousClock.Instant) throws -> thread_act_t {
        let localDeadline = min(end, ContinuousClock.now.advanced(by: .seconds(2)))
        while ContinuousClock.now < localDeadline {
            let candidates = try listNewThreads(in: task, excluding: beforeIDs)
            var fallback: thread_act_t?
            for th in candidates {
                guard let basic = readThreadBasicInfo(th) else {
                    mach_port_deallocate(mach_task_self_, th)
                    continue
                }
                if basic.run_state == TH_STATE_WAITING {
                    if candidates.count == 1 || threadHasLRInRange(th, start: sleepAddress, length: 0x400) {
                        for other in candidates where other != th { mach_port_deallocate(mach_task_self_, other) }
                        if let fallback { mach_port_deallocate(mach_task_self_, fallback) }
                        return th
                    }
                    if fallback == nil {
                        fallback = th
                        continue
                    }
                }
                mach_port_deallocate(mach_task_self_, th)
            }
            if let fallback { return fallback }
            usleep(200)
        }
        throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "Helper pthread did not enter sleep state")
    }

    private static func waitForThreadExitOrException(_ thread: thread_act_t, excPort: mach_port_t,
                                                     until end: ContinuousClock.Instant, context: String) throws {
        let msgBuffer = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 16)
        defer { msgBuffer.deallocate() }
        while ContinuousClock.now < end {
            let header = msgBuffer.assumingMemoryBound(to: mach_msg_header_t.self)
            header.pointee = mach_msg_header_t()
            let kr = mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, 512, excPort, 1,
                              mach_port_name_t(MACH_PORT_NULL))
            if kr == KERN_SUCCESS {
                _ = thread_suspend(thread)
                _ = thread_terminate(thread)
                finishHandledException(header)
                throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "\(context) raised Mach exception")
            }
            if !isThreadAlive(thread) {
                return
            }
        }
        _ = thread_terminate(thread)
        throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "\(context) timed out")
    }

    // MARK: - Mach thread & dyld inspection

    private static func readThreadIDs(in task: mach_port_t) throws -> Set<UInt64> {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(task, &list, &count) == KERN_SUCCESS, let list else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "task_threads failed")
        }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)),
                          vm_size_t(Int(count) * MemoryLayout<thread_act_t>.size))
        }
        var ids = Set<UInt64>()
        for index in 0..<Int(count) {
            let th = list[index]
            if let id = readThreadID(th) { ids.insert(id) }
            mach_port_deallocate(mach_task_self_, th)
        }
        return ids
    }

    private static func listNewThreads(in task: mach_port_t, excluding beforeIDs: Set<UInt64>) throws -> [thread_act_t] {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(task, &list, &count) == KERN_SUCCESS, let list else {
            throw Refusal(code: "outcome_unknown", tainted: true, diagnostic: "task_threads failed")
        }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)),
                          vm_size_t(Int(count) * MemoryLayout<thread_act_t>.size))
        }
        var result: [thread_act_t] = []
        for index in 0..<Int(count) {
            let th = list[index]
            if let id = readThreadID(th), !beforeIDs.contains(id) {
                result.append(th)
            } else {
                mach_port_deallocate(mach_task_self_, th)
            }
        }
        return result
    }

    private static func findNewThread(in task: mach_port_t, excluding beforeIDs: Set<UInt64>) -> thread_act_t? {
        guard let list = try? listNewThreads(in: task, excluding: beforeIDs) else { return nil }
        guard let first = list.first else { return nil }
        for th in list.dropFirst() { mach_port_deallocate(mach_task_self_, th) }
        return first
    }

    private static func readThreadID(_ thread: thread_act_t) -> UInt64? {
        var info = thread_identifier_info_data_t()
        var count = threadIdentifierInfoCount
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(threadIdentifierInfoCount)) {
                thread_info(thread, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.thread_id : nil
    }

    private static func readThreadBasicInfo(_ thread: thread_act_t) -> thread_basic_info_data_t? {
        var info = thread_basic_info_data_t()
        var count = threadBasicInfoCount
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(threadBasicInfoCount)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info : nil
    }

    private static func isThreadAlive(_ thread: thread_act_t) -> Bool {
        readThreadBasicInfo(thread) != nil
    }

    private static func threadHasLRInRange(_ thread: thread_act_t, start: UInt64, length: UInt64) -> Bool {
        guard thread_suspend(thread) == KERN_SUCCESS else { return false }
        defer { _ = thread_resume(thread) }
        var state = arm_thread_state64_t()
        var count = arm64ThreadStateCount
        let kr = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(arm64ThreadStateCount)) {
                thread_get_state(thread, ARM_THREAD_STATE64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return false }
        let lr = state.__lr
        return lr >= start && lr < start + length
    }

    private static func readLoadedImages(in task: mach_port_t, until end: ContinuousClock.Instant) throws -> [LoadedImage] {
        var dyldInfo = task_dyld_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_dyld_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &dyldInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task, task_flavor_t(TASK_DYLD_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS, dyldInfo.all_image_info_format == TASK_DYLD_ALL_IMAGE_INFO_64,
              dyldInfo.all_image_info_addr != 0 else {
            throw Refusal(code: "incompatible", tainted: false, diagnostic: "Cannot read target dyld image list")
        }

        let waitEnd = min(end, ContinuousClock.now.advanced(by: .milliseconds(500)))
        var infoCount: UInt32 = 0
        var infoArrayAddr: UInt64 = 0
        while true {
            let header = try readMemory(in: task, address: dyldInfo.all_image_info_addr, count: 16)
            infoCount = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            infoArrayAddr = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
            if infoArrayAddr != 0 || ContinuousClock.now >= waitEnd { break }
            usleep(1000)
        }
        guard infoArrayAddr != 0, infoCount > 0, infoCount < 16384 else {
            throw Refusal(code: "incompatible", tainted: false, diagnostic: "Target dyld image array unavailable")
        }

        let entries = try readMemory(in: task, address: infoArrayAddr, count: Int(infoCount) * 24)
        var images: [LoadedImage] = []
        images.reserveCapacity(Int(infoCount))
        for index in 0..<Int(infoCount) {
            let base = entries.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 24, as: UInt64.self) }
            let pathPtr = entries.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index * 24 + 8, as: UInt64.self) }
            guard base != 0, pathPtr != 0 else { continue }
            if let path = readCString(in: task, address: pathPtr) {
                images.append(LoadedImage(address: base, path: path))
            }
        }
        return images
    }

    private static func resolveRemoteFunctions(in images: [LoadedImage]) throws -> RemoteFunctions {
        func resolve(_ symbol: String) throws -> UInt64 {
            guard let ptr = dlsym(UnsafeMutableRawPointer(bitPattern: -2), symbol) else {
                throw Refusal(code: "incompatible", tainted: false, diagnostic: "Missing local symbol \(symbol)")
            }
            var info = Dl_info()
            guard dladdr(ptr, &info) != 0, let dylibBase = info.dli_fbase, let dylibPathPtr = info.dli_fname else {
                throw Refusal(code: "incompatible", tainted: false, diagnostic: "dladdr failed for \(symbol)")
            }
            let dylibPath = String(cString: dylibPathPtr)
            let offset = UInt64(UInt(bitPattern: ptr)) - UInt64(UInt(bitPattern: dylibBase))
            let match = images.first(where: { $0.path == dylibPath })
                ?? images.first(where: { URL(fileURLWithPath: $0.path).lastPathComponent == URL(fileURLWithPath: dylibPath).lastPathComponent })
            guard let targetImage = match else {
                throw Refusal(code: "incompatible", tainted: false,
                              diagnostic: "Target lacks system image \(dylibPath) for \(symbol)")
            }
            return targetImage.address + offset
        }
        return RemoteFunctions(
            pthreadCreate: try resolve("pthread_create_from_mach_thread"),
            dlopen: try resolve("dlopen"),
            pthreadExit: try resolve("pthread_exit"),
            sleep: try resolve("sleep")
        )
    }

    // MARK: - Mach-O & memory helpers

    private static func allocateMemory(in task: mach_port_t, size: UInt64) throws -> mach_vm_address_t {
        var address: mach_vm_address_t = 0
        let kr = mach_vm_allocate(task, &address, size, VM_FLAGS_ANYWHERE)
        guard kr == KERN_SUCCESS, address != 0 else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "mach_vm_allocate failed (\(kr))")
        }
        return address
    }

    private static func writeMemory(in task: mach_port_t, address: UInt64, data: Data) throws {
        let kr = data.withUnsafeBytes { bytes in
            mach_vm_write(task, address, vm_offset_t(UInt(bitPattern: bytes.baseAddress!)),
                          mach_msg_type_number_t(data.count))
        }
        guard kr == KERN_SUCCESS else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "mach_vm_write failed (\(kr))")
        }
    }

    private static func readMemory(in task: mach_port_t, address: UInt64, count: Int) throws -> Data {
        var data = Data(count: count)
        var readSize: mach_vm_size_t = 0
        let kr = data.withUnsafeMutableBytes { bytes in
            mach_vm_read_overwrite(task, address, mach_vm_size_t(count),
                                   mach_vm_address_t(UInt(bitPattern: bytes.baseAddress!)), &readSize)
        }
        guard kr == KERN_SUCCESS, Int(readSize) == count else {
            throw Refusal(code: "debugger_lost", tainted: false, diagnostic: "mach_vm_read_overwrite failed (\(kr))")
        }
        return data
    }

    private static func readUInt32(in task: mach_port_t, address: UInt64) throws -> UInt32 {
        let data = try readMemory(in: task, address: address, count: 4)
        return data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }

    private static func readInt32(in task: mach_port_t, address: UInt64) throws -> Int32 {
        let data = try readMemory(in: task, address: address, count: 4)
        return data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    }

    private static func readCString(in task: mach_port_t, address: UInt64, maxBytes: Int = 4096) -> String? {
        var result: [UInt8] = []
        var offset = 0
        while offset < maxBytes {
            let chunkSize = min(256, maxBytes - offset)
            guard let chunk = try? readMemory(in: task, address: address + UInt64(offset), count: chunkSize) else {
                // Fallback byte-wise near page boundary if 256-byte read spans unmapped page
                for idx in 0..<chunkSize {
                    guard let byte = try? readMemory(in: task, address: address + UInt64(offset + idx), count: 1) else {
                        return nil
                    }
                    if byte[0] == 0 { return String(decoding: result, as: UTF8.self) }
                    result.append(byte[0])
                }
                return nil
            }
            if let nul = chunk.firstIndex(of: 0) {
                result.append(contentsOf: chunk[..<nul])
                return String(decoding: result, as: UTF8.self)
            }
            result.append(contentsOf: chunk)
            offset += chunkSize
        }
        return nil
    }

    private static func readMemoryMachOUUID(in task: mach_port_t, base: UInt64, expectedCPUType: cpu_type_t,
                                            expectedFileType: UInt32) throws -> UUID? {
        let header = try readMemory(in: task, address: base, count: 32)
        let magic = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        let cputype = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: cpu_type_t.self) }
        let filetype = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }
        let ncmds = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) }
        let sizeofcmds = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self) }
        guard magic == MH_MAGIC_64, cputype == expectedCPUType, filetype == expectedFileType,
              sizeofcmds <= 65536, ncmds <= sizeofcmds / 8 else { return nil }

        let commands = try readMemory(in: task, address: base + 32, count: Int(sizeofcmds))
        return commands.withUnsafeBytes { raw in
            var offset = 0
            for _ in 0..<ncmds {
                guard offset + 8 <= raw.count else { break }
                let cmd = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                let cmdsize = Int(raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self))
                guard cmdsize >= 8, offset + cmdsize <= raw.count else { break }
                if cmd == UInt32(LC_UUID), cmdsize == 24 {
                    let bytes = raw.loadUnaligned(fromByteOffset: offset + 8, as: uuid_t.self)
                    return UUID(uuid: bytes)
                }
                offset += cmdsize
            }
            return nil
        }
    }

    private static func readPackagedArm64DylibUUID(_ path: String) -> UUID? {
        var raw = UUID().uuid
        let ok = withUnsafeMutableBytes(of: &raw) { ptr in
            mgtRdvReadFileUuid(path, UInt32(CPU_TYPE_ARM64), UInt32(MH_DYLIB),
                               ptr.bindMemory(to: UInt8.self).baseAddress)
        }
        return ok != 0 ? UUID(uuid: raw) : nil
    }

    private static func readExportedSymbolRVA(inArm64MachO url: URL, symbol: String) throws -> UInt64? {
        let data = try Data(contentsOf: url)
        let (sliceOffset, sliceSize) = try findArm64Slice(in: data)
        guard sliceOffset + 32 <= data.count, sliceSize >= 32 else { return nil }

        return data.withUnsafeBytes { raw in
            let slice = UnsafeRawBufferPointer(rebasing: raw[sliceOffset..<(sliceOffset + sliceSize)])
            let magic = slice.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            let cputype = slice.loadUnaligned(fromByteOffset: 4, as: cpu_type_t.self)
            let filetype = slice.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
            let ncmds = slice.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
            let sizeofcmds = slice.loadUnaligned(fromByteOffset: 20, as: UInt32.self)
            guard magic == MH_MAGIC_64, cputype == CPU_TYPE_ARM64, filetype == UInt32(MH_DYLIB),
                  32 + Int(sizeofcmds) <= slice.count else { return nil }

            var textVmAddr: UInt64 = 0
            var symtab: (symoff: Int, nsyms: Int, stroff: Int, strsize: Int)?
            var exportTrie: (off: Int, size: Int)?

            var cursor = 32
            for _ in 0..<ncmds {
                guard cursor + 8 <= 32 + Int(sizeofcmds) else { break }
                let cmd = slice.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                let cmdsize = Int(slice.loadUnaligned(fromByteOffset: cursor + 4, as: UInt32.self))
                guard cmdsize >= 8, cursor + cmdsize <= slice.count else { break }
                if cmd == UInt32(LC_SEGMENT_64), cmdsize >= MemoryLayout<segment_command_64>.size {
                    let seg = slice.loadUnaligned(fromByteOffset: cursor, as: segment_command_64.self)
                    let name = withUnsafeBytes(of: seg.segname) { ptr -> String in
                        let bytes = ptr.prefix(while: { $0 != 0 })
                        return String(decoding: bytes, as: UTF8.self)
                    }
                    if name == "__TEXT" { textVmAddr = seg.vmaddr }
                } else if cmd == UInt32(LC_SYMTAB), cmdsize >= MemoryLayout<symtab_command>.size {
                    let sc = slice.loadUnaligned(fromByteOffset: cursor, as: symtab_command.self)
                    symtab = (Int(sc.symoff), Int(sc.nsyms), Int(sc.stroff), Int(sc.strsize))
                } else if cmd == UInt32(LC_DYLD_EXPORTS_TRIE), cmdsize >= MemoryLayout<linkedit_data_command>.size {
                    let lc = slice.loadUnaligned(fromByteOffset: cursor, as: linkedit_data_command.self)
                    exportTrie = (Int(lc.dataoff), Int(lc.datasize))
                } else if (cmd == UInt32(LC_DYLD_INFO) || cmd == UInt32(LC_DYLD_INFO_ONLY)),
                          cmdsize >= MemoryLayout<dyld_info_command>.size, exportTrie == nil {
                    let dc = slice.loadUnaligned(fromByteOffset: cursor, as: dyld_info_command.self)
                    if dc.export_size > 0 { exportTrie = (Int(dc.export_off), Int(dc.export_size)) }
                }
                cursor += cmdsize
            }

            if let symtab, symtab.symoff + symtab.nsyms * 16 <= slice.count,
               symtab.stroff + symtab.strsize <= slice.count {
                let targetBytes = Array(symbol.utf8)
                for idx in 0..<symtab.nsyms {
                    let nl = slice.loadUnaligned(fromByteOffset: symtab.symoff + idx * 16, as: nlist_64.self)
                    guard (nl.n_type & UInt8(N_TYPE)) == UInt8(N_SECT) else { continue }
                    let strStart = symtab.stroff + Int(nl.n_un.n_strx)
                    guard strStart >= symtab.stroff, strStart < symtab.stroff + symtab.strsize else { continue }
                    let maxEnd = symtab.stroff + symtab.strsize
                    if strStart + targetBytes.count < maxEnd {
                        let candidate = slice[strStart..<(strStart + targetBytes.count)]
                        if candidate.elementsEqual(targetBytes), slice[strStart + targetBytes.count] == 0 {
                            return nl.n_value &- textVmAddr
                        }
                    }
                }
            }

            if let exportTrie, exportTrie.off + exportTrie.size <= slice.count {
                let trie = UnsafeRawBufferPointer(rebasing: slice[exportTrie.off..<(exportTrie.off + exportTrie.size)])
                if let rva = lookupInExportTrie(trie, symbol: Array(symbol.utf8)) {
                    return rva
                }
            }
            return nil
        }
    }

    private static func findArm64Slice(in data: Data) throws -> (offset: Int, size: Int) {
        guard data.count >= 8 else {
            throw Refusal(code: "incompatible", tainted: false, diagnostic: "Truncated Mach-O file")
        }
        return try data.withUnsafeBytes { raw in
            let leMagic = raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            if leMagic == MH_MAGIC_64 { return (0, data.count) }
            let beMagic = UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            let nfat = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            if beMagic == FAT_MAGIC, nfat > 0, nfat <= 16, 8 + nfat * 20 <= data.count {
                for idx in 0..<nfat {
                    let base = 8 + idx * 20
                    let cpu = cpu_type_t(bitPattern: UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: base, as: UInt32.self)))
                    if cpu == CPU_TYPE_ARM64 {
                        let off = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: base + 8, as: UInt32.self)))
                        let size = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: base + 12, as: UInt32.self)))
                        if off + size <= data.count { return (off, size) }
                    }
                }
            } else if beMagic == FAT_MAGIC_64, nfat > 0, nfat <= 16, 8 + nfat * 32 <= data.count {
                for idx in 0..<nfat {
                    let base = 8 + idx * 32
                    let cpu = cpu_type_t(bitPattern: UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: base, as: UInt32.self)))
                    if cpu == CPU_TYPE_ARM64 {
                        let off = Int(UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: base + 8, as: UInt64.self)))
                        let size = Int(UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: base + 16, as: UInt64.self)))
                        if off + size <= data.count { return (off, size) }
                    }
                }
            }
            throw Refusal(code: "incompatible", tainted: false, diagnostic: "No arm64 slice in Mach-O file")
        }
    }

    private static func lookupInExportTrie(_ trie: UnsafeRawBufferPointer, symbol: [UInt8]) -> UInt64? {
        func readULEB128(_ index: inout Int) -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while index < trie.count {
                let byte = trie[index]
                index += 1
                result |= UInt64(byte & 0x7F) << shift
                if (byte & 0x80) == 0 { return result }
                shift += 7
                if shift >= 64 { return nil }
            }
            return nil
        }

        var nodeOffset = 0
        var matched = 0
        for _ in 0..<256 {
            var cursor = nodeOffset
            guard let terminalSize = readULEB128(&cursor) else { return nil }
            if matched == symbol.count {
                guard terminalSize > 0 else { return nil }
                guard let flags = readULEB128(&cursor), (flags & 0x3) == 0, (flags & 0x8) == 0 else { return nil }
                return readULEB128(&cursor)
            }
            cursor += Int(terminalSize)
            guard cursor < trie.count else { return nil }
            let childCount = Int(trie[cursor])
            cursor += 1
            var foundNext: Int?
            for _ in 0..<childCount {
                let edgeStart = cursor
                while cursor < trie.count && trie[cursor] != 0 { cursor += 1 }
                guard cursor < trie.count else { return nil }
                let edgeLen = cursor - edgeStart
                cursor += 1
                guard let childOffset = readULEB128(&cursor) else { return nil }
                if edgeLen > 0, matched + edgeLen <= symbol.count,
                   trie[edgeStart..<(edgeStart + edgeLen)].elementsEqual(symbol[matched..<(matched + edgeLen)]) {
                    matched += edgeLen
                    foundNext = Int(childOffset)
                    break
                }
            }
            guard let next = foundNext else { return nil }
            nodeOffset = next
        }
        return nil
    }

    private static func parseHex(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = Data(capacity: chars.count / 2)
        var idx = 0
        while idx < chars.count {
            let pair = String(decoding: chars[idx..<(idx + 2)], as: UTF8.self)
            guard let byte = UInt8(pair, radix: 16) else { return nil }
            bytes.append(byte)
            idx += 2
        }
        return bytes
    }
}
