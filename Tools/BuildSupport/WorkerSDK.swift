import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// One statically linked SDK; its inputs are independent of a Pack's
/// declaration, generated commands or game adapter.
struct WorkerSDK {
    let directory: URL
    let compiled: [String]
    let inputHashes: [String]

    var imports: [String] { ["-I", directory.path] }
    var archive: URL { directory.appendingPathComponent("libTrainerBackendCore.a") }
    var link: [String] {
        #if os(macOS)
        ["-Xlinker", "-force_load", "-Xlinker", archive.path]
        #else
        [archive.path]
        #endif
    }

    struct Partition {
        let sdk: [(owner: URL, source: URL)]
        let worker: [(owner: URL, source: URL)]
    }

    static func partition(root: URL, sources: [URL], effective: [URL]) throws -> Partition {
        let owners = Set(MGTProductInputPaths.workerSDKSources.map { root.appendingPathComponent($0) })
        let all = Array(zip(sources, effective))
        let sdk = all.filter { owners.contains($0.0) }
        guard Set(sdk.map(\.0)) == owners else { throw BuildToolError("Worker SDK sources are incomplete") }
        return Partition(sdk: sdk, worker: all.filter { !owners.contains($0.0) })
    }

    static var sharedCache: URL? {
        ProcessInfo.processInfo.environment["MGT_WORKER_SDK_CACHE_DIR"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath()
        }
    }

    /// Compiler context and source bytes select an immutable archive/module
    /// pair. A fixture override has exactly the same ownership and cache key
    /// semantics as an ordinary source edit.
    static func build(root: URL, partition: Partition, cache rawCache: URL, compiler: String, sdk: String?,
                      context: [String: Any]?, platform: [String], optimization: [String],
                      typecheck: Bool = false) throws -> WorkerSDK {
        let fm = FileManager.default
        let flags = ["-package-name", "MacGamingTrainer", "-parse-as-library", "-module-name", "TrainerBackendCore",
                     "-strict-concurrency=targeted", "-warnings-as-errors", "-I", DirectWorkers.nativeHeaders(root: root).path]
            + platform + optimization + ["-whole-module-optimization"]
        let inputs = try partition.sdk.map { (owner: $0.owner, data: try Data(contentsOf: $0.source)) }
        let inputHashes = try inputs.map { try BuildFixtureWorkers.digest($0.data) }
        let identity = try BuildFixtureWorkers.json([
            "compiler": context ?? [:], "flags": flags, "typecheck": typecheck,
            "sources": zip(inputs.map { $0.owner.path }, inputHashes).map { [$0.0, $0.1] },
        ])
        let key = try BuildFixtureWorkers.digest(identity)
        let cache = try BuildFixtureWorkers.physicalDirectory(rawCache)
        let lock = try BuildFixtureWorkers.acquireLock(cache.appendingPathComponent(key + ".lock"))
        defer { close(lock) }
        let directory = cache.appendingPathComponent(key)
        func products(_ path: URL) -> [URL] {
            [path.appendingPathComponent("TrainerBackendCore.swiftmodule")]
                + (typecheck ? [] : [path.appendingPathComponent("libTrainerBackendCore.a")])
        }
        let record = directory.appendingPathComponent("products.json")
        if let receipt = try? Data(contentsOf: record),
           let actual = try? BuildFixtureWorkers.json(products(directory).map { try BuildFixtureWorkers.hash($0) }),
           receipt == actual {
            return WorkerSDK(directory: directory, compiled: [], inputHashes: inputHashes)
        }

        // The lock excludes readers until the exact products have a receipt.
        // Compile at their final path; debug module paths must not be renamed.
        if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let files = try inputs.map { item -> URL in
            let path = directory.appendingPathComponent(item.owner.lastPathComponent)
            try item.data.write(to: path)
            return path
        }
        var arguments = flags + ["-emit-module", "-emit-module-path", products(directory)[0].path,
                                 "-module-cache-path", directory.appendingPathComponent("ModuleCache").path]
        if !typecheck { arguments += ["-emit-library", "-static", "-o", products(directory)[1].path] }
        let (status, _) = try BuildFixtureWorkers.swiftc(arguments + files.map(\.path), sdk: sdk, compiler: compiler)
        guard status == 0 else { throw BuildToolError("Swift Worker SDK compilation failed (\(status))") }
        if let context, try BuildFixtureWorkers.json(BuildFixtureWorkers.compilerConfiguration(root: root, command: compiler, sdk: sdk))
            != BuildFixtureWorkers.json(context) {
            throw BuildToolError("Worker SDK compiler inputs changed during compilation")
        }
        guard try zip(partition.sdk, inputs).allSatisfy({ try Data(contentsOf: $0.0.source) == $0.1.data }) else {
            throw BuildToolError("Worker SDK inputs changed during compilation")
        }
        let receipt = try BuildFixtureWorkers.json(products(directory).map { try BuildFixtureWorkers.hash($0) })
        try receipt.write(to: record, options: .atomic)
        return WorkerSDK(directory: directory, compiled: partition.sdk.map { $0.owner.path }, inputHashes: inputHashes)
    }
}
