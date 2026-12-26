import Foundation

/// Stages the actual declared workbench, command and presentation inputs for
/// each scenario. The fixture supplies only an isolated target and its peer.
@main
enum PrepareWorkbench {
    typealias Object = [String: Any]
    static let fm = FileManager.default

    static func object(_ value: Any?) throws -> Object {
        guard let result = value as? Object else { throw BuildToolError("Expected object in preview metadata") }
        return result
    }

    static func string(_ value: Any?) throws -> String {
        guard let result = value as? String, !result.isEmpty else { throw BuildToolError("Expected string in preview metadata") }
        return result
    }

    static func writeJSON(_ value: Any, to path: URL) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
            .write(to: path, options: .atomic)
    }

    static func copy(_ source: URL, to target: URL) throws {
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: target)
    }

    static func stage(_ scenario: Object, root: URL, peers: URL, raw: Object, minimum: String) throws {
        let game = try string(scenario["module"]), id = try string(scenario["id"])
        try MGTBuildManifest.check(MGTBuildManifest.matches(id, "[a-z0-9_-]+"), "Invalid preview scenario ID")
        let module = root.appendingPathComponent("Modules/\(game)")
        let folder = peers.appendingPathComponent(id)
        let source = folder.appendingPathComponent("source")
        let pack = folder.appendingPathComponent("pack")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)

        let capabilities = try object(raw["hostCapabilities"])
        _ = try string(capabilities["workbench"])
        var resources: [Object] = []
        let original = try MGTBuildManifest.array(raw["appResources"], "preview appResources")
        for item in original {
            let field = try object(item)
            let from = try MGTBuildManifest.resourceSource(field["source"], build: raw["supportedBuild"] as? Object)
            let to = try MGTBuildManifest.relative(field["destination"], "preview resource destination")
            let input = try MGTBuildManifest.resolved(module, from, "preview resource")
            try copy(input, to: source.appendingPathComponent("assets/" + to))
            try copy(input, to: pack.appendingPathComponent(to))
            resources.append(["source": "assets/" + to, "destination": to])
        }
        try writeJSON(scenario, to: source.appendingPathComponent("preview-seed.json"))
        try copy(source.appendingPathComponent("preview-seed.json"), to: pack.appendingPathComponent("preview-seed.json"))
        resources.append(["source": "preview-seed.json", "destination": "preview-seed.json"])
        try copy(module.appendingPathComponent("commands.json"), to: source.appendingPathComponent("commands.json"))

        // The exact production workbench/commands/resources remain unchanged.
        // The synthetic native peer cannot discover or attach a real game's
        // process, and deliberately does not claim native recovery abilities.
        var fixtureCapabilities: Object = [
            "recoversLostOutcomes": false, "quitResetSettingsPaths": [String](),
            "presentationKeyPrefix": try string(capabilities["presentationKeyPrefix"]),
            "workbench": try string(capabilities["workbench"]),
        ]
        fixtureCapabilities["sidebarIconResource"] = capabilities["sidebarIconResource"]
        var declaration: Object = [
            "schemaVersion": 1, "id": game, "displayName": try string(raw["displayName"]),
            "packVersion": try string(raw["packVersion"]), "protocolVersion": raw["protocolVersion"]!,
            "targetApplication": ["processName": "MGT Native Speed Preview " + id,
                                  "bundleIdentifier": "org.mgt.fixture.speed." + id],
            "hostCapabilities": fixtureCapabilities, "commandContract": ["metadata": "commands.json"],
            "buildRequirements": ["swiftWorker": true, "minimumMacOS": minimum],
            "appResources": resources,
        ]
        declaration["saveManagement"] = raw["saveManagement"]
        try writeJSON(declaration, to: source.appendingPathComponent("module.json"))
    }

    static func prepare(_ arguments: [String]) throws {
        guard arguments.count == 2 else { throw BuildToolError("Usage: prepare-workbench CHECKOUT OUTPUT") }
        let root = URL(fileURLWithPath: arguments[0]).resolvingSymlinksInPath()
        let work = URL(fileURLWithPath: arguments[1]).resolvingSymlinksInPath()
        let scripts = root.appendingPathComponent("tests/native_speed_preview")
        let scenariosURL = scripts.appendingPathComponent("fixture_scenarios.json")
        guard let scenarios = try MGTMetadataJSON.decode(Data(contentsOf: scenariosURL)) as? [Object], !scenarios.isEmpty else {
            throw BuildToolError("Invalid preview scenario list")
        }
        let product = try MGTBuildManifest.json(root.appendingPathComponent("app.json"))
        var floor = try MGTBuildManifest.version(product["minimumMacOS"], "app.json minimumMacOS")
        var ids = Set<String>()
        for scenario in scenarios {
            let game = try string(scenario["module"])
            try MGTBuildManifest.check(ids.insert(try string(scenario["id"])).inserted, "Duplicate preview scenario")
            try MGTBuildManifest.check(MGTBuildManifest.matches(game, MGTBuildManifest.idPattern), "Invalid preview module ID")
            let raw = try MGTBuildManifest.json(root.appendingPathComponent("Modules/\(game)/module.json"))
            try MGTBuildManifest.check(raw["id"] as? String == game, "Preview module identity mismatch")
            let minimum = try MGTBuildManifest.workerPlatform(raw).minimumMacOS
            if floor.split(separator: ".").map({ Int($0)! })
                .lexicographicallyPrecedes(minimum.split(separator: ".").map({ Int($0)! })) { floor = minimum }
            try stage(scenario, root: root, peers: work.appendingPathComponent("peers"), raw: raw, minimum: minimum)
        }

        let contents = work.appendingPathComponent("WorkbenchPreview.app/Contents")
        let resources = contents.appendingPathComponent("Resources")
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        for locale in ["en", "zh-CN"] {
            let file = "\(locale).lproj/Host.strings"
            try copy(root.appendingPathComponent("Resources/Localization/").appendingPathComponent(file),
                     to: resources.appendingPathComponent(file))
        }
        let plist = ["CFBundleExecutable": "WorkbenchPreview", "CFBundleIdentifier": "org.mgt.fixture.WorkbenchPreview",
                     "CFBundleName": "Workbench Speed Preview", "CFBundlePackageType": "APPL",
                     "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0", "LSMinimumSystemVersion": floor,
                     "NSPrincipalClass": "NSApplication"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        // A fixed Core-only graph, not a generated list of game frontends.
        let package = work.appendingPathComponent("staged-workbench/MacGamingTrainer")
        func stageSources(_ files: [URL], in folder: URL) throws {
            var seen = Set<String>()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in files {
                var name = file.lastPathComponent, suffix = 0
                while !seen.insert(name).inserted { suffix += 1; name = "\(suffix)_\(file.lastPathComponent)" }
                try copy(file, to: folder.appendingPathComponent(name))
            }
        }
        let core = try BuildIO.sourceFiles(root: root, directory: root.appendingPathComponent("Sources/Core"))
            .filter { $0.pathExtension == "swift" }
        try stageSources(core, in: package.appendingPathComponent("TrainerCore"))
        let harness = ["HostedSpeedPreview.swift", "WorkbenchPreviewHost.swift", "PackSpeedPreviewWorker.swift"].map {
            scripts.appendingPathComponent($0)
        } + [root.appendingPathComponent("tests/fixtures/swift/InMemoryDefaults.swift")]
        try stageSources(harness, in: package.appendingPathComponent("WorkbenchPreview"))
        let threads = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let swift = """
        // swift-tools-version: 6.1
        import PackageDescription
        let package = Package(name: "MacGamingTrainer", platforms: [.macOS("\(floor)")],
            products: [.executable(name: "WorkbenchPreview", targets: ["WorkbenchPreview"])],
            targets: [
                .target(name: "TrainerCore", path: "TrainerCore", swiftSettings: [.unsafeFlags(["-parse-as-library", "-whole-module-optimization", "-num-threads", "\(threads)", "-enable-testing"])]),
                .executableTarget(name: "WorkbenchPreview", dependencies: ["TrainerCore"], path: "WorkbenchPreview", swiftSettings: [.unsafeFlags(["-parse-as-library", "-whole-module-optimization", "-num-threads", "\(threads)"])]),
            ], swiftLanguageModes: [.v5])
        """
        try Data((swift + "\n").utf8).write(to: package.appendingPathComponent("Package.swift"))
    }

    static func main() {
        do { try prepare(Array(CommandLine.arguments.dropFirst())) }
        catch { FileHandle.standardError.write(Data("Preview staging: \(error)\n".utf8)); exit(2) }
    }
}
