import Foundation

// Cache material stays identical across the old and new callers.
enum Cache {
    static let fm = FileManager.default
    static func toolchain(_ env: [String: String]) throws -> Object {
        let path = env["PATH"] ?? ""
        let developer = trim(env["DEVELOPER_DIR"] ?? "")
        let requestedSDK = trim(env["SDKROOT"] ?? "")
        guard let swiftc = path.split(separator: ":", omittingEmptySubsequences: false)
            .map({ $0.isEmpty ? "swiftc" : "\($0)/swiftc" })
            .first(where: { fm.isExecutableFile(atPath: $0) && (try? fm.attributesOfItem(atPath: $0)[.type]) as? FileAttributeType != .typeDirectory }) else {
            throw EvidenceError("swiftc required")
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
    static func walk(_ folder: String, recurse: Bool = true, suffix: String = "") throws -> [String] {
        guard isDirectory(folder) else { return [] }
        var files: [String] = []
        for name in try fm.contentsOfDirectory(atPath: folder) {
            let path = folder + "/" + name
            let type = try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType
            if type == .typeDirectory && recurse { files += try walk(path, suffix: suffix) }
            else if (suffix.isEmpty || path.hasSuffix(suffix)) && isFile(path) { files.append(path) }
        }
        return files
    }
    static func fingerprint(_ pieces: [String], namedFile: (String) -> Bool) throws -> String {
        let folder = fm.temporaryDirectory.appendingPathComponent("mgt-ci-key-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let spool = folder.appendingPathComponent("bytes")
        try Data().write(to: spool)
        let writer = try FileHandle(forWritingTo: spool)
        do {
            for piece in pieces {
                try writer.write(contentsOf: Data(piece.utf8) + Data([0]))
                if namedFile(piece) {
                    let reader = try FileHandle(forReadingFrom: URL(fileURLWithPath: piece))
                    defer { try? reader.close() }
                    while let block = try reader.read(upToCount: 1_048_576), !block.isEmpty { try writer.write(contentsOf: block) }
                    try writer.write(contentsOf: Data([0]))
                }
            }
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }
        let reader = try FileHandle(forReadingFrom: spool)
        defer { try? reader.close() }
        #if os(macOS)
        let digest = try text(command(["shasum", "-a", "256"], input: reader))
        #else
        let digest = try text(command(["sha256sum"], input: reader))
        #endif
        let prefix = String(digest.prefix(16))
        try require(matches("[0-9a-f]{16}", prefix), "Invalid digest output")
        return prefix
    }
    static func digest(_ platform: String, _ scopes: [String]) throws -> [String] {
        func base(_ scope: String) -> String { scope == "core" ? "ContractFixtures/reference_module" : "Modules/" + scope }
        try require(!scopes.isEmpty && scopes.allSatisfy { matches("[A-Za-z0-9_-]+", $0) }, "Invalid cache scope")
        if platform == "macos" {
            var elements: [String] = [], files: Set<String> = []
            for scope in scopes {
                elements.append(scope)
                for sub in ["module.json", "frontend", "worker", "commands.json", "tests"] {
                    let path = base(scope) + "/" + sub
                    let entries = isFile(path) ? [path] : try walk(path).sorted(by: pathOrder)
                    elements += entries
                    files.formUnion(entries)
                }
            }
            return ["scopes=" + (try fingerprint(elements, namedFile: files.contains))]
        }
        try require(platform == "linux", "Invalid cache platform")
        var inputs = ["tests/swift_fixture_layout.py", "tests/swiftpm_offline_fixture.py", "tests/swiftpm_fixture_builder.swift", "tests/swift_test_toolchain.py",
                      "Sources/Core/Runtime/GameModuleDescriptor.swift"]
        inputs += ["Package.swift"] + ["BuildManifest.swift", "Manifest.swift", "ModuleManifestContract.swift", "MetadataJSON.swift", "SupportedBuild.swift"]
            .map { "Tools/BuildSupport/" + $0 }
        inputs += try walk("Tools/BindingGenerator", suffix: ".swift")
        inputs += try walk("Sources/Core", suffix: ".swift")
        var recipes: [String] = []
        for scope in scopes {
            inputs.append(base(scope) + "/module.json")
            inputs += try walk(base(scope) + "/frontend", suffix: ".swift")
            if scope == "core" {
                recipes += try walk("tests", recurse: false, suffix: ".py")
                recipes += try walk("tests/fixtures", suffix: ".swift")
            } else {
                recipes += ["tests/module_contract_helpers.py"] + (try walk(base(scope) + "/tests", suffix: ".py"))
                recipes += try walk(base(scope) + "/tests", suffix: ".swift")
                recipes.append(base(scope) + "/tests/swiftpm-test-contracts.json")
            }
        }
        return try [("inputs", inputs), ("recipes", recipes)].map { key, paths in
            key + "=" + (try fingerprint(Set(paths).filter(isFile).sorted(by: order), namedFile: { _ in true }))
        }
    }
}
