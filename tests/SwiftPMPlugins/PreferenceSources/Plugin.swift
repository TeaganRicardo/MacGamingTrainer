import Foundation
import PackagePlugin

@main
struct PreferenceSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let work = context.pluginWorkDirectoryURL
        func source(_ relative: String) -> URL { root.appendingPathComponent(relative) }
        func copy(_ input: URL) -> Command {
            let output = work.appendingPathComponent(input.lastPathComponent)
            return .buildCommand(displayName: "Stage \(target.name) input \(input.lastPathComponent)",
                                 executable: URL(fileURLWithPath: "/bin/cp"), arguments: [input.path, output.path],
                                 inputFiles: [input], outputFiles: [output])
        }
        if target.name == "TrainerCore" {
            return [copy(source("tests/fixtures/swift/GameModuleDescriptorStub.swift"))]
        }

        let id: String, state: [String], worker: [String], fixtures: [String]
        let profile = ["BackendFiles", "VersionedDocumentStore", "ProfileStore", "OpaqueProfile", "LinuxSHA256"]
        let numeric = ["tests/fixtures/PercentPathExpectations.swift", "tests/fixtures/swift/NumericCatalogCoverage.swift"]
        switch target.name {
        case "HadesPreferenceTests":
            id = "hades"; state = profile; worker = ["HadesPreferences"]; fixtures = numeric
        case "Hades2PreferenceTests":
            id = "hades2"; state = profile
            worker = ["Hades2Preferences", "Hades2DesiredReconciler", "Hades2CommandValidation"]; fixtures = []
        case "DeadCellsPreferenceTests":
            id = "deadcells"; state = ["BackendFiles"]; worker = ["DeadCellsPreferences"]; fixtures = numeric
        default:
            throw UnsupportedTarget(name: target.name)
        }
        let inputs = ["Sources/Core/Runtime/BackendWire.swift", "Sources/Core/Runtime/TrainerJSON.swift",
                      "Sources/Backend/WorkerAdapter.swift"]
            + state.map { "Sources/Backend/State/\($0).swift" }
            + worker.map { "Modules/\(id)/worker/\($0).swift" } + fixtures
        let module = source("Modules/\(id)")
        let manifest = module.appendingPathComponent("module.json")
        let metadata = module.appendingPathComponent("commands.json")
        let declaration = try MGTMetadataJSON.decode(Data(contentsOf: manifest)) as? [String: Any]
        let locales = (declaration?["appResources"] as? [[String: String]] ?? [])
            .filter { ["\(id).en.json", "\(id).zh-CN.json"].contains($0["destination"] ?? "") }
            .compactMap { $0["source"] }.map { module.appendingPathComponent($0) }
        let commandDirectory = work.appendingPathComponent("Commands")
        return inputs.map { copy(source($0)) } + [
            .buildCommand(displayName: "Generate \(target.name) command fixture",
                          executable: try context.tool(named: "BindingGenerator").url,
                          arguments: [root.path, commandDirectory.path, "--command-fixture", module.path],
                          inputFiles: [manifest, metadata] + locales,
                          outputFiles: [commandDirectory.appendingPathComponent("SelectedCommand.swift")]),
        ]
    }
}

private struct UnsupportedTarget: Error { let name: String }
