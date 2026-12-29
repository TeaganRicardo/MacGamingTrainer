#if os(macOS)
import Foundation
import CryptoKit
import Darwin

/// Host-only asset catalog and bundle metadata tools. No interpreter is needed.
enum BuildAssets {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
    static let fm = FileManager.default

    static func run(_ command: String, _ args: [String]) throws -> Bool {
        switch command {
        case "compile-app-assets", "asset-catalog":
            guard args.count == 7 else { throw Failure("compile-app-assets expects actool, catalog, resources, info, sdk, minimum and accent") }
            try compileAssets(args)
        case "patch-info-plist":
            try patchInfo(args)
        default: return false
        }
        return true
    }

    static func url(_ path: String) -> URL { URL(fileURLWithPath: path).standardizedFileURL }
    static func sha(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func fileHash(_ path: URL) throws -> String { sha(try Data(contentsOf: path)) }
    static func isFile(_ path: URL) -> Bool {
        var directory = ObjCBool(false)
        return fm.fileExists(atPath: path.path, isDirectory: &directory) && !directory.boolValue
    }
    static func resolvedPath(_ path: URL) -> String {
        guard let resolved = realpath(path.path, nil) else { return path.resolvingSymlinksInPath().path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    static func files(_ root: URL) -> [URL] {
        guard let names = try? fm.subpathsOfDirectory(atPath: root.path) else { return [] }
        return names.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.map { root.appendingPathComponent($0) }.filter(isFile)
    }
    static func relative(_ path: URL, to root: URL) -> String { String(path.path.dropFirst(root.path.count + 1)) }
    static func plist(_ path: URL) throws -> [String: Any] {
        guard let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: path), options: [], format: nil) as? [String: Any] else {
            throw Failure("Expected a dictionary plist: \(path.path)")
        }
        return value
    }
    static func invoke(_ executable: URL, _ arguments: [String], environment: [String: String]? = nil) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit && process.terminationStatus == 0 else {
            throw Failure("\(executable.lastPathComponent) failed (\(process.terminationStatus))")
        }
    }

    // Python json.dumps defaults are part of the existing v2 cache identity.
    // Preserve spaces, ASCII escaping and surrogate pairs for cross-language hits.
    static func jsonString(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 34: result += "\\\""
            case 92: result += "\\\\"
            case 8: result += "\\b"
            case 9: result += "\\t"
            case 10: result += "\\n"
            case 12: result += "\\f"
            case 13: result += "\\r"
            case 32...126: result.unicodeScalars.append(scalar)
            case 0...0xffff: result += String(format: "\\u%04x", scalar.value)
            default:
                let value = scalar.value - 0x10000
                result += String(format: "\\u%04x\\u%04x", 0xd800 + (value >> 10), 0xdc00 + (value & 0x3ff))
            }
        }
        return result + "\""
    }
    static func jsonArray(_ values: [String]) -> String { "[" + values.joined(separator: ", ") + "]" }
    static func receipt(_ root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        for path in [root.appendingPathComponent("info.plist")] + files(root.appendingPathComponent("resources")) where isFile(path) {
            result[relative(path, to: root)] = try fileHash(path)
        }
        return result
    }
    static func validateAssets(_ resources: URL, _ info: URL, _ accent: String) throws {
        guard isFile(resources.appendingPathComponent("Assets.car")) else { throw Failure("Asset catalog compilation produced no Assets.car.") }
        guard try plist(info)["NSAccentColorName"] as? String == accent else {
            throw Failure("Asset catalog compilation did not declare the application accent color.")
        }
    }
    static func copyFile(_ source: URL, _ destination: URL) throws {
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.copyItem(at: source, to: destination)
        let attributes = try fm.attributesOfItem(atPath: source.path)
        var preserved: [FileAttributeKey: Any] = [:]
        for key in [FileAttributeKey.posixPermissions, .modificationDate] { preserved[key] = attributes[key] }
        try fm.setAttributes(preserved, ofItemAtPath: destination.path)
    }
    static func copyTree(_ source: URL, _ destination: URL) throws {
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            let target = destination.appendingPathComponent(child.lastPathComponent)
            var isDirectory = ObjCBool(false)
            if fm.fileExists(atPath: child.path, isDirectory: &isDirectory), isDirectory.boolValue {
                try copyTree(child, target)
            } else {
                try copyFile(child, target)
            }
        }
        let attrs = try fm.attributesOfItem(atPath: source.path)
        try fm.setAttributes([.posixPermissions: attrs[.posixPermissions]!, .modificationDate: attrs[.modificationDate]!], ofItemAtPath: destination.path)
    }
    static func compileAssets(_ args: [String]) throws {
        let actool = url(args[0]), catalog = url(args[1]), resources = url(args[2]), info = url(args[3]), sdk = url(args[4])
        let minimum = args[5], accent = args[6]
        let settings = ["--platform", "macosx", "--minimum-deployment-target", minimum, "--accent-color", accent]
        func compile(_ outputs: URL, _ metadata: URL) throws {
            var env = ProcessInfo.processInfo.environment
            env["SDKROOT"] = sdk.path
            try invoke(actool, [catalog.path, "--compile", outputs.path] + settings + ["--output-partial-info-plist", metadata.path, "--errors", "--warnings", "--output-format", "human-readable-text"], environment: env)
            try validateAssets(outputs, metadata, accent)
        }
        guard let directory = ProcessInfo.processInfo.environment["MGT_BUILD_APP_ASSET_CACHE_DIR"], !directory.isEmpty else {
            try compile(resources, info)
            return
        }
        let inputs = try files(catalog).map { path in
            jsonArray([jsonString(relative(path, to: catalog)), jsonString(try fileHash(path))])
        }
        let material = jsonArray([
            "2", jsonString(catalog.lastPathComponent), jsonString(resolvedPath(actool)), jsonString(try fileHash(actool)),
            jsonString(resolvedPath(sdk)), jsonString(ProcessInfo.processInfo.environment["MGT_BUILD_APP_ASSET_TOOLCHAIN"] ?? ""),
            jsonArray(settings.map(jsonString)), jsonArray(inputs)
        ])
        let cache = url(directory)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let key = sha(Data(material.utf8))
        let entry = cache.appendingPathComponent(key)
        // Keep one stable lock inode per key, outside the replaceable entry.
        // A repair must not remove another build's files mid-copy.
        let lock = open(cache.appendingPathComponent(".\(key).lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o666)
        guard lock >= 0 else { throw Failure("Cannot open asset cache lock: \(String(cString: strerror(errno)))") }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            if errno != EINTR { throw Failure("Cannot acquire asset cache lock: \(String(cString: strerror(errno)))") }
        }

        let compiled = entry.appendingPathComponent("resources"), metadata = entry.appendingPathComponent("info.plist")
        var hit = false
        do {
            try validateAssets(compiled, metadata, accent)
            let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: entry.appendingPathComponent("receipt.json"))) as? [String: String]
            hit = try expected == receipt(entry)
        } catch { hit = false }
        if !hit {
            if fm.fileExists(atPath: entry.path) { try fm.removeItem(at: entry) }
            let staging = cache.appendingPathComponent(".asset-" + UUID().uuidString)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: staging) }
            let staged = staging.appendingPathComponent("entry"), outputs = staged.appendingPathComponent("resources")
            try fm.createDirectory(at: outputs, withIntermediateDirectories: true)
            try compile(outputs, staged.appendingPathComponent("info.plist"))
            let bytes = try JSONSerialization.data(withJSONObject: receipt(staged), options: [.sortedKeys])
            try bytes.write(to: staged.appendingPathComponent("receipt.json"))
            try fm.moveItem(at: staged, to: entry)
        }
        try copyTree(compiled, resources)
        try copyFile(metadata, info)
        print("MGT_APP_ASSET_CACHE \(hit ? "hit" : "miss")")
    }
}
#endif
