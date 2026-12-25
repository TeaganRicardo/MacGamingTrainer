import Foundation

struct RoutingFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Lane: Encodable {
    let name: String
    let scopes: [String]
}

struct Plan: Encodable {
    /// Portable (Linux) scopes.
    let scopes: [String]
    /// App builds in order: "all" is the unified App, a module id its diagnostic App.
    let apps: [String]
    /// macOS test lanes.
    let lanes: [Lane]
    /// Whether the native speed preview runs.
    let preview: Bool
    let reason: String
}

struct Change {
    let path: String
    /// The file's Git blobs at the base and at HEAD, without a side where it is missing.
    let blobs: [String]
}

/// Plans CI from the folders of the changed files. It never searches for users of a file:
/// what is not clearly owned by one scope runs every scope.
struct Router {
    let root: URL
    let discovery: String
    let modules: [String]
    /// Files each module's App ships, relative to the module. No entry if its manifest is unreadable.
    let packaged: [String: Set<String>]
    let env = ProcessInfo.processInfo.environment
    var allScopes: [String] { ["core"] + modules }

    static let linuxOnlyFiles: Set<String> = [
        ".github/workflows/linux-contracts.yml", "Tools/run_linux_checks.sh",
        "Tools/python_static_checks.py", "Tools/python_static_requirements.txt",
    ]

    init(root: URL, discovery: String) throws {
        self.root = root
        self.discovery = discovery
        modules = try MGTBuildManifest.discoverModuleIDs(root: root)
        var packaged: [String: Set<String>] = [:]
        for module in modules {
            packaged[module] = try? Self.packagedFiles(root.appendingPathComponent("Modules/\(module)"))
        }
        self.packaged = packaged
    }

    static func packagedFiles(_ module: URL) throws -> Set<String> {
        let raw = try MGTBuildManifest.json(module.appendingPathComponent("module.json"))
        var files = Set<String>()
        for value in try MGTBuildManifest.array(raw["appResources"], "appResources") {
            let row = try MGTBuildManifest.object(value, "appResources entry")
            let source = try MGTBuildManifest.resourceSource(row["source"], build: raw["supportedBuild"] as? MGTBuildManifest.Object)
            let target = try MGTBuildManifest.resolved(module, source, "source")
            files.insert(source)
            files.insert(MGTBuildManifest.repoRelative(target, module.resolvingSymlinksInPath()))
        }
        return files
    }

    func command(_ arguments: [String]) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RoutingFailure("\(arguments[0]) exited \(process.terminationStatus)")
        }
        return data
    }

    func changes(since base: String) throws -> [Change] {
        let data = try command(["git", "diff", "--no-ext-diff", "--no-renames", "--raw", "--no-abbrev", "-z",
                                "\(base)^{commit}", "HEAD", "--"])
        guard let text = String(data: data, encoding: .utf8) else { throw RoutingFailure("invalid UTF-8 in git diff") }
        let fields = text.split(separator: "\0")
        guard fields.count.isMultiple(of: 2) else { throw RoutingFailure("invalid git diff") }
        return try stride(from: 0, to: fields.count, by: 2).map { index in
            let path = String(fields[index + 1])
            // :<old mode> <new mode> <old blob> <new blob> <status>
            let entry = fields[index].dropFirst().split(separator: " ").map(String.init)
            guard entry.count == 5 else { throw RoutingFailure("invalid git diff") }
            // A link can redirect files that this diff does not list.
            if entry[0] == "120000" || entry[1] == "120000" { throw RoutingFailure("symbolic link changed at \(path)") }
            return Change(path: path, blobs: entry[2...3].filter { !$0.allSatisfy { $0 == "0" } })
        }
    }

    // MARK: What a path is

    func owner(_ path: String) -> String? {
        modules.first { path.hasPrefix("Modules/\($0)/") }
    }

    func isPackaged(_ path: String) -> Bool {
        guard let module = owner(path) else { return false }
        return packaged[module]?.contains(String(path.dropFirst("Modules/\(module)/".count))) ?? true
    }

    /// Documentation that no build or test reads.
    func isDocumentation(_ path: String) -> Bool {
        guard path.hasSuffix(".md") else { return false }
        if let module = owner(path) { return path.hasPrefix("Modules/\(module)/evidence/") && !isPackaged(path) }
        return path == "README.md" || path == "AGENTS.md" || path.hasPrefix("docs/")
    }

    /// A test or test input that no App ships.
    func isTestFile(_ path: String) -> Bool {
        guard let module = owner(path) else { return path.hasPrefix("tests/") }
        return path.hasPrefix("Modules/\(module)/tests/") && !isPackaged(path)
    }

    static func isEntrypoint(_ path: String, in folder: String) -> Bool {
        path.hasPrefix(folder + "/test_") && path.hasSuffix(".py") && !path.dropFirst(folder.count + 1).contains("/")
    }

    /// Whether macOS test lanes or Apps depend on a change. The preview has its own rule.
    func affectsMac(_ change: Change) throws -> Bool {
        let path = change.path
        if isDocumentation(path) || path.hasPrefix("docs/") || path.hasPrefix("tests/native_speed_preview/")
            || Self.linuxOnlyFiles.contains(path) { return false }
        let tests = owner(path).map { "Modules/\($0)/tests" } ?? "tests"
        guard isTestFile(path), Self.isEntrypoint(path, in: tests) else { return true }
        return try change.blobs.contains { try declaresMac($0) }
    }

    /// The header rule of Tools/test_platform.swift: a test without the header runs only on Linux.
    func declaresMac(_ blob: String) throws -> Bool {
        let source = String(decoding: try command(["git", "cat-file", "blob", blob]), as: UTF8.self)
        let lines = source.split(maxSplits: 2, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let header: Substring? = lines[0].hasPrefix("#!") ? lines.dropFirst().first : lines[0]
        return header?.hasPrefix("# mgt-test:") == true
    }

    // MARK: What a set of paths needs

    func scopes(for paths: [String]) -> (names: [String], reason: String) {
        if let shared = paths.first(where: { owner($0) == nil && !Self.isEntrypoint($0, in: "tests") }) {
            return (allScopes, "every scope for \(shared)")
        }
        let touched = Set(paths.map { owner($0) ?? "core" })
        let names = allScopes.filter { touched.contains($0) }
        return (names, names.isEmpty ? "nothing" : names.joined(separator: ", "))
    }

    func apps(for paths: [String], products: [String]) -> [String] {
        let inputs = paths.filter { !isTestFile($0) }
        if inputs.isEmpty { return [] }
        let owners = Set(inputs.map { owner($0) ?? "" })
        if owners.count == 1, let module = owners.first, products.contains(module) { return [module] }
        // On a pull request the unified App covers every module, unless the build script itself changed.
        let unifiedOnly = env["GITHUB_EVENT_NAME"] == "pull_request" && !inputs.contains("build.sh")
        return ["all"] + (unifiedOnly ? [] : products)
    }

    /// One Mac for up to 600 estimated seconds of tests, otherwise two balanced ones.
    func lanes(for scopes: [String]) throws -> [Lane] {
        if scopes.isEmpty { return [] }
        let output = try command(["bash", discovery, "--macos-weights"] + scopes)
        let seconds = try JSONDecoder().decode([String: Int].self, from: output)
        let active = scopes.filter { seconds[$0] != nil }
        if active.isEmpty { return [] }
        var groups = [active]
        if active.count > 1, active.reduce(0, { $0 + seconds[$1]! }) > 600 {
            var totals = [0, 0]
            groups = [[], []]
            for scope in active.sorted(by: { seconds[$0]! == seconds[$1]! ? $0 < $1 : seconds[$0]! > seconds[$1]! }) {
                let lighter = totals[0] <= totals[1] ? 0 : 1
                groups[lighter].append(scope)
                totals[lighter] += seconds[scope]!
            }
            if !groups[0].contains(active[0]) { groups.swapAt(0, 1) }
        }
        return groups.map { group in
            let names = active.filter { group.contains($0) }
            return Lane(name: names.joined(separator: "+"), scopes: names)
        }
    }

    func plan(base: String) throws -> Plan {
        for module in modules {
            let path = "docs/reference/\(module)"
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
                throw RoutingFailure("\(path): game-specific reference belongs under Modules/\(module)/")
            }
        }
        let product = try MGTBuildManifest.json(root.appendingPathComponent("app.json"))
        guard let products = product["modules"] as? [String], !products.isEmpty,
              Set(products).count == products.count, Set(products).isSubset(of: modules) else {
            throw RoutingFailure("app.json must declare unique, discoverable product modules")
        }

        let full = env["MGT_CI_FULL"] == "1"
        var changed: [Change] = [], mac: [String] = [], everything = "full run"
        if !full {
            do {
                everything = "empty diff"
                changed = try changes(since: base)
                mac = try changed.filter { try affectsMac($0) }.map(\.path)
            } catch {
                everything = "the diff could not be read (\(error))"
                changed = []
            }
        }
        let paths = changed.map(\.path)
        // Before the early return, so that broken scenario metadata always fails.
        let preview = try affectsPreview(paths)
        if paths.isEmpty {
            let unifiedOnly = !full && env["GITHUB_EVENT_NAME"] == "pull_request"
            return Plan(scopes: allScopes, apps: ["all"] + (unifiedOnly ? [] : products),
                        lanes: try lanes(for: allScopes), preview: true, reason: "everything: \(everything)")
        }
        let portable = scopes(for: paths.filter { !isDocumentation($0) })
        let native = scopes(for: mac)
        return Plan(scopes: portable.names, apps: apps(for: mac, products: products),
                    lanes: try lanes(for: native.names), preview: preview,
                    reason: "Linux: \(portable.reason); macOS: \(native.reason)")
    }
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 4, args[0] == "--base" else { throw RoutingFailure("usage: ci_scope.sh --base COMMIT") }
    let router = try Router(root: URL(fileURLWithPath: args[2]).resolvingSymlinksInPath(), discovery: args[3])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let json = try encoder.encode(router.plan(base: args[1]))
    print(String(decoding: json, as: UTF8.self))
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
}
