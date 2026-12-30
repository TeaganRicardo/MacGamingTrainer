import Foundation

/// The direct compiler and SwiftPM build the same two App targets from
/// checked-in sources. No code generation or Pack discovery runs here.
enum BuildFrontendInputs {
    static func run(_ command: String, _ arguments: [String]) throws -> Bool {
        guard command == "prepare-swift-inputs" else { return false }
        guard arguments.count == 3 else {
            throw BuildToolError("prepare-swift-inputs MANIFEST ROOT LISTS")
        }
        let selection = try BuildIO.json(arguments[0])
        let root = URL(fileURLWithPath: arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
        let lists = URL(fileURLWithPath: arguments[2])
        let layout = try MGTBuildManifest.requireCoreApp(selection)
        try MGTBuildManifest.validateSwiftOwnership(layout, root: root)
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
