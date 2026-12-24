import Foundation

enum BuildProducts {
    static func run(_ command: String, _ args: [String]) throws -> Bool {
        guard command == "build-swiftpm-products" else { return false }
        let workersOnly = args.count == 3 && args[2] == "--workers-only"
        guard args.count == 2 || workersOnly else {
            throw BuildToolError("build-swiftpm-products MANIFEST CONTENTS [--workers-only]")
        }
        let selection = try BuildIO.json(args[0])
        let root = BuildIO.root
        let contents = URL(fileURLWithPath: args[1])
        guard let frontend = selection["frontend"] as? [String: Any],
              let swift = frontend["swift"] as? [String: Any],
              let layout = swift["modules"] as? [[String: Any]],
              let modules = selection["modules"] as? [[String: Any]],
              let minimum = frontend["minimumMacOS"] as? String,
              let app = selection["app"] as? [String: Any], let executable = app["executable"] as? String else {
            throw BuildToolError("Invalid normalized build selection")
        }
        let ids = try BuildIO.strings(selection["moduleIDs"])
        let workerIDs = try BuildIO.strings(selection["swiftWorkerIDs"])
        var targets: [String] = []
        for module in layout where module["role"] as? String != "app" { targets += try BuildIO.strings(module["sources"]) }
        for module in modules {
            guard let directory = module["moduleDirectory"] as? String else { throw BuildToolError("Missing module directory") }
            targets.append(directory + "/worker")
        }
        var inputs: [String: [String]] = [:]
        for target in targets {
            let directory = root.appendingPathComponent(target)
            inputs[target] = try BuildIO.sourceFiles(root: root, directory: directory).filter { $0.pathExtension == "swift" }
                .map { String($0.path.dropFirst(directory.path.count + 1)) }
        }
        var env = ProcessInfo.processInfo.environment
        env["MGT_SWIFTPM_MODULES"] = ids.joined(separator: ",")
        env["MGT_SWIFTPM_SOURCES"] = String(decoding: try JSONSerialization.data(withJSONObject: inputs, options: [.sortedKeys]), as: UTF8.self)
        env["MGT_SWIFTPM_MINIMUM_MACOS"] = minimum
        let sdk = try env["SDKROOT"] ?? BuildIO.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], capture: true).trimmingCharacters(in: .whitespacesAndNewlines)
        var directories: [URL] = []
        for arch in try BuildIO.strings(frontend["architectures"]) {
            let scratch: URL
            if let batch = env["MGT_SWIFTPM_BATCH_SCRATCH_DIR"], !batch.isEmpty { scratch = URL(fileURLWithPath: batch).appendingPathComponent(minimum).appendingPathComponent(arch) }
            else { scratch = root.appendingPathComponent(".build/packaging").appendingPathComponent(ids.joined(separator: ",")).appendingPathComponent(arch) }
            let command = ["xcrun", "swift", "build", "--package-path", root.path, "--scratch-path", scratch.path,
                           "--manifest-cache", "none", "--configuration", "release", "--arch", arch, "--sdk", sdk,
                           "-Xswiftc", "-Xclang-linker", "-Xswiftc", "-isysroot" + sdk]
            if workersOnly {
                for id in workerIDs {
                    try BuildIO.run(command + ["--product", id + "-worker"], env: env)
                }
            } else {
                try BuildIO.run(command, env: env)
            }
            directories.append(URL(fileURLWithPath: try BuildIO.run(command + ["--show-bin-path"], env: env, capture: true).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if !workersOnly {
            try assemble(contents.appendingPathComponent("MacOS/" + executable), directories.map { $0.appendingPathComponent("TrainerApp") })
        }
        for id in workerIDs {
            try assemble(contents.appendingPathComponent("Helpers/" + id + "-worker"), directories.map { $0.appendingPathComponent(id + "-worker") })
        }
        return true
    }
    static func assemble(_ destination: URL, _ slices: [URL]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if slices.count == 1 { try BuildIO.run(["/bin/cp", slices[0].path, destination.path]) }
        else { try BuildIO.run(["xcrun", "lipo", "-create"] + slices.map(\.path) + ["-output", destination.path]) }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
    }
}
