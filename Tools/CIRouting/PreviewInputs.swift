import Foundation

extension Router {
    /// The foreground preview has its own independent hosted check.
    /// Scenario metadata owns the game and scripted-peer selection.
    func nativePreviewOnlyPath(_ path: String) -> Bool {
        path == ".github/workflows/native-speed-preview.yml" || path.hasPrefix("tests/native_speed_preview/")
    }

    func nativePreviewPlan(base: String) throws -> [String: Any] {
        guard try nativePreviewAvailable() else {
            return ["run": false, "reason": "no native speed preview scenarios"]
        }
        if env["MGT_CI_FULL"] == "1" { return ["run": true, "reason": "full run"] }
        let changed: [String]
        do { changed = try changedPaths(base) }
        catch {
            return ["run": true, "reason": "full preview because inputs could not be determined (\(error))"]
        }
        let inputs = try nativePreviewInputs(changed)
        return ["run": !inputs.isEmpty,
                "reason": inputs.isEmpty ? "no native speed preview inputs" : "changed native speed preview inputs (\(inputs.count))"]
    }

    func nativePreviewAvailable() throws -> Bool {
        let scenarios = root.appendingPathComponent("tests/native_speed_preview/fixture_scenarios.json")
        let exists = FileManager.default.fileExists(atPath: scenarios.path)
        if !exists && FileManager.default.fileExists(atPath: root.appendingPathComponent(".github/workflows/native-speed-preview.yml").path) {
            throw RoutingFailure("Native speed preview scenario list is missing")
        }
        return exists
    }

    func nativePreviewInputs(_ paths: [String]) throws -> Set<String> {
        guard try nativePreviewAvailable() else { return [] }
        var exact: Set<String> = [
            ".github/workflows/native-speed-preview.yml", "Tools/ci_scope.sh",
            "Tools/CIRouting/main.swift", "Tools/CIRouting/PreviewInputs.swift",
            ".github/actions/macos-python/action.yml", "Tools/python_runtime.json", "Tools/ci_prerequisites/python.sh",
            "app.json", "Info.plist",
            "Tools/BuildSupport/ModuleManifestContract.swift",
            "Tools/BuildSupport/Manifest.swift", "Tools/BuildSupport/MetadataJSON.swift",
            "Tools/BuildSupport/SupportedBuild.swift", "Tools/BuildSupport/BuildManifest.swift",
            "Tools/BuildSupport/BuildIO.swift",
            "tests/fixtures/swift/TrainerBackendFixture.swift", "tests/fixtures/swift/InMemoryDefaults.swift",
            "tests/fixtures/swift/NativeAccessibility.swift"
        ]
        var trees: Set<String> = ["Sources/Core", "Resources/Localization", "Tools/BindingGenerator", "tests/native_speed_preview"]
        let data = try Data(contentsOf: root.appendingPathComponent("tests/native_speed_preview/fixture_scenarios.json"))
        guard let scenarios = try MGTBuildManifest.decodeJSON(data) as? [MGTBuildManifest.Object], !scenarios.isEmpty else {
            throw RoutingFailure("Invalid native speed preview scenarios")
        }
        var games = Set<String>()
        for scenario in scenarios {
            let game = try MGTBuildManifest.string(scenario["module"], "preview module")
            guard modules.contains(game) else { throw RoutingFailure("Unknown native preview module: \(game)") }
            let directory = "Modules/\(game)"
            let worker = try MGTBuildManifest.relative(scenario["worker"], "preview peer")
            exact.insert(directory + "/tests/" + worker)
            if games.insert(game).inserted {
                let raw = try MGTBuildManifest.json(root.appendingPathComponent(directory + "/module.json"))
                let frontend = try MGTBuildManifest.object(raw["frontend"], "frontend")
                let source = try MGTBuildManifest.relative(frontend["sourceDirectory"], "frontend.sourceDirectory")
                trees.insert(directory + "/" + source)
                let resolved = root.appendingPathComponent(directory + "/" + source).resolvingSymlinksInPath()
                try MGTBuildManifest.check(MGTBuildManifest.within(resolved, root), "Preview frontend outside checkout")
                trees.insert(MGTBuildManifest.repoRelative(resolved, root))
                // The preview's localization staging reads this directory.
                trees.insert(directory + "/frontend/Presentation/Localization")
                for item in ["module.json", "commands.json", "symbols.json", "data/catalog.json"] {
                    exact.insert(directory + "/" + item)
                }
                if let supported = raw["supportedBuild"] as? MGTBuildManifest.Object {
                    if let reference = supported["referenceDirectory"] {
                        let relative = try MGTBuildManifest.relative(reference, "supportedBuild.referenceDirectory")
                        exact.insert(directory + "/" + relative + "/installed_source_hashes.json")
                        exact.insert(directory + "/" + relative + "/ui_terminology.json")
                    }
                    if let header = supported["nativeUUIDHeader"] {
                        exact.insert(directory + "/" + (try MGTBuildManifest.relative(header, "nativeUUIDHeader")))
                    }
                }
            }
        }
        return Set(paths.filter { path in
            if exact.contains(path) || trees.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
            guard let game = owner(path), games.contains(game) else { return false }
            return packaged(game, path: String(path.dropFirst("Modules/\(game)/".count)))
        })
    }
}
