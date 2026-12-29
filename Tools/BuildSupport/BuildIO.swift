import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct BuildToolError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

enum BuildIO {
    static var hostArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    static let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_BUILD_ROOT"] ?? FileManager.default.currentDirectoryPath).standardizedFileURL.resolvingSymlinksInPath()
    static func publishWorkerFile(_ from: URL, _ to: URL) throws {
        if rename(from.path, to.path) != 0 {
            throw BuildToolError("Cannot publish \(to.path): \(String(cString: strerror(errno)))")
        }
    }

    static func fail(_ message: String) throws -> Never { throw BuildToolError(message) }
    static func json(_ path: String) throws -> [String: Any] {
        try MGTBuildManifest.json(URL(fileURLWithPath: path))
    }

    /// Subscribe before launch so short-lived tools cannot outrun the waiter.
    static func launch(_ process: Process) throws -> DispatchSemaphore {
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        return exited
    }

    @discardableResult
    static func run(_ arguments: [String], env: [String: String]? = nil, capture: Bool = false) throws -> String {
        guard !arguments.isEmpty else { throw BuildToolError("Empty command") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.environment = env ?? ProcessInfo.processInfo.environment
        let pipe = capture ? Pipe() : nil
        if let pipe { process.standardOutput = pipe }
        let exited = try launch(process)
        // Drain the pipe before waiting. An EOF alone does not prove success.
        let data = pipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        exited.wait()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw BuildToolError("Command failed (\(process.terminationStatus)): \(arguments.joined(separator: " "))")
        }
        return String(decoding: data, as: UTF8.self)
    }
    static func strings(_ value: Any?) throws -> [String] {
        guard let result = value as? [String] else { throw BuildToolError("Expected a string array") }
        return result
    }
    static func sourceFiles(root: URL, directory: URL, allowExternalDirectory: Bool = false) throws -> [URL] {
        let fm = FileManager.default
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        let insideRoot = directory.path == root.path || directory.path.hasPrefix(root.path + "/")
        guard insideRoot || allowExternalDirectory else { throw BuildToolError("Source directory escapes checkout") }
        let entries: [URL]
        if insideRoot, fm.fileExists(atPath: root.appendingPathComponent(".git").path) {
            let relative = directory.path == root.path ? "." : String(directory.path.dropFirst(root.path.count + 1))
            entries = try run(["git", "-C", root.path, "--literal-pathspecs", "ls-files", "-z", "--", relative], capture: true)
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
}
