import Foundation

struct RoutingFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct RoutingFacts {
    let excluded: [String]
    let extraScopes: [String]
    let macosUncertainty: String?
    let sharedScopes: [String]?
    let sharedUncertainty: String?
    let scopeError: String?
    static let empty = RoutingFacts(excluded: [], extraScopes: [], macosUncertainty: nil,
                                    sharedScopes: nil, sharedUncertainty: nil, scopeError: nil)
}

struct Router {
    let root: URL
    let discovery: String
    let env = ProcessInfo.processInfo.environment
    let modules: Set<String>
    var allScopes: [String] { ["core"] + modules.sorted() }

    init(root: URL, discovery: String) throws {
        self.root = root
        self.discovery = discovery
        self.modules = Set(try MGTBuildManifest.discoverModuleIDs(root: root))
    }

    func command(_ arguments: [String], input: Data? = nil) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = root
        let out = Pipe()
        process.standardOutput = out
        // git cat-file consumes a list while writing the blobs. A temporary
        // input file avoids a pipe deadlock when both streams exceed a pipe buffer.
        let inputURL = input.map { _ in FileManager.default.temporaryDirectory
            .appendingPathComponent("mgt-router-stdin-\(UUID().uuidString)") }
        defer { if let inputURL { try? FileManager.default.removeItem(at: inputURL) } }
        if let input, let inputURL {
            try input.write(to: inputURL, options: .atomic)
            process.standardInput = try FileHandle(forReadingFrom: inputURL)
        }
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RoutingFailure("\(arguments.first ?? "command") exited \(process.terminationStatus)")
        }
        return data
    }

    func git(_ arguments: String...) throws -> String {
        let data = try command(["git", "-C", root.path] + arguments)
        guard let text = String(data: data, encoding: .utf8) else { throw RoutingFailure("invalid UTF-8 in git output") }
        return text
    }

    func changedPaths(_ base: String) throws -> [String] {
        let sha = try git("rev-parse", "--verify", "--end-of-options", "\(base)^{commit}")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = try git("diff", "--no-ext-diff", "--no-renames", "--raw", "-z", sha, "HEAD", "--")
            .split(separator: "\0")
        guard fields.count.isMultiple(of: 2) else { throw RoutingFailure("invalid git diff") }
        return try stride(from: 0, to: fields.count, by: 2).map { index in
            let path = String(fields[index + 1])
            let parts = fields[index].dropFirst().split(separator: " ")
            guard parts.count >= 2 else { throw RoutingFailure("invalid git diff") }
            if parts.prefix(2).contains("120000") { throw RoutingFailure("symbolic link changed at \(path)") }
            return path
        }
    }

    func owner(_ path: String) -> String? {
        let parts = path.components(separatedBy: "/")
        guard parts.count > 2, parts[0] == "Modules", modules.contains(parts[1]) else { return nil }
        return parts[1]
    }

    func packaged(_ module: String, path: String) -> Bool {
        let directory = root.appendingPathComponent("Modules/\(module)")
        do {
            let raw = try MGTBuildManifest.json(directory.appendingPathComponent("module.json"))
            var destinations = Set<String>(), sources: [String] = []
            for value in try MGTBuildManifest.array(raw["appResources"], "appResources") {
                let row = try MGTBuildManifest.object(value, "appResources entry")
                try MGTBuildManifest.check(Set(row.keys) == ["source", "destination"], "malformed appResources")
                let source = try MGTBuildManifest.resourceSource(row["source"], build: raw["supportedBuild"] as? MGTBuildManifest.Object)
                let destination = try MGTBuildManifest.relative(row["destination"], "destination")
                let key = MGTBuildManifest.folded(destination)
                try MGTBuildManifest.check(!destinations.contains { $0 == key || $0.hasPrefix(key + "/") || key.hasPrefix($0 + "/") },
                                           "overlapping appResources destinations")
                destinations.insert(key)
                let resolved = try MGTBuildManifest.resolved(directory, source, "source")
                sources.append(source)
                sources.append(MGTBuildManifest.repoRelative(resolved, directory.resolvingSymlinksInPath()))
            }
            return sources.contains { path == $0 || path.hasPrefix($0 + "/") }
        } catch { return true }
    }

    func nonBuildDocumentation(_ path: String) -> Bool {
        if path == "README.md" || path == "AGENTS.md" || (path.hasPrefix("docs/") && path.hasSuffix(".md")) { return true }
        guard path.hasSuffix(".md"), let module = owner(path) else { return false }
        let parts = path.components(separatedBy: "/")
        return parts.count > 3 && parts[2] == "evidence" && !packaged(module, path: parts.dropFirst(2).joined(separator: "/"))
    }

    func buildInput(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        if parts[0] == "tests" { return false }
        if let module = owner(path), parts.count > 3, parts[2] == "tests" {
            return packaged(module, path: parts.dropFirst(2).joined(separator: "/"))
        }
        return !nonBuildDocumentation(path)
    }

    static func coreTest(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        return parts.count == 2 && parts[0] == "tests" && parts[1].hasPrefix("test_") && parts[1].hasSuffix(".py")
    }

    func lanes(_ scopes: [String], _ loads: [String: Int]) -> [[String: Any]] {
        let active = scopes.compactMap { scope in loads[scope].map { (scope, $0) } }
        guard !active.isEmpty else { return [] }
        let scopes = active.map(\.0)
        func lane(_ scopes: [String]) -> [String: Any] {
            ["name": scopes.joined(separator: "+"), "scopes": scopes]
        }
        if active.count == 1 || active.reduce(0, { $0 + $1.1 }) <= 600 { return [lane(scopes)] }
        var buckets = [Set<String>(), Set<String>()], totals = [0, 0]
        for (scope, weight) in active.sorted(by: { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }) {
            let i = totals[0] <= totals[1] ? 0 : 1
            buckets[i].insert(scope)
            totals[i] += weight
        }
        return buckets.map { bucket in scopes.filter(bucket.contains) }
            .filter { !$0.isEmpty }
            .sorted { scopes.firstIndex(of: $0[0])! < scopes.firstIndex(of: $1[0])! }.map(lane)
    }

    func artifactPlan(base: String, paths: [String]?) throws -> (app: Bool, diagnostics: [String], packs: [String], reason: String) {
        let raw = try MGTBuildManifest.json(root.appendingPathComponent("app.json"))
        guard let selected = raw["modules"] as? [String],
              Set(selected).count == selected.count, Set(selected).isSubset(of: modules) else {
            throw RoutingFailure("app.json must declare unique, discoverable product modules")
        }
        // A bundled game keeps its existing App verification. A bundled
        // game with a declared workbench also gets its independently built
        // pack candidate during staged native parity; the old App continues
        // to own the bundled ID until that proof permits final cutover.
        let independent = try Set(modules.subtracting(selected).filter { id in
            let module = try MGTBuildManifest.json(root.appendingPathComponent("Modules/\(id)/module.json"))
            guard module["frontend"] == nil else { return false }
            return try MGTModuleManifestContract.hostCapabilities(raw: module)?["workbench"] != nil
        })
        if selected.isEmpty {
            let missing = modules.subtracting(independent).sorted()
            guard missing.isEmpty else {
                throw RoutingFailure("Core-only product requires independently declared packs for: \(missing.joined(separator: ", "))")
            }
        }
        let bundledPacks = try Set(selected.filter { id in
            let module = try MGTBuildManifest.json(root.appendingPathComponent("Modules/\(id)/module.json"))
            return try MGTModuleManifestContract.hostCapabilities(raw: module)?["workbench"] != nil
        })
        let candidates = independent.union(bundledPacks)
        let allPacks = candidates.sorted()
        if env["MGT_CI_FULL"] == "1" { return (true, selected, allPacks, "full run") }
        do {
            let changed = try paths ?? changedPaths(base)
            // The mounted journey consumes the signed candidate from this
            // job. A change to its input needs that same artifact; ordinary
            // test inputs continue to run without building a product.
            let parityPaths = changed.filter { !$0.hasSuffix(".md") }
            let sharedParity = parityPaths.contains {
                $0 == "tests/stage5_pack_parity.py" || $0.hasPrefix("tests/fixtures/swift/pack_parity/")
            }
            let parityPacks = sharedParity ? candidates : Set(parityPaths.compactMap { path -> String? in
                guard let id = owner(path), candidates.contains(id),
                      path.hasPrefix("Modules/\(id)/tests/pack_parity/") else { return nil }
                return id
            })
            let inputs = changed.filter(buildInput)
            if !changed.isEmpty && inputs.isEmpty {
                return (false, [], parityPacks.sorted(), parityPacks.isEmpty
                    ? "only tests or non-build documentation changed" : "mounted pack parity inputs changed")
            }
            var owners = Set<String>()
            for path in inputs {
                guard let module = owner(path) else { return (true, selected, allPacks, "shared or unknown ownership in \(path)") }
                owners.insert(module)
            }
            let packs = owners.intersection(candidates).union(parityPacks).sorted()
            let legacy = owners.subtracting(independent)
            if legacy.isEmpty && !packs.isEmpty {
                return (false, [], packs, "build inputs only in independent packs (\(packs.joined(separator: ", ")))")
            }
            guard legacy.count == 1, let module = legacy.first else {
                return (true, selected, owners.isEmpty ? allPacks : packs, "mixed modules or an empty diff")
            }
            guard selected.contains(module) else { return (true, selected, packs, "\(module) is not a product module") }
            return (false, [module], packs, "build inputs only in \(module)" +
                    (packs.isEmpty ? "" : " and independent packs (\(packs.joined(separator: ", ")))"))
        } catch { return (true, selected, allPacks, "build inputs could not be determined (\(error))") }
    }

    func plan(base: String, macos: Bool) throws -> [String: Any] {
        if !macos {
            for module in modules.sorted() {
                let path = "docs/reference/\(module)"
                if FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
                    throw RoutingFailure("\(path): game-specific reference belongs under Modules/\(module)/")
                }
            }
        }
        let full = env["MGT_CI_FULL"] == "1"
        var scopes = allScopes, reason = "full run", paths: [String] = [], artifactPaths: [String]?
        let linuxOnly = Set([".github/workflows/linux-contracts.yml", "Tools/run_linux_checks.sh",
                             "Tools/python_static_checks.py", "Tools/python_static_requirements.txt"])
        let changed: [String]
        do {
            changed = try full ? [] : changedPaths(base)
        } catch {
            let artifacts = try artifactPlan(base: base, paths: nil)
            return try result(scopes: scopes, app: artifacts.app,
                          diagnostics: macos && env["GITHUB_EVENT_NAME"] == "pull_request" && artifacts.app ? [] : artifacts.diagnostics,
                          packs: artifacts.packs, reason: "full suite because scope could not be determined (\(error)); \(artifacts.reason)")
        }
        paths = changed.filter {
            !nonBuildDocumentation($0) && !(macos &&
                ($0.hasPrefix("docs/") || linuxOnly.contains($0) || nativePreviewOnlyPath($0)))
        }
        if !changed.isEmpty && paths.isEmpty {
            return skipped(macos: macos)
        }
        let facts = facts(base: base, paths: paths, macos: macos)
        if !full {
            if let error = facts.scopeError {
                reason = "full suite because scope could not be determined (\(error))"
            } else if let unknown = facts.macosUncertainty {
                artifactPaths = paths
                reason = "full suite because \(unknown)"
            } else {
                let excluded = Set(facts.excluded)
                paths.removeAll(where: excluded.contains)
                if !changed.isEmpty && paths.isEmpty { return skipped(macos: macos) }
                artifactPaths = paths
                (scopes, reason) = classify(paths: paths, facts: facts)
                if !facts.extraScopes.isEmpty {
                    let merged = Set(scopes + facts.extraScopes)
                    scopes = allScopes.filter(merged.contains)
                    reason = "isolated scopes (\(scopes.joined(separator: ", ")))"
                }
                if !excluded.isEmpty { reason += "; excluded \(excluded.count) Linux-only test(s)" }
            }
        }
        let artifacts = try artifactPlan(base: base, paths: artifactPaths)
        let diagnostics = macos && !full && env["GITHUB_EVENT_NAME"] == "pull_request" && artifacts.app && !paths.contains("build.sh")
            ? [] : artifacts.diagnostics
        return try result(scopes: scopes, app: artifacts.app, diagnostics: diagnostics, packs: artifacts.packs,
                          reason: "\(reason); \(artifacts.reason)")
    }

    private func classify(paths: [String], facts: RoutingFacts) -> ([String], String) {
        if paths.isEmpty { return (allScopes, "full suite for an empty diff") }
        var touched = Set<String>()
        for path in paths {
            if nonBuildDocumentation(path) { continue }
            if let owner = owner(path) { touched.insert(owner) }
            else if Self.coreTest(path) { touched.insert("core") }
            else if !path.hasPrefix("tests/") { return (allScopes, "full suite for shared or unknown ownership in \(path)") }
        }
        if let reason = facts.sharedUncertainty { return (allScopes, "full suite because \(reason)") }
        touched.formUnion(facts.sharedScopes ?? [])
        if touched.isEmpty { return ([], "documentation-only change") }
        let scopes = allScopes.filter(touched.contains)
        return (scopes, "isolated scopes (\(scopes.joined(separator: ", ")))")
    }

    private func skipped(macos: Bool) -> [String: Any] {
        ["run": false, "scopes": [], "macos_jobs": [], "app": false, "diagnostics": [], "packs": [],
         "reason": macos ? "no macOS inputs" : "documentation-only change"]
    }

    private func result(scopes: [String], app: Bool, diagnostics: [String], packs: [String], reason: String) throws -> [String: Any] {
        let data = try command(["bash", discovery, "--macos-weights"] + scopes)
        let weights = try JSONDecoder().decode([String: Int].self, from: data)
        let jobs = lanes(scopes, weights)
        return ["run": true, "scopes": scopes, "macos_jobs": jobs, "app": app,
                "diagnostics": diagnostics, "packs": packs, "reason": reason]
    }

}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 5, args[0] == "--base",
          ["--plan", "--macos-plan", "--native-preview-plan", "--artifacts", "--documentation-only"].contains(args[2]) else {
        throw RoutingFailure("Expected --base COMMIT (--plan|--macos-plan|--native-preview-plan|--artifacts|--documentation-only) ROOT DISCOVERY")
    }
    let root = URL(fileURLWithPath: args[3]).resolvingSymlinksInPath()
    if args[2] == "--documentation-only" {
        // Failure to classify an input must not permit a documentation skip.
        do {
            let router = try Router(root: root, discovery: args[4])
            let paths = try router.changedPaths(args[1])
            exit(!paths.isEmpty && paths.allSatisfy(router.nonBuildDocumentation) ? 0 : 1)
        } catch {
            exit(1)
        }
    }
    let router = try Router(root: root, discovery: args[4])
    let value: [String: Any]
    if args[2] == "--artifacts" {
        let plan = try router.artifactPlan(base: args[1], paths: nil)
        value = ["app": plan.app, "diagnostics": plan.diagnostics, "packs": plan.packs, "reason": plan.reason]
    } else if args[2] == "--native-preview-plan" {
        value = try router.nativePreviewPlan(base: args[1])
    } else {
        value = try router.plan(base: args[1], macos: args[2] == "--macos-plan")
    }
    let json = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    print(String(decoding: json, as: UTF8.self))
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(2)
}
