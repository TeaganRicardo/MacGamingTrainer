import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The App publication transaction is independent of the platform signing
/// tools. Production supplies real metadata cleanup and signature checks;
/// disposable tests exercise the same filesystem rollback on either platform.
enum AppPublication {
    private static var files: FileManager { .default }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func posixFailure(_ path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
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

    private static func copyApp(_ source: String, _ destination: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cp")
        process.arguments = ["-pR", source, destination]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        _ = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure("/bin/cp failed (\(process.terminationStatus))")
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

    static func publish(
        source: URL, dist: URL, name: String,
        cleanSigningMetadata: (URL, URL) throws -> Void,
        verifySignature: (String) throws -> Void,
        copy: (String, String) throws -> Void = copyApp,
        renamePath: (String, String) -> Int32 = { rename($0, $1) }
    ) throws {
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
        try copy(source.path, candidate)
        let candidateURL = URL(fileURLWithPath: candidate).standardizedFileURL
        try cleanSigningMetadata(candidateURL, candidateURL.deletingLastPathComponent())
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
            guard renamePath(destination, previous) == 0 else { throw posixFailure(previous) }
        }
        do {
            guard renamePath(candidate, destination) == 0 else { throw posixFailure(destination) }
            try verifySignature(destination)
            guard try moduleID(destination) == selectedGame else { throw Failure("Published app selected-module identity changed during publication.") }
            try requireSameDirectory()
        } catch {
            let originalError = error
            do {
                let current = URL(fileURLWithPath: destination)
                if exists(current), (try? files.attributesOfItem(atPath: destination)[.type] as? FileAttributeType) != .typeSymbolicLink {
                    guard renamePath(destination, "\(temporary)/\(name).failed.app") == 0 else { throw posixFailure(destination) }
                }
                if hadPrevious, renamePath(previous, destination) != 0 { throw posixFailure(previous) }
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
}
