import Foundation

extension Router {
    /// Whether the native speed preview builds or runs one of these files.
    /// Its scenarios choose the games and their scripted peers.
    func affectsPreview(_ paths: [String]) throws -> Bool {
        // Files or folders.
        var inputs: Set<String> = [
            ".github/workflows/build2-macos.yml", ".github/actions/macos-python/action.yml",
            "Tools/ci_scope.sh", "Tools/CIRouting", "Tools/python_runtime.json", "Tools/ci_prerequisites/python.sh",
            "app.json", "Info.plist", "Sources/Core", "Resources/Localization", "Tools/BindingGenerator",
            "Tools/BuildSupport/ModuleManifestContract.swift", "Tools/BuildSupport/Manifest.swift",
            "Tools/BuildSupport/MetadataJSON.swift", "Tools/BuildSupport/SupportedBuild.swift",
            "Tools/BuildSupport/BuildManifest.swift", "Tools/BuildSupport/BuildIO.swift",
            "tests/native_speed_preview", "tests/fixtures/swift/TrainerBackendFixture.swift",
            "tests/fixtures/swift/InMemoryDefaults.swift", "tests/fixtures/swift/NativeAccessibility.swift",
        ]
        let list = root.appendingPathComponent("tests/native_speed_preview/fixture_scenarios.json")
        guard let scenarios = try MGTBuildManifest.decodeJSON(Data(contentsOf: list)) as? [MGTBuildManifest.Object],
              !scenarios.isEmpty else { throw RoutingFailure("Invalid native speed preview scenarios") }
        var games = Set<String>()
        for scenario in scenarios {
            let game = try MGTBuildManifest.string(scenario["module"], "preview module")
            guard modules.contains(game) else { throw RoutingFailure("Unknown native preview module: \(game)") }
            let module = "Modules/\(game)/"
            inputs.insert(module + "tests/" + (try MGTBuildManifest.relative(scenario["worker"], "preview peer")))
            guard games.insert(game).inserted else { continue }

            let raw = try MGTBuildManifest.json(root.appendingPathComponent(module + "module.json"))
            let frontend = try MGTBuildManifest.object(raw["frontend"], "frontend")
            let source = module + (try MGTBuildManifest.relative(frontend["sourceDirectory"], "frontend.sourceDirectory"))
            let resolved = root.appendingPathComponent(source).resolvingSymlinksInPath()
            try MGTBuildManifest.check(MGTBuildManifest.within(resolved, root), "Preview frontend outside checkout")
            inputs.formUnion([source, MGTBuildManifest.repoRelative(resolved, root)])
            // The preview's localization staging reads the Localization folder.
            for item in ["module.json", "commands.json", "symbols.json", "data/catalog.json",
                         "frontend/Presentation/Localization"] {
                inputs.insert(module + item)
            }
            guard let supported = raw["supportedBuild"] as? MGTBuildManifest.Object else { continue }
            if let directory = supported["referenceDirectory"] {
                let reference = module + (try MGTBuildManifest.relative(directory, "supportedBuild.referenceDirectory"))
                inputs.formUnion([reference + "/installed_source_hashes.json", reference + "/ui_terminology.json"])
            }
            if let header = supported["nativeUUIDHeader"] {
                inputs.insert(module + (try MGTBuildManifest.relative(header, "nativeUUIDHeader")))
            }
        }
        return paths.contains { path in
            if inputs.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
            guard let game = owner(path) else { return false }
            return games.contains(game) && isPackaged(path)
        }
    }
}
