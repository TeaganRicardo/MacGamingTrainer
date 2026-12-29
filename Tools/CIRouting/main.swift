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
    let shared: [String]
    var allScopes: [String] { ["core"] + shared + modules.sorted() }

    static func testOwner(_ path: String) -> String {
        for name in ["tool", "sdk", "native"] where path.hasPrefix("tests/test_\(name)_") {
            return "@" + name
        }
        return "core"
    }

    init(root: URL, discovery: String) throws {
        self.root = root
        self.discovery = discovery
        self.modules = Set(try MGTBuildManifest.discoverModuleIDs(root: root))
        let tests = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tests").path)) ?? []
        self.shared = Set(tests.filter { $0.hasPrefix("test_") && $0.hasSuffix(".py") }
            .map { Self.testOwner("tests/" + $0) }).subtracting(["core"]).sorted()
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
        // Foundation waitUntilExit polls a run loop on Linux. Signal after
        // termination while the caller drains stdout, including large blobs.
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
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

    /// Routing, cache, dispatch and ledger changes have no runtime bytes.
    /// A change to a compiler or packager still follows its product recipe.
    func toolOnlyInput(_ path: String) -> Bool {
        path.hasPrefix("Tools/CIRouting/") || path.hasPrefix("Tools/CICache/") ||
            ["Tools/ci_scope.sh", "Tools/ci_occupancy.py", "Tools/publish_tested_release.sh",
             "Tools/verify_release_handoff.sh", "Tools/verify_release_handoff.swift",
             ".github/workflows/release.yml"].contains(path)
    }

    func buildInput(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        if parts[0] == "tests" || toolOnlyInput(path) { return false }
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

    /// Released compatibility is a separate consumer check, not a fresh
    /// producer build. The compatibility corpus owns its own immutable pins.
    func compatibilityOnlyInput(_ path: String) -> Bool {
        path.hasPrefix("tests/fixtures/pack_compatibility/")
    }

    func reverseCompatibilityInput(_ path: String) -> Bool {
        path.hasPrefix("tests/fixtures/core_compatibility/") ||
            path == "tests/released_core_compatibility.py" ||
            path == "tests/released_pack_compatibility.py"
    }

    func compatibilityMode(_ paths: [String], app: Bool) -> String {
        if paths.contains(where: { compatibilityOnlyInput($0) ||
            $0 == "tests/released_pack_compatibility.py" || $0 == "tests/stage5_pack_parity.py" || $0.hasPrefix("tests/fixtures/swift/pack_parity/") }) {
            return "all"
        }
        // Bundle version, icon and visual asset packaging do not change the
        // consumer contract. The product/archive gate proves these inputs.
        let coreInputs = paths.filter(buildInput).filter { owner($0) == nil }
        func metadata(_ path: String) -> Bool {
            path == "Info.plist" || path == "AppIcon.icns" || path.hasPrefix("Resources/Assets.xcassets/")
        }
        guard app && !coreInputs.allSatisfy(metadata) else { return "none" }
        // Only presentation-owned inputs get the fixed representative
        // cohort. Newly introduced Core contract/lifecycle/model adapters
        // default to broad released compatibility, not fresh Pack builds.
        func presentation(_ path: String) -> Bool {
            metadata(path) || path.hasPrefix("Sources/Core/UI/") ||
                path.hasPrefix("Sources/Core/Cheats/") ||
                path.hasPrefix("Resources/Localization/") ||
                ["Sources/Core/Pack/TrainerPackRows.swift", "Sources/Core/Pack/TrainerPackView.swift",
                 "Sources/Core/Pack/TrainerPacksView.swift", "Sources/Core/Pack/TrainerPackSearchEntry.swift",
                 "Sources/Core/Pack/TrainerFileTransformEditor.swift",
                 "Sources/Core/Save/TrainerSaveEditorView.swift", "Sources/Core/Save/TrainerSaveManagerView.swift",
                 "Sources/Core/Save/TrainerSaveRecoveryView.swift", "Sources/Core/Host/TrainerPresentationLanguage.swift",
                 "Sources/Core/Input/TrainerPercentField.swift", "Sources/Core/Input/TrainerPercentFieldFeedback.swift",
                 "Sources/Core/Input/TrainerShortcutCapture.swift"].contains(path)
        }
        return coreInputs.allSatisfy(presentation) ? "representative" : "all"
    }

    /// Version-only release metadata still requires the actual signed Core
    /// product/archive check, but neither Linux nor Core behavioral journeys.
    /// Compare complete property lists; malformed or otherwise changed
    /// content retains ordinary verification.
    func versionMetadataOnly(base: String, paths: [String]) -> Bool {
        guard paths == ["Info.plist"] else { return false }
        func read(_ ref: String) throws -> [String: Any]? {
            let data = try command(["git", "-C", root.path, "show", "\(ref):Info.plist"])
            return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        }
        do {
            guard var before = try read(base), var after = try read("HEAD") else { return false }
            let keys = ["CFBundleShortVersionString", "CFBundleVersion"]
            func versions(_ fields: inout [String: Any]) -> [String]? {
                guard let version = fields.removeValue(forKey: keys[0]) as? String,
                      let build = fields.removeValue(forKey: keys[1]) as? String,
                      version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil,
                      build.range(of: #"\A[1-9][0-9]*\z"#, options: .regularExpression) != nil else { return nil }
                return [version, build]
            }
            guard let old = versions(&before), let new = versions(&after), old != new else { return false }
            // Property-list equality must preserve types; NSNumber compares
            // true and integer 1 as equal. A non-version field changing type
            // is not a version-only change.
            let oldFields = try PropertyListSerialization.data(fromPropertyList: before, format: .xml, options: 0)
            let newFields = try PropertyListSerialization.data(fromPropertyList: after, format: .xml, options: 0)
            return oldFields == newFields
        } catch { return false }
    }

    /// A bounded group is just a matrix row, not a second scheduler. Whole
    /// owner journeys remain isolated; a 100-Pack explicit full run cannot
    /// put every build into the original single 45-minute runner.
    func packBatches(_ packs: [String]) -> [[String: Any]] {
        stride(from: 0, to: packs.count, by: 5).map { offset in
            let ids = Array(packs[offset..<min(offset + 5, packs.count)])
            return ["name": ids.joined(separator: "+"), "packs": ids]
        }
    }

    func portableNativeFixtureInput(_ path: String) -> Bool {
        path == "Native/Package.swift" || path.hasPrefix("Native/LinuxWorker/")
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
        if active.count == 1 || (active.count <= 10 && active.reduce(0, { $0 + $1.1 }) <= 600) { return [lane(scopes)] }
        // Keep the existing two-lane balance for the present cohort. A
        // genuinely broad change grows by bounded lanes rather than exceeding
        // 45-minute job limits. Cap number of owners as weights for a new
        // game are only estimates.
        let work = active.reduce(0) { $0 + $1.1 }
        if active.count > 10 || work > 1800 {
            var groups: [[String]] = [], load: [Int] = []
            for (scope, weight) in active.sorted(by: { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }) {
                let available = groups.indices.filter { groups[$0].count < 5 && load[$0] + weight <= 900 }
                if let index = available.min(by: { load[$0] == load[$1] ? $0 < $1 : load[$0] < load[$1] }) {
                    groups[index].append(scope)
                    load[index] += weight
                } else {
                    groups.append([scope])
                    load.append(weight)
                }
            }
            return groups.map { group in scopes.filter(Set(group).contains) }
                .sorted { scopes.firstIndex(of: $0[0])! < scopes.firstIndex(of: $1[0])! }.map(lane)
        }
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

    struct ArtifactPlan {
        let app: Bool
        let packs: [String]
        let producerPacks: Set<String>
        let compatibility: String
        let reason: String
    }

    func artifactPlan(base: String, paths: [String]?) throws -> ArtifactPlan {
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
        func full(_ reason: String) -> ArtifactPlan {
            .init(app: true, packs: allPacks, producerPacks: independent, compatibility: "all", reason: reason)
        }
        if env["MGT_CI_CORE_RELEASE"] == "1" {
            return .init(app: true, packs: [], producerPacks: [], compatibility: "all", reason: "Core release")
        }
        if env["MGT_CI_FULL"] == "1" { return full("full run") }
        do {
            let changed = try paths ?? changedPaths(base)
            if changed.isEmpty { return full("empty diff") }
            // Only producer fixture changes require freshly built owner
            // candidates. A compatibility-only change consumes released
            // artifacts and cannot accidentally rebuild the current owners.
            let parityPacks = try mountedConsumers(changed.filter { !compatibilityOnlyInput($0) })
            let inputs = changed.filter(buildInput)
            let archiveFixture = changed.contains("tests/test_delivered_archive_macos.py")
            if inputs.isEmpty {
                return .init(app: archiveFixture, packs: parityPacks.sorted(), producerPacks: [],
                             compatibility: compatibilityMode(changed, app: archiveFixture),
                             reason: archiveFixture ? "Core archive verification inputs changed" :
                                parityPacks.isEmpty ? "only tests or non-build documentation changed" :
                                "mounted pack parity inputs changed")
            }
            let producers = try artifactProducers(base: base, paths: inputs)
            let app = producers.app || archiveFixture
            let packs = producers.packs.union(parityPacks).intersection(independent).sorted()
            let sharedInputs = inputs.filter { owner($0) == nil && !coreAppInput($0) }
            let reason: String
            if app && packs.isEmpty { reason = "Core App-only build inputs" }
            else if !sharedInputs.isEmpty && !packs.isEmpty {
                if app && Set(packs) == independent {
                    reason = "shared or unknown ownership in \(sharedInputs[0])"
                } else {
                    reason = app ? "Core App and shared independent-pack build inputs" : "shared independent-pack build inputs"
                }
            } else if !packs.isEmpty {
                reason = "\(app ? "Core App and independent pack build inputs" : "build inputs only in independent packs") (\(packs.joined(separator: ", ")))"
            } else {
                reason = "no affected product build inputs"
            }
            let uncertain = app && Set(packs) == independent && !sharedInputs.isEmpty
            return .init(app: app, packs: packs, producerPacks: producers.packs, compatibility: uncertain ? "all" : compatibilityMode(changed, app: app), reason: reason)
        } catch { return full("build inputs could not be determined (\(error))") }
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
        if env["MGT_CI_CORE_RELEASE"] == "1" {
            let artifacts = try artifactPlan(base: base, paths: nil)
            return try result(scopes: ["core"] + shared, app: artifacts.app, packs: artifacts.packs,
                              compatibility: artifacts.compatibility, reason: "Core release; Core release")
        }
        let full = env["MGT_CI_FULL"] == "1"
        var scopes = allScopes, reason = "full run", paths: [String] = [], artifactPaths: [String]?
        var knownArtifacts: ArtifactPlan?
        let linuxOnly = Set(["Tools/run_linux_checks.sh",
                             "Tools/python_static_checks.py", "Tools/python_static_requirements.txt"])
        let changed: [String]
        do {
            changed = try full ? [] : changedPaths(base)
        } catch {
            let artifacts = try artifactPlan(base: base, paths: nil)
            return try result(scopes: scopes, app: artifacts.app,
                          packs: artifacts.packs, compatibility: artifacts.compatibility, reason: "full suite because scope could not be determined (\(error)); \(artifacts.reason)")
        }
        paths = changed.filter {
            !nonBuildDocumentation($0) && !(macos &&
                ($0.hasPrefix("docs/") || linuxOnly.contains($0) || portableNativeFixtureInput($0) || nativePreviewOnlyPath($0)))
        }
        if !changed.isEmpty && paths.isEmpty {
            return skipped(macos: macos)
        }
        if !full && versionMetadataOnly(base: base, paths: paths) {
            if !macos { return skipped(macos: false, reason: "version-only product metadata") }
            return try result(scopes: [], app: true, packs: [], compatibility: "none",
                              reason: "version-only product metadata; Core App-only build inputs")
        }
        // Shared workflow changes exercise every producer. Avoid constructing
        // a text index of the entire repository to rediscover that union.
        if paths.contains(".github/workflows/build2-macos.yml") {
            let artifacts = try artifactPlan(base: base, paths: [])
            return try result(scopes: allScopes, app: true, packs: artifacts.packs, compatibility: "all",
                              reason: "full suite for shared workflow")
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
                let selected = try artifactPlan(base: base, paths: paths)
                knownArtifacts = selected
                (scopes, reason) = classify(paths: paths, facts: facts, artifacts: selected)
                let capabilityScopes = (try? capabilityConsumerScopes(base: base, paths: paths)) ?? modules
                let extraScopes = Set(facts.extraScopes).union(capabilityScopes)
                if !extraScopes.isEmpty {
                    let merged = Set(scopes).union(extraScopes)
                    scopes = allScopes.filter(merged.contains)
                    reason = "isolated scopes (\(scopes.joined(separator: ", ")))"
                }
                if !excluded.isEmpty { reason += "; excluded \(excluded.count) Linux-only test(s)" }
            }
        }
        let artifacts = try knownArtifacts ?? artifactPlan(base: base, paths: artifactPaths)
        return try result(scopes: scopes, app: artifacts.app, packs: artifacts.packs, compatibility: artifacts.compatibility,
                          reason: "\(reason); \(artifacts.reason)")
    }

    private func classify(paths: [String], facts: RoutingFacts, artifacts: ArtifactPlan) -> ([String], String) {
        if paths.isEmpty { return (allScopes, "full suite for an empty diff") }
        if let path = paths.first(where: portableNativeFixtureInput) {
            return (allScopes, "full portable suite for shared native fixture input \(path)")
        }
        var touched = Set<String>()
        let buildPaths = paths.filter(buildInput)
        if !buildPaths.isEmpty {
            // The producer graph, not the number of declared games, gives
            // the actual build fan-out. Shared SDK inputs also exercise Core's
            // common portable contract suite even when the App is unchanged.
            touched.formUnion(artifacts.producerPacks)
            if artifacts.app || buildPaths.contains(where: { owner($0) == nil }) {
                touched.insert("core")
            }
        }
        for path in paths {
            if nonBuildDocumentation(path) { continue }
            if let owner = owner(path) { touched.insert(owner); continue }
            if Self.coreTest(path) { touched.insert(Self.testOwner(path)); continue }
            if toolOnlyInput(path) { touched.insert("@tool"); continue }
            if coreAppInput(path) || compatibilityOnlyInput(path) || reverseCompatibilityInput(path) {
                touched.insert("core")
            }
            if path.hasPrefix("Native/") { touched.insert("@native") }
            if path.hasPrefix("Sources/Backend/") || MGTProductInputPaths.workerCoreSources.contains(path) {
                touched.formUnion(["@sdk", "@native"])
            }
            if path.hasPrefix("Tools/") || path == "build.sh" || path == "app.json" ||
                path == "Info.plist" || path.hasPrefix("Plugins/") || path == "Package.swift" {
                touched.insert("@tool")
            }
            if path.hasPrefix("Sources/Core/") && !artifacts.producerPacks.isEmpty {
                // BuildSupport compiles the same declaration and validation
                // sources as the product. Preserve its negative tests too.
                touched.formUnion(["@sdk", "@tool"])
            }
        }
        if !buildPaths.isEmpty, artifacts.app, artifacts.producerPacks == modules,
           buildPaths.contains(where: { owner($0) == nil && !coreAppInput($0) }) {
            touched.formUnion(shared)
        }
        if let reason = facts.sharedUncertainty { return (allScopes, "full suite because \(reason)") }
        touched.formUnion(facts.sharedScopes ?? [])
        if touched.isEmpty { return ([], "documentation-only change") }
        let scopes = allScopes.filter(touched.contains)
        if scopes.isEmpty { return (allScopes, "full suite for unresolved test ownership") }
        if scopes == allScopes, let shared = buildPaths.first(where: { owner($0) == nil && !coreAppInput($0) }) {
            return (scopes, "full suite for shared or unknown ownership in \(shared)")
        }
        return (scopes, "isolated scopes (\(scopes.joined(separator: ", ")))")
    }

    private func skipped(macos: Bool, reason: String? = nil) -> [String: Any] {
        ["run": false, "scopes": [], "macos_jobs": [], "app": false, "packs": [], "compatibility": "none", "pack_batches": [],
         "reason": reason ?? (macos ? "no macOS inputs" : "documentation-only change")]
    }

    private var cachedJobs: [[String]: [[String: Any]]] = [:]

    private func result(scopes: [String], app: Bool, packs: [String], compatibility: String, reason: String) throws -> [String: Any] {
        if cachedJobs[scopes] == nil {
            let data = try command(["bash", discovery, "--macos-weights"] + scopes)
            let weights = try JSONDecoder().decode([String: Int].self, from: data)
            cachedJobs[scopes] = lanes(scopes, weights)
        }
        let jobs = cachedJobs[scopes]!
        return ["run": true, "scopes": scopes, "macos_jobs": jobs, "app": app,
                "packs": packs, "pack_batches": packBatches(packs), "compatibility": compatibility, "reason": reason]
    }

}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 5, args[0] == "--base",
          ["--verify-plan", "--plan", "--macos-plan", "--native-preview-plan", "--artifacts", "--documentation-only"].contains(args[2]) else {
        throw RoutingFailure("Expected --base COMMIT (--verify-plan|--plan|--macos-plan|--native-preview-plan|--artifacts|--documentation-only) ROOT DISCOVERY")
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
    if args[2] == "--verify-plan" {
        value = try ["portable": router.plan(base: args[1], macos: false),
                     "mac": router.plan(base: args[1], macos: true),
                     "preview": router.nativePreviewPlan(base: args[1])]
    } else if args[2] == "--artifacts" {
        let plan = try router.artifactPlan(base: args[1], paths: nil)
        value = ["app": plan.app, "packs": plan.packs, "pack_batches": router.packBatches(plan.packs), "compatibility": plan.compatibility, "reason": plan.reason]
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
