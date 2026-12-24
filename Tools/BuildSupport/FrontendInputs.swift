import Foundation

/// Prepare the direct compiler's input graph from the same normalized
/// selection and binding renderer used by the SwiftPM packaging path.
enum BuildFrontendInputs {
    static func run(_ command: String, _ arguments: [String]) throws -> Bool {
        guard command == "prepare-swift-inputs" else { return false }
        guard arguments.count == 4 else {
            throw BuildToolError("prepare-swift-inputs MANIFEST ROOT GENERATED LISTS")
        }
        let selection = try BuildIO.json(arguments[0])
        let root = URL(fileURLWithPath: arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
        let generated = URL(fileURLWithPath: arguments[2]), lists = URL(fileURLWithPath: arguments[3])
        let frontend = try MGTBuildManifest.object(selection["frontend"], "frontend")
        let swift = try MGTBuildManifest.object(frontend["swift"], "frontend.swift")
        let layout = try MGTBuildManifest.array(swift["modules"], "frontend.swift.modules")
            .map { try MGTBuildManifest.object($0, "Swift module") }
        try MGTBuildManifest.validateSwiftOwnership(layout, root: root)
        let ids = try BuildIO.strings(selection["moduleIDs"])
        let workers = Set(try BuildIO.strings(selection["swiftWorkerIDs"]))
        let manifests = try ids.map { try MGTBuildManifest.json(root.appendingPathComponent("Modules/\($0)/module.json")) }
        let gameBindings = try Dictionary(uniqueKeysWithValues: zip(ids, manifests).map { id, manifest in
            (id, try binding(manifest, swiftWorker: workers.contains(id)))
        })
        let roles = try layout.map { try MGTBuildManifest.string($0["role"], "Swift module role") }
        try MGTBuildManifest.check(roles.last == "app" && roles.filter { $0 == "app" }.count == 1,
                                   "The Swift layout must end with exactly one App module.")
        let fm = FileManager.default
        try fm.createDirectory(at: lists, withIntermediateDirectories: true)
        var built = Set<String>(), owners: [String: String] = [:], order: [String] = []
        for module in layout {
            let name = try MGTBuildManifest.string(module["name"], "Swift module name")
            let role = try MGTBuildManifest.string(module["role"], "Swift module role")
            let deps = try BuildIO.strings(module["dependencies"])
            try MGTBuildManifest.check(deps.allSatisfy { built.contains($0) },
                                       "Swift module \(name) depends on a module not built before it.")
            var sources: [URL] = []
            for relative in try BuildIO.strings(module["sources"]) {
                let path = root.appendingPathComponent(relative).standardizedFileURL
                let values = try path.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values.isDirectory == true {
                    sources += try BuildIO.sourceFiles(root: root, directory: path).filter { $0.pathExtension == "swift" }
                } else {
                    try MGTBuildManifest.check(values.isRegularFile == true && path.pathExtension == "swift",
                                               "Missing Swift source for \(name): \(relative)")
                    sources.append(path)
                }
            }
            let source: (String, String)?
            switch role {
            case "core": source = nil
            case "game":
                let id = try MGTBuildManifest.string(module["gameID"], "Swift game module ID")
                guard let contents = gameBindings[id] else { throw BuildToolError("Missing binding for \(id)") }
                source = ("GameBinding.generated.swift", contents)
            case "app": source = ("TrainerGameCatalog.generated.swift", try catalog(manifests))
            default: throw BuildToolError("Unknown Swift module role: \(role)")
            }
            if let (filename, contents) = source {
                let directory = generated.appendingPathComponent(name)
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let file = directory.appendingPathComponent(filename)
                try Data(contents.utf8).write(to: file)
                sources.append(file)
            }
            try MGTBuildManifest.check(!sources.isEmpty, "No Swift sources for module \(name).")
            for file in sources {
                let path = file.resolvingSymlinksInPath().path
                if let other = owners[path], other != name {
                    throw BuildToolError("Swift source belongs to both \(other) and \(name): \(file.path).")
                }
                owners[path] = name
            }
            let inputs = sources.map { $0.path + "\n" }.joined()
            try Data(inputs.utf8).write(to: lists.appendingPathComponent(name + ".txt"))
            order.append([name, role, deps.joined(separator: ",")].joined(separator: "\t"))
            built.insert(name)
        }
        for line in order { print(line) }
        return true
    }
}
