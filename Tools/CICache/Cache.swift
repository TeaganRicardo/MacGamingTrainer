import Foundation
#if os(macOS)
import CryptoKit
#endif

// The Actions archive key scopes a restore. The compiler still validates each cached product.
enum Cache {
    static let fm = FileManager.default
    static func toolchain(_ env: [String: String]) throws -> Object {
        let path = env["PATH"] ?? ""
        let developer = trim(env["DEVELOPER_DIR"] ?? "")
        let requestedSDK = trim(env["SDKROOT"] ?? "")
        guard let swiftc = path.split(separator: ":", omittingEmptySubsequences: false)
            .map({ $0.isEmpty ? "swiftc" : "\($0)/swiftc" })
            .first(where: { fm.isExecutableFile(atPath: $0) && (try? fm.attributesOfItem(atPath: $0)[.type]) as? FileAttributeType != .typeDirectory }) else {
            throw CacheError("swiftc required")
        }
        var child: [String: String] = [:]
        if !path.isEmpty { child["PATH"] = path }
        if !developer.isEmpty { child["DEVELOPER_DIR"] = developer }
        var sdk = "", sdkVersion = "", xcrunSwiftc = ""
        if !requestedSDK.isEmpty && !requestedSDK.hasPrefix("/Library/Developer/CommandLineTools/") {
            child["SDKROOT"] = requestedSDK
            sdk = requestedSDK
        }
        let version = try trim(text(command([swiftc, "--version"], environment: child, mergeError: true)))
        let arch = try trim(text(command(["uname", "-m"])))
        if try trim(text(command(["uname", "-s"]))) == "Darwin" {
            func xcrun(_ args: [String]) -> String? { try? trim(text(command(["xcrun"] + args, environment: child))) }
            xcrunSwiftc = xcrun(["--find", "swiftc"]) ?? ""
            if sdk.isEmpty { sdk = xcrun(["--sdk", "macosx", "--show-sdk-path"]) ?? requestedSDK }
            if sdk.isEmpty { sdk = requestedSDK }
            sdkVersion = xcrun(["--sdk", sdk.isEmpty ? "macosx" : sdk, "--show-sdk-version"]) ?? ""
        }
        return ["request": [swiftc, requestedSDK, developer, path], "identity": [
            "swiftc": swiftc, "resolved_swiftc": canonicalPath(swiftc), "xcrun_swiftc": xcrunSwiftc,
            "swiftc_version": version, "sdk_path": sdk, "sdk_version": sdkVersion,
            "developer_dir": developer, "arch": arch,
        ]]
    }

    static func pathOrder(_ a: String, _ b: String) -> Bool {
        a.split(separator: "/").map(String.init).lexicographicallyPrecedes(b.split(separator: "/").map(String.init), by: order)
    }
    static func isFile(_ path: String) -> Bool {
        // is_file follows the final symlink, pathlib's recursive walk does not follow directory links.
        (try? fm.attributesOfItem(atPath: canonicalPath(path))[.type]) as? FileAttributeType == .typeRegular
    }
    static func isDirectory(_ path: String) -> Bool {
        (try? fm.attributesOfItem(atPath: canonicalPath(path))[.type]) as? FileAttributeType == .typeDirectory
    }
    static func walk(_ folder: String) throws -> [String] {
        guard isDirectory(folder) else { return [] }
        var files: [String] = []
        for name in try fm.contentsOfDirectory(atPath: folder) {
            let path = folder + "/" + name
            let type = try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType
            if type == .typeDirectory { files += try walk(path) }
            else if isFile(path) { files.append(path) }
        }
        return files
    }
    static func fingerprint(_ pieces: [String], namedFile: (String) -> Bool) throws -> String {
        func feed(_ write: (Data) throws -> Void) throws {
            for piece in pieces {
                try write(Data(piece.utf8) + Data([0]))
                if namedFile(piece) {
                    let reader = try FileHandle(forReadingFrom: URL(fileURLWithPath: piece))
                    defer { try? reader.close() }
                    while let block = try reader.read(upToCount: 1_048_576), !block.isEmpty { try write(block) }
                    try write(Data([0]))
                }
            }
        }
        #if os(macOS)
        var hash = SHA256()
        try feed { hash.update(data: $0) }
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        #else
        let folder = fm.temporaryDirectory.appendingPathComponent("mgt-ci-key-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let spool = folder.appendingPathComponent("bytes")
        try Data().write(to: spool)
        let writer = try FileHandle(forWritingTo: spool)
        do {
            try feed { try writer.write(contentsOf: $0) }
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }
        let reader = try FileHandle(forReadingFrom: spool)
        defer { try? reader.close() }
        let digest = try text(command(["sha256sum"], input: reader))
        let prefix = String(digest.prefix(16))
        try require(matches("[0-9a-f]{16}", prefix), "Invalid digest output")
        return prefix
        #endif
    }
    // Shared tests invalidate every scope's archive. Keep this cache inventory
    // separate from workflow commands that actually execute a test fixture.
    static func sharedTests() throws -> String {
        let checkout = canonicalPath(".") + "/"
        var pieces: [String] = [], files = Set<String>()
        func visit(_ path: String, ancestors: Set<String>) throws {
            var attributes = try fm.attributesOfItem(atPath: path)
            let resolved = canonicalPath(path)
            try require(resolved.hasPrefix(checkout), "Shared test input outside checkout: \(path)")
            if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                pieces.append("link:\(path)")
                pieces.append("target:" + (try fm.destinationOfSymbolicLink(atPath: path)))
                pieces.append("resolved:" + resolved.dropFirst(checkout.count))
                attributes = try fm.attributesOfItem(atPath: resolved)
            }
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory:
                try require(!ancestors.contains(resolved), "Shared test directory cycle at \(path)")
                pieces.append("directory:\(path)")
                let nested = ancestors.union([resolved])
                for child in try fm.contentsOfDirectory(atPath: path).sorted(by: order) {
                    try visit(path + "/" + child, ancestors: nested)
                }
            case .typeRegular:
                let size: NSNumber = try checked(attributes[.size], "Missing size for \(path)")
                let mode: NSNumber = try checked(attributes[.posixPermissions], "Missing permissions for \(path)")
                pieces.append("executable:\(mode.intValue & 0o111 != 0)")
                pieces.append("bytes:\(size)")
                pieces.append(path)
                files.insert(path)
            default: throw CacheError("Missing or unsupported shared test input: \(path)")
            }
        }
        for name in ["fixtures", "SwiftPMPlugins", "swift_build.py", "swift_test_toolchain.py"] {
            try visit("tests/" + name, ancestors: [])
        }
        return try fingerprint(pieces, namedFile: files.contains)
    }
    static func digest(_ platform: String, _ scopes: [String]) throws -> [String] {
        try require(platform == "macos", "Invalid cache platform")
        try require(!scopes.isEmpty && scopes.allSatisfy { ["@native", "@tool", "@sdk"].contains($0) || matches("[A-Za-z0-9_-]+", $0) }, "Invalid cache scope")
        var elements: [String] = [], files: Set<String> = []
        for scope in scopes {
            elements.append(scope)
            if scope.hasPrefix("@") { continue }
            let paths: [String]
            if scope == "core" {
                paths = ["module.json", "worker", "commands.json", "resources", "tests"].map {
                    "ContractFixtures/reference_module/" + $0
                } + ["ContractFixtures/reference_pack"]
            } else {
                paths = ["module.json", "commands.json", "workbench.json", "worker", "presentation",
                         "native", "data", "runtime", "signing", "resources", "tests"].map {
                    "Modules/" + scope + "/" + $0
                }
            }
            for path in paths {
                let entries = isFile(path) ? [path] : try walk(path).sorted(by: pathOrder)
                elements += entries
                files.formUnion(entries)
            }
        }
        return ["scopes=" + (try fingerprint(elements, namedFile: files.contains))]
    }
}
