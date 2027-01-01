import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Test-only launcher. The supplied worker keeps its Foundation-created group.
private let registrationSeconds = 2.0
private let fm = FileManager.default

private struct RegistrationFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func systemFailure(_ operation: String, _ code: Int32 = errno) -> RegistrationFailure {
    RegistrationFailure("\(operation): \(String(cString: strerror(code)))")
}

private func deadline() -> Double { ProcessInfo.processInfo.systemUptime + registrationSeconds }
private func pending(_ end: Double) -> Bool { ProcessInfo.processInfo.systemUptime < end }
private func pauseRegistration() { Thread.sleep(forTimeInterval: 0.01) }
private func suffix(_ request: URL, _ extensionName: String) -> URL {
    request.deletingPathExtension().appendingPathExtension(extensionName)
}
private func exists(_ path: URL) -> Bool { fm.fileExists(atPath: path.path) }
private func isFile(_ path: URL) -> Bool {
    (try? path.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
}
private func touch(_ path: URL, exclusive: Bool = false) throws {
    let flags = O_WRONLY | O_CREAT | O_CLOEXEC | (exclusive ? O_EXCL : 0)
    let fd = open(path.path, flags, mode_t(0o666))
    guard fd >= 0 else { throw systemFailure("create \(path.lastPathComponent)") }
    _ = close(fd)
}
private func lock(_ fd: Int32, _ operation: Int32) throws {
    while flock(fd, operation) != 0 {
        if errno != EINTR { throw systemFailure("worker group registration lock") }
    }
}

private func pinGroup(_ request: URL) throws {
    signal(SIGTERM, SIG_IGN)
    let fd = open(suffix(request, "lock").path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o666))
    guard fd >= 0 else { throw systemFailure("create worker group registration lock") }
    let gate = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? gate.close() }
    try lock(fd, LOCK_EX)
    try gate.write(contentsOf: Data("open".utf8))
    try Data(String(getpid()).utf8).write(to: suffix(request, "pinned"))
    try lock(fd, LOCK_UN)
    let end = deadline()
    let owner = request.deletingLastPathComponent().appendingPathComponent("open")
    while exists(owner) && pending(end) {
        if ["run", "failed", "cancel"].contains(where: { exists(suffix(request, $0)) }) { break }
        pauseRegistration()
    }
    // Keep this inode open until exit, serialized with the anchor's join.
    try lock(fd, LOCK_EX)
    try gate.seek(toOffset: 0)
    try gate.write(contentsOf: Data("closed".utf8))
    try gate.truncate(atOffset: 6)
    let closed = suffix(request, "closed")
    do { try touch(closed) }
    catch { if exists(closed.deletingLastPathComponent()) { throw error } }
}

private func anchorGroup(_ group: pid_t, _ request: URL) throws {
    signal(SIGTERM, SIG_IGN)
    do {
        let lockPath = suffix(request, "lock")
        let fd = open(lockPath.path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw systemFailure("open worker group registration lock") }
        let gate = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            defer { try? gate.close() }
            try lock(fd, LOCK_EX)
            var retained = stat(), current = stat()
            guard fstat(fd, &retained) == 0, stat(lockPath.path, &current) == 0,
                  retained.st_dev == current.st_dev, retained.st_ino == current.st_ino else {
                throw RegistrationFailure("worker group registration lock was replaced")
            }
            let owner = request.deletingLastPathComponent().appendingPathComponent("open")
            guard try gate.read(upToCount: 5) == Data("open".utf8),
                  isFile(owner), isFile(suffix(request, "pinned")),
                  try String(contentsOf: request, encoding: .ascii) == String(group) else {
                throw RegistrationFailure("worker group registration already closed")
            }
            guard setpgid(0, group) == 0 else { throw systemFailure("join worker process group") }
            try touch(suffix(request, "anchored"), exclusive: true)
        }
        var byte: UInt8 = 0
        while read(STDIN_FILENO, &byte, 1) == -1 {
            if errno != EINTR { throw systemFailure("wait for worker group owner") }
        }
    } catch {
        try? Data(String(describing: error).utf8).write(to: suffix(request, "failed"))
        throw error
    }
}

private func withArguments<T>(_ arguments: [String], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) throws -> T) throws -> T {
    var pointers: [UnsafeMutablePointer<CChar>?] = []
    defer { pointers.forEach { free($0) } }
    for value in arguments {
        guard let pointer = strdup(value) else { throw systemFailure("prepare worker arguments") }
        pointers.append(pointer)
    }
    pointers.append(nil)
    return try pointers.withUnsafeMutableBufferPointer { try body($0.baseAddress!) }
}

private func spawnPin(_ launcher: String, _ request: URL) throws -> pid_t {
    #if canImport(Darwin)
    var actions: posix_spawn_file_actions_t? = nil
    #else
    var actions = posix_spawn_file_actions_t()
    #endif
    func check(_ result: Int32) throws {
        if result != 0 { throw systemFailure("spawn worker group pin", result) }
    }
    try check(posix_spawn_file_actions_init(&actions))
    defer { posix_spawn_file_actions_destroy(&actions) }
    for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
        try check(posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null",
                                                   descriptor == STDIN_FILENO ? O_RDONLY : O_WRONLY, 0))
    }
    // Match Popen(close_fds=True) for the pin only. The actual Worker still
    // inherits its original descriptors when the launcher later execs it.
    #if canImport(Darwin)
    var attributes: posix_spawnattr_t? = nil
    try check(posix_spawnattr_init(&attributes))
    defer { posix_spawnattr_destroy(&attributes) }
    try check(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)))
    #else
    try check(posix_spawn_file_actions_addclosefrom_np(&actions, STDERR_FILENO + 1))
    #endif
    // Do not set POSIX_SPAWN_SETPGROUP; the pin must stay in the original group.
    var pid: pid_t = 0
    let environment = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
    try withArguments([launcher, "--pin", request.path]) { arguments in
        try withArguments(environment) { envp in
            #if canImport(Darwin)
            try check(posix_spawn(&pid, launcher, &actions, &attributes, arguments, envp))
            #else
            try check(posix_spawn(&pid, launcher, &actions, nil, arguments, envp))
            #endif
        }
    }
    return pid
}

private func waitForPin(_ pid: pid_t) throws {
    let end = deadline()
    var status: Int32 = 0
    repeat {
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid {
            guard status == 0 else { throw RegistrationFailure("worker group pin failed") }
            return
        }
        if result < 0 && errno != EINTR { throw systemFailure("wait for worker group pin") }
        pauseRegistration()
    } while pending(end)
    // A pending anchor may still hold the inode's join lock. Do not kill its pin.
    throw RegistrationFailure("worker group handoff did not finish")
}

private func waitForRegistration(_ request: URL, owner: URL, marker name: String, end: Double,
                                 fileExists: (URL) -> Bool = exists) throws {
    let marker = suffix(request, name)
    while true {
        // The pin may publish .closed immediately after the owner publishes
        // .run. Read the terminal condition before the awaited marker, so an
        // acknowledged handoff that closes between reads cannot be refused.
        let pinClosed = fileExists(suffix(request, "closed"))
        let waiting = !pinClosed && pending(end)
        if fileExists(marker), name == "run" || !pinClosed { break }
        let failed = suffix(request, "failed")
        if fileExists(failed) { throw RegistrationFailure(try String(contentsOf: failed, encoding: .utf8)) }
        guard fileExists(owner), waiting else {
            throw RegistrationFailure("fixture owner closed before worker launch")
        }
        pauseRegistration()
    }
    guard fileExists(owner) else { throw RegistrationFailure("fixture owner closed before worker launch") }
}

// Drive the exact launch predicate with a deterministic marker publication
// between reads, without relying on a scheduler race or a longer timeout.
private func verifyRegistrationOrdering() throws {
    let owner = URL(fileURLWithPath: "/test/open")
    let request = URL(fileURLWithPath: "/test/group.request")
    let run = suffix(request, "run"), closed = suffix(request, "closed")
    var acknowledged = false
    try waitForRegistration(request, owner: owner, marker: "run", end: deadline(), fileExists: { path in
        if path == run {
            defer { acknowledged = true } // registrar publishes .run, then pin closes
            return acknowledged
        }
        return path == owner || (path == closed && acknowledged)
    })

    let unadmitted: [(String, Set<URL>, Double)] = [
        ("run", [owner, closed], deadline()),
        ("run", [run, closed], deadline()),
        ("pinned", [owner, suffix(request, "pinned"), closed], deadline()),
        ("run", [owner], 0),
    ]
    for (marker, existing, end) in unadmitted {
        do {
            try waitForRegistration(request, owner: owner, marker: marker, end: end, fileExists: existing.contains)
        } catch let error as RegistrationFailure {
            guard error.description == "fixture owner closed before worker launch" else { throw error }
            continue
        }
        throw RegistrationFailure("registration accepted a genuinely closed owner or unacknowledged pin")
    }
}

private func launch(_ launcher: String, directory: URL, executable: String, arguments: [String]) throws {
    let group = getpgrp()
    guard group == getpid() else { throw RegistrationFailure("fixture worker requires its native private group") }
    let owner = directory.appendingPathComponent("open")
    let request = directory.appendingPathComponent(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + ".request")
    let pin = try spawnPin(launcher, request)
    var failure: Error?
    do {
        let end = deadline()
        for name in ["pinned", "run"] {
            try waitForRegistration(request, owner: owner, marker: name, end: end)
            if name == "pinned" {
                let pending = suffix(request, "pending")
                try Data(String(group).utf8).write(to: pending)
                guard rename(pending.path, request.path) == 0 else { throw systemFailure("publish worker group request") }
            }
        }
    } catch {
        failure = error
        try? touch(suffix(request, "cancel"))
    }
    do { try waitForPin(pin) }
    catch { if failure == nil { failure = error } }
    if let failure { throw failure }
    // The previous Python bootstrap ignored these at startup; exec preserves
    // ignored dispositions. Do not change the Worker's other signal state.
    signal(SIGPIPE, SIG_IGN)
    signal(SIGXFSZ, SIG_IGN)
    try withArguments([executable] + arguments) {
        _ = execv(executable, $0)
        throw systemFailure("execute fixture worker")
    }
}

let args = CommandLine.arguments
do {
    if args.count == 2 && args[1] == "--verify-registration-ordering" {
        try verifyRegistrationOrdering()
    } else if args.count == 3 && args[1] == "--pin" {
        try pinGroup(URL(fileURLWithPath: args[2]))
    } else if args.count == 4 && args[1] == "--anchor", let group = pid_t(args[2]), group > 0 {
        try anchorGroup(group, URL(fileURLWithPath: args[3]))
    } else if args.count >= 3 && !args[1].hasPrefix("--") {
        try launch(args[0], directory: URL(fileURLWithPath: args[1]), executable: args[2], arguments: Array(args.dropFirst(3)))
    } else {
        throw RegistrationFailure("invalid launcher arguments")
    }
} catch {
    FileHandle.standardError.write(Data("fixture worker ownership unavailable: \(error)\n".utf8))
    exit(1)
}
