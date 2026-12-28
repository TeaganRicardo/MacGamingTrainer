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

final class Router {
    lazy var sourceIndex = Result { try SourceIndex(router: self) }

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

    func documentationOnly(base: String) -> Bool {
        guard let paths = try? changedPaths(base), !paths.isEmpty else { return false }
        return paths.allSatisfy(nonBuildDocumentation)
    }

    func buildInput(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        if parts[0] == "tests" { return false }
        if let module = owner(path), parts.count > 3, parts[2] == "tests" {
            return packaged(module, path: parts.dropFirst(2).joined(separator: "/"))
        }
        return !nonBuildDocumentation(path)
    }

    /// Inputs owned by the independently built Core App, not by installed
    /// GamePacks or their mounted compatibility fixture. Shared Core runtime
    /// and app.json remain broad because they govern pack compatibility.
    func coreAppInput(_ path: String) -> Bool {
        ["Info.plist", "AppIcon.icns", "Sources/App.swift", "build.sh",
         "Tools/build_app_products.sh", "Tools/BuildSupport/InfoPlist.swift"].contains(path)
            || path.hasPrefix("Resources/Assets.xcassets/")
    }

    /// Worker-only runtime inputs affect every independent pack, not the
    /// Core App binary. Core's test scope still verifies shared contracts.
    func sharedPackInput(_ path: String) -> Bool {
        ["Sources/Backend/", "Native/CommandMailbox/", "Native/ProcessTimeWarp/"].contains { path.hasPrefix($0) }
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
        // Non-core-only lanes restore/install Lua 5.2 (~5s observed setup delta).
        func setupDelta(_ list: [String]) -> Int { list == ["core"] ? 0 : 5 }
        if active.count <= 16 {
            let rest = Array(active.dropFirst())
            let limit = (1 << rest.count) - 1
            var best: (peak: Int, gap: Int, left: [String], right: [String])?
            for mask in 0..<limit {
                var left = [active[0].0], right: [String] = []
                var leftLoad = active[0].1, rightLoad = 0
                for (bit, item) in rest.enumerated() {
                    if (mask & (1 << bit)) != 0 {
                        left.append(item.0)
                        leftLoad += item.1
                    } else {
                        right.append(item.0)
                        rightLoad += item.1
                    }
                }
                let lCost = leftLoad + setupDelta(left)
                let rCost = rightLoad + setupDelta(right)
                let peak = max(lCost, rCost)
                let gap = abs(lCost - rCost)
                let better: Bool
                if let current = best {
                    if peak != current.peak { better = peak < current.peak }
                    else if gap != current.gap { better = gap < current.gap }
                    else if left != current.left { better = left.lexicographicallyPrecedes(current.left) }
                    else { better = right.lexicographicallyPrecedes(current.right) }
                } else {
                    better = true
                }
                if better { best = (peak, gap, left, right) }
            }
            if let best { return [lane(best.left), lane(best.right)] }
        }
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

    func artifactPlan(base: String, paths: [String]?) throws -> (app: Bool, packs: [String], reason: String) {
        let raw = try MGTBuildManifest.json(root.appendingPathComponent("app.json"))
        guard let selected = raw["modules"] as? [String], selected.isEmpty else {
            throw RoutingFailure("Core-only product requires app.json modules to be empty")
        }
        let independent = try Set(modules.filter { id in
            let module = try MGTBuildManifest.json(root.appendingPathComponent("Modules/\(id)/module.json"))
            guard module["frontend"] == nil else { return false }
            return try MGTModuleManifestContract.hostCapabilities(raw: module)?["workbench"] != nil
        })
        let missing = modules.subtracting(independent).sorted()
        guard missing.isEmpty else {
            throw RoutingFailure("Core-only product requires independently declared packs for: \(missing.joined(separator: ", "))")
        }
        let allPacks = independent.sorted()
        if env["MGT_CI_FULL"] == "1" { return (true, allPacks, "full run") }
        do {
            let changed = try paths ?? changedPaths(base)
            // The mounted journey consumes the signed candidate from this
            // job. A change to its input needs that same artifact; ordinary
            // test inputs continue to run without building a product.
            let parityPacks = try mountedConsumers(changed)
            let inputs = changed.filter(buildInput)
            if !changed.isEmpty && inputs.isEmpty {
                return (false, parityPacks.sorted(), parityPacks.isEmpty
                    ? "only tests or non-build documentation changed" : "mounted pack parity inputs changed")
            }
            var app = false, sharedPacks = false, owners = Set<String>()
            for path in inputs {
                if coreAppInput(path) { app = true }
                else if sharedPackInput(path) { sharedPacks = true }
                else if let module = owner(path) { owners.insert(module) }
                else { return (true, allPacks, "shared or unknown ownership in \(path)") }
            }
            let packs = (sharedPacks ? independent : owners.union(parityPacks)).sorted()
            if app && packs.isEmpty { return (true, [], "Core App-only build inputs") }
            if sharedPacks {
                return (app, packs, app ? "Core App and shared independent-pack build inputs" : "shared independent-pack build inputs")
            }
            if !packs.isEmpty {
                let reason = app ? "Core App and independent pack build inputs" : "build inputs only in independent packs"
                return (app, packs, "\(reason) (\(packs.joined(separator: ", ")))")
            }
            return (true, allPacks, "empty diff")
        } catch { return (true, allPacks, "build inputs could not be determined (\(error))") }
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
        return try result(scopes: scopes, app: artifacts.app, packs: artifacts.packs,
                          reason: "\(reason); \(artifacts.reason)")
    }

    private func classify(paths: [String], facts: RoutingFacts) -> ([String], String) {
        if paths.isEmpty { return (allScopes, "full suite for an empty diff") }
        var touched = Set<String>()
        for path in paths {
            if nonBuildDocumentation(path) { continue }
            if let owner = owner(path) { touched.insert(owner) }
            else if Self.coreTest(path) || coreAppInput(path) { touched.insert("core") }
            else if !path.hasPrefix("tests/") { return (allScopes, "full suite for shared or unknown ownership in \(path)") }
        }
        if let reason = facts.sharedUncertainty { return (allScopes, "full suite because \(reason)") }
        touched.formUnion(facts.sharedScopes ?? [])
        if touched.isEmpty { return ([], "documentation-only change") }
        let scopes = allScopes.filter(touched.contains)
        return (scopes, "isolated scopes (\(scopes.joined(separator: ", ")))")
    }

    private func skipped(macos: Bool) -> [String: Any] {
        ["run": false, "scopes": [], "macos_jobs": [], "app": false, "packs": [],
         "reason": macos ? "no macOS inputs" : "documentation-only change"]
    }

    private func result(scopes: [String], app: Bool, packs: [String], reason: String) throws -> [String: Any] {
        let data = try command(["bash", discovery, "--macos-weights"] + scopes)
        let weights = try JSONDecoder().decode([String: Int].self, from: data)
        let jobs = lanes(scopes, weights)
        return ["run": true, "scopes": scopes, "macos_jobs": jobs, "app": app,
                "packs": packs, "reason": reason]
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
            exit(router.documentationOnly(base: args[1]) ? 0 : 1)
        } catch {
            exit(1)
        }
    }
    let router = try Router(root: root, discovery: args[4])
    let value: [String: Any]
    if args[2] == "--artifacts" {
        let plan = try router.artifactPlan(base: args[1], paths: nil)
        value = ["app": plan.app, "packs": plan.packs, "reason": plan.reason]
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
