import Foundation
#if os(Linux)
import Glibc
// Keep the bootstrap snapshot distinct from live Worker modulemaps on CPATH.
import MGTBuildSupportLinuxDigest
#else
import Darwin
#endif

/// The compiler owns dependencies; this fixture driver owns
/// input identity, checkout isolation and artifact publication.
enum BuildFixtureWorkers {
    private static let fm = FileManager.default

    struct Input: Codable, Equatable {
        let path: String
        let hash: String
    }

    private struct Record: Codable {
        let config: Data
        let inputs: [Input]
        let binary: String
    }

    private static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    static func digest(_ data: Data) throws -> String {
        #if os(Linux)
        var bytes = [UInt8](repeating: 0, count: 32)
        var length: UInt32 = 0
        let status = data.withUnsafeBytes {
            EVP_Digest($0.baseAddress, $0.count, &bytes, &length, EVP_sha256(), nil)
        }
        guard status == 1, length == 32 else { throw BuildToolError("Cannot digest Worker input") }
        return bytes.map { String(format: "%02x", $0) }.joined()
        #else
        return BuildAssets.sha(data)
        #endif
    }

    static func hashes(_ files: [URL]) throws -> [Input] {
        try files.map { Input(path: $0.path, hash: try hash($0)) }
    }

    static func hash(_ path: URL) throws -> String {
        try digest(Data(contentsOf: path, options: .mappedIfSafe))
    }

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

    static func compilerConfiguration(root: URL, command: String, sdk: String?) throws -> [String: Any] {
        let env = DirectWorkers.compilerEnvironment(sdk: sdk)
        let candidates = command.contains("/") ? [URL(fileURLWithPath: command)] :
            (env["PATH"] ?? "").split(separator: ":", omittingEmptySubsequences: false)
                .map { URL(fileURLWithPath: $0.isEmpty ? "." : String($0)).appendingPathComponent(command) }
        guard let compiler = candidates.first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            throw BuildToolError("swiftc required: \(command)")
        }
        let frontend = compiler.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("swift-frontend")
        var identity = try [compilerIdentity(compiler), compilerIdentity(frontend)]
        if let override = env["SWIFT_DRIVER_SWIFT_FRONTEND_EXEC"], !override.isEmpty {
            identity.append(try compilerIdentity(URL(fileURLWithPath: override)))
        }
        let target = try JSONSerialization.jsonObject(with: Data(BuildIO.run([compiler.path, "-print-target-info"], env: env, capture: true).utf8))
        #if os(macOS)
        let sdkBuild: Any = try BuildIO.run(["xcrun", "--sdk", sdk ?? "macosx", "--show-sdk-build-version"], env: env, capture: true)
        identity.append(try compilerIdentity(URL(fileURLWithPath: BuildIO.run(["xcrun", "--find", "swiftc"], capture: true)
            .trimmingCharacters(in: .whitespacesAndNewlines))))
        #else
        let sdkBuild: Any = NSNull()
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
        return [
            "compiler": compiler.path, "compilerIdentity": identity, "target": target, "sdk": sdkBuild,
            "native": Dictionary(uniqueKeysWithValues: nativeHashes.map { ($0.path, $0.hash) }), "environment": environment,
        ]
    }

    private static func configuration(_ compiler: [String: Any], flags: [String], declarations: [URL]) throws -> Data {
        try json([
            "compiler": compiler, "flags": flags,
            "declarations": hashes(declarations.filter { fm.fileExists(atPath: $0.path) }).map { [$0.path, $0.hash] },
        ])
    }

    static func physicalDirectory(_ path: URL) throws -> URL {
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        guard let physicalPath = realpath(path.path, nil) else {
            throw BuildToolError("Cannot resolve Worker cache: \(path.path)")
        }
        defer { free(physicalPath) }
        return URL(fileURLWithPath: String(cString: physicalPath), isDirectory: true)
    }

    static func acquireLock(_ url: URL) throws -> Int32 {
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else { throw BuildToolError("Cannot open Worker build lock") }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            close(descriptor)
            throw BuildToolError("Cannot acquire Worker build lock")
        }
        return descriptor
    }

    // CI cancels the lane process group. Foundation Process starts a new
    // group, so spawn the compiler and linker directly into the caller's.
    static func swiftc(_ arguments: [String], sdk: String?, captureErrors: Bool = false, compiler: String = "swiftc") throws -> (Int32, Data) {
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
        var argv = ([compiler] + arguments).map { strdup($0) }
        var envp = DirectWorkers.compilerEnvironment(sdk: sdk).map { strdup("\($0.key)=\($0.value)") }
        defer { for value in argv + envp { free(value) } }
        guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else {
            throw BuildToolError("Cannot allocate compiler arguments")
        }
        argv.append(nil); envp.append(nil)
        var pid: pid_t = 0
        try check(posix_spawnp(&pid, compiler, &actions, nil, &argv, &envp))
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

    private static func compileObjects(_ arguments: [String], sdk: String?) throws -> [String] {
        let (status, messages) = try swiftc(arguments + ["-parseable-output"], sdk: sdk, captureErrors: true)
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

    private static func remove(_ path: URL) throws {
        if fm.fileExists(atPath: path.path) { try fm.removeItem(at: path) }
    }

    static func resolveEffectiveSources(_ sources: [URL], overrides: [String: URL]) throws -> [URL] {
        var effective = sources
        for (name, replacement) in overrides.sorted(by: { $0.key < $1.key }) {
            let indices = sources.indices.filter { sources[$0].lastPathComponent == name }
            guard indices.count == 1 else {
                throw BuildToolError("Expected one worker source named '\(name)', found \(indices.count)")
            }
            effective[indices[0]] = replacement
        }
        return effective
    }

    private static func stagedRelativePath(for canonical: URL, under root: URL) -> String {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        if canonical.path.hasPrefix(prefix) {
            return String(canonical.path.dropFirst(prefix.count))
        }
        return "external/" + canonical.lastPathComponent
    }

    private static func build(root: URL, id: String, output requested: URL, mode: String, scratch: URL,
                              sourceOverrides: [String: URL] = [:]) throws {
        let start = clock(), root = root.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try MGTBuildManifest.loadModule(root: root, id: id)
        let fixtureDir = scratch.appendingPathComponent(mode)
        let output = fixtureDir.appendingPathComponent("\(id)-worker")
        let cache = fixtureDir.appendingPathComponent("incremental")
        let module = root.appendingPathComponent(try text(manifest["moduleDirectory"], "moduleDirectory"))
        let declarations = [module.appendingPathComponent("module.json"), module.appendingPathComponent("commands.json")]
        let resolvedCache = cache.resolvingSymlinksInPath().path
        let resolvedOutput = requested.resolvingSymlinksInPath().path
        guard resolvedOutput != resolvedCache, !resolvedOutput.hasPrefix(resolvedCache + "/") else {
            throw BuildToolError("Choose a worker output outside the compiler cache.")
        }

        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let descriptor = try acquireLock(cache.appendingPathComponent("lock"))
        defer { close(descriptor) }
        let source = try DirectWorkers.inputs(root: root, id: id)
        let effective = try resolveEffectiveSources(source.sources, overrides: sourceOverrides)
        let partition = try WorkerSDK.partition(root: root, sources: source.sources, effective: effective)
        let stagedData = try partition.worker.map { try Data(contentsOf: $0.source) }
        // Stage sources at stable cache-local paths so debug --source-override
        // variants reuse the validated incremental object graph and only
        // recompile the overridden file(s) and their compiler-tracked dependents.
        let stagedRoot = cache.appendingPathComponent("sources")
        let stagedFiles = partition.worker.map { stagedRoot.appendingPathComponent(stagedRelativePath(for: $0.owner, under: root)) }
        guard Set(stagedFiles).count == stagedFiles.count else { throw BuildToolError("Worker staged filenames collide") }
        let generated = cache.appendingPathComponent("WorkerBinding.swift")
        let files = stagedFiles + [generated]
        let optimization = mode == "release" ? ["-O"] : ["-Onone", "-DDEBUG", "-g"]
        // A changed header can retain both size and mtime. A cold rebuild
        // drops the private Clang module cache together with the objects.
        let objects = cache.appendingPathComponent("objects")
        let moduleCache = ["-module-cache-path", objects.appendingPathComponent("ModuleCache").path]
        #if os(macOS)
        let minimum = try MGTBuildManifest.workerPlatform(manifest).minimumMacOS
        let sdk = try DirectWorkers.macOSSDK()
        let linkFlags = ["-sdk", sdk, "-target", "\(BuildIO.hostArchitecture)-apple-macosx\(minimum)"]
        #else
        let sdk: String? = nil
        let linkFlags: [String] = []
        #endif
        let context = try compilerConfiguration(root: root, command: "swiftc", sdk: sdk)
        let sdkProduct = try WorkerSDK.build(
            root: root, partition: partition, cache: WorkerSDK.sharedCache ?? scratch.appendingPathComponent("sdk"),
            compiler: "swiftc", sdk: sdk, context: context, platform: linkFlags, optimization: optimization
        )
        let flags = DirectWorkers.baseFlags(root: root) + optimization + moduleCache + linkFlags + sdkProduct.imports
            + ["-incremental", "-enable-batch-mode", "-j", "4", "-c"]
        let config = try configuration(context, flags: flags, declarations: declarations)
        let record = cache.appendingPathComponent("build.json")
        // Old or interrupted records are cache misses, never trusted artifacts.
        let previous = (try? JSONDecoder().decode(Record.self, from: Data(contentsOf: record)))
        let cold = previous?.config != config || previous?.inputs.map(\.path) != files.map(\.path)
        if cold {
            try remove(objects)
            try remove(stagedRoot)
        }
        for (target, data) in zip(stagedFiles, stagedData) {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeChanged(data, to: target)
        }
        try writeChanged(Data((source.binding + workerSDKImports).utf8), to: generated)
        let inputs = try hashes(files)
        let oldHashes = Dictionary(uniqueKeysWithValues: (previous?.inputs ?? []).map { ($0.path, $0.hash) })
        let changed = Set(inputs.filter { oldHashes[$0.path] != $0.hash }.map(\.path))
        try fm.createDirectory(at: objects, withIntermediateDirectories: true)
        let paths = files.map { objects.appendingPathComponent($0.deletingPathExtension().lastPathComponent + ".o") }
        guard Set(paths).count == paths.count else { throw BuildToolError("Worker object filenames collide") }
        var map: [String: [String: String]] = ["": ["swift-dependencies": objects.appendingPathComponent("master.swiftdeps").path]]
        for (file, object) in zip(files, paths) {
            map[file.path] = ["object": object.path, "swift-dependencies": object.deletingPathExtension().appendingPathExtension("swiftdeps").path]
        }
        let outputMap = cache.appendingPathComponent("outputs.json")
        try writeChanged(try json(map), to: outputMap)
        // Do not certify partial objects after any compile or link failure.
        try remove(record)
        for (file, object) in zip(files, paths) where changed.contains(file.path) { try remove(object) }
        let compiled = try compileObjects(flags + ["-output-file-map", outputMap.path] + files.map(\.path), sdk: sdk)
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
            let (status, _) = try swiftc(linkFlags + paths.map(\.path) + sdkProduct.link + ["-o", candidate.path], sdk: sdk)
            guard status == 0 else { throw BuildToolError("Swift Worker link failed (\(status))") }
            linkTime = clock() - start
        }
        let binary = try hash(linked ? candidate : output)
        let current = try DirectWorkers.inputs(root: root, id: id)
        let currentEffective = try resolveEffectiveSources(current.sources, overrides: sourceOverrides)
        let currentPartition = try WorkerSDK.partition(root: root, sources: current.sources, effective: currentEffective)
        let currentContext = try compilerConfiguration(root: root, command: "swiftc", sdk: sdk)
        guard current.sources == source.sources, current.binding == source.binding,
              try configuration(currentContext, flags: flags, declarations: declarations) == config,
              try hashes(currentPartition.sdk.map(\.source)).map(\.hash) == sdkProduct.inputHashes,
              try hashes(currentPartition.worker.map(\.source)).map(\.hash) == inputs.dropLast().map(\.hash),
              try hashes(files) == inputs else {
            throw BuildToolError("Worker inputs changed during the build; run it again.")
        }
        // Prepare the receipt before publication. No fallible cache write
        // may turn a successfully replaced Worker into a failed build.
        let stagedRecord = cache.appendingPathComponent("build-\(UUID()).json")
        defer { try? fm.removeItem(at: stagedRecord) }
        try JSONEncoder().encode(Record(config: config, inputs: inputs, binary: binary)).write(to: stagedRecord)
        do {
            try BuildIO.publishWorkerFile(stagedRecord, record)
            if linked { try BuildIO.publishWorkerFile(candidate, output) }
        } catch {
            try remove(record)
            throw error
        }
        // Hold the input/cache lock until the exact selected build is copied.
        let replica = requested.deletingLastPathComponent().appendingPathComponent(".fixture-worker-\(UUID())")
        defer { try? fm.removeItem(at: replica) }
        try fm.copyItem(at: output, to: replica)
        try BuildIO.publishWorkerFile(replica, requested)
        print(String(decoding: try json([
            "worker": output.path, "cache": cache.path, "action": cold ? "cold" : !compiled.isEmpty ? "incremental" : linked ? "relink" : "no-op",
            "compiled": compiled, "sdk_compiled": sdkProduct.compiled, "linked": linked, "compile_seconds": compileTime,
            "link_seconds": linkTime, "runnable_seconds": clock() - start,
        ]), as: UTF8.self))
    }

    static func run(_ command: String, _ args: [String]) throws -> Bool {
        guard command == "build-fixture-worker" else { return false }
        let usage = "build-fixture-worker ROOT ID OUTPUT debug|release SCRATCH [--source-override NAME PATH]..."
        guard args.count >= 5, ["debug", "release"].contains(args[3]) else {
            throw BuildToolError(usage)
        }
        var overrides: [String: URL] = [:]
        var options = args.dropFirst(5).makeIterator()
        while let option = options.next() {
            switch option {
            case "--source-override":
                guard let name = options.next(), let path = options.next(), overrides[name] == nil else {
                    throw BuildToolError(usage)
                }
                overrides[name] = URL(fileURLWithPath: path).standardizedFileURL
            default:
                throw BuildToolError(usage)
            }
        }
        let root = URL(fileURLWithPath: args[0]).standardizedFileURL
        let output = URL(fileURLWithPath: args[2]).standardizedFileURL
        let scratchPath = URL(fileURLWithPath: args[4], isDirectory: true)
        // On macOS, standardizing a not-yet-created directory can retain
        // /private/var until it exists, then spell the same path /var.
        // Compile paths and cache records must use one physical identity.
        let scratch = try physicalDirectory(scratchPath)
        guard fm.changeCurrentDirectoryPath(root.path) else { throw BuildToolError("Cannot enter checkout: \(root.path)") }
        try build(root: root, id: args[1], output: output, mode: args[3], scratch: scratch, sourceOverrides: overrides)
        return true
    }
}
