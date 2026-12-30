import Foundation

/// Direct compiler modes share the same manifest and binding renderer as the
/// distributable package. The flattened Worker is one compiler module.
enum DirectWorkers {
    struct Inputs {
        let sources: [URL]
        let binding: String
    }

    static func inputs(root rawRoot: URL, id: String) throws -> Inputs {
        let root = rawRoot.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try MGTBuildManifest.loadModule(root: root, id: id)
        try MGTBuildManifest.validateOutputIdentities(root: root, module: manifest)
        let module = root.appendingPathComponent(try text(manifest["moduleDirectory"], "moduleDirectory"))
        return try inputs(root: root, moduleDirectory: module, expectedID: id)
    }

    static func inputs(root rawRoot: URL, moduleDirectory rawModule: URL, expectedID: String? = nil) throws -> Inputs {
        let root = rawRoot.resolvingSymlinksInPath().standardizedFileURL
        let module = rawModule.resolvingSymlinksInPath().standardizedFileURL
        let manifestURL = module.appendingPathComponent("module.json")
        guard GamePackValidator.nodeKind(atPath: rawModule.standardizedFileURL.path) == .directory,
              GamePackValidator.nodeKind(atPath: manifestURL.path) == .regular else {
            throw BuildToolError("Module directory or module.json is invalid: \(rawModule.path)")
        }
        let raw = try object(manifestURL)
        let metadata = try MGTModuleManifestContract.publicMetadata(raw: raw)
        let id = expectedID ?? (metadata["id"] as! String)
        if let expectedID {
            try MGTModuleManifestContract.check(metadata["id"] as? String == expectedID, "Module id must match \(expectedID).")
        }
        let worker = module.appendingPathComponent("worker")
        guard GamePackValidator.nodeKind(atPath: worker.path) == .directory else {
            throw BuildToolError("\(id) has no Swift worker")
        }
        let backend = try BuildIO.sourceFiles(root: root, directory: root.appendingPathComponent(MGTProductInputPaths.backendSources))
        let adapter = try BuildIO.sourceFiles(root: root, directory: worker, allowExternalDirectory: true)
        let shared = MGTProductInputPaths.workerCoreSources.map { root.appendingPathComponent($0) }
        let sources = shared + (backend + adapter).filter { $0.pathExtension == "swift" }
        return Inputs(sources: sources, binding: try workerBinding(manifest: raw, module: module, layout: .flattened))
    }

    static func nativeHeaders(root: URL) -> URL {
        #if os(Linux)
        root.appendingPathComponent(MGTProductInputPaths.linuxWorkerHeaders)
        #else
        root.appendingPathComponent(MGTProductInputPaths.macWorkerHeaders)
        #endif
    }

    static func baseFlags(root: URL) -> [String] {
        ["-package-name", "MacGamingTrainer", "-parse-as-library", "-I", nativeHeaders(root: root).path,
         "-module-name", "MGTWorker", "-strict-concurrency=targeted", "-warnings-as-errors"]
    }

    private static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mgt-worker-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    static func build(root: URL, id: String, output: URL, compiler: String, target: String? = nil,
                      sdk: String? = nil, typecheck: Bool = false, optimize: Bool = true,
                      sourceOverrides: [String: URL] = [:]) throws {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let inputs = try inputs(root: root, id: id)
        try compileWorker(
            root: root, inputs: inputs, output: output, compiler: compiler,
            target: target, sdk: sdk, typecheck: typecheck, optimize: optimize, sourceOverrides: sourceOverrides
        )
    }

    static func build(root: URL, moduleDirectory: URL, output: URL, compiler: String, target: String? = nil,
                      sdk: String? = nil, typecheck: Bool = false, optimize: Bool = true,
                      sourceOverrides: [String: URL] = [:]) throws {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let inputs = try inputs(root: root, moduleDirectory: moduleDirectory)
        try compileWorker(
            root: root, inputs: inputs, output: output, compiler: compiler,
            target: target, sdk: sdk, typecheck: typecheck, optimize: optimize, sourceOverrides: sourceOverrides
        )
    }

    #if os(macOS)
    static func macOSSDK() throws -> String {
        let configured = ProcessInfo.processInfo.environment["SDKROOT"] ?? ""
        if !configured.isEmpty && !configured.hasPrefix("/Library/Developer/CommandLineTools/") { return configured }
        return try BuildIO.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], capture: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif

    // The Swift driver's linker must see the same SDK as the compiler.
    static func compilerEnvironment(sdk: String?) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if let sdk, !sdk.isEmpty { environment["SDKROOT"] = sdk }
        return environment
    }

    private static func compileWorker(
        root: URL,
        inputs: Inputs,
        output: URL,
        compiler: String,
        target: String?,
        sdk: String?,
        typecheck: Bool,
        optimize: Bool,
        sourceOverrides: [String: URL]
    ) throws {
        try withTemporaryDirectory { directory in
            var sources = inputs.sources
            let generated = directory.appendingPathComponent("WorkerBinding.swift")
            try Data(inputs.binding.utf8).write(to: generated)
            for (name, replacement) in sourceOverrides.sorted(by: { $0.key < $1.key }) {
                let indices = sources.indices.filter { sources[$0].lastPathComponent == name }
                guard indices.count == 1 else {
                    throw BuildToolError("Expected one worker source named '\(name)', found \(indices.count)")
                }
                let override = directory.appendingPathComponent(name)
                try FileManager.default.copyItem(at: replacement, to: override)
                sources[indices[0]] = override
            }
            var flags = baseFlags(root: root)
            if let sdk, !sdk.isEmpty { flags += ["-sdk", sdk] }
            if let target { flags += ["-target", target] }
            if typecheck {
                // Typecheck the module in one frontend job instead of reparsing
                // all shared sources for every primary file. No code is emitted.
                flags += ["-typecheck", "-whole-module-optimization"]
            } else {
                flags += optimize ? ["-O", "-whole-module-optimization"] : ["-whole-module-optimization", "-num-threads", "4"]
                flags += ["-o", output.path]
            }
            try BuildIO.run([compiler] + flags + sources.map(\.path) + [generated.path],
                            env: compilerEnvironment(sdk: sdk))
        }
    }

    private static func buildSelection(_ args: [String]) throws {
        let usage = "build-swift-workers MANIFEST CONTENTS COMPILER [--typecheck | --jobs COUNT]"
        let typecheck = args.last == "--typecheck"
        let jobs: Int
        switch args.count {
        case 3: jobs = 1
        case 4 where typecheck: jobs = 1
        case 5 where args[3] == "--jobs":
            guard let count = Int(args[4]), count > 0 else { throw BuildToolError(usage) }
            jobs = count
        default: throw BuildToolError(usage)
        }
        let selection = try BuildIO.json(args[0])
        let frontend = try MGTBuildManifest.object(selection["frontend"], "frontend")
        let ids = try BuildIO.strings(selection["swiftWorkerIDs"])
        let architectures = try BuildIO.strings(frontend["architectures"])
        let minimum = try text(frontend["minimumMacOS"], "minimumMacOS")
        let contents = URL(fileURLWithPath: args[1]), compiler = args[2], root = BuildIO.root

        let batch = ProcessInfo.processInfo.environment["MGT_APP_WORKER_BATCH"].flatMap {
            $0.isEmpty || typecheck ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
        @Sendable func buildOne(_ id: String) throws {
            let worker = contents.appendingPathComponent("Helpers/\(id)-worker")
            try withTemporaryDirectory { staging in
                var slices: [URL] = []
                for arch in architectures {
                    let slice = staging.appendingPathComponent(worker.lastPathComponent + "." + arch)
                    // The batch owns unsigned slices. Each selected App still assembles,
                    // signs and verifies its own Helpers directory.
                    let cached = batch?.appendingPathComponent(slice.lastPathComponent)
                    if let cached, FileManager.default.fileExists(atPath: cached.path) {
                        slices.append(cached)
                        continue
                    }
                    try build(root: root, id: id, output: slice, compiler: compiler,
                              target: "\(arch)-apple-macosx\(minimum)", typecheck: typecheck)
                    if let batch, let cached {
                        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
                        // A second App may be reading or publishing this same slice.
                        let staged = batch.appendingPathComponent(".slice-\(UUID())")
                        defer { try? FileManager.default.removeItem(at: staged) }
                        try FileManager.default.copyItem(at: slice, to: staged)
                        try BuildIO.publishWorkerFile(staged, cached)
                    }
                    slices.append(slice)
                }
                if !typecheck { try BinarySlices.assemble(worker, slices) }
            }
        }

        // Each optimized Worker uses one WMO frontend; its flags and binary
        // identity are independent of how many other Workers are built.
        if !typecheck, ids.count > 1, jobs > 1 {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = min(jobs, ids.count)
            let failures = Failures()
            for (index, id) in ids.enumerated() {
                queue.addOperation {
                    do { try buildOne(id) } catch { failures.record(index, error) }
                }
            }
            queue.waitUntilAllOperationsAreFinished()
            if let error = failures.first { throw error }
        } else {
            for id in ids { try buildOne(id) }
        }
    }

    private final class Failures: @unchecked Sendable {
        private let lock = NSLock()
        private var errors: [Int: Error] = [:]
        func record(_ index: Int, _ error: Error) {
            lock.lock()
            errors[index] = error
            lock.unlock()
        }
        var first: Error? {
            lock.lock()
            defer { lock.unlock() }
            return errors.min(by: { $0.key < $1.key })?.value
        }
    }

    static func run(_ command: String, _ args: [String]) throws -> Bool {
        switch command {
        case "prepare-worker-inputs":
            guard args.count == 3 || (args.count == 4 && args[1] == "--module-dir") else {
                throw BuildToolError("prepare-worker-inputs ROOT ID|--module-dir MODULE BINDING")
            }
            let root = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath()
            let inputs = args.count == 3
                ? try inputs(root: root, id: args[1])
                : try inputs(root: root, moduleDirectory: URL(fileURLWithPath: args[2]))
            try inputs.binding.write(toFile: args.last!, atomically: true, encoding: .utf8)
            FileHandle.standardOutput.write(try JSONEncoder().encode(inputs.sources.map(\.path)))
        case "build-swift-workers":
            try buildSelection(args)
        case "build-swift-worker":
            let usage = "build-swift-worker ROOT ID OUTPUT [--compiler PATH] [--target TRIPLE] [--typecheck] [--debug] [--source-override NAME PATH]"
            guard args.count >= 3 else { throw BuildToolError(usage) }
            var compiler = "swiftc", target: String?, typecheck = false, optimize = true, overrides: [String: URL] = [:]
            var options = args.dropFirst(3).makeIterator()
            while let option = options.next() {
                switch option {
                case "--compiler":
                    guard let value = options.next() else { throw BuildToolError(usage) }
                    compiler = value
                case "--target":
                    guard let value = options.next() else { throw BuildToolError(usage) }
                    target = value
                case "--typecheck": typecheck = true
                case "--debug": optimize = false
                case "--source-override":
                    guard let name = options.next(), let path = options.next(), overrides[name] == nil else { throw BuildToolError(usage) }
                    overrides[name] = URL(fileURLWithPath: path)
                default: throw BuildToolError(usage)
                }
            }
            let root = URL(fileURLWithPath: args[0])
            var sdk: String?
            #if os(macOS)
            if target == nil {
                let manifest = try MGTBuildManifest.loadModule(root: root, id: args[1])
                let minimum = try MGTBuildManifest.workerPlatform(manifest).minimumMacOS
                target = "\(BuildIO.hostArchitecture)-apple-macosx\(minimum)"
            }
            if target?.contains("-apple-macos") == true { sdk = try macOSSDK() }
            #endif
            try build(root: root, id: args[1], output: URL(fileURLWithPath: args[2]),
                      compiler: compiler, target: target, sdk: sdk, typecheck: typecheck, optimize: optimize, sourceOverrides: overrides)
        default: return false
        }
        return true
    }
}
