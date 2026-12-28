import Foundation
#if os(Linux)
import Glibc
// Keep the bootstrap snapshot distinct from live Worker modulemaps on CPATH.
import MGTBuildSupportLinuxDigest
#else
import Darwin
#endif

/// The compiler owns dependencies; this shared development/test driver owns
/// input identity, checkout isolation and artifact publication.
enum BuildDevelopmentWorkers {
    private static let fm = FileManager.default

    private struct Input: Codable, Equatable {
        let path: String
        let hash: String
    }

    private struct Record: Codable {
        let config: Data
        let inputs: [Input]
        let binary: String
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    private static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    private static func hashes(_ files: [URL]) throws -> [Input] {
        try files.map { file in
            #if os(Linux)
            // The portable fixture compiler uses this same OpenSSL digest.
            // Avoid spawning a process for each graph/hash on the warm loop.
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            var bytes = [UInt8](repeating: 0, count: 32)
            var length: UInt32 = 0
            let status = data.withUnsafeBytes {
                EVP_Digest($0.baseAddress, $0.count, &bytes, &length, EVP_sha256(), nil)
            }
            guard status == 1, length == 32 else { throw BuildToolError("Cannot digest Worker input: \(file.path)") }
            let digest = bytes.map { String(format: "%02x", $0) }.joined()
            #else
            let digest = try BuildAssets.fileHash(file)
            #endif
            return Input(path: file.path, hash: digest)
        }
    }

    static func hash(_ path: URL) throws -> String { try hashes([path])[0].hash }

    private static func writeChanged(_ data: Data, to path: URL) throws {
        if (try? Data(contentsOf: path)) != data { try data.write(to: path, options: .atomic) }
    }

    private static func compilerIdentity(_ path: URL) throws -> [String: Any] {
        let real = path.resolvingSymlinksInPath()
        if !fm.fileExists(atPath: real.path) { return ["path": real.path, "missing": true] }
        let attributes = try fm.attributesOfItem(atPath: real.path)
        return ["path": real.path, "device": attributes[.systemNumber]!, "inode": attributes[.systemFileNumber]!,
                "size": attributes[.size]!, "modified": (attributes[.modificationDate] as! Date).timeIntervalSinceReferenceDate]
    }

    private static func configuration(root: URL, flags: [String], declarations: [URL]) throws -> Data {
        let env = ProcessInfo.processInfo.environment
        guard let compiler = (env["PATH"] ?? "").split(separator: ":", omittingEmptySubsequences: false)
            .map({ URL(fileURLWithPath: $0.isEmpty ? "." : String($0)).appendingPathComponent("swiftc") })
            .first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            throw BuildToolError("swiftc required")
        }
        let frontend = compiler.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("swift-frontend")
        var identity = try [compilerIdentity(compiler), compilerIdentity(frontend)]
        if let override = env["SWIFT_DRIVER_SWIFT_FRONTEND_EXEC"], !override.isEmpty {
            identity.append(try compilerIdentity(URL(fileURLWithPath: override)))
        }
        let target = try JSONSerialization.jsonObject(with: Data(BuildIO.run(["swiftc", "-print-target-info"], capture: true).utf8))
        #if os(macOS)
        let sdk: Any = try BuildIO.run(["xcrun", "--show-sdk-build-version"], capture: true)
        identity.append(try compilerIdentity(URL(fileURLWithPath: BuildIO.run(["xcrun", "--find", "swiftc"], capture: true)
            .trimmingCharacters(in: .whitespacesAndNewlines))))
        #else
        let sdk: Any = NSNull()
        #endif
        let headers = DirectWorkers.nativeHeaders(root: root)
        #if os(Linux)
        let native = headers
        #else
        // SwiftClient includes headers next to its own directory.
        let native = headers.deletingLastPathComponent()
        #endif
        var nativeInputs = try BuildIO.sourceFiles(root: root, directory: native)
            .filter { ["h", "modulemap"].contains($0.pathExtension) }
        #if os(macOS)
        // The shared Clang module imports the SDK's read-only receipt contract.
        nativeInputs.append(root.appendingPathComponent("Native/ProcessTimeWarp/TimeWarpReadback.h"))
        #endif
        let nativeHashes = try hashes(nativeInputs)
        let environment = [
            "DEVELOPER_DIR", "TOOLCHAINS", "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
            "CPATH", "C_INCLUDE_PATH", "CPLUS_INCLUDE_PATH", "LIBRARY_PATH",
        ].reduce(into: [String: Any]()) { $0[$1] = env[$1] as Any? ?? NSNull() }
        return try json([
            "compiler": compiler.path, "compilerIdentity": identity, "target": target, "sdk": sdk, "flags": flags,
            "declarations": try hashes(declarations.filter { fm.fileExists(atPath: $0.path) }).map { [$0.path, $0.hash] },
            "native": Dictionary(uniqueKeysWithValues: nativeHashes.map { ($0.path, $0.hash) }), "environment": environment,
        ])
    }

    // CI cancels the lane process group. Foundation Process starts a new
    // group, so spawn the compiler and linker directly into the caller's.
    private static func swiftc(_ arguments: [String], captureErrors: Bool = false) throws -> (Int32, Data) {
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        #else
        var actions: posix_spawn_file_actions_t? = nil
        #endif
        func check(_ code: Int32) throws {
            if code != 0 { throw BuildToolError("Cannot run swiftc: \(String(cString: strerror(code)))") }
        }
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        var fds: [Int32] = [-1, -1]
        if captureErrors {
            if pipe(&fds) != 0 { try check(errno) }
        }
        defer { for fd in fds where fd >= 0 { close(fd) } }
        if captureErrors {
            try check(posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO))
            for fd in fds { try check(posix_spawn_file_actions_addclose(&actions, fd)) }
        }
        var argv = (["swiftc"] + arguments).map { strdup($0) }
        var envp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") }
        defer { for value in argv + envp { free(value) } }
        guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else {
            throw BuildToolError("Cannot allocate compiler arguments")
        }
        argv.append(nil); envp.append(nil)
        var pid: pid_t = 0
        try check(posix_spawnp(&pid, "swiftc", &actions, nil, &argv, &envp))
        var messages = Data()
        if captureErrors {
            close(fds[1]); fds[1] = -1
            messages = FileHandle(fileDescriptor: fds[0], closeOnDealloc: false).readDataToEndOfFile()
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { try check(errno) }
        }
        let signal = status & 0x7f
        return (signal == 0 ? (status >> 8) & 0xff : 128 + signal, messages)
    }

    private static func compileObjects(_ arguments: [String]) throws -> [String] {
        let (status, messages) = try swiftc(arguments + ["-parseable-output"], captureErrors: true)
        var compiled: [String] = [], position = messages.startIndex
        // Object timestamps are not job receipts. Swift's framed driver output
        // records exactly which primary files actually entered compilation.
        while position < messages.endIndex {
            let end = messages[position...].firstIndex(of: 10) ?? messages.endIndex
            let line = messages[position..<end]
            position = end == messages.endIndex ? end : end + 1
            let trimmed = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let count = Int(trimmed), count > 0, count <= messages.endIndex - position else {
                FileHandle.standardError.write(Data(line) + Data([10]))
                continue
            }
            let job = try MGTBuildManifest.object(JSONSerialization.jsonObject(with: messages[position..<(position + count)]), "compiler job")
            position += count
            if job["kind"] as? String == "began", job["name"] as? String == "compile" {
                compiled += try BuildIO.strings(job["inputs"])
            }
            if let output = job["output"] as? String { FileHandle.standardError.write(Data(output.utf8)) }
        }
        guard status == 0 else {
            throw BuildToolError("Swift incremental compilation failed (\(status))")
        }
        return compiled.sorted()
    }

    private static func runtimeSnapshot(root: URL, id: String) throws -> [String: Data] {
        let module = try MGTBuildManifest.loadModule(root: root, id: id)
        var files = ["module.json": try text(module["manifestPath"], "manifestPath")]
        for resource in module["appResources"] as! [[String: Any]] {
            let destination = try text(resource["destination"], "destination")
            if destination.hasSuffix(".json") { files[destination] = try text(resource["source"], "source") }
        }
        return try files.mapValues { try Data(contentsOf: root.appendingPathComponent($0)) }
    }

    private static func remove(_ path: URL) throws {
        if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
    }

    private static func publish(_ from: URL, _ to: URL) throws {
        if rename(from.path, to.path) != 0 {
            throw BuildToolError("Cannot publish \(to.path): \(String(cString: strerror(errno)))")
        }
    }

    struct Fixture {
        let scratch: URL
        let mode: String
    }

    static func build(root: URL, id: String, output requested: URL, clean: Bool, snapshotRuntime: Bool,
                      fixture: Fixture? = nil) throws {
        let start = clock(), root = root.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try MGTBuildManifest.loadModule(root: root, id: id)
        let fixtureDir = fixture.map { $0.scratch.appendingPathComponent($0.mode) }
        let output = fixtureDir?.appendingPathComponent("\(id)-worker") ?? requested
        let cache = fixtureDir?.appendingPathComponent("incremental") ?? root.appendingPathComponent(".build/swift-worker/\(id)")
        let module = root.appendingPathComponent(try text(manifest["moduleDirectory"], "moduleDirectory"))
        let declarations = fixture == nil ? [] : [root.appendingPathComponent("app.json"),
            module.appendingPathComponent("module.json"), module.appendingPathComponent("commands.json")]
        let resolvedCache = cache.resolvingSymlinksInPath().path
        let resolvedOutput = requested.resolvingSymlinksInPath().path
        guard resolvedOutput != resolvedCache, !resolvedOutput.hasPrefix(resolvedCache + "/") else {
            throw BuildToolError("Choose a worker output outside the compiler cache.")
        }

        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let descriptor = open(cache.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw BuildToolError("Cannot open incremental Worker lock") }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw BuildToolError("Cannot acquire incremental Worker lock") }
        }
        let runtime = snapshotRuntime ? try runtimeSnapshot(root: root, id: id) : nil
        let source = try DirectWorkers.inputs(root: root, id: id)
        let generated = cache.appendingPathComponent("WorkerBinding.swift")
        try writeChanged(Data(source.binding.utf8), to: generated)
        let files = source.sources + [generated]
        var fixtureFlags: [String] = [], linkFlags: [String] = []
        if let fixture {
            fixtureFlags = fixture.mode == "debug" ? ["-DDEBUG", "-g"] : ["-O"]
            // Clang can otherwise reuse a stale module when a header changes
            // without changing size or mtime. A cold input identity drops this.
            fixtureFlags += ["-module-cache-path", cache.appendingPathComponent("objects/ModuleCache").path]
            #if os(macOS)
            let minimum = try MGTBuildManifest.workerPlatform(manifest).minimumMacOS
            linkFlags = ["-target", "\(BuildIO.hostArchitecture)-apple-macosx\(minimum)"]
            if let sdk = ProcessInfo.processInfo.environment["SDKROOT"], !sdk.isEmpty {
                linkFlags += ["-sdk", sdk]
            }
            #endif
        }
        let flags = DirectWorkers.baseFlags(root: root) + fixtureFlags + linkFlags + ["-incremental", "-enable-batch-mode", "-j", "4", "-c"]
        let config = try configuration(root: root, flags: flags, declarations: declarations)
        let inputs = try hashes(files)
        let record = cache.appendingPathComponent("build.json")
        // Old or interrupted records are cache misses, never trusted artifacts.
        let previous = (try? JSONDecoder().decode(Record.self, from: Data(contentsOf: record)))
        let oldHashes = Dictionary(uniqueKeysWithValues: (previous?.inputs ?? []).map { ($0.path, $0.hash) })
        let changed = Set(inputs.filter { oldHashes[$0.path] != $0.hash }.map(\.path))
        let cold = clean || previous?.config != config || previous?.inputs.map(\.path) != inputs.map(\.path)
        let objects = cache.appendingPathComponent("objects")
        if cold { try remove(objects) }
        try fm.createDirectory(at: objects, withIntermediateDirectories: true)
        let paths = files.map { objects.appendingPathComponent($0.deletingPathExtension().lastPathComponent + ".o") }
        guard Set(paths).count == paths.count else { throw BuildToolError("Worker object filenames collide") }
        var map: [String: [String: String]] = ["": ["swift-dependencies": objects.appendingPathComponent("master.swiftdeps").path]]
        for (file, object) in zip(files, paths) {
            map[file.path] = ["object": object.path, "swift-dependencies": object.deletingPathExtension().appendingPathExtension("swiftdeps").path]
        }
        let outputMap = cache.appendingPathComponent("outputs.json")
        try writeChanged(try json(map), to: outputMap)
        // Do not certify partial objects after any compile, link or snapshot failure.
        try remove(record)
        for (file, object) in zip(files, paths) where changed.contains(file.path) { try remove(object) }
        let compiled = try compileObjects(flags + ["-output-file-map", outputMap.path] + files.map(\.path))
        let compileTime = clock() - start
        guard changed.isSubset(of: compiled) else {
            throw BuildToolError("Swift skipped changed inputs: \(changed.subtracting(compiled).sorted())")
        }
        let linked = try !compiled.isEmpty || !fm.isExecutableFile(atPath: output.path) || hash(output) != previous?.binary
        let parent = output.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".mgt-worker-\(UUID())")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let candidate = staging.appendingPathComponent("worker")
        var linkTime = 0.0
        if linked {
            let start = clock()
            let (status, _) = try swiftc(linkFlags + paths.map(\.path) + ["-o", candidate.path])
            guard status == 0 else { throw BuildToolError("Swift Worker link failed (\(status))") }
            linkTime = clock() - start
        }
        let binary = try hash(linked ? candidate : output)
        let current = try DirectWorkers.inputs(root: root, id: id)
        guard current.sources == source.sources, current.binding == source.binding,
              try !snapshotRuntime || runtime == runtimeSnapshot(root: root, id: id),
              try configuration(root: root, flags: flags, declarations: declarations) == config, try hashes(files) == inputs else {
            throw BuildToolError("Worker inputs changed during the build; run it again.")
        }
        let destination = parent.appendingPathComponent("runtime")
        let stagedRuntime = staging.appendingPathComponent("runtime")
        if let runtime {
            guard !fm.fileExists(atPath: destination.path) else { throw BuildToolError("Runtime snapshot already exists: \(destination.path)") }
            try fm.createDirectory(at: stagedRuntime, withIntermediateDirectories: false)
            for (relative, data) in runtime {
                let path = stagedRuntime.appendingPathComponent(relative)
                try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: path)
            }
        }
        // Prepare the receipt before publication. If final publication fails,
        // withdraw it and any newly staged runtime. No fallible cache write
        // may turn a successfully replaced Worker into a failed build.
        let stagedRecord = cache.appendingPathComponent("build-\(UUID()).json")
        defer { try? fm.removeItem(at: stagedRecord) }
        try JSONEncoder().encode(Record(config: config, inputs: inputs, binary: binary)).write(to: stagedRecord)
        if snapshotRuntime { try fm.moveItem(at: stagedRuntime, to: destination) }
        do {
            try publish(stagedRecord, record)
            if linked { try publish(candidate, output) }
        } catch {
            try remove(record)
            if snapshotRuntime { try remove(destination) }
            throw error
        }
        if fixture != nil {
            // Hold the input/cache lock until the exact selected build is copied.
            let replica = requested.deletingLastPathComponent().appendingPathComponent(".fixture-worker-\(UUID())")
            defer { try? fm.removeItem(at: replica) }
            try fm.copyItem(at: output, to: replica)
            try publish(replica, requested)
        }
        print(String(decoding: try json([
            "worker": output.path, "cache": cache.path, "action": cold ? "cold" : !compiled.isEmpty ? "incremental" : linked ? "relink" : "no-op",
            "compiled": compiled, "linked": linked, "compile_seconds": compileTime,
            "link_seconds": linkTime, "runnable_seconds": clock() - start,
        ]), as: UTF8.self))
    }

    static func run(_ command: String, _ args: [String]) throws -> Bool {
        if command == "build-fixture-worker" {
            guard args.count == 5, ["debug", "release"].contains(args[3]) else {
                throw BuildToolError("build-fixture-worker ROOT ID OUTPUT debug|release SCRATCH")
            }
            let root = URL(fileURLWithPath: args[0]).standardizedFileURL
            let output = URL(fileURLWithPath: args[2]).standardizedFileURL
            let scratchPath = URL(fileURLWithPath: args[4], isDirectory: true)
            // On macOS, standardizing a not-yet-created directory can retain
            // /private/var until it exists, then spell the same path /var.
            // Compile paths and cache records must use one physical identity.
            try fm.createDirectory(at: scratchPath, withIntermediateDirectories: true)
            guard let physicalPath = realpath(scratchPath.path, nil) else {
                throw BuildToolError("Cannot resolve fixture Worker cache: \(scratchPath.path)")
            }
            defer { free(physicalPath) }
            let scratch = URL(fileURLWithPath: String(cString: physicalPath), isDirectory: true)
            guard fm.changeCurrentDirectoryPath(root.path) else { throw BuildToolError("Cannot enter checkout: \(root.path)") }
            try build(root: root, id: args[1], output: output, clean: false, snapshotRuntime: false,
                      fixture: Fixture(scratch: scratch, mode: args[3]))
            return true
        }
        guard command == "build-development-worker" else { return false }
        let usage = "build-development-worker ROOT ID OUTPUT [--clean] [--snapshot-runtime]"
        guard args.count >= 3, args.dropFirst(3).allSatisfy({ ["--clean", "--snapshot-runtime"].contains($0) }) else {
            throw BuildToolError(usage)
        }
        let root = URL(fileURLWithPath: args[0]).standardizedFileURL
        let output = URL(fileURLWithPath: args[2]).standardizedFileURL
        // Relative compiler environment inputs have always been checkout-local.
        guard fm.changeCurrentDirectoryPath(root.path) else { throw BuildToolError("Cannot enter checkout: \(root.path)") }
        try build(root: root, id: args[1], output: output, clean: args.contains("--clean"), snapshotRuntime: args.contains("--snapshot-runtime"))
        return true
    }
}
