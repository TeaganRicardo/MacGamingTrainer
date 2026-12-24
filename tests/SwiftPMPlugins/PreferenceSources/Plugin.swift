import Foundation
import PackagePlugin

@main
struct PreferenceSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let root = context.package.directoryURL
        let work = context.pluginWorkDirectoryURL
        // This is a Core-owned type, staged only in the portable Core slice.
        if target.name == "TrainerCore" {
            return [FixtureInputs.copy(root.appendingPathComponent("Sources/Core/Runtime/GameModuleDescriptor.swift"),
                                       target: target.name, work: work)]
        }

        let fixture = try FixtureInputs.load(target)
        let inputs = try FixtureInputs.sources(fixture.target, root: root)
        var commands = inputs.map { FixtureInputs.copy($0, target: target.name, work: work, declaration: fixture.declaration) }
        if fixture.target.commandFixture == true {
            let module = fixture.module, id = module.lastPathComponent
            let manifest = module.appendingPathComponent("module.json")
            let metadata = module.appendingPathComponent("commands.json")
            let declaration = try MGTMetadataJSON.decode(Data(contentsOf: manifest)) as? [String: Any]
            let locales = (declaration?["appResources"] as? [[String: String]] ?? [])
                .filter { ["\(id).en.json", "\(id).zh-CN.json"].contains($0["destination"] ?? "") }
                .compactMap { $0["source"] }.map { module.appendingPathComponent($0) }
            let commandDirectory = work.appendingPathComponent("Commands")
            commands.append(.buildCommand(displayName: "Generate \(target.name) command fixture",
                                          executable: try context.tool(named: "BindingGenerator").url,
                                          arguments: [root.path, commandDirectory.path, "--command-fixture", module.path],
                                          inputFiles: [manifest, metadata, fixture.declaration] + locales,
                                          outputFiles: [commandDirectory.appendingPathComponent("SelectedCommand.swift")]))
        }
        return commands
    }
}
