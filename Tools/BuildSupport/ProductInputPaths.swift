import Foundation

struct BuildToolError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Production and SwiftPM must discover the same Worker sources in Git checkouts and source exports.
enum MGTProductInputPaths {
    static let storageJSON = "Sources/Core/Runtime/TrainerJSON.swift"
    static let storageFiles = "Sources/Backend/State/BackendFiles.swift"
    static let workerCoreSources = [
        storageJSON,
        "Sources/Core/Runtime/BackendWire.swift",
        "Sources/Core/Runtime/WorkbenchState.swift",
        "Sources/Core/Runtime/TrainerTargetExecutable.swift",
        "Sources/Core/Save/TrainerSaveRequest.swift",
    ]
    static let backendSources = "Sources/Backend"
    static let workerSDKSources = [
        storageJSON, storageFiles,
        "Sources/Backend/State/BackendLogTail.swift",
        "Sources/Backend/State/SteamBundleInstall.swift",
        "Sources/Core/Runtime/TrainerTargetExecutable.swift",
        "Sources/Backend/Mailbox/LuaLiteral.swift",
        "Sources/Backend/State/AtomicFilePublication.swift",
    ]

    /// Match the installed top-level filename. Pack paths can contain
    /// redundant slashes or dot components, and sources can be aliases.
    static func localizationResources(_ manifest: [String: Any], named name: String) -> [[String: String]] {
        let resources = manifest["appResources"] as? [[String: String]] ?? []
        return resources.filter { entry in
            guard let path = entry["destination"], !path.hasPrefix("/") else { return false }
            return path.split(separator: "/").filter { $0 != "." } == [Substring(name)]
        }
    }

    static func supportedBuildResource(_ source: String) -> String? {
        let prefix = "@supportedBuild/"
        return source.hasPrefix(prefix) ? String(source.dropFirst(prefix.count)) : nil
    }

    static func workerLocalizationSources(_ manifest: [String: Any]) -> [String] {
        guard let id = manifest["id"] as? String else { return [] }
        return ["en", "zh-CN"].compactMap { language in
            localizationResources(manifest, named: "\(id).\(language).json").first?["source"]
        }
    }

    static func swiftPMWorkerLocalizations(_ manifest: [String: Any]) -> [String] {
        // SwiftPM plans every Worker. Omit unusable hints here and let the
        // selected generator diagnose them against the actual Pack directory.
        func relative(_ path: String?) -> String? {
            guard let path, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return nil }
            let parts = path.split(separator: "/").filter { $0 != "." }
            guard !parts.isEmpty, !parts.contains("..") else { return nil }
            return parts.joined(separator: "/")
        }
        let build = manifest["supportedBuild"] as? [String: Any]
        return workerLocalizationSources(manifest).compactMap { source in
            guard let file = supportedBuildResource(source) else { return relative(source) }
            guard let base = relative(build?["referenceDirectory"] as? String), let path = relative(file) else { return nil }
            return base + "/" + path
        }
    }

    static func sourceFiles(root: URL, directory: URL, allowExternalDirectory: Bool = false,
                            tracked: ([String]) throws -> String) throws -> [URL] {
        let fm = FileManager.default
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        let insideRoot = directory.path == root.path || directory.path.hasPrefix(root.path + "/")
        guard insideRoot || allowExternalDirectory else { throw BuildToolError("Source directory escapes checkout") }
        let entries: [URL]
        if insideRoot, fm.fileExists(atPath: root.appendingPathComponent(".git").path) {
            let relative = directory.path == root.path ? "." : String(directory.path.dropFirst(root.path.count + 1))
            entries = try tracked(["git", "-C", root.path, "--literal-pathspecs", "ls-files", "-z", "--", relative])
                .split(separator: "\0").map { root.appendingPathComponent(String($0)) }
        } else {
            let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            entries = (enumerator?.allObjects as? [URL] ?? []).filter { url in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isSymbolicLink == true || values?.isDirectory != true
            }
        }
        return try Array(Set(entries.map(\.standardizedFileURL))).sorted { $0.path < $1.path }.filter { entry in
            let relativeParts = String(entry.path.dropFirst(directory.path.count + 1)).split(separator: "/")
            if relativeParts.contains("__pycache__") || entry.lastPathComponent == ".DS_Store" || ["pyc", "pyo"].contains(entry.pathExtension) { return false }
            let values = try entry.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, entry.resolvingSymlinksInPath().path == entry.path, values.isRegularFile == true else {
                throw BuildToolError("Runtime input must be a regular non-symlink file: \(entry.path)")
            }
            return true
        }
    }

    /// SwiftPM must declare precisely the files the generator will copy.
    /// The shared Worker SDK compiles its sources directly.
    static func swiftPMWorkerSources(_ rawRoot: URL) throws -> [URL] {
        let root = rawRoot.standardizedFileURL.resolvingSymlinksInPath()
        let backend = try sourceFiles(root: root, directory: root.appendingPathComponent(backendSources)) { args in
            let (output, status) = try runBindingCommand(args: args)
            guard status == 0 else { throw BuildToolError("Cannot list indexed backend sources") }
            return output
        }
        let sdk = Set(workerSDKSources.map { root.appendingPathComponent($0) })
        let core = workerCoreSources.map { root.appendingPathComponent($0) }
        var names = Set(["WorkerBinding.swift"])
        return try (core + backend).filter { url in
            guard url.pathExtension == "swift" else { return false }
            guard names.insert(url.lastPathComponent).inserted else {
                throw BuildToolError("Duplicate Swift worker filename: \(url.lastPathComponent)")
            }
            return !sdk.contains(url)
        }
    }
}

/// SwiftPM and the standalone generator both run without BuildIO.
func runBindingCommand(root: URL? = nil, args: [String]) throws -> (String, Int32) {
    let process = Process(), pipe = Pipe(), exited = DispatchSemaphore(value: 0)
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    if let root { process.currentDirectoryURL = root }
    process.standardOutput = pipe
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    exited.wait()
    return (String(decoding: bytes, as: UTF8.self), process.terminationStatus)
}
