#if os(macOS)
import Foundation

/// One-shot A/B witness only. Each split trial builds a fresh private SDK once;
/// every measured product uses the real Pack build, signing and archive path.
enum WorkerStorageExperiment {
    private static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    static func run(_ arguments: [String]) throws {
        guard let path = arguments.first else {
            throw BuildToolError("experiment-worker-storage OUTPUT [MODULE_ID...]")
        }
        let root = BuildIO.root
        let output = URL(fileURLWithPath: path).standardizedFileURL
        let selected = Array(arguments.dropFirst())
        let ids = selected.isEmpty ? ["dave_the_diver", "vampire_survivors"] : selected
        guard Set(ids).count == ids.count, ids.count >= 2 else {
            throw BuildToolError("Select at least two distinct modules")
        }
        let architecture = BuildIO.hostArchitecture
        let minimum = "26.0"
        let target = "\(architecture)-apple-macosx\(minimum)"
        let sdk = try DirectWorkers.macOSSDK()
        let sdkVersion = try BuildIO.run(["xcrun", "--sdk", sdk, "--show-sdk-version"], capture: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let compiler = try BuildIO.run(["xcrun", "--find", "swiftc"], capture: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let toolchain = try BuildIO.run([compiler, "--version"], capture: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        log("MGT_STORAGE_SDK_EXPERIMENT target=\(target) sdk=\(sdk) version=\(sdkVersion) compiler=\(compiler)")
        log(toolchain)

        // This is not a general cache or compiler configuration API.
        // The experiment owns its empty output and same-checkout sources.
        for id in ids {
            let manifest = try MGTBuildManifest.loadModule(root: root, id: id)
            let platform = try MGTBuildManifest.workerPlatform(manifest)
            guard platform.minimumMacOS == minimum,
                  try platform.resolvedArchitectures([architecture]) == [architecture] else {
                throw BuildToolError("Module \(id) uses a different storage SDK configuration")
            }
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)

        for round in 1...2 {
            let order = round == 1 ? ids : Array(ids.reversed())
            let variants = round == 1 ? ["baseline", "partitioned"] : ["partitioned", "baseline"]
            for variant in variants {
                let directory = output.appendingPathComponent("round-\(round)-\(variant)")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                log("MGT_STORAGE_SDK_TRIAL round=\(round) variant=\(variant) modules=\(order.joined(separator: ","))")
                let start = ProcessInfo.processInfo.systemUptime
                let storage: DirectWorkers.StorageSDK?
                if variant == "partitioned" {
                    let started = ProcessInfo.processInfo.systemUptime
                    storage = try .build(root: root, directory: directory.appendingPathComponent("storage-sdk"),
                                         compiler: compiler, target: target, sdk: sdk)
                    log("MGT_STORAGE_SDK_SHARED round=\(round) seconds=\(ProcessInfo.processInfo.systemUptime - started)")
                } else {
                    storage = nil
                }
                for id in order {
                    let module = root.appendingPathComponent("Modules/\(id)")
                    let pack = directory.appendingPathComponent("\(id).pack")
                    log("MGT_STORAGE_SDK_PACK round=\(round) variant=\(variant) id=\(id)")
                    let started = ProcessInfo.processInfo.systemUptime
                    _ = try BuildPackBuilder.buildPack(
                        moduleDirectory: module, outputDirectory: pack, compiler: compiler,
                        requestedArchitectures: [architecture], clang: nil, sdk: sdk,
                        requestedMinimumMacOS: minimum, skipSign: false, storageSDK: storage, measureWorker: true
                    )
                    log("MGT_STORAGE_SDK_PACK_BUILD round=\(round) variant=\(variant) id=\(id) seconds=\(ProcessInfo.processInfo.systemUptime - started)")
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                log("MGT_STORAGE_SDK_BUILD_TOTAL round=\(round) variant=\(variant) seconds=\(elapsed)")
                // Keep verification outside compilation totals; both graphs
                // must produce a source-verified signed Pack and hello peer.
                for id in order {
                    let module = root.appendingPathComponent("Modules/\(id)")
                    let pack = directory.appendingPathComponent("\(id).pack")
                    let archive = directory.appendingPathComponent("\(id).zip")
                    try BuildPackArtifact.verify([pack.path, "--module-dir", module.path,
                                                  "--archive", archive.path, "--linked-sdk", sdkVersion,
                                                  "--minimum-macos", minimum, "--probe-local-worker"])
                }
            }
        }
    }
}
#endif
