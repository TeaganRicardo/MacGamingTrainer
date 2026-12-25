import Foundation
import PackagePlugin

@main
struct PreferenceSources: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let module = context.package.directoryURL.deletingLastPathComponent().deletingLastPathComponent()
        let root = module.deletingLastPathComponent().deletingLastPathComponent()
        let work = context.pluginWorkDirectoryURL
        let id = module.lastPathComponent
        let manifest = module.appendingPathComponent("module.json")
        let metadata = module.appendingPathComponent("commands.json")
        let declaration = try MGTMetadataJSON.decode(Data(contentsOf: manifest)) as? [String: Any]
        let locales = (declaration?["appResources"] as? [[String: String]] ?? [])
            .filter { ["\(id).en.json", "\(id).zh-CN.json"].contains($0["destination"] ?? "") }
            .compactMap { $0["source"] }.map { module.appendingPathComponent($0) }
        let commandDirectory = work.appendingPathComponent("Commands")
        return [.buildCommand(displayName: "Generate \(target.name) command fixture",
                              executable: try context.tool(named: "BindingGenerator").url,
                              arguments: [root.path, commandDirectory.path, "--command-fixture", module.path],
                              inputFiles: [manifest, metadata] + locales,
                              outputFiles: [commandDirectory.appendingPathComponent("SelectedCommand.swift")])]
    }
}
