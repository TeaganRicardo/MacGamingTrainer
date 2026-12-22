import Foundation
#if os(Linux)
import Glibc
import CFixtureDigest
#else
import Darwin
import CryptoKit
#endif

private let files = FileManager.default
private let inherited = ProcessInfo.processInfo.environment
private let scratchKey = "MGT_SWIFTPM_WORKER_SCRATCH_DIR"
private let cliUsage = "FixtureWorkerCLI build SWIFT ROOT WORKER|--declared ID OUTPUT debug|release [SCRATCH] | stage ROOT SELECTION RESOURCES [PLAN]"

private func canonical(_ path: String) -> URL {
    URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
}

private func swiftPMPath(_ url: URL) -> String {
    // Keep the physical path used by the previous driver. On macOS Foundation
    // may shorten /private/var to /var, while compiler dependency paths retain
    // /private/var. Mixing the spellings invalidates incremental SwiftPM products.
    var ancestor = url
    var suffix: [String] = []
    while true {
        if let physical = realpath(ancestor.path, nil) {
            defer { free(physical) }
            let path = String(cString: physical)
            if suffix.isEmpty { return path }
            return (path as NSString).appendingPathComponent(suffix.reversed().joined(separator: "/"))
        }
        let parent = ancestor.deletingLastPathComponent()
        if parent.path == ancestor.path { return url.path }
        suffix.append(ancestor.lastPathComponent)
        ancestor = parent
    }
}

private func posix(_ code: Int32, context: String) throws {
    if code != 0 { throw BuildToolError("\(context): \(String(cString: strerror(code)))") }
}

private struct ChildFailure: Error { let status: Int32 }

@discardableResult
private func run(_ executable: String, _ arguments: [String], directory: URL, env: [String: String],
                 capture: Bool = false) throws -> String {
    // Building is covered by the same CI process group as its Python or shell
    // caller. Swift Foundation Process can create a separate process group.
    #if os(Linux)
    var actions = posix_spawn_file_actions_t()
    #else
    var actions: posix_spawn_file_actions_t? = nil
    #endif
    try posix(posix_spawn_file_actions_init(&actions), context: "spawn file actions")
    defer { posix_spawn_file_actions_destroy(&actions) }
    var fds: [Int32] = [-1, -1]
    if capture, pipe(&fds) != 0 { try posix(errno, context: "pipe") }
    defer { for fd in fds where fd >= 0 { close(fd) } }
    if capture {
        try posix(posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO), context: "capture stdout")
        for fd in fds { try posix(posix_spawn_file_actions_addclose(&actions, fd), context: "close child pipe") }
    }
    var argv = ([executable] + arguments).map { strdup($0) }
    var envp = env.map { strdup("\($0.key)=\($0.value)") }
    defer { for value in argv + envp { free(value) } }
    guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else {
        throw BuildToolError("Cannot allocate SwiftPM Worker process arguments")
    }
    argv.append(nil); envp.append(nil)
    let previous = open(".", O_RDONLY | O_CLOEXEC)
    guard previous >= 0 else { throw BuildToolError("Cannot save Worker caller directory") }
    defer { close(previous) }
    if chdir(directory.path) != 0 { try posix(errno, context: "chdir \(directory.path)") }
    var pid: pid_t = 0
    let started = posix_spawn(&pid, executable, &actions, nil, &argv, &envp)
    _ = fchdir(previous)
    try posix(started, context: executable)
    let bytes: Data
    if capture {
        close(fds[1]); fds[1] = -1
        bytes = FileHandle(fileDescriptor: fds[0], closeOnDealloc: false).readDataToEndOfFile()
    } else { bytes = Data() }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 {
        if errno != EINTR { try posix(errno, context: "wait for SwiftPM Worker") }
    }
    let signal = status & 0x7f
    let result = signal == 0 ? (status >> 8) & 0xff : 128 + signal
    if result != 0 { throw ChildFailure(status: result) }
    return String(decoding: bytes, as: UTF8.self)
}

private func sha(_ bytes: Data) throws -> Data {
    #if os(Linux)
    var digest = [UInt8](repeating: 0, count: 32)
    var length: UInt32 = 0
    let result = bytes.withUnsafeBytes { EVP_Digest($0.baseAddress, $0.count, &digest, &length, EVP_sha256(), nil) }
    guard result == 1, length == 32 else { throw BuildToolError("Cannot hash Worker build inputs") }
    return Data(digest)
    #else
    return Data(SHA256.hash(data: bytes))
    #endif
}

private func fingerprint(root: URL, _ paths: [URL]) throws -> String {
    var data = Data()
    for path in paths where (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
        data.append(contentsOf: path.path.dropFirst(root.path.count + 1).utf8)
        data.append(0)
        data.append(try sha(Data(contentsOf: path)))
    }
    return try sha(data).map { String(format: "%02x", $0) }.joined()
}

private func flags(root: URL, worker: URL) throws -> [String] {
    #if os(macOS)
    let native = "Native/CommandMailbox"
    #else
    let native = "Native/LinuxWorker"
    #endif
    let headers = try BuildIO.sourceFiles(root: root, directory: root.appendingPathComponent(native))
        .filter { ["h", "modulemap"].contains($0.pathExtension) }
    let declarations = [root.appendingPathComponent("app.json"), root.appendingPathComponent("Info.plist"),
                        worker.deletingLastPathComponent().appendingPathComponent("module.json"),
                        worker.deletingLastPathComponent().appendingPathComponent("commands.json")]
    return ["-DMGT_SWIFT_WORKER_NATIVE_INPUTS_" + (try fingerprint(root: root, headers)),
            "-DMGT_SWIFT_WORKER_DECLARED_INPUTS_" + (try fingerprint(root: root, declarations))]
}

private func publish(_ binary: URL, output: URL) throws {
    var pattern = output.deletingLastPathComponent().appendingPathComponent("mgt-worker-XXXXXX").path.utf8CString
    let temporary = try pattern.withUnsafeMutableBufferPointer { storage -> URL in
        guard let path = mkdtemp(storage.baseAddress!) else {
            throw BuildToolError("Cannot stage Worker under \(output.deletingLastPathComponent().path)")
        }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }
    defer { try? files.removeItem(at: temporary) }
    let staged = temporary.appendingPathComponent(binary.lastPathComponent)
    try files.copyItem(at: binary, to: staged)
    if chmod(staged.path, mode_t(0o755)) != 0 { try posix(errno, context: "chmod \(staged.path)") }
    if rename(staged.path, output.path) != 0 { try posix(errno, context: "publish \(output.path)") }
}

private func build(_ parameters: [String]) throws {
    guard (6...7).contains(parameters.count), ["debug", "release"].contains(parameters[5]) else { throw BuildToolError(cliUsage) }
    let swift = URL(fileURLWithPath: parameters[0]).standardizedFileURL.path
    let root = canonical(parameters[1]), game = parameters[3]
    let output = URL(fileURLWithPath: parameters[4]).standardizedFileURL
    let manifest = root.appendingPathComponent("Package.swift")
    guard (try? manifest.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
        throw BuildToolError("Missing Worker package manifest: \(manifest.path)")
    }
    let source: String
    if parameters[2] == "--declared" {
        let module = try MGTBuildManifest.loadModule(root: root, id: game)
        try MGTBuildManifest.validateOutputIdentities(root: root, module: module)
        source = try MGTBuildManifest.string(module["moduleDirectory"], "moduleDirectory") + "/worker"
    } else { source = parameters[2] }
    let worker = canonical(source.hasPrefix("/") ? source : root.appendingPathComponent(source).path)
    guard worker.path.hasPrefix(root.path + "/") else { throw BuildToolError("Worker source directory escapes checkout") }
    let relative = String(worker.path.dropFirst(root.path.count + 1))
    let sources = try BuildIO.sourceFiles(root: root, directory: worker).filter { $0.pathExtension == "swift" }
        .map { String($0.path.dropFirst(worker.path.count + 1)) }
    var env = inherited
    env["MGT_SWIFTPM_MODULES"] = game
    env["MGT_SWIFTPM_SOURCES"] = String(decoding: try JSONEncoder().encode([relative: sources]), as: UTF8.self)
    env.removeValue(forKey: "MGT_SWIFTPM_MINIMUM_MACOS")
    let scratch: URL
    if parameters.count == 7 { scratch = canonical(parameters[6]) }
    else {
        let base = inherited[scratchKey].flatMap { $0.isEmpty ? nil : canonical($0) } ?? root.appendingPathComponent(".build/workers")
        scratch = base.appendingPathComponent(game)
    }
    let input = try flags(root: root, worker: worker)
    var command = ["build", "--build-system", "native", "--package-path", swiftPMPath(root),
                   "--scratch-path", swiftPMPath(scratch), "--manifest-cache", "none",
                   "--configuration", parameters[5], "--disable-index-store", "-Xcc", input[0], "-Xswiftc", input[1]]
    #if os(macOS)
    var sdk = inherited["SDKROOT"].flatMap { $0.isEmpty ? nil : $0 } ?? inherited["MGT_SWIFT_TEST_WORKER_SDK"] ?? ""
    if sdk.isEmpty || sdk.hasPrefix("/Library/Developer/CommandLineTools/") {
        sdk = try run("/usr/bin/xcrun", ["--sdk", "macosx", "--show-sdk-path"], directory: root, env: env, capture: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    env["SDKROOT"] = sdk
    command += ["--sdk", sdk, "-Xswiftc", "-Xclang-linker", "-Xswiftc", "-isysroot" + sdk]
    #endif
    let product = "\(game)-worker"
    try run(swift, command + ["--product", product], directory: root, env: env)
    let bin = try run(swift, command + ["--show-bin-path"], directory: root, env: env, capture: true)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard try flags(root: root, worker: worker) == input else {
        throw BuildToolError("Swift Worker native headers or declarations changed during compilation")
    }
    try publish(URL(fileURLWithPath: bin).appendingPathComponent(product), output: output)
}

private func stage(_ parameters: [String]) throws {
    guard (3...4).contains(parameters.count) else { throw BuildToolError(cliUsage) }
    let root = canonical(parameters[0])
    let selection = try MGTBuildManifest.normalizedSelection(root: root, selection: parameters[1])
    for module in selection["modules"] as? [MGTBuildManifest.Object] ?? [] {
        try MGTBuildManifest.validateOutputIdentities(root: root, module: module)
    }
    if parameters.count == 4 {
        let data = try JSONSerialization.data(withJSONObject: selection, options: [.sortedKeys, .withoutEscapingSlashes])
        try (data + Data([10])).write(to: URL(fileURLWithPath: parameters[3]))
    }
    try BuildStaging.stageRuntime(selection, root: root, resources: canonical(parameters[2]))
}

let argv = Array(CommandLine.arguments.dropFirst())
do {
    switch argv.first {
    case "build": try build(Array(argv.dropFirst()))
    case "stage": try stage(Array(argv.dropFirst()))
    default: throw BuildToolError(cliUsage)
    }
} catch let child as ChildFailure {
    exit(child.status)
} catch {
    FileHandle.standardError.write(Data("Fixture Worker: \(error)\n".utf8))
    exit(1)
}
