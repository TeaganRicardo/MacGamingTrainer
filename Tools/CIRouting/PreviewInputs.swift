import Foundation

extension Router {
    /// The foreground preview has its own independent hosted check.
    /// Scenario metadata selects actual module declarations, sealed assets and the native peer.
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
            "app.json", "tests/fixtures/swift/InMemoryDefaults.swift",
            // The native pack emitter compiles these BuildSupport symlink targets.
            "Tools/BindingGenerator/Validation.swift", "Tools/BindingGenerator/BindingSources.swift",
            "Tools/BindingGenerator/ExactNumericDecimal.swift",
        ]
        let trees: Set<String> = ["Sources/Core", "Resources/Localization", "Tools/BuildSupport", "tests/native_speed_preview"]
        let data = try Data(contentsOf: root.appendingPathComponent("tests/native_speed_preview/fixture_scenarios.json"))
        guard let scenarios = try MGTBuildManifest.decodeJSON(data) as? [MGTBuildManifest.Object], !scenarios.isEmpty else {
            throw RoutingFailure("Invalid native speed preview scenarios")
        }
        var games = Set<String>()
        for scenario in scenarios {
            let game = try MGTBuildManifest.string(scenario["module"], "preview module")
            guard modules.contains(game) else { throw RoutingFailure("Unknown native preview module: \(game)") }
            if games.insert(game).inserted {
                exact.insert("Modules/\(game)/module.json")
                let raw = try MGTBuildManifest.json(root.appendingPathComponent("Modules/\(game)/module.json"))
                let commands = try MGTBuildManifest.object(raw["commandContract"], "preview commandContract")
                let metadata = try MGTBuildManifest.relative(commands["metadata"], "preview command metadata")
                exact.insert("Modules/\(game)/" + metadata)
            }
        }
        return Set(paths.filter { path in
            if coreAppInput(path) { return false }
            if exact.contains(path) || trees.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
            guard let game = owner(path), games.contains(game) else { return false }
            return packaged(game, path: String(path.dropFirst("Modules/\(game)/".count)))
        })
    }
}
