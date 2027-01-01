import Foundation

/// Direct compiler modes share the same manifest and binding renderer as the
/// distributable package. The shared SDK is compiled once per exact variant.
enum DirectWorkers {
    struct Inputs {
        let sources: [URL]
        let binding: String
    }

    static func inputs(root rawRoot: URL, id: String) throws -> Inputs {
        let root = rawRoot.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try MGTBuildManifest.loadModule(root: root, id: id)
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
            let effective = try BuildFixtureWorkers.resolveEffectiveSources(inputs.sources, overrides: sourceOverrides)
            let partition = try WorkerSDK.partition(root: root, sources: inputs.sources, effective: effective)
            var platform: [String] = []
            if let sdk, !sdk.isEmpty { platform += ["-sdk", sdk] }
            if let target { platform += ["-target", target] }
            let optimization = typecheck ? [] : optimize ? ["-O"] : ["-num-threads", "4"]
            let shared = WorkerSDK.sharedCache
            let context = try shared.map { _ in try BuildFixtureWorkers.compilerConfiguration(root: root, command: compiler, sdk: sdk) }
            let builtSDK = try WorkerSDK.build(
                root: root, partition: partition, cache: shared ?? directory.appendingPathComponent("sdk"),
                compiler: compiler, sdk: sdk, context: context, platform: platform,
                optimization: optimization, typecheck: typecheck
            )
            var sources: [URL] = []
            for input in partition.worker {
                if input.owner == input.source {
                    sources.append(input.source)
                } else {
                    let override = directory.appendingPathComponent(input.owner.lastPathComponent)
                    try FileManager.default.copyItem(at: input.source, to: override)
                    sources.append(override)
                }
            }
            let generated = directory.appendingPathComponent("WorkerBinding.swift")
            try Data((inputs.binding + workerSDKImports).utf8).write(to: generated)
            var flags = baseFlags(root: root) + platform + builtSDK.imports + optimization + ["-whole-module-optimization"]
            if typecheck {
                flags += ["-typecheck"]
            } else {
                flags += builtSDK.link + ["-o", output.path]
            }
            if !builtSDK.compiled.isEmpty {
                FileHandle.standardError.write(Data("MGT_WORKER_SDK_COMPILED sources=\(builtSDK.compiled.count)\n".utf8))
            }
            try BuildIO.run([compiler] + flags + sources.map(\.path) + [generated.path],
                            env: compilerEnvironment(sdk: sdk))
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
