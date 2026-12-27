import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The resource-only subset of the packaging CLI. Compilation, signing, and
/// game-specific native build steps are deliberately owned by other commands.
enum BuildStaging {
    private static var files: FileManager { FileManager.default }
    private static let languages = ["en", "zh-CN"]

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func path(_ string: String) -> URL {
        URL(fileURLWithPath: string).standardizedFileURL
    }

    private static func exists(_ url: URL) -> Bool {
        (try? files.attributesOfItem(atPath: url.path)) != nil
    }

    private static func isFile(_ url: URL) -> Bool {
        (try? files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }

    private static func isInside(_ candidate: URL, _ parent: URL) -> Bool {
        candidate.path.hasPrefix(parent.path == "/" ? "/" : parent.path + "/") && candidate.path != parent.path
    }

    private static func source(_ root: URL, _ relative: String) throws -> URL {
        let candidate = root.appendingPathComponent(relative).standardizedFileURL
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains(".."), isInside(candidate, root), candidate.resolvingSymlinksInPath().path == candidate.path else {
            throw Failure("Runtime source escapes its directory or uses a symlink: \(candidate.path)")
        }
        return candidate
    }

    private static func execute(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("\(executable) failed (\(process.terminationStatus))")
        }
        return data
    }

    private static func copyFile(_ original: URL, _ destination: URL) throws {
        guard isFile(original) else { throw Failure("Missing runtime file: \(original.path)") }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The previous packager uses cp -p on macOS to preserve extended
        // attributes as well as timestamps, ACLs, and file mode.
        _ = try execute("/bin/cp", ["-p", original.path, destination.path])
    }

    private static func copyDirectoryMetadata(_ original: URL, _ destination: URL) throws {
        guard let iterator = files.enumerator(atPath: destination.path) else {
            throw Failure("Cannot enumerate directory metadata: \(destination.path)")
        }
        let directories = iterator.compactMap { $0 as? String }.map { destination.appendingPathComponent($0) }.filter(isDirectory).sorted { $0.path > $1.path }
        for directory in directories + [destination] {
            let suffix = String(directory.path.dropFirst(destination.path.count))
            let sourceDirectory = URL(fileURLWithPath: original.path + suffix)
            #if canImport(Darwin)
            let flags = copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW_SRC | COPYFILE_NOFOLLOW_DST)
            guard copyfile(sourceDirectory.path, directory.path, nil, flags) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: directory.path])
            }
            #else
            let attributes = try files.attributesOfItem(atPath: sourceDirectory.path)
            let metadata = attributes.filter { $0.key == .posixPermissions || $0.key == .modificationDate }
            try files.setAttributes(metadata, ofItemAtPath: directory.path)
            #endif
        }
    }

    private static func sourceEntries(root: URL, directory: URL) throws -> [URL] {
        guard isInside(directory, root) || directory.path == root.path else {
            throw Failure("Source directory escapes root: \(directory.path)")
        }
        if exists(root.appendingPathComponent(".git")) {
            let relative = directory.path == root.path ? "." : String(directory.path.dropFirst(root.path.count + 1))
            let result = try execute("/usr/bin/env", ["git", "-C", root.path, "--literal-pathspecs", "ls-files", "-z", "--", relative])
            var entries = Set<String>()
            for raw in result.split(separator: 0) {
                guard let name = String(data: Data(raw), encoding: .utf8) else { throw Failure("Build input path is not UTF-8") }
                entries.insert(name)
            }
            return entries.sorted().map { root.appendingPathComponent($0).standardizedFileURL }
        }
        guard let iterator = files.enumerator(atPath: directory.path) else {
            throw Failure("Cannot enumerate build inputs: \(directory.path)")
        }
        return iterator.compactMap { $0 as? String }.map { directory.appendingPathComponent($0) }.filter { !isDirectory($0) }.sorted { $0.path < $1.path }
    }

    static func stageSourceTree(root rawRoot: URL, source rawSource: URL, destination rawDestination: URL) throws {
        let root = rawRoot.resolvingSymlinksInPath(), source = rawSource.resolvingSymlinksInPath()
        let destination = rawDestination.standardizedFileURL
        guard !exists(destination) else { throw Failure("Expected a fresh staging directory: \(destination.path)") }
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        for entry in try sourceEntries(root: root, directory: source) {
            let relative = String(entry.path.dropFirst(source.path.count + 1))
            if relative.split(separator: "/").contains("__pycache__") || entry.lastPathComponent == ".DS_Store" || ["pyc", "pyo"].contains(entry.pathExtension) { continue }
            guard entry.resolvingSymlinksInPath().path == entry.path,
                  (try? files.attributesOfItem(atPath: entry.path)[.type] as? FileAttributeType) != .typeSymbolicLink else {
                throw Failure("Runtime path must not use a symlink: \(relative)")
            }
            guard isFile(entry) else { throw Failure("Runtime input must be a regular file: \(entry.path)") }
            try copyFile(entry, destination.appendingPathComponent(relative))
        }
        try copyDirectoryMetadata(source, destination)
    }

    static func verifyHostLocalization(source: URL, resources: URL) throws {
        for language in languages {
            let relative = "\(language).lproj/Host.strings"
            let original = source.appendingPathComponent(relative), packaged = resources.appendingPathComponent(relative)
            guard isFile(packaged), try Data(contentsOf: original) == Data(contentsOf: packaged) else {
                throw Failure("Host localization package mismatch: \(packaged.path)")
            }
        }
    }

    static func packageAppResources(_ selection: [String: Any], root: URL, resources: URL) throws {
        for item in selection["appResources"] as? [[String: String]] ?? [] {
            guard let sourcePath = item["source"], let destinationPath = item["destination"] else { throw Failure("Invalid app resource") }
            let original = (sourcePath.hasPrefix("/") ? URL(fileURLWithPath: sourcePath) : root.appendingPathComponent(sourcePath)).resolvingSymlinksInPath()
            let destination = (destinationPath.hasPrefix("/") ? URL(fileURLWithPath: destinationPath) : resources.appendingPathComponent(destinationPath)).resolvingSymlinksInPath()
            guard isInside(original, root), isFile(original) else { throw Failure("Invalid/missing app resource source: \(sourcePath)") }
            guard isInside(destination, resources) else { throw Failure("App resource destination escapes Contents/Resources: \(destinationPath)") }
            try copyFile(original, destination)
        }
    }

    static func stageRuntime(_ selection: [String: Any], root rawRoot: URL, resources rawResources: URL) throws {
        let root = rawRoot.resolvingSymlinksInPath(), resources = rawResources.resolvingSymlinksInPath()
        guard resources.lastPathComponent == "Resources", resources.deletingLastPathComponent().lastPathComponent == "Contents" else {
            throw Failure("Runtime staging requires a Contents/Resources directory.")
        }
        let backend = resources.appendingPathComponent("Backend"), modulesResources = resources.appendingPathComponent("Modules")
        if try exists(backend) && (!isDirectory(backend) || !files.contentsOfDirectory(atPath: backend.path).isEmpty) {
            throw Failure("Runtime staging requires an empty Backend directory: \(backend.path)")
        }
        guard !exists(modulesResources) else { throw Failure("Runtime staging requires a fresh Modules directory: \(modulesResources.path)") }
        guard selection["pythonModuleIDs"] == nil,
              let ids = selection["moduleIDs"] as? [String],
              let workerIDs = selection["swiftWorkerIDs"] as? [String], workerIDs == ids else {
            throw Failure("Runtime staging requires a Swift worker for every selected module.")
        }
        let localization = try source(root, "Resources/Localization")
        for language in languages {
            let relative = "\(language).lproj/Host.strings"
            try copyFile(source(localization, relative), resources.appendingPathComponent(relative))
        }
        try verifyHostLocalization(source: localization, resources: resources)
        guard let modules = selection["modules"] as? [[String: Any]] else { throw Failure("Missing modules") }
        for module in modules {
            guard let id = module["id"] as? String, let directory = module["moduleDirectory"] as? String,
                  let manifest = module["manifestPath"] as? String else { throw Failure("Invalid runtime module") }
            let destination = modulesResources.appendingPathComponent(id).standardizedFileURL
            guard destination.deletingLastPathComponent().path == modulesResources.path else {
                throw Failure("Invalid runtime module directory: \(destination.path)")
            }
            let moduleSource = try source(root, directory)
            try copyFile(source(root, manifest), destination.appendingPathComponent("module.json"))
            try copyDirectoryMetadata(moduleSource, destination)
        }
        try packageAppResources(selection, root: root, resources: resources)
    }


    private static func posixFailure(_ path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
    }

    #if canImport(Darwin)
    private static func attributes(_ path: String) throws -> Set<String> {
        while true {
            let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { throw posixFailure(path) }
            if size == 0 { return [] }
            var bytes = [CChar](repeating: 0, count: size)
            let written = listxattr(path, &bytes, size, XATTR_NOFOLLOW)
            if written >= 0 {
                return Set(bytes.prefix(written).split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) })
            }
            if errno != ERANGE { throw posixFailure(path) }
        }
    }

    static func cleanSigningMetadata(app: URL, staging: URL) throws {
        guard isDirectory(staging), isDirectory(app), app.pathExtension == "app",
              app.deletingLastPathComponent().path == staging.path,
              app.resolvingSymlinksInPath().deletingLastPathComponent().path == staging.resolvingSymlinksInPath().path else {
            throw Failure("Cleanup target must be a real .app directly inside staging: \(app.path)")
        }
        let iterator = files.enumerator(atPath: app.path)
        let entries = (iterator?.compactMap { $0 as? String } ?? []).map { app.appendingPathComponent($0).path }
        let cleanup: Set<String> = ["com.apple.FinderInfo", "com.apple.ResourceFork"]
        for item in [app.path] + entries {
            for name in cleanup.intersection(try attributes(item)) {
                guard removexattr(item, name, XATTR_NOFOLLOW) == 0 else { throw posixFailure(item) }
            }
            guard cleanup.intersection(try attributes(item)).isEmpty else {
                throw Failure("Unable to remove signing metadata from \(item)")
            }
        }
    }

    private static func moduleID(_ app: String) throws -> String {
        let marker = URL(fileURLWithPath: app).appendingPathComponent("Contents/Resources/ACTIVE_GAME_ID")
        guard isFile(marker) else { throw Failure("App has no safe selected-module marker: \(app)") }
        let id = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !id.contains("/"), !id.contains("\\") else {
            throw Failure("App has invalid selected-module marker: \(marker.path)")
        }
        return id
    }

    private static func verifySignature(_ app: String) throws {
        _ = try execute("/usr/bin/codesign", ["--verify", "--deep", "--strict", app])
    }

    static func publishApp(source: URL, dist: URL, name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw Failure("Invalid app name for publication.")
        }
        guard isDirectory(source) else { throw Failure("Signed staging app is missing or unsafe: \(source.path)") }
        let selectedGame = try moduleID(source.path)
        try files.createDirectory(at: dist, withIntermediateDirectories: true)
        let directoryFD = open(dist.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directoryFD >= 0 else { throw posixFailure(dist.path) }
        defer { close(directoryFD) }
        let previousFD = open(".", O_RDONLY | O_DIRECTORY)
        guard previousFD >= 0 else { throw posixFailure(".") }
        defer { _ = fchdir(previousFD); close(previousFD) }
        var identity = stat()
        guard fstat(directoryFD, &identity) == 0 else { throw posixFailure(dist.path) }
        func requireSameDirectory() throws {
            var current = stat()
            guard lstat(dist.path, &current) == 0 else { throw posixFailure(dist.path) }
            guard current.st_mode & S_IFMT == S_IFDIR,
                  current.st_dev == identity.st_dev, current.st_ino == identity.st_ino else {
                throw Failure("Build output directory changed during publication: \(dist.path)")
            }
        }
        guard fchdir(directoryFD) == 0 else { throw posixFailure(dist.path) }
        var template = Array(".mgt-publish-XXXXXX".utf8CString)
        guard mkdtemp(&template) != nil else { throw posixFailure(".mgt-publish-XXXXXX") }
        let temporary = String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        defer { try? files.removeItem(atPath: temporary) }
        let candidate = "\(temporary)/\(name).app"
        _ = try execute("/bin/cp", ["-pR", source.path, candidate])
        let candidateURL = URL(fileURLWithPath: candidate).standardizedFileURL
        try cleanSigningMetadata(app: candidateURL, staging: candidateURL.deletingLastPathComponent())
        try verifySignature(candidate)
        guard try moduleID(candidate) == selectedGame else {
            throw Failure("Copied app selected-module identity changed during publication.")
        }
        try requireSameDirectory()
        let destination = "\(name).app", previous = ".\(name).previous-\(temporary).app"
        let destinationURL = URL(fileURLWithPath: destination)
        if (try? files.attributesOfItem(atPath: destination)[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw Failure("Build output app must not be a symlink: \(destination)")
        }
        let hadPrevious = exists(destinationURL)
        if hadPrevious {
            guard isDirectory(destinationURL) else { throw Failure("Build output app is not a directory: \(destination)") }
            let previousGame = try moduleID(destination)
            guard previousGame == selectedGame else {
                throw Failure("Build output app \(dist.path)/\(destination) belongs to \(previousGame); cannot replace it with \(selectedGame). Move the existing generated app aside, or build again with MGT_BUILD_OUTPUT_DIR set to a fresh output directory.")
            }
            guard rename(destination, previous) == 0 else { throw posixFailure(previous) }
        }
        do {
            guard rename(candidate, destination) == 0 else { throw posixFailure(destination) }
            try verifySignature(destination)
            guard try moduleID(destination) == selectedGame else { throw Failure("Published app selected-module identity changed during publication.") }
            try requireSameDirectory()
        } catch {
            let originalError = error
            do {
                let current = URL(fileURLWithPath: destination)
                if exists(current), (try? files.attributesOfItem(atPath: destination)[.type] as? FileAttributeType) != .typeSymbolicLink {
                    guard rename(destination, "\(temporary)/\(name).failed.app") == 0 else { throw posixFailure(destination) }
                }
                if hadPrevious, rename(previous, destination) != 0 { throw posixFailure(previous) }
            } catch {
                if hadPrevious {
                    throw Failure("Publication failed and the previous app could not be restored; preserved backup at \(dist.path)/\(previous)")
                }
                throw error
            }
            throw originalError
        }
        if hadPrevious { try files.removeItem(atPath: previous) }
    }
    #endif

    private static func manifest(_ name: String) throws -> [String: Any] {
        guard let result = try JSONSerialization.jsonObject(with: Data(contentsOf: path(name))) as? [String: Any] else { throw Failure("Manifest must be an object") }
        return result
    }

    static func run(_ command: String, _ args: [String]) throws -> Bool {
        func count(_ expected: Int) throws {
            guard args.count == expected else { throw Failure("\(command): expected \(expected) arguments") }
        }
        switch command {
        #if canImport(Darwin)
        case "clean-signing-metadata":
            try count(3)
            guard args[1] == "--staging-root" else { throw Failure("clean-signing-metadata requires --staging-root") }
            try cleanSigningMetadata(app: path(args[0]), staging: path(args[2]))
        case "publish-app":
            try count(3)
            try publishApp(source: path(args[0]), dist: path(args[1]), name: args[2])
        #endif
        case "stage-source-tree":
            try count(3)
            try stageSourceTree(root: path(args[0]), source: path(args[1]), destination: path(args[2]))
        case "stage-fixture-runtime":
            guard (3...4).contains(args.count) else { throw Failure("stage-fixture-runtime ROOT SELECTION RESOURCES [PLAN]") }
            let root = path(args[0]).resolvingSymlinksInPath()
            let selection = try MGTBuildManifest.normalizedSelection(root: root, selection: args[1])
            for module in selection["modules"] as! [MGTBuildManifest.Object] {
                try MGTBuildManifest.validateOutputIdentities(root: root, module: module)
            }
            if args.count == 4 {
                let data = try JSONSerialization.data(withJSONObject: selection, options: [.sortedKeys, .withoutEscapingSlashes])
                try (data + Data([10])).write(to: path(args[3]))
            }
            try stageRuntime(selection, root: root, resources: path(args[2]).resolvingSymlinksInPath())
        case "stage-runtime", "package-app-resources":
            try count(3)
            let selection = try manifest(args[0]), root = path(args[1]).resolvingSymlinksInPath(), resources = path(args[2]).resolvingSymlinksInPath()
            if command == "stage-runtime" { try stageRuntime(selection, root: root, resources: resources) }
            else { try packageAppResources(selection, root: root, resources: resources) }
        case "verify-host-localization":
            try count(2)
            try verifyHostLocalization(source: path(args[0]), resources: path(args[1]))
        case "write-game-modules":
            try count(2)
            guard let ids = try manifest(args[0])["moduleIDs"] as? [String] else { throw Failure("Missing moduleIDs") }
            // The marker has historically been a JSON array with a final newline.
            let elements = try ids.map { id -> String in
                let data = try JSONSerialization.data(withJSONObject: [id], options: [.withoutEscapingSlashes])
                return String(decoding: data, as: UTF8.self).dropFirst().dropLast().description
            }
            try Data(("[" + elements.joined(separator: ", ") + "]\n").utf8).write(to: path(args[1]))
        default: return false
        }
        return true
    }
}
