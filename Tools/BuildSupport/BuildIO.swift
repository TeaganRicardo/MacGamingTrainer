import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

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
        try MGTProductInputPaths.sourceFiles(root: root, directory: directory, allowExternalDirectory: allowExternalDirectory) {
            try run($0, capture: true)
        }
    }
}
