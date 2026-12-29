import Foundation
import Dispatch

struct HandoffError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

enum ReleaseArchiveProof {
    static func command(_ args: [String]) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        // This file also builds in the standalone handoff verifier, without
        // BuildIO. Observe exit before launch to avoid Linux run-loop polling.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw HandoffError("\(args.joined(separator: " ")) failed (\(process.terminationStatus))")
        }
        return bytes
    }

    static func plist(_ bytes: Data) throws -> [String: Any] {
        guard let result = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] else {
            throw HandoffError("Expected a plist dictionary")
        }
        return result
    }

    static func match(_ actual: [String: Any], _ expected: [String: Any]) throws {
        for key in expected.keys.sorted() {
            guard let required = expected[key] as? NSObject, let found = actual[key] as? NSObject, found.isEqual(required) else {
                throw HandoffError("\(key): expected \(expected[key]!), got \(actual[key].map(String.init(describing:)) ?? "<missing>")")
            }
        }
    }

    /// Hash and read one private snapshot, not two potentially different files at the input path.
    static func snapshot(_ source: URL, at destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw HandoffError("Could not stage input ZIP")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while let block = try input.read(upToCount: 1_048_576), !block.isEmpty { try output.write(contentsOf: block) }
    }

    static func archiveMember(_ name: String, in archive: URL) throws -> Data {
        // Info-ZIP uses wildcard member names. Quote metacharacters for an exact lookup.
        let pattern = name.map { "\\*?[]".contains($0) ? "\\" + String($0) : String($0) }.joined()
        let members = try command(["unzip", "-Z1", archive.path, pattern])
        guard members == Data((name + "\n").utf8) else { throw HandoffError("Expected one \(name) in the inner App ZIP") }
        return try command(["unzip", "-p", archive.path, pattern])
    }

    /// Check metadata extracted from the same private, digest-verified ZIP.
    /// The caller supplies the product/version/selection from its trusted source.
    static func verify(_ archiveURL: URL, checksum: String, appName: String,
                       expectedInfo: [String: Any], expectedIdentity: [String: Any], modules: [String]) throws -> String {
        let contents = "\(appName).app/Contents"
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("mgt-handoff-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let archive = scratch.appendingPathComponent("candidate.zip")
        try snapshot(archiveURL, at: archive)
        let hashLine = String(decoding: try command(["shasum", "-a", "256", archive.path]), as: UTF8.self)
        let digest = String(hashLine.split(whereSeparator: \.isWhitespace).first ?? "")
        guard digest == checksum else { throw HandoffError("Inner ZIP SHA-256 mismatch: got \(digest)") }

        let info = try plist(archiveMember("\(contents)/Info.plist", in: archive))
        guard let identity = info["MGTBuildIdentity"] as? [String: Any] else {
            throw HandoffError("Missing or invalid MGTBuildIdentity")
        }
        try match(info, expectedInfo)
        try match(identity, expectedIdentity)
        guard try MGTMetadataJSON.decode(archiveMember("\(contents)/Resources/GAME_MODULES.json", in: archive)) as? [String] == modules else {
            throw HandoffError("GAME_MODULES.json differs from the expected product selection")
        }
        return digest
    }
}
