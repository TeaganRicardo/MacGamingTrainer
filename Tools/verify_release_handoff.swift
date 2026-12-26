import Foundation

struct HandoffError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func command(_ args: [String]) throws -> Data {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    try process.run()
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw HandoffError("\(args.joined(separator: " ")) failed (\(process.terminationStatus))")
    }
    return bytes
}

func plist(_ bytes: Data) throws -> [String: Any] {
    guard let result = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] else {
        throw HandoffError("Expected a plist dictionary")
    }
    return result
}

func value<T>(_ dictionary: [String: Any], _ key: String) throws -> T {
    guard let result = dictionary[key] as? T else { throw HandoffError("Missing or invalid \(key)") }
    return result
}

func match(_ actual: [String: Any], _ expected: [String: Any]) throws {
    for key in expected.keys.sorted() {
        guard let required = expected[key] as? NSObject, let found = actual[key] as? NSObject, found.isEqual(required) else {
            throw HandoffError("\(key): expected \(expected[key]!), got \(actual[key].map(String.init(describing:)) ?? "<missing>")")
        }
    }
}

/// Hash and read one private snapshot, not two potentially different files at the input path.
func snapshot(_ source: URL, at destination: URL) throws {
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
        throw HandoffError("Could not stage input ZIP")
    }
    let output = try FileHandle(forWritingTo: destination)
    defer { try? output.close() }
    while let block = try input.read(upToCount: 1_048_576), !block.isEmpty { try output.write(contentsOf: block) }
}

func archiveMember(_ name: String, in archive: URL) throws -> Data {
    // Info-ZIP uses wildcard member names. Quote metacharacters for an exact lookup.
    let pattern = name.map { "\\*?[]".contains($0) ? "\\" + String($0) : String($0) }.joined()
    let members = try command(["unzip", "-Z1", archive.path, pattern])
    guard members == Data((name + "\n").utf8) else { throw HandoffError("Expected one \(name) in the inner App ZIP") }
    return try command(["unzip", "-p", archive.path, pattern])
}

func verify(_ path: String, revision: String, checksum: String) throws -> [String: Any] {
    guard revision.range(of: #"\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z"#, options: .regularExpression) != nil else {
        throw HandoffError("Use the full candidate commit SHA")
    }
    func source(_ name: String) throws -> Data { try command(["git", "cat-file", "blob", "\(revision):\(name)"]) }
    guard let product = try MGTMetadataJSON.decode(source("app.json")) as? [String: Any] else {
        throw HandoffError("Invalid app.json")
    }
    let version = try plist(source("Info.plist"))
    let app: [String: Any] = try value(product, "app")
    let appName: String = try value(app, "displayName")
    let modules: [String] = try value(product, "modules")
    let architectures: [String] = try value(product, "architectures")
    let minimum: String = try value(product, "minimumMacOS")
    let contents = "\(appName).app/Contents"

    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent("mgt-handoff-" + UUID().uuidString)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: scratch) }
    let archive = scratch.appendingPathComponent("candidate.zip")
    try snapshot(URL(fileURLWithPath: path), at: archive)
    let hashLine = String(decoding: try command(["shasum", "-a", "256", archive.path]), as: UTF8.self)
    let digest = String(hashLine.split(whereSeparator: \.isWhitespace).first ?? "")
    guard digest == checksum else { throw HandoffError("Inner ZIP SHA-256 mismatch: got \(digest)") }

    let info = try plist(archiveMember("\(contents)/Info.plist", in: archive))
    let identity: [String: Any] = try value(info, "MGTBuildIdentity")
    try match(info, [
        "CFBundleShortVersionString": try value(version, "CFBundleShortVersionString") as Any,
        "CFBundleVersion": try value(version, "CFBundleVersion") as Any,
        "CFBundleIdentifier": try value(app, "bundleIdentifier") as String,
        "LSMinimumSystemVersion": minimum,
        "LSArchitecturePriority": architectures,
    ])
    try match(identity, [
        "sourceRevision": revision, "sourceState": "clean", "origin": "ci",
        "productSelection": modules.isEmpty ? "core-only" : "all", "moduleIDs": modules,
    ])
    guard try MGTMetadataJSON.decode(archiveMember("\(contents)/Resources/GAME_MODULES.json", in: archive)) as? [String] == modules else {
        throw HandoffError("GAME_MODULES.json differs from app.json")
    }
    return [
        "revision": revision, "sha256": digest,
        "version": try value(info, "CFBundleShortVersionString") as Any,
        "build": try value(info, "CFBundleVersion") as Any,
        "architectures": architectures, "minimumMacOS": minimum, "modules": modules,
    ]
}

@main enum ReleaseHandoff {
    static let usage = "usage: bash Tools/verify_release_handoff.sh ZIP --revision TESTED_COMMIT --sha256 TESTED_INNER_SHA256"

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            var position = 0, options: [String: String] = [:]
            var archive: String?, positionalOnly = false
            while position < arguments.count {
                let arg = arguments[position]
                position += 1
                if !positionalOnly && (arg == "--help" || arg == "-h") { print(usage); return }
                if !positionalOnly && arg == "--" { positionalOnly = true; continue }
                if !positionalOnly && arg.hasPrefix("-") {
                    let pair = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let option = String(pair[0])
                    guard ["--revision", "--sha256"].contains(option) else { throw HandoffError(usage) }
                    if pair.count == 2 { options[option] = String(pair[1]) }
                    else {
                        guard position < arguments.count else { throw HandoffError(usage) }
                        options[option] = arguments[position]
                        position += 1
                    }
                } else {
                    guard archive == nil else { throw HandoffError(usage) }
                    archive = arg
                }
            }
            guard let archive, let revision = options["--revision"], let checksum = options["--sha256"] else { throw HandoffError(usage) }
            let receipt = try verify(archive, revision: revision, checksum: checksum)
            let bytes = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: bytes, as: UTF8.self))
        } catch {
            FileHandle.standardError.write(Data("Release handoff: \(error)\n".utf8))
            exit(2)
        }
    }
}
