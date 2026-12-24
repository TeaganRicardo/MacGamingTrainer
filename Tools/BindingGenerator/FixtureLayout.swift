import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// The fixture supplies its own client and application. Use the product's
/// selected frontends and resources, but do not resolve an installed Worker.
enum FixtureLayout {
    static func run(root: URL, destination: String, ids: [String]) throws {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        let output = URL(fileURLWithPath: destination, isDirectory: true)
        let manifests = try ids.map { id in
            let manifest = try MGTBuildManifest.loadModule(root: root, id: id)
            try MGTBuildManifest.validateOutputIdentities(root: root, module: manifest)
            return manifest
        }
        let frontends = try manifests.map { manifest -> (name: String, directory: String) in
            let frontend = manifest["frontend"] as? [String: Any] ?? [:]
            return (try text(frontend["swiftModule"], "swiftModule"), try text(frontend["sourceDirectory"], "sourceDirectory"))
        }
        let modules = [("TrainerCore", "Sources/Core")] + frontends.map { ($0.name, $0.directory) }
        var names = Set<String>(), owned: [(String, URL)] = []
        for (name, path) in modules + [("TrainerApp", "Sources/App.swift")] {
            let source = root.appendingPathComponent(path).resolvingSymlinksInPath()
            guard names.insert(MGTBuildManifest.folded(name)).inserted, MGTBuildManifest.within(source, root) else {
                throw GenerationError("Duplicate Swift module or source escapes checkout: \(name): \(path)")
            }
            for (other, directory) in owned where other != name {
                guard source.path != directory.path,
                      !MGTBuildManifest.within(source, directory),
                      !MGTBuildManifest.within(directory, source) else {
                    throw GenerationError("Overlapping Swift source ownership: \(other) and \(name): \(path)")
                }
            }
            owned.append((name, source))
        }
        for (index, manifest) in manifests.enumerated() {
            // The normalized build manifest projects saveManagement to public
            // fields. The shared binding renderer takes the source declaration.
            let raw = try object(root.appendingPathComponent(try text(manifest["manifestPath"], "manifestPath")))
            try write(binding(raw, swiftWorker: false), output.appendingPathComponent(frontends[index].name)
                .appendingPathComponent("GameBinding.generated.swift"))
        }
        try write(catalog(manifests), output.appendingPathComponent("TrainerApp/TrainerGameCatalog.generated.swift"))

        var sourceOwners: [String: String] = [:], layout: [[Any]] = []
        for (name, relative) in modules {
            let directory = root.appendingPathComponent(relative, isDirectory: true).resolvingSymlinksInPath()
            let productFiles = try sourceFiles(root: root, directory: directory)
            let generated = output.appendingPathComponent(name, isDirectory: true)
            let generatedFiles: [URL] = fm.fileExists(atPath: generated.path)
                ? try fm.contentsOfDirectory(at: generated, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "swift" }.sorted(by: pathOrder) : []
            guard !productFiles.isEmpty || !generatedFiles.isEmpty else {
                throw GenerationError("No Swift sources for module \(name).")
            }
            let resolvedFiles = productFiles + generatedFiles.map {
                ($0, canonical($0) ?? $0.standardizedFileURL.path)
            }
            for (file, key) in resolvedFiles {
                if let previous = sourceOwners[key], previous != name {
                    throw GenerationError("Swift source belongs to both \(previous) and \(name): \(file.path)")
                }
                sourceOwners[key] = name
            }
            let generatedPaths = generatedFiles.map {
                (destination == "." ? "" : destination.hasSuffix("/") ? destination : destination + "/")
                    + name + "/" + $0.lastPathComponent
            }
            layout.append([name, name == "TrainerCore" ? [] : ["TrainerCore"],
                           productFiles.map { $0.0.path } + generatedPaths])
        }
        let resources = try manifests.flatMap { manifest in
            try (manifest["appResources"] as? [[String: Any]] ?? []).map {
                ["moduleID": try text(manifest["id"], "id"),
                 "source": root.appendingPathComponent(try text($0["source"], "resource source")).path,
                 "destination": try text($0["destination"], "resource destination")]
            }
        }
        try BuildManifest.output(["modules": layout, "resources": resources])
    }

    private static func pathOrder(_ a: URL, _ b: URL) -> Bool {
        a.path.utf8.lexicographicallyPrecedes(b.path.utf8)
    }

    private static func write(_ contents: String, _ path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: path, options: .atomic)
    }

    private static func canonical(_ file: URL) -> String? {
        guard let path = realpath(file.path, nil) else { return nil }
        defer { free(path) }
        return String(validatingCString: path)
    }

    private static func sourceFiles(root: URL, directory: URL) throws -> [(URL, String)] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw GenerationError("Missing Swift source directory: \(directory.path)")
        }
        let entries: [URL]
        if fm.fileExists(atPath: root.appendingPathComponent(".git").path) {
            let relative = String(directory.path.dropFirst(root.path.count + 1))
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-C", root.path, "--literal-pathspecs", "ls-files", "-z", "--", relative]
            process.standardOutput = pipe
            try process.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationReason == .exit, process.terminationStatus == 0,
                  let paths = String(data: bytes, encoding: .utf8) else {
                throw GenerationError("Cannot enumerate tracked Swift sources under \(directory.path)")
            }
            entries = paths.split(separator: "\0").map { root.appendingPathComponent(String($0)) }
        } else {
            let iterator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            entries = (iterator?.allObjects as? [URL] ?? []).filter { item in
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isSymbolicLink == true || values?.isDirectory != true
            }
        }
        guard let sourceRoot = canonical(directory) else {
            throw GenerationError("Cannot resolve Swift source directory: \(directory.path)")
        }
        return try Array(Set(entries)).sorted(by: pathOrder).compactMap { entry in
            guard entry.pathExtension == "swift" else { return nil }
            // Resolve each source once; reuse its physical path for both
            // containment and cross-module ownership.
            guard let resolved = canonical(entry), resolved.hasPrefix(sourceRoot + "/"),
                  (try? fm.attributesOfItem(atPath: resolved)[.type] as? FileAttributeType) == .typeRegular else {
                throw GenerationError("Swift source must be a regular file inside \(directory.path): \(entry.path)")
            }
            return (entry, resolved)
        }
    }
}
